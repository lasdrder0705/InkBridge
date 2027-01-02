import Foundation
import CryptoKit
import WebKit
import UniformTypeIdentifiers
import AVFoundation
import PDFKit
import Vision
import ImageIO
import Speech
#if os(macOS)
import AppKit
typealias LabPlatformView = NSView
#else
import UIKit
import PhotosUI
typealias LabPlatformView = UIView

// Measure the docked keyboard without animating WKWebView's bounds. WebKit
// otherwise scrolls the focused field while UIKit is resizing the same page.
@MainActor
private final class KeyboardOverlap: UIView {
    weak var shell: WKWebView?
    private var sentHeight: Int?

    // The editor itself has no native scroll range. WebKit can enqueue a
    // keyboard-sized bounds.origin animation even after the model offset
    // has returned to zero. Cancel it on this one layer, never its children.
    func pinOrigin() {
        guard let scroll = shell?.scrollView else { return }
        if scroll.contentOffset != .zero {
            UIView.performWithoutAnimation { scroll.setContentOffset(.zero, animated: false) }
        }
        scroll.layer.removeAllAnimations()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updatePage()
    }

    func updatePage(reloaded: Bool = false) {
        guard let shell, let superview else { return }
        let height = max(0, Int((superview.bounds.height - bounds.height).rounded(.up)))
        guard reloaded || height != sentHeight else { return }
        sentHeight = height
        pinOrigin()
        DispatchQueue.main.async { [weak self] in self?.pinOrigin() }
        shell.evaluateJavaScript("window.labKeyboardInset?.(\(height))", completionHandler: nil)
    }
}
#endif

@MainActor
private final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: LabHost?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner, message.webView === owner.shell, message.frameInfo.isMainFrame,
              message.name == "lab", let input = message.body as? [String: Any],
              let method = input["method"] as? String, let args = input["args"] as? [String: Any] else {
            replyHandler(nil, "消息来源无效。")
            return
        }
        Task { @MainActor in
            do { replyHandler(try await owner.handle(method, args), nil) }
            catch is CancellationError { replyHandler(nil, "已停止。") }
            catch { replyHandler(nil, error.localizedDescription) }
        }
    }
}

@MainActor
final class LabHost: LabPlatformView, WKNavigationDelegate {
    private static var resourceBundle: Bundle {
        #if SWIFT_PACKAGE
        return .module
        #else
        return .main
        #endif
    }
    let shell: WKWebView
    private let preview = PreviewEngine()
    private var browser:ResearchBrowser?
    private let reader=ResearchReader()
    // Scope every task to this editor, even when two scenes share a connection.
    private let windowID = UUID().uuidString
    private var running = [String:ResearchReader]()
    private func endRun(_ id:String) {
        guard let instance=running.removeValue(forKey:id) else {return}
        instance.stop()
        if let notebook {notebook.connection.endRun(windowID + id)}
        else {gateway.cancel(runID:windowID + id)}
        preview.unregister(runID:id)
    }
    private func cancelWindowTasks() {
        for key in Array(running.keys) {endRun(key)}
        gateway.cancel(runID:windowID)
    }
    private let gateway: ModelGateway
    private var activeModelID: String?
    private let library: LabLibrary
    private let notebook: NotebookLink?
    private let bridge = Bridge()
    private var loadingBundle = false
    private var presentingFileDialog = false
    private var ownsActiveVoiceInput = false
    #if LAB_QA
    var testFile: URL?
    var exportedForTest: String?
    var archiveForTest: Data?
    var previewForTest: WKWebView {preview.view}
    var browserForTest: WKWebView? {browser?.view}
    #endif
    #if os(macOS)
    override var isFlipped: Bool { true }
    #else
    weak var presenter: UIViewController?
    private let keyboardOverlap = KeyboardOverlap()
    private var fileResult: CheckedContinuation<[URL], Never>?
    private var photoResult:CheckedContinuation<[PHPickerResult],Never>?
    #endif

    init(frame: CGRect, library: LabLibrary = LabLibrary(), gateway: ModelGateway? = nil, notebook: NotebookLink? = nil) {
        self.notebook = notebook
        self.library = library
        self.gateway = notebook?.connection.gateway ?? gateway ?? ModelGateway()
        activeModelID = notebook?.connection.fields?["connectionID"] as? String
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // A minimized editor remains part of the current scene. Let WebKit
        // deliver bridge callbacks while the user reads another notebook.
        if notebook != nil {config.preferences.inactiveSchedulingPolicy = .none}
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "lab")
        if notebook != nil {
            config.userContentController.addUserScript(WKUserScript(source:"window.inkNotebook=true",injectionTime:.atDocumentStart,forMainFrameOnly:true))
            if notebook?.presentationMode == .embeddedSplit {
                config.userContentController.addUserScript(WKUserScript(source:"window.inkSplitPane=true",injectionTime:.atDocumentStart,forMainFrameOnly:true))
            }
        }
        self.shell = WKWebView(frame: CGRect(origin:.zero, size:frame.size), configuration: config)
        super.init(frame:frame)
        bridge.owner = self
        shell.navigationDelegate = self
        #if os(macOS)
        shell.autoresizingMask = [.width, .height]
        shell.allowsMagnification = false
        wantsLayer = true
        #else
        shell.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shell.isOpaque = false
        shell.backgroundColor = .clear
        shell.underPageBackgroundColor = .clear
        shell.scrollView.backgroundColor = .clear
        shell.scrollView.isScrollEnabled = false
        shell.scrollView.bounces = false
        shell.scrollView.delegate = self
        shell.scrollView.contentInsetAdjustmentBehavior = .never
        keyboardOverlap.shell = shell
        keyboardOverlap.isUserInteractionEnabled = false
        keyboardOverlap.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keyboardOverlap)
        NSLayoutConstraint.activate([
            keyboardOverlap.leadingAnchor.constraint(equalTo: leadingAnchor),
            keyboardOverlap.trailingAnchor.constraint(equalTo: trailingAnchor),
            keyboardOverlap.topAnchor.constraint(equalTo: topAnchor),
            keyboardOverlap.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)
        ])
        #endif
        shell.allowsBackForwardNavigationGestures = false
        addSubview(shell)
        preview.view.frame = CGRect(x:0,y:0,width:900,height:650)
        mountPreview()
        preview.onReplaced = { [weak self] in self?.mountPreview() }
        preview.onTerminated = { [weak self] in
            guard let self else { return }
            self.preview.resetMain()
            self.shell.evaluateJavaScript("window.labPreviewLost?.()",completionHandler:nil)
        }
        loadEditor()
    }

    private func mountPreview() {
        preview.view.isHidden = true
        #if os(macOS)
        preview.view.wantsLayer = true
        preview.view.layer?.cornerRadius = 11
        preview.view.layer?.masksToBounds = true
        #else
        preview.view.layer.cornerRadius = 11
        preview.view.clipsToBounds = true
        #endif
        addSubview(preview.view)
    }

    private func resetPreview() {
        preview.reset()
    }

    private func clearBrowser() {
        reader.stop()
        browser?.end()
        browser=nil
    }

    private func webBrowser()->ResearchBrowser {
        if let browser {return browser}
        let new=ResearchBrowser()
        new.onChange={[weak self] state in
            self?.shell.callAsyncJavaScript("window.labWebState?.(data)",arguments:["data":state],
                                             in:nil,in:.page,completionHandler:nil)
        }
        browser=new
        addSubview(new.view)
        return new
    }

    required init?(coder: NSCoder) { fatalError() }

    private func loadEditor() {
        guard let url = Self.resourceBundle.url(forResource:"editor", withExtension:"html"),
              let html = try? String(contentsOf:url, encoding:.utf8) else {
            if let notebook {notebook.onFailure?("课件编辑器资源不完整，请重新安装墨页。")}
            else {assertionFailure("Missing bundled editor")}
            return
        }
        loadingBundle = true
        shell.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === shell, loadingBundle, action.targetFrame?.isMainFrame == true,
              action.request.url?.absoluteString == "about:blank" else {
            decisionHandler(.cancel)
            return
        }
        loadingBundle = false
        decisionHandler(.allow)
    }

    #if os(iOS)
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === shell {
            keyboardOverlap.updatePage(reloaded: true)
            applyChromeInsetsToShell()
        }
    }
    #endif

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === shell {
            if notebook?.finished == true {return}
            if let notebook, notebook.submitted {try? notebook.leave();return}
            shellReady = false
            notebook?.onReload?()
            activeModelID=nil
            cancelWindowTasks()
            if ownsActiveVoiceInput {
                ownsActiveVoiceInput = false
                AuthoringBridgeHub.activeVoiceInputProvider?.cancelVoiceInput()
            }
            if notebook == nil { gateway.clear() }
            clearBrowser()
            resetPreview()
            loadEditor()
        }
    }

    private var shellReady = false
    private var pendingCanvasEvent: [String: Any]?
    private var pendingSplitExpanded: Bool?
    private var pendingChromeInsets: (top: CGFloat, leading: CGFloat) = (0, 0)

    func updateSafeAreaChrome(top: CGFloat, leading: CGFloat) {
        let cleanTop = max(0, top)
        let cleanLeading = max(0, leading)
        pendingChromeInsets = (cleanTop, cleanLeading)
        applyChromeInsetsToShell()
    }

    private func applyChromeInsetsToShell() {
        let topPx = Int(pendingChromeInsets.top.rounded(.up))
        let leadingPx = Int(pendingChromeInsets.leading.rounded(.up))
        let script = """
        document.documentElement.style.setProperty('--ink-safe-top','\(topPx)px');
        document.documentElement.style.setProperty('--ink-traffic-leading','\(leadingPx)px');
        window.labChromeInsets?.({top:\(topPx),leading:\(leadingPx)});
        """
        shell.evaluateJavaScript(script, completionHandler: nil)
    }

    func notifyCanvasChanged(revision: String, pageIndex: Int, isBoard: Bool, strokeCount: Int) {
        let payload: [String: Any] = [
            "revision": revision,
            "pageIndex": pageIndex,
            "isBoard": isBoard,
            "strokeCount": strokeCount
        ]
        pendingCanvasEvent = payload
        guard shellReady else { return }
        shell.callAsyncJavaScript("window.labCanvasChanged?.(data)", arguments: ["data": payload],
                                  in: nil, in: .page, completionHandler: nil)
    }

    func setSplitExpanded(_ expanded: Bool) {
        pendingSplitExpanded = expanded
        guard shellReady else { return }
        shell.callAsyncJavaScript("window.labSplitExpanded?.(expanded)", arguments: ["expanded": expanded],
                                  in: nil, in: .page, completionHandler: nil)
    }

    func notifyUnifiedModelConfigChanged() {
        guard let notebook else { return }
        let refreshed = notebook.connection.reloadFromUnifiedProvider()
        activeModelID = notebook.connection.fields?["connectionID"] as? String
        guard shellReady else { return }
        var payload: [String: Any] = [
            "hasUnifiedProvider": notebook.connection.hasUnifiedProvider,
            "profiles": notebook.connection.listUnifiedProfiles()
        ]
        if let config = refreshed ?? notebook.connection.fields { payload["config"] = config }
        if let critic = notebook.connection.criticFields { payload["critic"] = critic }
        if let warning = notebook.connection.warning { payload["warning"] = warning }
        shell.callAsyncJavaScript("window.labUnifiedModelChanged?.(data)", arguments: ["data": payload],
                                  in: nil, in: .page, completionHandler: nil)
    }

    func command(_ name: String) {
        shell.callAsyncJavaScript("window.labCommand?.(command)", arguments:["command":name],
                                  in:nil, in:.page, completionHandler:nil)
    }

    func flushBeforeLeaving(stop: Bool) async throws {
        _ = try await shell.callAsyncJavaScript("return (await window.labFlush?.(stop)) ?? true",
                                              arguments:["stop":stop], in:nil, contentWorld:.page)
    }

    /// 读取课件工坊当前运行态（对接 Web 侧 `window.labReadVoiceState()`，供 Skydive 场景 A 实时语音协同使用）。
    func readVoiceState() async -> [String: Any]? {
        guard shellReady else { return nil }
        let script = "return typeof window.labReadVoiceState === 'function' ? window.labReadVoiceState() : null;"
        let value = try? await shell.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        return value as? [String: Any]
    }

    /// 将实时语音工具产出的课件联动指令直连下发至 Web 侧 `window.labVoiceDispatch(...)`。
    func dispatchVoiceCommand(op: String, page: Int?, instruction: String) async throws -> String {
        guard shellReady else {
            return #"{"ok":false,"error":"editor_not_ready"}"#
        }
        var payload: [String: Any] = [
            "op": op,
            "instruction": instruction
        ]
        if let page { payload["page"] = page }
        let script = """
        if (typeof window.labVoiceDispatch !== 'function') {
          return JSON.stringify({ ok: false, error: 'labVoiceDispatch_unavailable' });
        }
        const res = await window.labVoiceDispatch(payload);
        return typeof res === 'string' ? res : JSON.stringify(res ?? { ok: true });
        """
        let raw = try await shell.callAsyncJavaScript(script, arguments: ["payload": payload], in: nil, contentWorld: .page)
        if let text = raw as? String { return text }
        if let dict = raw as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return #"{"ok":true}"#
    }

    /// 汇总当前课件页与运行态摘要，供实时多模态模型理解上下文。
    func readCurrentSlideSummary() async -> String? {
        guard let state = await readVoiceState() else { return nil }
        let title = (state["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let page = (state["page"] as? NSNumber)?.intValue ?? 0
        let busy = (state["busy"] as? Bool) ?? false
        let tab = (state["tab"] as? String) ?? ""
        let name = title.isEmpty ? "未命名课件" : title
        return "AI 课件工坊《\(name)》，当前页码：\(page)，视图：\(tab.isEmpty ? "预览" : tab)，状态：\(busy ? "正在生成" : "空闲")"
    }

    #if !os(macOS)
    /// 截取当前课件预览（优先真实预览 `WKWebView`，隐藏时回退主界面；640px 轻量且强制 `afterScreenUpdates = false` 零闪屏）。
    func capturePreviewSnapshotImage() async -> UIImage? {
        let target: WKWebView
        if !preview.view.isHidden, preview.view.bounds.width > 20, preview.view.bounds.height > 20 {
            target = preview.view
        } else if shell.bounds.width > 20, shell.bounds.height > 20 {
            target = shell
        } else {
            return nil
        }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        config.snapshotWidth = NSNumber(value: min(640.0, max(320.0, Double(target.bounds.width))))
        return try? await target.takeSnapshot(configuration: config)
    }

    /// 在课件预览或工坊界面直接执行点击、滑块设值、拖拽、滑动、翻页等 UI 交互动作（供 Skydive 实时语音操控）。
    func performPreviewUIAction(
        op: String,
        nx: Double?,
        ny: Double?,
        endX: Double? = nil,
        endY: Double? = nil,
        direction: String?,
        amount: Double?,
        targetLabel: String?,
        page: Int?,
        value: String? = nil,
        delta: Double? = nil
    ) async -> String {
        let webTarget: WKWebView = (!preview.view.isHidden && preview.view.bounds.width > 20) ? preview.view : shell
        if op == "turn_page" {
            let cmd = (direction == "prev") ? "prev_slide" : "next_slide"
            if let res = try? await executePreviewCommand(cmd),
               let data = try? JSONSerialization.data(withJSONObject: res, options: [.sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
        }
        let js = """
        const vw = Math.max(window.innerWidth || 1, 1);
        const vh = Math.max(window.innerHeight || 1, 1);
        const vx = Math.max(1, Math.min(vw - 2, (nx ?? 0.5) * vw));
        const vy = Math.max(1, Math.min(vh - 2, (ny ?? 0.5) * vh));
        if (op === 'tap' || op === 'double_tap') {
          let el = null;
          if (targetLabel && targetLabel.length > 0) {
            const needle = targetLabel.toLowerCase();
            for (const node of document.querySelectorAll('button, a, [role="button"], [role="tab"], input, summary, [onclick]')) {
              const r = node.getBoundingClientRect();
              if (r.width < 8 || r.height < 8 || r.bottom < 0 || r.top > vh) continue;
              const txt = ((node.getAttribute('aria-label') || '') + ' ' + (node.innerText || '') + ' ' + (node.value || '')).replace(/\\s+/g, ' ').trim().toLowerCase();
              if (txt && (txt === needle || txt.includes(needle))) { el = node; break; }
            }
          }
          if (!el) el = document.elementFromPoint(vx, vy);
          if (!el) return JSON.stringify({ ok: false, detail: '未找到目标元素' });
          const clickable = el.closest('button, a, [role="button"], [role="tab"], input, summary, [onclick]') || el;
          clickable.click();
          if (op === 'double_tap') clickable.dispatchEvent(new MouseEvent('dblclick', { bubbles: true, cancelable: true }));
          return JSON.stringify({ ok: true, detail: '已点击' });
        }
        if (op === 'set_value') {
          const controls = Array.from(document.querySelectorAll('input[type="range"], input[type="number"], input[type="text"], select'))
            .filter(el => { const r = el.getBoundingClientRect(); return !el.disabled && r.width >= 10 && r.height >= 10 && r.bottom >= 0 && r.top <= vh; });
          if (controls.length === 0) return JSON.stringify({ ok: false, detail: '未找到可调节控件' });
          const needle = String(targetLabel || '').toLowerCase();
          let el = controls[0];
          if (needle) {
            for (const c of controls) {
              const txt = ((c.getAttribute('aria-label') || '') + ' ' + (c.parentElement?.innerText || '')).toLowerCase();
              if (txt.includes(needle)) { el = c; break; }
            }
          }
          const minVal = (el.min !== '' && !Number.isNaN(Number(el.min))) ? Number(el.min) : -1e9;
          const maxVal = (el.max !== '' && !Number.isNaN(Number(el.max))) ? Number(el.max) : 1e9;
          const curVal = !Number.isNaN(Number(el.value)) ? Number(el.value) : 0;
          const cleaned = String(rawValue || '').replace(/[°度%]/g, '').trim();
          let nextVal = (cleaned !== '' && !Number.isNaN(Number(cleaned))) ? Number(cleaned) : (hasDelta ? curVal + deltaVal : curVal + (dir === 'left' || dir === 'down' ? -10 : 10));
          if (Number.isFinite(minVal)) nextVal = Math.max(minVal, nextVal);
          if (Number.isFinite(maxVal)) nextVal = Math.min(maxVal, nextVal);
          const desc = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
          if (el.tagName.toLowerCase() === 'input' && desc && typeof desc.set === 'function') desc.set.call(el, String(nextVal));
          else el.value = String(nextVal);
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return JSON.stringify({ ok: true, detail: '已调至 ' + nextVal });
        }
        if (op === 'drag') {
          const ex = Math.max(1, Math.min(vw - 2, ((endX >= 0 ? endX : (nx ?? 0.5) + (dir === 'left' ? -0.2 : 0.2))) * vw));
          const ey = Math.max(1, Math.min(vh - 2, ((endY >= 0 ? endY : (ny ?? 0.5))) * vh));
          const target = document.elementFromPoint(vx, vy) || document.body;
          const base = { bubbles: true, cancelable: true, view: window, buttons: 1, pointerId: 1, pointerType: 'touch', isPrimary: true };
          target.dispatchEvent(new PointerEvent('pointerdown', Object.assign({}, base, { clientX: vx, clientY: vy })));
          for (let i = 1; i <= 6; i++) {
            const cx = vx + (ex - vx) * (i / 6), cy = vy + (ey - vy) * (i / 6);
            window.dispatchEvent(new PointerEvent('pointermove', Object.assign({}, base, { clientX: cx, clientY: cy })));
          }
          window.dispatchEvent(new PointerEvent('pointerup', Object.assign({}, base, { buttons: 0, clientX: ex, clientY: ey })));
          return JSON.stringify({ ok: true, detail: '已完成拖拽' });
        }
        if (op === 'scroll' || op === 'swipe') {
          const frac = Math.min(1.5, Math.max(0.1, amount || 0.55));
          const dy = dir === 'down' ? Math.round(vh * frac) : (dir === 'up' ? -Math.round(vh * frac) : 0);
          const dx = dir === 'right' ? Math.round(vw * frac) : (dir === 'left' ? -Math.round(vw * frac) : 0);
          let node = document.elementFromPoint(vx, vy);
          let moved = false;
          while (node && node !== document.body && node !== document.documentElement) {
            const st = getComputedStyle(node);
            if ((dy !== 0 && (st.overflowY === 'auto' || st.overflowY === 'scroll') && node.scrollHeight > node.clientHeight + 4) ||
                (dx !== 0 && (st.overflowX === 'auto' || st.overflowX === 'scroll') && node.scrollWidth > node.clientWidth + 4)) {
              node.scrollBy({ top: dy, left: dx, behavior: 'smooth' });
              moved = true;
              break;
            }
            node = node.parentElement;
          }
          if (!moved) window.scrollBy({ top: dy, left: dx, behavior: 'smooth' });
          return JSON.stringify({ ok: true, detail: '已滑动' });
        }
        return JSON.stringify({ ok: false, detail: '不支持的操作' });
        """
        let args: [String: Any] = [
            "op": op,
            "nx": nx ?? 0.5,
            "ny": ny ?? 0.5,
            "endX": endX ?? -1.0,
            "endY": endY ?? -1.0,
            "dir": direction ?? "down",
            "amount": amount ?? 0.55,
            "targetLabel": targetLabel ?? "",
            "page": page ?? 0,
            "rawValue": value ?? "",
            "hasDelta": delta != nil,
            "deltaVal": delta ?? 0.0
        ]
        if let str = try? await webTarget.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? String {
            return str
        }
        return #"{"ok":true}"#
    }
    #endif

    /// 执行来自实时语音协同的课件预览翻页控制（`next_slide` / `prev_slide`）。
    private func executePreviewCommand(_ command: String) async throws -> [String: Any] {
        guard command == "next_slide" || command == "prev_slide" else {
            throw LabError("不支持的预览控制指令。")
        }
        let script = """
        const isNext = (cmd === 'next_slide');
        const snapshot = () => {
          const active = document.querySelector('.slide.active, .page.active, section.active, [aria-current="page"], [aria-current="step"]');
          const activeIdx = active ? Array.from(document.querySelectorAll('.slide, .page, section')).indexOf(active) : -1;
          return `${location.hash}|${Math.round(window.scrollX)}|${Math.round(window.scrollY)}|${activeIdx}|${active ? active.id : ''}`;
        };
        if (window.Reveal && typeof (isNext ? window.Reveal.next : window.Reveal.prev) === 'function') {
          isNext ? window.Reveal.next() : window.Reveal.prev();
          return { ok: true, command: cmd, strategy: 'reveal' };
        }
        const directFn = isNext
          ? (window.nextSlide || window.inkBridgeNextSlide || window.goNextSlide)
          : (window.prevSlide || window.inkBridgePrevSlide || window.goPrevSlide);
        if (typeof directFn === 'function') {
          directFn();
          return { ok: true, command: cmd, strategy: 'global_fn' };
        }
        const before = snapshot();
        const key = isNext ? 'ArrowRight' : 'ArrowLeft';
        const code = isNext ? 39 : 37;
        const ev = new KeyboardEvent('keydown', { key, code: key, keyCode: code, which: code, bubbles: true, cancelable: true });
        (document.body || document).dispatchEvent(ev);
        if (snapshot() !== before) {
          return { ok: true, command: cmd, strategy: 'keydown' };
        }
        const selectors = isNext
          ? ['[data-nav="next"]', '[data-action="next"]', '[data-slide="next"]', '.next-slide', '.slide-next', '#next-btn', '#btn-next', '.btn-next', 'button.next']
          : ['[data-nav="prev"]', '[data-action="prev"]', '[data-slide="prev"]', '.prev-slide', '.slide-prev', '#prev-btn', '#btn-prev', '.btn-prev', 'button.prev'];
        const isVisible = (el) => {
          if (!el || el.disabled) return false;
          const r = el.getBoundingClientRect();
          const st = getComputedStyle(el);
          return r.width > 0 && r.height > 0 && st.visibility !== 'hidden' && st.display !== 'none';
        };
        for (const sel of selectors) {
          const btn = document.querySelector(sel);
          if (isVisible(btn)) {
            btn.click();
            return { ok: true, command: cmd, strategy: 'selector_button' };
          }
        }
        const labelPattern = isNext ? /(下一页|下页|next|›|→)/i : /(上一页|上页|prev|previous|‹|←)/i;
        for (const btn of document.querySelectorAll('button, [role="button"], a')) {
          if (!isVisible(btn)) continue;
          const label = ((btn.getAttribute('aria-label') || '') + ' ' + (btn.textContent || '')).trim();
          if (label.length <= 24 && labelPattern.test(label)) {
            btn.click();
            return { ok: true, command: cmd, strategy: 'label_button' };
          }
        }
        const delta = (isNext ? 1 : -1) * Math.max(240, Math.round(window.innerHeight * 0.85));
        window.scrollBy({ top: delta, behavior: 'smooth' });
        return { ok: true, command: cmd, strategy: 'scroll' };
        """
        let raw = try await preview.view.callAsyncJavaScript(
            script,
            arguments: ["cmd": command],
            in: nil,
            contentWorld: .page
        )
        if let dict = raw as? [String: Any] {
            return dict
        }
        return ["ok": true, "command": command, "strategy": "unknown"]
    }

    private func pushVoiceInputEvent(_ event: InkAuthoringVoiceInputEvent) {
        guard shellReady else { return }
        shell.callAsyncJavaScript(
            "window.labVoiceInput?.(data)",
            arguments: ["data": event.dictionary],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    private func handleVoiceInput(_ args: [String: Any]) async throws -> [String: Any] {
        let action = (args["action"] as? String ?? "status")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let provider = AuthoringBridgeHub.activeVoiceInputProvider else {
            let unavailable = InkAuthoringVoiceInputEvent(
                recording: false,
                text: "",
                isFinal: false,
                level: 0,
                engine: "unavailable",
                error: action == "start" ? "当前环境未接入语音转文字引擎。" : nil
            )
            if action == "start" {
                pushVoiceInputEvent(unavailable)
            }
            return unavailable.dictionary
        }
        switch action {
        case "start":
            let rawLocale = (args["locale"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let locale = (rawLocale?.isEmpty == false) ? rawLocale! : "zh-CN"
            ownsActiveVoiceInput = true
            do {
                let event = try await provider.startVoiceInput(locale: locale) { [weak self] update in
                    guard let self else { return }
                    if !update.recording {
                        self.ownsActiveVoiceInput = false
                    }
                    self.pushVoiceInputEvent(update)
                }
                if !event.recording {
                    ownsActiveVoiceInput = false
                }
                pushVoiceInputEvent(event)
                return event.dictionary
            } catch {
                ownsActiveVoiceInput = false
                let failed = InkAuthoringVoiceInputEvent(
                    recording: false,
                    text: "",
                    isFinal: false,
                    level: 0,
                    engine: "unavailable",
                    error: error.localizedDescription
                )
                pushVoiceInputEvent(failed)
                return failed.dictionary
            }
        case "stop":
            ownsActiveVoiceInput = false
            let event = await provider.stopVoiceInput()
            pushVoiceInputEvent(event)
            return event.dictionary
        case "cancel":
            ownsActiveVoiceInput = false
            provider.cancelVoiceInput()
            let current = await provider.voiceInputStatus()
            let cancelled = InkAuthoringVoiceInputEvent(
                recording: false,
                text: "",
                isFinal: false,
                level: 0,
                engine: current.engine
            )
            pushVoiceInputEvent(cancelled)
            return cancelled.dictionary
        case "status":
            let status = await provider.voiceInputStatus()
            return status.dictionary
        default:
            throw LabError("不支持的语音输入操作。")
        }
    }

    private func openLocalFileInBrowser() async throws -> [String: Any] {
        let files = try await open(kind: "browserFile")
        guard let first = files.first,
              let name = first["name"],
              let b64 = first["data"],
              let data = Data(base64Encoded: b64) else {
            var current = try await webBrowser().act("status", args: [:])
            current["cancelled"] = true
            return current
        }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        let title = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        let mime: String
        switch ext {
        case "html", "htm": mime = "text/html"
        case "md", "markdown": mime = "text/markdown"
        case "svg": mime = "image/svg+xml"
        case "json": mime = "application/json"
        case "pdf": mime = "application/pdf"
        default: mime = "text/plain"
        }
        if mime == "application/pdf" {
            let excerpt: String = await Task.detached(priority: .userInitiated) {
                guard let info = try? PDFEngine.inspect(pdfData: data, includeText: true, maxTextCharsPerPage: 1000, maxPages: 6),
                      let pages = info["pages"] as? [[String: Any]] else { return "" }
                return pages.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }.value
            return try await webBrowser().openLocalPDF(data: data, title: title, sourceName: name, excerpt: excerpt)
        }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return try await webBrowser().openContent(html: text, title: title, mime: mime, sourceName: name)
    }

    func shutDown() {
        bridge.owner=nil
        activeModelID=nil
        cancelWindowTasks()
        if ownsActiveVoiceInput {
            ownsActiveVoiceInput = false
            AuthoringBridgeHub.activeVoiceInputProvider?.cancelVoiceInput()
        }
        if notebook == nil {gateway.stopDiscovery()}
        shell.stopLoading()
        shell.navigationDelegate=nil
        clearBrowser()
        preview.stop()
        #if !os(macOS)
        finish([])
        let photos=photoResult
        photoResult=nil
        photos?.resume(returning:[])
        #endif
    }

    fileprivate func handle(_ method: String, _ args: [String:Any]) async throws -> Any {
        func string(_ key: String) throws -> String {
            guard let s = args[key] as? String else { throw LabError("缺少必要的参数。") }
            return s
        }
        let runID = args["runID"] as? String
        if let id = runID {
            guard UUID(uuidString:id) != nil else {throw LabError("无效的任务编号。")}
            switch method {
            case "beginRun":
                guard notebook?.finished != true else {throw CancellationError()}
                guard running[id] == nil else {throw LabError("任务已在进行。")}
                notebook?.connection.beginRun(windowID + id, connectionID:activeModelID)
                running[id]=ResearchReader()
                preview.register(runID:id)
                return true
            case "stop", "endRun":
                endRun(id)
                return true
            default:
                guard running[id] != nil else {throw CancellationError()}
            }
        }
        if let notebook {
            // SwiftUI animates dismissal for several frames. A pending layout
            // message from the outgoing shell must not become an error alert.
            if notebook.finished, method == "layout" { return true }
            guard !notebook.finished else {throw LabError("课件编辑已关闭。")}
            switch method {
            case "inkStart":
                let initial = try await notebook.initial()
                activeModelID = notebook.connection.fields?["connectionID"] as? String
                return initial
            case "inkFresh": return try notebook.startFresh(string("id"))
            case "inkReady":
                shellReady = true
                notebook.onReady?()
                applyChromeInsetsToShell()
                if let expanded = pendingSplitExpanded {
                    shell.callAsyncJavaScript("window.labSplitExpanded?.(expanded)", arguments: ["expanded": expanded],
                                              in: nil, in: .page, completionHandler: nil)
                }
                if let canvasEvent = pendingCanvasEvent {
                    shell.callAsyncJavaScript("window.labCanvasChanged?.(data)", arguments: ["data": canvasEvent],
                                              in: nil, in: .page, completionHandler: nil)
                }
                return true
            case "inkSetExpanded":
                let expanded = args["expanded"] as? Bool == true
                notebook.onRequestExpand?(expanded)
                return true
            case "inkCloseSplit":
                notebook.onCloseSplit?()
                return true
            case "inkOpenUnifiedSettings":
                notebook.connection.openUnifiedAISettings()
                return true
            case "inkUnifiedProfiles":
                var result: [String: Any] = [
                    "hasUnifiedProvider": notebook.connection.hasUnifiedProvider,
                    "profiles": notebook.connection.listUnifiedProfiles()
                ]
                if let fields = notebook.connection.fields { result["config"] = fields }
                if let critic = notebook.connection.criticFields { result["critic"] = critic }
                return result
            case "inkSelectUnifiedProfile":
                let role = args["role"] as? String ?? "authoring"
                let profileID = try string("profileID")
                let model = args["model"] as? String
                let result = try notebook.connection.selectUnifiedProfile(role: role, profileID: profileID, model: model)
                activeModelID = notebook.connection.fields?["connectionID"] as? String
                return result
            case "inkReadNoteCanvas":
                guard let provider = notebook.canvasProvider else {
                    throw LabError("当前未绑定可读取的笔记画布。")
                }
                let scope = args["scope"] as? String ?? "viewport"
                let pageIndex = args["pageIndex"] as? Int
                let includeImage = args["includeImage"] as? Bool ?? true
                let includeOCR = args["includeOCR"] as? Bool ?? true
                let includeShapes = args["includeShapes"] as? Bool ?? true
                let snap = try await provider.readNoteCanvas(
                    scope: scope,
                    pageIndex: pageIndex,
                    includeImage: includeImage,
                    includeOCR: includeOCR,
                    includeShapes: includeShapes
                )
                var out: [String: Any] = [
                    "revision": snap.revision,
                    "kind": snap.kind,
                    "pageIndex": snap.pageIndex,
                    "pageCount": snap.pageCount,
                    "scope": snap.scope,
                    "structuredJSON": snap.structuredJSON
                ]
                if let imageDataURL = snap.imageDataURL { out["imageDataURL"] = imageDataURL }
                return out
            case "inkListNotePages":
                guard let provider = notebook.canvasProvider else {
                    throw LabError("当前未绑定笔记页面列表。")
                }
                let pages = try await provider.listNotePages()
                return [
                    "noteID": provider.canvasNoteID.uuidString.lowercased(),
                    "title": provider.canvasNoteTitle,
                    "kind": provider.canvasKind,
                    "pages": pages.map(\.dictionary)
                ] as [String: Any]
            case "inkImportNoteImage":
                guard let provider = notebook.canvasProvider else {
                    throw LabError("当前未绑定笔记素材。")
                }
                let itemID = try string("itemID")
                let imported = try await provider.importNoteImage(itemID: itemID)
                return [
                    "name": imported.name,
                    "mime": imported.mime,
                    "dataBase64": imported.dataBase64
                ] as [String: Any]
            case "inkFailure": notebook.onFailure?(String(try string("message").prefix(240)));return true
            case "inkWorkspaceFolders":
                return try await notebook.workspaceFolders()
            case "inkOpenShelfFolder":
                var opened = try await notebook.openShelfFolder(notebookID: string("notebookID"))
                if let doc = notebook.currentPreviewDocument {
                    let resources = try PreviewResources(directory: doc.directory, entry: doc.entry)
                    preview.resources = resources
                    opened["images"] = await resources.imagePaths()
                    opened["usesPackage"] = true
                } else {
                    preview.resources = nil
                    opened["images"] = [] as [String]
                    opened["usesPackage"] = false
                }
                return opened
            case "inkApplyToFolder":
                let keepOpen = args["keepOpen"] as? Bool ?? true
                return try await notebook.applyToFolder(
                    id: string("id"),
                    notebookID: args["notebookID"] as? String,
                    html: string("html"),
                    keepOpen: keepOpen
                )
            case "inkSaveAsCopy":
                return try await notebook.saveAsCopy(
                    id: string("id"),
                    name: string("name"),
                    html: string("html"),
                    subjectID: args["subjectID"] as? String
                )
            case "inkPromoteStaging":
                var promoted = try await notebook.promoteStaging(
                    id: string("id"),
                    name: string("name"),
                    html: string("html"),
                    subjectID: args["subjectID"] as? String
                )
                if let doc = notebook.currentPreviewDocument {
                    let resources = try PreviewResources(directory: doc.directory, entry: doc.entry)
                    preview.resources = resources
                    promoted["images"] = await resources.imagePaths()
                    promoted["usesPackage"] = true
                } else {
                    promoted["images"] = [] as [String]
                    promoted["usesPackage"] = false
                }
                return promoted
            case "inkSelect":
                let linked=try await notebook.select(string("id"))
                if linked,let source=notebook.currentPreviewDocument {
                    let resources=try PreviewResources(directory:source.directory,entry:source.entry)
                    preview.resources=resources
                    return ["usesPackage":true,"images":await resources.imagePaths()] as [String:Any]
                }
                preview.resources=nil
                return ["usesPackage":false,"images":[] as [String]] as [String:Any]
            case "inkPrevious": return try await notebook.prior(string("id"))
            case "inkPublish":
                guard let replace=args["replace"] as? Bool else {throw LabError("请选择保存方式。")}
                let keepOpen=args["keepOpen"] as? Bool == true
                return try await notebook.publish(id:string("id"),name:string("name"),html:string("html"),replace:replace,keepOpen:keepOpen)
            case "inkMinimize","inkActivity":
                try notebook.updateActivity(args,minimize:method=="inkMinimize",running:running.count)
                return true
            case "inkLeave":
                guard running.isEmpty else {throw LabError("仍有任务运行中，请先收起助手。")}
                try notebook.leave()
                return true
            case "list": return try await notebook.projects().map(\.info)
            case "listConversations": return try await notebook.conversations()
            case "updateConversation":
                try await notebook.updateConversation(
                    id: string("id"),
                    chatID: string("chatID"),
                    action: string("action"),
                    changes: args["changes"] as? [String:Any] ?? [:]
                )
                return true
            case "save": return try await notebook.save(string("id"),name:string("name"),payload:string("payload"))
            case "read": return try await notebook.read(string("id"))
            case "delete": try await notebook.delete(string("id"));return true
            default: break
            }
        }
        switch method {
        case "layout":
            let visible = args["visible"] as? Bool == true
            let web=args["target"] as? String == "browser"
            if !visible || web { preview.cancelPick();preview.view.isHidden = true }
            if !visible || !web {browser?.view.isHidden=true}
            guard let x = args["x"] as? Double, let y = args["y"] as? Double,
                  let w = args["width"] as? Double, let h = args["height"] as? Double,
                  [x,y,w,h].allSatisfy(\.isFinite), w > 0, h > 0 else {
                if visible { throw LabError("无效的预览尺寸。") }
                return true
            }
            let rect = bounds.intersection(CGRect(x:x, y:y, width:w, height:h).integral)
            if web && !visible {return true}
            let surface = web ? webBrowser().view : preview.view
            if !rect.isEmpty && !rect.isNull {
                if surface.frame != rect {surface.frame=rect}
                surface.isHidden = !visible
            } else { surface.isHidden = true }
            return true
        case "resetPreview": resetPreview(); return true
        case "preview":
            if args["force"] as? Bool == true { preview.resetMain() }
            return try await preview.display(html: string("html"),startPage:args["page"] as? Int)
        case "previewCommand":
            return try await executePreviewCommand(try string("command"))
        case "reference": return try await preview.reference()
        case "pick": return try await preview.pick(mode:string("mode"))
        case "web":
            let action = try string("action")
            if action == "clear" { clearBrowser(); return [:] as [String: Any] }
            if action == "openLocalFile" { return try await openLocalFileInBrowser() }
            return try await webBrowser().act(action, args: args)
        case "voiceInput":
            return try await handleVoiceInput(args)
        case "research": return try await (runID.flatMap {running[$0]} ?? reader).read(action:string("action"),value:string("value"))
        case "downloadPackage": return try await (runID.flatMap {running[$0]} ?? reader).fetchPackage(urlString:string("url"))
        case "downloadArchive": return try await (runID.flatMap {running[$0]} ?? reader).fetchArchive(urlString:string("url"))
        case "preferences": return try await library.preferences(args["value"] as? String, session:notebook?.sessionID)
        case "copyText":
            let text=String(try string("text").prefix(20_000))
            #if os(macOS)
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text,forType:.string)
            #else
            UIPasteboard.general.setItems([[UTType.plainText.identifier:text]],options:[.localOnly:true])
            return true
            #endif
        case "check":
            let options = args["options"] as? [String:Any] ?? [:]
            return try await preview.test(html:string("html"), options:options, runID:runID)
        case "config":
            var connection: [String: Any]
            if let notebook {
                connection = try notebook.connection.configure(args)
            } else {
                connection = try gateway.configure(args)
                connection["connectionID"] = UUID().uuidString
            }
            activeModelID = connection["connectionID"] as? String
            return connection
        case "discover": return try await gateway.discover(args)
        case "stopDiscovery": gateway.stopDiscovery(try string("id")); return true
        case "model":
            let connectionID=args["connectionID"] as? String
            let service:ModelGateway?
            if let notebook, let runID {
                service=notebook.connection.gateway(forRun:windowID + runID,connectionID:connectionID)
            } else if let current=activeModelID, connectionID==current,
                      notebook == nil || (args["runID"] == nil && notebook?.connection.fields?["connectionID"] as? String == current) {
                service=gateway
            } else {service=nil}
            guard let service else {
                throw LabError("编程模型连接已变更，请重新确认服务后发送。")
            }
            let requestID = args["requestID"] as? String
            let display: ModelDisplay = { [weak self] sequence, delta in
                guard let self, let runID, let requestID, self.running[runID] != nil else {return}
                self.shell.callAsyncJavaScript("window.labDisplay?.(run,request,sequence,delta)", arguments: [
                    "run":runID, "request":requestID, "sequence":sequence,
                    "delta":[
                        "thought":delta.thought,
                        "summary":delta.summary,
                        "text":delta.text,
                        "writing":delta.writing,
                        "thinkingBytes":delta.thinkingBytes,
                        "toolName":delta.toolName,
                        "toolArgsBytes":delta.toolArgsBytes
                    ] as [String:Any]
                ], in:nil, in:.page, completionHandler:nil)
            }
            let progress:ModelProgress = { [weak self] bytes, firstMS in
                guard let self, let runID, let requestID, self.running[runID] != nil else { return }
                self.shell.callAsyncJavaScript("window.labUsage?.(run,request,bytes,first)", arguments: [
                    "run":runID, "request":requestID, "bytes":bytes, "first":firstMS
                ], in:nil, in:.page, completionHandler:nil)
            }
            var requestParams: [String: Any] = ["body": try string("body"), "runID": windowID + (runID ?? "")]
            if let requestID, !requestID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                requestParams["requestID"] = requestID
            }
            do {
                return try await service.request(requestParams,
                                                 display:display,showThoughts:args["showThoughts"] as? Bool == true,
                                                 showAnswer:args["showAnswer"] as? Bool == true,progress:progress)
            } catch ModelGatewayError.timeout(let phase) {
                return phase.bridgeResponse
            }
        case "forget":
            if let notebook { try notebook.connection.forget() }
            else { gateway.clear() }
            activeModelID = nil
            return true
        case "stop": gateway.cancel(runID:windowID); reader.stop(); preview.stop(runID:""); return true
        case "list": return try await library.list().map(\.info)
        case "listConversations": return try await library.allConversations()
        case "updateConversation":
            try await library.updateConversation(
                id: string("id"),
                chatID: string("chatID"),
                action: string("action"),
                changes: args["changes"] as? [String:Any] ?? [:]
            )
            return true
        case "read": return try await library.read(id:string("id"))
        case "save": return try await library.save(id:string("id"), name:string("name"), payload:string("payload")).info
        case "delete": try await library.delete(id:string("id")); return true
        case "open": return try await open(kind:string("kind"))
        case "thumbnail":
            let encoded=try string("data")
            return try await Task.detached(priority:.userInitiated){
                guard encoded.utf8.count<=12*1024*1024,let data=Data(base64Encoded:encoded) else {throw LabError("图片已损坏或过大。")}
                return "data:image/jpeg;base64,"+(try WorkshopImage.jpeg(data)).base64EncodedString()
            }.value
        case "export": return try await exportHTML(html:string("html"), name:string("name"))
        case "decodeFile": return try await decodeFile(args)
        case "pdfInspect":
            let raw = try string("data")
            let includeText = (args["includeText"] as? Bool) ?? true
            let maxPages = (args["maxPages"] as? Int) ?? 40
            let maxChars = (args["maxCharsPerPage"] as? Int) ?? 2400
            return try await Task.detached(priority: .userInitiated) {
                let data = try PDFEngine.decodePDFBase64(raw)
                return try PDFEngine.inspect(
                    pdfData: data,
                    includeText: includeText,
                    maxTextCharsPerPage: maxChars,
                    maxPages: maxPages
                )
            }.value
        case "pdfRenderPage":
            let raw = try string("data")
            let pageIndex = (args["pageIndex"] as? Int) ?? 0
            let maxSide = (args["maxSide"] as? Int) ?? 1400
            let quality = (args["quality"] as? Double) ?? 0.86
            return try await Task.detached(priority: .userInitiated) {
                let data = try PDFEngine.decodePDFBase64(raw)
                return try PDFEngine.renderPage(
                    pdfData: data,
                    pageIndex: pageIndex,
                    maxSide: maxSide,
                    quality: quality
                )
            }.value
        case "pdfFromHTML":
            let html = try string("html")
            let options = args["options"] as? [String: Any] ?? [:]
            return try await PDFEngine.renderHTMLToPDF(html: html, options: options)
        case "exportPDF":
            let data = try PDFEngine.decodePDFBase64(try string("data"))
            return try await exportPDF(data: data, name: try string("name"))
        case "savePDFToShelf":
            let data = try PDFEngine.decodePDFBase64(try string("data"))
            let title = (args["name"] as? String ?? "新建文档")
            if let notebook {
                let res = try await notebook.savePDFToShelf(
                    title: title,
                    data: data,
                    subjectID: args["subjectID"] as? String
                )
                if res["saved"] as? Bool == true {
                    return res
                }
            }
            let exported = try await shareOrExportPDF(data: data, name: title)
            return ["saved": exported, "mode": "shareSheet", "title": title] as [String: Any]
        case "gitDigest":
            // Git's loose object and index identifiers. No archive access to host files.
            let raw=try string("data")
            guard raw.utf8.count<=29*1024*1024,let bytes=Data(base64Encoded:raw) else {throw LabError("无效的 Git 对象。")}
            return Insecure.SHA1.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        case "exportArchive":
            let raw=try string("data")
            guard raw.utf8.count<=86*1024*1024, let data=Data(base64Encoded:raw),data.count<=64*1024*1024,
                  data.starts(with:[0x50,0x4b,3,4]) else {throw LabError("Git 包无效或超过 64 MiB。")}
            return try await exportFile(data:data,name:string("name"),archive:true)
        case "licenses":
            guard let url = Self.resourceBundle.url(forResource:"THIRD_PARTY", withExtension:"txt") else { return "" }
            return try String(contentsOf:url, encoding:.utf8)
        default: throw LabError("当前版本不支持此操作。")
        }
    }

    private static let projectImportContentTypes: [UTType] = {
        let explicitIDs = [
            "org.openxmlformats.wordprocessingml.document",      // .docx
            "com.microsoft.word.doc",                            // .doc
            "org.openxmlformats.spreadsheetml.sheet",            // .xlsx
            "com.microsoft.excel.xls",                           // .xls
            "org.openxmlformats.presentationml.presentation",    // .pptx
            "com.microsoft.powerpoint.ppt",                      // .ppt
            "net.daringfireball.markdown"                        // .md
        ].compactMap { UTType($0) }
        let extTypes = [
            "docx", "doc", "rtf",
            "xlsx", "xls", "csv", "tsv",
            "pptx", "ppt",
            "md", "markdown", "txt", "html", "htm", "css", "js", "mjs", "ts", "tsx", "jsx", "json", "svg", "xml", "py", "yaml", "yml",
            "pdf",
            "mp3", "wav", "m4a", "flac", "aac", "ogg",
            "png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "heif", "avif",
            "mp4", "mov", "webm", "m4v"
        ].compactMap { UTType(filenameExtension: $0) }
        let base: [UTType] = [
            .pdf, .html, .plainText, .rtf, .commaSeparatedText, .tabSeparatedText,
            .json, .svg, .image, .audio, .movie, .spreadsheet, .presentation, .zip,
            .content, .data, .item
        ]
        var seen = Set<String>()
        var result: [UTType] = []
        for t in base + explicitIDs + extTypes {
            if seen.insert(t.identifier).inserted {
                result.append(t)
            }
        }
        return result
    }()

    private func open(kind: String) async throws -> [[String: String]] {
        guard !presentingFileDialog else { throw LabError("请先完成当前文件操作。") }
        #if !os(macOS)
        if kind=="photos" {return try await photos()}
        #endif
        let types: [UTType]
        switch kind {
        case "course": types = [.html, .zip]
        case "pdf", "pdfs": types = [.pdf]
        case "extension": types = [.json, .plainText] + [UTType(filenameExtension:"md")].compactMap { $0 }
        case "browserFile": types = Self.projectImportContentTypes
        case "projectFiles", "files", "any": types = Self.projectImportContentTypes
        case "image", "images", "photos": types = [.png,.jpeg,.gif,.webP,.bmp,.heic,.heif] + [UTType(filenameExtension:"avif")].compactMap { $0 }
        default: throw LabError("不支持这种文件。")
        }
        presentingFileDialog = true
        defer { presentingFileDialog = false }
        let urls: [URL]
        #if LAB_QA
        guard let url=testFile else {return []}
        urls = [url]
        #elseif os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = kind == "images" || kind == "photos" || kind == "pdfs" || kind == "projectFiles" || kind == "files" || kind == "any"
        panel.prompt = kind == "course" ? "打开副本" : (kind == "pdf" || kind == "pdfs" ? "导入 PDF" : "导入")
        guard let window, await panel.beginSheetModal(for:window) == .OK else { return [] }
        urls = panel.urls
        #else
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:types, asCopy:true)
        picker.allowsMultipleSelection = kind == "images" || kind == "pdfs" || kind == "projectFiles" || kind == "files" || kind == "any"
        urls = await show(picker)
        #endif
        guard urls.count <= 32 else { throw LabError("一次最多选择 32 个文件。") }
        let maxBudget = (kind == "projectFiles" || kind == "files" || kind == "any") ? (48 * 1024 * 1024) : (24 * 1024 * 1024)
        return try await Task.detached(priority:.userInitiated) {
            var left = maxBudget
            var result: [[String:String]] = []
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let properties = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey, .isSymbolicLinkKey])
                guard properties.isRegularFile == true, properties.isSymbolicLink != true,
                      let size = properties.fileSize, size > 0, size <= left else {
                    throw LabError("文件「\(url.lastPathComponent)」为空或超过合计 \(maxBudget / (1024 * 1024)) MB 上限。")
                }
                let data = try Data(contentsOf:url, options:.mappedIfSafe)
                guard data.count <= left else { throw LabError("文件「\(url.lastPathComponent)」体积超出上限。") }
                left -= data.count
                let ext = url.pathExtension.lowercased()
                if ["heic","heif"].contains(ext) {
                    let jpeg=try WorkshopImage.jpeg(data,maxSide:3200,maxBytes:8*1024*1024)
                    result.append(["name":url.deletingPathExtension().lastPathComponent+".jpg","mime":"image/jpeg","data":jpeg.base64EncodedString()])
                }else{
                    let mime = Self.resolvedMimeType(forExtension: ext)
                    result.append(["name":url.lastPathComponent, "mime":mime, "data":data.base64EncodedString()])
                }
            }
            return result
        }.value
    }

    private nonisolated static func resolvedMimeType(forExtension ext: String) -> String {
        switch ext {
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "doc": return "application/msword"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "xls": return "application/vnd.ms-excel"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "tsv": return "text/tab-separated-values"
        case "rtf": return "application/rtf"
        default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    private func decodeFile(_ args: [String: Any]) async throws -> [String: Any] {
        let name = (args["name"] as? String ?? "file").trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        let mime = (args["mime"] as? String ?? "").lowercased()
        let requestedKind = (args["kind"] as? String ?? "").lowercased()
        let rawBase64 = (args["dataBase64"] as? String) ?? (args["data"] as? String) ?? ""
        guard !rawBase64.isEmpty else {
            return ["ok": false, "kind": requestedKind.isEmpty ? "unknown" : requestedKind, "error": "缺少待解码文件的 Base64 数据。"]
        }
        let maxBase64Chars = 68 * 1024 * 1024
        guard rawBase64.utf8.count <= maxBase64Chars,
              let data = Data(base64Encoded: rawBase64, options: .ignoreUnknownCharacters),
              !data.isEmpty, data.count <= 48 * 1024 * 1024 else {
            return ["ok": false, "kind": requestedKind.isEmpty ? "unknown" : requestedKind, "error": "文件数据无效或超过 48 MiB 解码上限。"]
        }

        let resolvedKind: String = {
            if ["pdf", "audio", "video", "image"].contains(requestedKind) { return requestedKind }
            if ext == "pdf" || mime.contains("pdf") || PDFEngine.isPDFData(data) { return "pdf" }
            if ["mp3", "wav", "m4a", "flac", "aac", "ogg", "caf"].contains(ext) || mime.hasPrefix("audio/") { return "audio" }
            if ["mp4", "mov", "webm", "m4v", "avi"].contains(ext) || mime.hasPrefix("video/") { return "video" }
            if ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "heif", "tiff"].contains(ext) || mime.hasPrefix("image/") { return "image" }
            return requestedKind.isEmpty ? "document" : requestedKind
        }()

        let maxPages = max(1, min(60, (args["maxPages"] as? Int) ?? 24))
        let maxFrames = max(2, min(8, (args["maxFrames"] as? Int) ?? 6))

        switch resolvedKind {
        case "pdf":
            return await Task.detached(priority: .userInitiated) {
                Self.decodePDFWithOCR(data: data, maxPages: maxPages)
            }.value
        case "image":
            return await Task.detached(priority: .userInitiated) {
                Self.decodeImageWithOCR(data: data)
            }.value
        case "audio":
            return await decodeAudioFile(data: data, ext: ext.isEmpty ? "m4a" : ext)
        case "video":
            return await decodeVideoFile(data: data, ext: ext.isEmpty ? "mp4" : ext, maxFrames: maxFrames)
        default:
            return await Task.detached(priority: .userInitiated) {
                Self.decodeRichDocumentOrText(data: data, name: name, ext: ext, resolvedKind: resolvedKind)
            }.value
        }
    }

    private nonisolated static func decodeRichDocumentOrText(
        data: Data,
        name: String,
        ext: String,
        resolvedKind: String
    ) -> [String: Any] {
        if ext == "rtf" {
            if let attr = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ) {
                let text = String(attr.string.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64_000))
                return [
                    "ok": true,
                    "kind": "document",
                    "text": text,
                    "summary": "\(name) · RTF 文档（\(text.count) 字）",
                    "metadata": ["bytes": data.count, "format": "rtf", "engine": "FoundationRTF"]
                ]
            }
        }
        if ext == "doc" || ext == "ppt" {
            // 旧版二进制 .doc / .ppt 兜底提取可见 UTF-16LE / UTF-8 连续文本片段
            let extracted = extractReadableLegacyOfficeText(from: data)
            if !extracted.isEmpty {
                return [
                    "ok": true,
                    "kind": "document",
                    "text": extracted,
                    "summary": "\(name) · 旧版 Office 文本提取（\(extracted.count) 字）",
                    "metadata": ["bytes": data.count, "format": ext, "engine": "LegacyBinaryText"]
                ]
            }
            return [
                "ok": false,
                "kind": "document",
                "error": "旧版二进制 .\(ext) 建议另存为 .\(ext)x 或 PDF 后导入以获得完整排版与表格。"
            ]
        }
        // 纯文本 / Markdown / CSV / 代码：优先 UTF-8，回退 GB18030
        let prefix = data.prefix(512 * 1024)
        let text: String
        if let utf8 = String(data: prefix, encoding: .utf8) {
            text = utf8
        } else {
            let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            text = String(data: prefix, encoding: String.Encoding(rawValue: gb))
                ?? String(decoding: prefix, as: UTF8.self)
        }
        let lineCount = text.components(separatedBy: .newlines).count
        return [
            "ok": true,
            "kind": resolvedKind,
            "text": String(text.prefix(64_000)),
            "summary": "\(name) · \(lineCount) 行 · \(text.count) 字符",
            "metadata": ["bytes": data.count, "lines": lineCount, "format": ext.isEmpty ? "text" : ext]
        ]
    }

    private nonisolated static func extractReadableLegacyOfficeText(from data: Data) -> String {
        var chunks: [String] = []
        var utf16Run: [UInt16] = []
        func flushRun() {
            if utf16Run.count >= 6 {
                let s = String(utf16CodeUnits: utf16Run, count: utf16Run.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if s.count >= 4 { chunks.append(s) }
            }
            utf16Run.removeAll(keepingCapacity: true)
        }
        let limit = min(data.count, 1_048_576)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var i = 0
            while i + 1 < limit {
                let u = UInt16(ptr[i]) | (UInt16(ptr[i + 1]) << 8)
                let isReadable = (u >= 0x4E00 && u <= 0x9FFF)
                    || (u >= 0x3000 && u <= 0x303F)
                    || (u >= 0xFF00 && u <= 0xFFEF)
                    || (u >= 0x0020 && u <= 0x007E)
                    || u == 0x000A || u == 0x000D || u == 0x0009
                if isReadable {
                    utf16Run.append(u)
                    if utf16Run.count >= 4096 { flushRun() }
                } else {
                    flushRun()
                }
                i += 2
            }
            flushRun()
        }
        var seen = Set<String>()
        var result = ""
        for chunk in chunks {
            if seen.insert(chunk).inserted {
                if !result.isEmpty { result += "\n" }
                result += chunk
                if result.count >= 24_000 { break }
            }
        }
        return String(result.prefix(24_000))
    }

    private nonisolated static func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let observations = request.results ?? []
            return observations
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return ""
        }
    }

    private nonisolated static func decodePDFWithOCR(data: Data, maxPages: Int) -> [String: Any] {
        guard let doc = PDFDocument(data: data) else {
            return ["ok": false, "kind": "pdf", "error": "无法解析此 PDF 文档。"]
        }
        let total = doc.pageCount
        let limit = min(total, maxPages)
        var pages = [[String: Any]]()
        var merged = [String]()
        var ocrPages = 0
        for index in 0..<limit {
            guard let page = doc.page(at: index) else { continue }
            var pageText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let compactCount = pageText.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            var usedOCR = false
            if compactCount < 24 {
                let bounds = page.bounds(for: .mediaBox)
                let scale = min(2.0, max(1.0, 1400.0 / max(1.0, max(bounds.width, bounds.height))))
                let width = max(1, Int((bounds.width * scale).rounded()))
                let height = max(1, Int((bounds.height * scale).rounded()))
                if let ctx = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: ctx)
                    if let cgImage = ctx.makeImage() {
                        let ocrText = recognizeText(in: cgImage)
                        if ocrText.count > pageText.count {
                            pageText = ocrText
                            usedOCR = true
                            ocrPages += 1
                        }
                    }
                }
            }
            pages.append(["page": index + 1, "text": String(pageText.prefix(4000)), "ocrUsed": usedOCR])
            if !pageText.isEmpty {
                merged.append("【第 \(index + 1) 页】\n" + String(pageText.prefix(4000)))
            }
        }
        return [
            "ok": true,
            "kind": "pdf",
            "text": merged.joined(separator: "\n\n"),
            "pages": pages,
            "metadata": [
                "pageCount": total,
                "extractedPages": limit,
                "ocrPages": ocrPages,
                "engine": ocrPages > 0 ? "PDFKit+VisionOCR" : "PDFKit"
            ]
        ]
    }

    private nonisolated static func decodeImageWithOCR(data: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return ["ok": false, "kind": "image", "error": "无法解码此图片文件。"]
        }
        let text = recognizeText(in: cgImage)
        return [
            "ok": true,
            "kind": "image",
            "text": text,
            "metadata": [
                "width": cgImage.width,
                "height": cgImage.height,
                "engine": "VisionOCR"
            ]
        ]
    }

    private func transcribeTempAudioFile(at url: URL) async -> InkAuthoringAudioTranscriptionResult {
        if let provider = AuthoringBridgeHub.activeMediaDecoderProvider {
            do {
                return try await provider.transcribeAudioFile(at: url, locale: "zh-CN")
            } catch {
                return InkAuthoringAudioTranscriptionResult(
                    transcript: "",
                    engine: "sensevoice-error",
                    durationSec: nil,
                    error: error.localizedDescription
                )
            }
        }
        return await Self.fallbackSystemSpeechTranscribe(at: url, locale: "zh-CN")
    }

    private static func fallbackSystemSpeechTranscribe(at url: URL, locale: String) async -> InkAuthoringAudioTranscriptionResult {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            return InkAuthoringAudioTranscriptionResult(
                transcript: "",
                engine: "unavailable",
                durationSec: nil,
                error: "系统离线语音识别不可用。"
            )
        }
        return await withCheckedContinuation { continuation in
            let request = SFSpeechURLRecognitionRequest(url: url)
            request.shouldReportPartialResults = false
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: InkAuthoringAudioTranscriptionResult(
                        transcript: result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines),
                        engine: "system-speech",
                        durationSec: nil
                    ))
                } else if let error {
                    resumed = true
                    continuation.resume(returning: InkAuthoringAudioTranscriptionResult(
                        transcript: "",
                        engine: "system-speech",
                        durationSec: nil,
                        error: error.localizedDescription
                    ))
                }
            }
        }
    }

    private func decodeAudioFile(data: Data, ext: String) async -> [String: Any] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ink-decode-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return ["ok": false, "kind": "audio", "error": error.localizedDescription]
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let safeExt = ext.filter { $0.isLetter || $0.isNumber }
        let fileURL = dir.appendingPathComponent("audio." + (safeExt.isEmpty ? "m4a" : safeExt))
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return ["ok": false, "kind": "audio", "error": error.localizedDescription]
        }
        let asset = AVURLAsset(url: fileURL)
        let durationCM = (try? await asset.load(.duration)) ?? .zero
        let durationSec = durationCM.isNumeric ? max(0, CMTimeGetSeconds(durationCM)) : 0
        let asr = await transcribeTempAudioFile(at: fileURL)
        var out: [String: Any] = [
            "ok": true,
            "kind": "audio",
            "transcript": asr.transcript,
            "text": asr.transcript,
            "metadata": [
                "durationSec": (durationSec * 10).rounded() / 10,
                "engine": asr.engine
            ]
        ]
        if let err = asr.error, !err.isEmpty, asr.transcript.isEmpty {
            out["error"] = err
        }
        return out
    }

    private func decodeVideoFile(data: Data, ext: String, maxFrames: Int) async -> [String: Any] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ink-video-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return ["ok": false, "kind": "video", "error": error.localizedDescription]
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let safeExt = ext.filter { $0.isLetter || $0.isNumber }
        let videoURL = dir.appendingPathComponent("video." + (safeExt.isEmpty ? "mp4" : safeExt))
        do {
            try data.write(to: videoURL, options: .atomic)
        } catch {
            return ["ok": false, "kind": "video", "error": error.localizedDescription]
        }

        let asset = AVURLAsset(url: videoURL)
        let durationCM = (try? await asset.load(.duration)) ?? .zero
        let durationSec = durationCM.isNumeric ? max(0, CMTimeGetSeconds(durationCM)) : 0
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        var width = 0
        var height = 0
        if let firstTrack = videoTracks.first, let natural = try? await firstTrack.load(.naturalSize) {
            width = Int(abs(natural.width).rounded())
            height = Int(abs(natural.height).rounded())
        }

        let frameCount = max(4, min(6, maxFrames))
        var frames = [[String: Any]]()
        if !videoTracks.isEmpty {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 960, height: 960)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.6, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.6, preferredTimescale: 600)
            let sampleTimes: [Double] = durationSec > 0.4
                ? (0..<frameCount).map { idx in durationSec * (Double(idx) + 0.5) / Double(frameCount) }
                : [0]
            for sec in sampleTimes {
                let cm = CMTime(seconds: sec, preferredTimescale: 600)
                if let cgImage = try? await generator.image(at: cm).image,
                   let jpegData = Self.encodeCGImageJPEG(cgImage, quality: 0.72) {
                    let mins = Int(sec) / 60
                    let secs = Int(sec) % 60
                    let label = String(format: "%02d:%02d", mins, secs)
                    frames.append([
                        "label": "关键帧 \(label)",
                        "timestampSec": (sec * 10).rounded() / 10,
                        "dataURL": "data:image/jpeg;base64," + jpegData.base64EncodedString()
                    ])
                }
            }
        }

        var transcript = ""
        var asrEngine = "none"
        var asrError: String?
        if !audioTracks.isEmpty {
            let audioURL = dir.appendingPathComponent("extracted-audio.m4a")
            var transcribeTarget = videoURL
            if let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
                if #available(iOS 18.0, macOS 15.0, *) {
                    try? await export.export(to: audioURL, as: .m4a)
                    if FileManager.default.fileExists(atPath: audioURL.path) {
                        transcribeTarget = audioURL
                    }
                } else {
                    export.outputURL = audioURL
                    export.outputFileType = .m4a
                    await export.export()
                    if export.status == .completed && FileManager.default.fileExists(atPath: audioURL.path) {
                        transcribeTarget = audioURL
                    }
                }
            }
            let asr = await transcribeTempAudioFile(at: transcribeTarget)
            transcript = asr.transcript
            asrEngine = asr.engine
            asrError = asr.error
        }

        var out: [String: Any] = [
            "ok": true,
            "kind": "video",
            "transcript": transcript,
            "text": transcript,
            "frames": frames,
            "metadata": [
                "durationSec": (durationSec * 10).rounded() / 10,
                "width": width,
                "height": height,
                "frameCount": frames.count,
                "hasAudio": !audioTracks.isEmpty,
                "engine": asrEngine
            ]
        ]
        if let asrError, !asrError.isEmpty, transcript.isEmpty {
            out["error"] = asrError
        }
        return out
    }

    private nonisolated static func encodeCGImageJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private func exportHTML(html: String, name: String) async throws -> Bool {
        guard !presentingFileDialog, !html.isEmpty, html.utf8.count <= 20*1024*1024 else {
            throw LabError("无法导出，请检查大小是否超过 20 MB，或关闭其他文件对话框。")
        }
        return try await exportFile(data:Data(html.utf8),name:name,archive:false)
    }

    private func exportFile(data:Data,name:String,archive:Bool) async throws -> Bool {
        guard !presentingFileDialog else {throw LabError("请先完成当前导出。")}
        let leaf = URL(fileURLWithPath:name).deletingPathExtension().lastPathComponent
        let outputName = String(leaf.prefix(100)) + (archive ? "-Git.zip" : "-修改版.html")
        presentingFileDialog = true
        defer { presentingFileDialog = false }
        #if LAB_QA
        if archive {archiveForTest=data;return outputName.hasSuffix("-Git.zip")}
        exportedForTest = String(decoding:data,as:UTF8.self)
        return outputName.hasSuffix("-修改版.html")
        #elseif os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [archive ? .zip : .html]
        panel.nameFieldStringValue = outputName
        panel.canCreateDirectories = true
        panel.prompt = archive ? "导出 Git 仓库" : "导出 HTML"
        guard let window, await panel.beginSheetModal(for:window) == .OK, let url = panel.url else { return false }
        try data.write(to:url, options:.atomic)
        return true
        #else
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appendingPathComponent(outputName)
        try data.write(to:url, options:.atomic)
        let urls = await show(UIDocumentPickerViewController(forExporting:[url],asCopy:true))
        return !urls.isEmpty
        #endif
    }

    private func exportPDF(data: Data, name: String) async throws -> Bool {
        guard !presentingFileDialog else { throw LabError("请先完成当前文件操作。") }
        let leaf = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        let cleanLeaf = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputName = String((cleanLeaf.isEmpty ? "文档" : cleanLeaf).prefix(100)) + ".pdf"
        presentingFileDialog = true
        defer { presentingFileDialog = false }
        #if LAB_QA
        archiveForTest = data
        return outputName.hasSuffix(".pdf")
        #elseif os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = outputName
        panel.canCreateDirectories = true
        panel.prompt = "导出 PDF"
        guard let window, await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }
        try data.write(to: url, options: .atomic)
        return true
        #else
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(outputName)
        try data.write(to: url, options: .atomic)
        let urls = await show(UIDocumentPickerViewController(forExporting: [url], asCopy: true))
        return !urls.isEmpty
        #endif
    }

    private func shareOrExportPDF(data: Data, name: String) async throws -> Bool {
        #if os(macOS) || LAB_QA
        return try await exportPDF(data: data, name: name)
        #else
        guard !presentingFileDialog else { throw LabError("请先完成当前文件操作。") }
        guard let presenter, presenter.presentedViewController == nil else { return false }
        let leaf = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        let cleanLeaf = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputName = String((cleanLeaf.isEmpty ? "文档" : cleanLeaf).prefix(100)) + ".pdf"
        presentingFileDialog = true
        defer { presentingFileDialog = false }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(outputName)
        try data.write(to: url, options: .atomic)
        let completed: Bool = await withCheckedContinuation { continuation in
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let pop = sheet.popoverPresentationController {
                pop.sourceView = presenter.view
                pop.sourceRect = CGRect(x: presenter.view.bounds.midX, y: 72, width: 1, height: 1)
                pop.permittedArrowDirections = [.up]
            }
            var resumed = false
            sheet.completionWithItemsHandler = { _, didComplete, _, _ in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: didComplete)
            }
            presenter.present(sheet, animated: true)
        }
        return completed
        #endif
    }
}

#if !os(macOS)
extension LabHost: UIScrollViewDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate, PHPickerViewControllerDelegate {
    // The shell never scrolls. Its thread, dialogs and source editor scroll
    // independently in the DOM. Leave the separate lesson web view alone.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === shell.scrollView else { return }
        keyboardOverlap.pinOrigin()
    }

    private func photos() async throws->[[String:String]] {
        guard let presenter,presenter.presentedViewController==nil else {return []}
        presentingFileDialog=true
        defer {presentingFileDialog=false}
        var options=PHPickerConfiguration()
        options.filter = .images
        options.selectionLimit=8
        options.selection = .ordered
        options.preferredAssetRepresentationMode = .compatible
        let picker=PHPickerViewController(configuration:options)
        let results:[PHPickerResult]=await withCheckedContinuation { continuation in
            photoResult=continuation;picker.delegate=self
            picker.presentationController?.delegate=self
            presenter.present(picker,animated:true)
        }
        var output=[[String:String]]()
        var remaining=20*1024*1024
        for result in results{
            let provider=result.itemProvider
            let image:Data=try await withCheckedThrowingContinuation{ continuation in
                provider.loadDataRepresentation(forTypeIdentifier:UTType.image.identifier){ data,_ in
                    do{
                        guard let data else {throw LabError("暂时无法获取所选照片。")}
                        let jpeg=try WorkshopImage.jpeg(data,maxSide:3200,maxBytes:8*1024*1024)
                        continuation.resume(returning:jpeg)
                    }catch{continuation.resume(throwing:error)}
                }
            }
            guard image.count<=remaining else {throw LabError("选中的照片过大，请分批添加。")}
            remaining-=image.count
            output.append(["name":"照片-\(output.count+1).jpg","data":image.base64EncodedString()])
        }
        return output
    }
    func picker(_ picker:PHPickerViewController,didFinishPicking results:[PHPickerResult]){
        let continuation=photoResult;photoResult=nil
        picker.dismiss(animated:true){continuation?.resume(returning:results)}
    }
    private func show(_ picker: UIDocumentPickerViewController) async -> [URL] {
        guard var hostVC = presenter else { return [] }
        while let next = hostVC.presentedViewController, !next.isBeingDismissed {
            hostVC = next
        }
        return await withCheckedContinuation { continuation in
            fileResult = continuation
            picker.delegate = self
            picker.presentationController?.delegate = self
            hostVC.present(picker, animated:true)
        }
    }
    private func finish(_ urls: [URL]) {
        let reply = fileResult
        fileResult = nil
        reply?.resume(returning:urls)
    }
    func documentPicker(_ controller:UIDocumentPickerViewController, didPickDocumentsAt urls:[URL]) { finish(urls) }
    func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) { finish([]) }
    func presentationControllerDidDismiss(_ presentationController:UIPresentationController) {
        if presentationController.presentedViewController is PHPickerViewController {
            photoResult?.resume(returning:[]);photoResult=nil
        } else {finish([])}
    }
}
#endif
