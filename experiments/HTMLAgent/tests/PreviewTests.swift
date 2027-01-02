#if os(macOS)
import AppKit
import WebKit

/// 用 swiftc 同时编译 native/Preview.swift 与此文件。可选参数为含两个本地课件副本的目录。
@main @MainActor
private struct PreviewTests {
    private static var failures = 0

    private static func check(_ value: Bool, _ label: String) {
        if !value { failures += 1 }
        print(value ? "通过" : "失败", label)
    }

    private static func inspect(_ report: [String: Any], _ label: String, expectOK: Bool = true) {
        let ok = report["ok"] as? Bool
        let valid = JSONSerialization.isValidJSONObject(report) &&
            report["title"] is String && report["text"] is String && report["width"] is Int &&
            report["height"] is Int && report["errors"] is [String] && report["warnings"] is [String] &&
            report["checks"] is [[String: Any]] && report["structure"] is [String: Any]
        check(ok == expectOK && valid, label)
        if ok != expectOK || !valid {
            for key in ["errors","warnings","checks","structure","width","height"] { print(key, report[key] ?? "缺失") }
        }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await run() }
            catch { failures += 1; print("测试未完成", error.localizedDescription) }
            print("预览检查失败数", failures)
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }

    private static func run() async throws {
        let engine = PreviewEngine()
        let view = engine.view
        let frame = CGRect(x: -20000, y: -20000, width: 960, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        defer { engine.stop(); window.orderOut(nil) }
        check(!view.configuration.websiteDataStore.isPersistent, "独立临时网站数据")
        let sample = #"""
        <!doctype html><html lang="zh"><head><title>交互预览</title>
        <meta name="viewport" content="width=device-width, initial-scale=1"></head>
        <body><button id="advance">下一题</button><span id="n">第一题</span>
        <span id="hidden" style="display:none">隐藏</span>
        <script>document.querySelector('#advance').onclick = () => document.querySelector('#n').textContent = '第二题：平行线';</script>
        </body></html>
        """#
        let result = try await engine.display(html: sample)
        inspect(result, "主预览可加载")
        check(result["width"] as? Int == 960 && result["height"] as? Int == 640, "主预览跟随父窗口")
        _ = try await view.evaluateJavaScript("document.querySelector('#advance').click()")
        let current = try await view.evaluateJavaScript("document.querySelector('#n').textContent")
        check(current as? String == "第二题：平行线", "主预览按钮可交互")
        let steps: [[String: Any]] = [
            ["op":"exists","selector":"#hidden"], ["op":"visible","selector":"#advance"],
            ["op":"text","selector":"#n","text":"第一题"], ["op":"click","selector":"#advance"],
            ["op":"wait","ms":10], ["op":"text","text":"平行线"]
        ]
        for (w, h) in [(390,844), (1366,1024)] {
            let report = try await engine.test(html: sample, options: ["width":w, "height":h, "actions":steps])
            inspect(report, "离屏动作 \(w)×\(h)")
            check(report["width"] as? Int == w && report["height"] as? Int == h && (report["checks"] as? [Any])?.count == 6,
                  "尺寸及动作数量 \(w)×\(h)")
        }
        var extended: [[String: Any]] = Array(repeating: ["op":"click","selector":"#advance"], count: 16)
        extended.insert(["op":"wait","ms":3100], at: 4)
        extended.append(["op":"wait","ms":3100])
        extended.append(["op":"assert","code":"document.querySelector('#n').textContent.includes('平行线')"])
        extended.append(["op":"text","selector":"#n","text":"第二题"])
        let longRun = try await engine.test(html: sample, options: ["actions":extended])
        inspect(longRun, "长动作序列支持单次等待超过 2 秒、累计等待超过 6 秒")
        check((longRun["checks"] as? [[String: Any]])?.count == extended.count, "长动作序列完整返回每步结果")
        let after = try await view.evaluateJavaScript("document.querySelector('#n').textContent")
        check(view === engine.view && after as? String == current as? String, "自动测试保留主预览及操作结果")

        let covered = try await engine.test(html: #"""
        <!doctype html><title>尚未点击</title><button id="covered" onclick="document.title='误点'">下一步</button>
        <div style="position:fixed;top:0;left:0;width:160px;height:40px;z-index:50;background:white">遮住</div>
        <div style="margin-top:80px;width:100px;overflow:hidden"><p id="clipped" style="position:relative;left:240px">已经裁剪</p></div>
        <p hidden id="answer">隐藏答案</p>
        <button id="free"><span>正常按钮</span></button>
        """#, options:["actions":[["op":"visible","selector":"#covered"],["op":"click","selector":"#covered"],
                                 ["op":"visible","selector":"#clipped"],["op":"text","selector":"#answer","text":"隐藏答案"],
                                 ["op":"text","text":"已经裁剪"],["op":"click","selector":"#free"]]])
        let checked = (covered["checks"] as? [[String:Any]])?.compactMap{$0["ok"] as? Bool}
        check(checked == [false,false,false,false,false,true] && covered["title"] as? String=="尚未点击",
              "遮挡、祖先裁剪与隐藏文本不能冒充可见，能点击按钮内子元素")
        try await exerciseActions(engine)
        try await exerciseDSHAndScripts(engine)
        try await exerciseBackgroundRuns()
        try await exerciseInspection(engine)
        let notes = try await engine.test(html: #"""
        <!doctype html><title>告警</title><div style="width:1800px">横向溢出</div>
        <img src="./missing.png"><img src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='20'%3E%3Crect width='20' height='20'/%3E%3C/svg%3E">
        <script>console.warn('测试警告')</script>
        """#, options: [:])
        inspect(notes, "非致命告警保留可用状态")
        check(notes["visualOk"] as? Bool == false, "横向溢出与破图触发 visualOk=false")
        let snapReport = try await engine.test(html: #"""
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>视觉自检</title>
        <style>body{margin:0;padding:24px;font:16px/1.6 -apple-system,sans-serif;background:#fbfaf7;color:#1f2329}</style>
        </head><body><h1><span>第一部分</span><span>第二部分</span></h1><p>正常排版正文</p></body></html>
        """#, options: ["width": 800, "height": 600, "actions": [
            ["op": "text", "text": "第一部分 第二部分"],
            ["op": "screenshot", "label": "首屏"]
        ]])
        inspect(snapReport, "离屏截图与跨节点空白匹配通过")
        check(snapReport["visualOk"] as? Bool == true && (snapReport["screenshot"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true,
              "正常页面 visualOk=true 且 screenshot 返回压缩 JPEG Data URL")
        let badVisual = try await engine.test(html: #"""
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>坏排版</title></head>
        <body><p style="font-size:8px">过小文字</p><p>公式 2^n &lt;= 1/2 🚀</p></body></html>
        """#, options: ["width": 800, "height": 600])
        check(badVisual["visualOk"] as? Bool == true && (badVisual["visualWarnings"] as? [String] ?? []).count >= 3,
              "量化视觉探针将过小字号、Emoji 泄漏与原始 ASCII 数学符号记为非阻断 visualWarnings（仅致命问题阻断 visualOk）")
        let offscreenTex = try await engine.test(html: #"""
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>滚屏外未渲染公式</title></head>
        <body><h1>首屏正常内容</h1><div style="height:2200px"></div>
        <p id="far-math">补集：$\complement_U A=\{x\mid \underline{\hspace{3.2em}}\}$</p></body></html>
        """#, options: ["width": 800, "height": 600])
        let offscreenTexIssues = (offscreenTex["visualIssues"] as? [String] ?? []).joined()
        check(offscreenTex["visualOk"] as? Bool == false && offscreenTexIssues.contains("公式源码未排版"),
              "滚屏之外的未渲染 TeX 公式必须阻断 visualOk=false")
        let offscreenKatexErr = try await engine.test(html: #"""
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>滚屏外 KaTeX 报错</title></head>
        <body><h1>首屏正常内容</h1><div style="height:2200px"></div>
        <span id="far-err" class="katex-error" title="ParseError">\\badcmd</span></body></html>
        """#, options: ["width": 800, "height": 600])
        let offscreenErrIssues = (offscreenKatexErr["visualIssues"] as? [String] ?? []).joined()
        check(offscreenKatexErr["visualOk"] as? Bool == false && offscreenErrIssues.contains("公式排版报错"),
              "滚屏之外的 .katex-error 必须阻断 visualOk=false")
        let safeMathDoc = try await engine.test(html: #"""
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>正常数学页</title></head>
        <body><h1>价格 $12.50</h1><code>\frac{1}{2}</code><p hidden>$\complement_U A$</p>
        <span class="katex"><span class="katex-html">n</span></span></body></html>
        """#, options: ["width": 800, "height": 600])
        check(safeMathDoc["visualOk"] as? Bool == true,
              "货币、代码块、隐藏元素与正常 .katex 节点不触发公式误报")
        let warnings = (notes["warnings"] as? [String] ?? []).joined()
        let structure = notes["structure"] as? [String: Any]
        check(warnings.contains("溢出") && warnings.contains("测试警告") && structure?["failedImages"] as? Int == 1,
              "检查溢出、缺失图片及内嵌图片")
        let errors = try await engine.test(html: #"""
        <body>测试<script>Promise.reject(new Error('异步出错')); throw Error('同步出错')</script>
        <script>console.error('控制台出错'); for(let i=0;i<100;i++) console.warn('警告'+i)</script></body>
        """#, options: [:])
        inspect(errors, "脚本错误使测试失败", expectOK: false)
        let detail = (errors["errors"] as? [String] ?? []).joined()
        check(detail.contains("同步出错") && detail.contains("异步出错") && detail.contains("控制台出错") &&
              (errors["warnings"] as? [String] ?? []).count <= 24, "捕获异常且限制条数")
        if !detail.contains("异步出错") { print("异常信息", detail) }

        let restricted = try await engine.test(html: #"""
        <!doctype html><html><body><div id="status"></div>
        <a id="out" href="https://preview.invalid/test">外部链接</a>
        <script>
        const statusNode = document.querySelector('#status');
        const noBridge = !window.webkit?.messageHandlers;
        const noRTC = typeof RTCPeerConnection === 'undefined';
        const noPopup = window.open('about:blank') === null;
        const noDialog = !confirm('测试确认') && prompt('测试输入') === null;
        let noEval = false;
        try { Function('return 1')(); } catch { noEval = true; }
        Promise.all(['https://preview.invalid/test', 'file:///nonexistent-inkbridge-test', 'data:text/plain,example']
         .map(u => fetch(u).then(() => false, () => true))).then(result => {
          statusNode.textContent = [noBridge,noRTC,noPopup,noDialog,noEval,...result].join('/');
        });
        </script></body></html>
        """#, options: ["actions": [["op":"click","selector":"#out"], ["op":"text","selector":"#status","text":"true/true/true/true/true/true/true/true"]]])
        let status = restricted["text"] as? String ?? ""
        check(status.contains("true/true/true/true/true/true/true/true"), "禁止桥接、弹窗、动态执行、联网与文件读取")
        let guardNotes = (restricted["warnings"] as? [String] ?? []).joined()
        check(guardNotes.contains("跳转") && guardNotes.contains("connect-src"), "外部跳转与连接均有诊断")
        if !status.contains("true/true/true/true/true/true/true/true") { print(status, restricted["warnings"] ?? "") }
        let anchor = try await engine.test(html: #"""
        <a href="#second" id="toc">目录</a><p id="second">第二页</p>
        <script>window.addEventListener("hashchange", () => { document.title = location.hash; });</script>
        """#, options: ["actions":[["op":"click","selector":"#toc"]]])
        check(anchor["title"] as? String == "#second", "允许课件内的锚点跳转")
        let invalid = try await engine.test(html: sample, options: ["actions":[
            ["op":"exists","selector":"#no-such"], ["op":"visible","selector":"#hidden"],
            ["op":"click","selector":"#hidden"], ["op":"text","text":"不存在"], ["op":"exists","selector":"***("]
        ]])
        inspect(invalid, "缺失、隐藏、文字不符和非法选择器均可报告", expectOK: false)
        check((invalid["checks"] as? [[String: Any]])?.filter { $0["ok"] as? Bool == false }.count == 5, "逐项报告五步失败")
        for options: [String: Any] in [
            ["width":10000], ["height":false], ["actions":[["op":"js"]]], ["actions":[["op":"wait","ms":-1]]],
            ["actions":[["op":"wait","ms":Int(Int32.max)+1]]],
            ["actions":[["op":"wait","ms":10_001]]],
            ["actions":Array(repeating: ["op":"wait","ms":1], count: 41)],
            ["actions":[["op":"fill","selector":"#field"]]],
            ["actions":[["op":"fill","selector":"#field","value":String(repeating:"字",count:700)]]],
            ["actions":[["op":"select","selector":"#field","value":2]]],
            ["actions":[["op":"check","selector":"#field","checked":1]]],
            ["actions":[["op":"press","key":"Meta+Q"]]],
            ["actions":[["op":"waitFor","code":"  "]]],
            ["actions":[["op":"assert","code":String(repeating:"a",count:8001)]]],
            ["actions":[["op":"evaluate","code":"true","ms":2500]]],
            ["actions":[["op":"script","code":"a\u{0}b"]]],
            ["actions":[["op":"drag","selector":"canvas","x":0.5,"y":0.7,"toX":1.5,"toY":0]]],
            ["actions":[["op":"click","role":"button","name":"按钮","selector":"button"]]],
            ["actions":[["op":"scroll","role":"document","name":"Page"]]],
            ["actions":[["op":"scroll"]]],
            ["actions":[["op":"inspect","selector":"   "]]]
        ] {
            do {
                _ = try await engine.test(html: sample, options: options)
                check(false, "应拒绝越界参数")
            } catch { check(true, "拒绝越界参数或不支持的动作") }
        }
        do {
            _ = try await engine.display(html: String(repeating: "a", count: 20 * 1_024 * 1_024 + 1))
            check(false, "拒绝过大的文件")
        } catch { check(error.localizedDescription.contains("20 MiB"), "拒绝超过 20 MiB 的页面") }
        let cancelled = Task { try await engine.test(html: sample, options: ["actions":[["op":"wait","ms":9_000]]]) }
        try await Task.sleep(nanoseconds: 130_000_000)
        cancelled.cancel()
        do { _ = try await cancelled.value; check(false, "取消任务") }
        catch is CancellationError { check(true, "取消调用者任务立即结束测试") }
        let pending = Task { try await engine.test(html: sample, options: ["actions":[["op":"wait","ms":1600]]]) }
        try await Task.sleep(nanoseconds: 140_000_000)
        engine.stop()
        do { _ = try await pending.value; check(false, "停止测试") }
        catch is CancellationError { check(true, "停止测试且释放等待者") }
        let competing = Task { try await engine.test(html: sample, options: ["actions":[["op":"wait","ms":1800]]]) }
        try await Task.sleep(nanoseconds: 120_000_000)
        let next = try await engine.test(html: sample, options: [:])
        inspect(next, "新测试成功")
        do { _ = try await competing.value; check(false, "替换旧测试") }
        catch is CancellationError { check(true, "新测试取消旧测试") }
        let offscreen = Task { try await engine.test(html: sample, options: ["actions":[["op":"wait","ms":320]]]) }
        let changed = try await engine.display(html: "<title>另一份主预览</title><body>示例</body>")
        let isolated = try await offscreen.value
        check(isolated["title"] as? String == "交互预览" && changed["title"] as? String == "另一份主预览",
              "主预览和离屏测试并发时结果互不干扰")
        if ProcessInfo.processInfo.environment["INKBRIDGE_PREVIEW_TIMEOUT_TEST"] == "1" {
            // 有限时长的阻塞脚本，只在明确要求验证真实看门狗的本地测试中使用。
            let start = ContinuousClock.now
            do {
                _ = try await engine.test(html: "<script>const end = Date.now()+13500; while(Date.now()<end){}</script>", options: [:])
                check(false, "超时测试应终止")
            } catch {
                check(error.localizedDescription.contains("超时") && start.duration(to: .now) < .seconds(13.5),
                      "网页脚本卡住时独立计时器可结束等待")
            }
            inspect(try await engine.test(html: sample, options: [:]), "超时后新测试正常")
            let stuck=PreviewEngine()
            let old=stuck.view
            do {
                _ = try await stuck.display(html:"<script>let end=Date.now()+26500; while(Date.now()<end){}</script>")
                check(false,"主预览卡住应超时")
            } catch {
                check(error.localizedDescription.contains("超时") && old !== stuck.view, "主预览超时后使用全新网页进程")
            }
            let nextStart=ContinuousClock.now
            let retry=try await stuck.display(html:"<h1>修复后的课件</h1>")
            check(nextStart.duration(to:.now) < .seconds(8) && (retry["text"] as? String)=="修复后的课件", "超时后能立即打开修好的页面")
        }

        if let path = CommandLine.arguments.dropFirst().first {
            for (suffix, attr) in [("SIMILAR","data-slide-index"), ("PARALLEL","data-slide")] {
                let url = URL(fileURLWithPath: path).appendingPathComponent("INKBRIDGE_LOCAL_\(suffix).html")
                let html = try String(contentsOf: url, encoding: .utf8)
                // The original similarity lesson references two img files outside the
                // HTML. The single-file copy exported after repairing images embeds both.
                let embedded = CommandLine.arguments.contains("--embedded-assets")
                let expectedFailures = suffix == "SIMILAR" && !embedded ? 2 : 0
                if suffix == "SIMILAR" && embedded {
                    check(html.components(separatedBy: "data:image/png;base64,").count >= 4 &&
                          !html.contains("assets/cover_visual.png") && !html.contains("assets/app_measure_height.png") &&
                          !html.contains("assets/slide_bg.png"), "单文件副本内含背景图与两张外置插图")
                }
                let main = try await engine.display(html: html)
                inspect(main, "主预览载入 \(suffix)")
                window.setContentSize(NSSize(width: 768, height: 1024))
                try await Task.sleep(nanoseconds: 120_000_000)
                let pos = try await view.evaluateJavaScript("document.getElementById('btn-next').getBoundingClientRect().left >= innerWidth")
                let outside = pos as? Bool == true
                check(pos is Bool, "实测竖屏下一页按钮位置 \(suffix)")
                window.setContentSize(NSSize(width: 1024, height: 768))
                try await Task.sleep(nanoseconds: 120_000_000)
                _ = try await view.evaluateJavaScript("document.querySelector('#btn-next').click()")
                let forward = try await view.evaluateJavaScript("document.querySelector('.slide.is-active').getAttribute('\(attr)')")
                check(forward as? String == "1", "预览点击下一页 \(suffix)")
                let pageSteps: [[String: Any]] = [
                    ["op":"exists", "selector":".slide.is-active[\(attr)='0']"],
                    ["op":"visible","selector":"#btn-next"], ["op":"click","selector":"#btn-next"],
                    ["op":"exists","selector":".slide.is-active[\(attr)='1']"],
                    ["op":"click","selector":"#btn-prev"], ["op":"exists","selector":".slide.is-active[\(attr)='0']"]
                ]
                for (w,h) in [(1024,768), (768,1024), (1366,1024)] {
                    let deck = try await engine.test(html: html, options: ["width":w,"height":h,"actions":pageSteps])
                    let clipped = w == 768 && outside
                    inspect(deck, "离屏翻页与实测按钮位置一致 \(suffix) \(w)×\(h)", expectOK: !clipped)
                    let info = deck["structure"] as? [String: Any]
                    check(deck["width"] as? Int == w && deck["height"] as? Int == h &&
                          info?["slides"] as? Int == (suffix == "SIMILAR" ? 28 : 30) &&
                          info?["failedImages"] as? Int == expectedFailures,
                          "课件结构、视口和缺图统计 \(suffix)")
                    if clipped {
                        let checks = deck["checks"] as? [[String: Any]] ?? []
                        check(checks.count == 6 && checks[1]["ok"] as? Bool == false && checks[2]["ok"] as? Bool == false &&
                              (deck["errors"] as? [String])?.isEmpty == true && (info?["offscreenButtons"] as? Int ?? 0) >= 1,
                              "确实不可见的固定按钮不可点击且有警告")
                    } else {
                        check(info?["offscreenButtons"] as? Int == 0, "已收起的目录抽屉不报越界 \(suffix)")
                    }
                    print("诊断", deck["title"] ?? "", deck["warnings"] ?? "")
                }
                let preserved = try await view.evaluateJavaScript("document.querySelector('.slide.is-active').getAttribute('\(attr)')")
                check(preserved as? String == "1", "主课件仍停在第二页 \(suffix)")
                let ref = try await engine.reference()
                check(ref["page"] as? Int == 2 && ref["anchor"] as? String == "\(attr)=\"1\"",
                      "准确引用当前页面的页码与定位属性 \(suffix)")
                let position = suffix == "SIMILAR" ? 12 : 25
                inspect(try await engine.display(html:html, startPage:position),"改稿回到第 \(position) 页 \(suffix)")
                let revised = try await engine.reference()
                check(revised["page"] as? Int == position,"实际回到所选页面 \(suffix)")
                let pinned = try await engine.test(html:html, options:["page":position,"actions":[
                    ["op":"exists","selector":".slide.is-active[\(attr)='\(position-1)']"]
                ]])
                inspect(pinned,"引用页页面检查 \(suffix)")
                let invalid = try await engine.test(html:html, options:["page":999])
                inspect(invalid,"页码越界时拒绝谎报成功 \(suffix)",expectOK:false)
            }
        }
        try await exercisePicks(window: window, engine: engine)
        try await exerciseReset(window: window, sample: sample)
    }

    private static func exerciseBackgroundRuns() async throws {
        let engine = PreviewEngine()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { engine.stop(); try? FileManager.default.removeItem(at: base) }
        engine.register(runID: "empty")
        for id in ["A", "B"] {
            let directory = base.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try "document.title='\(id)'".write(to: directory.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
            engine.resources = try PreviewResources(directory: directory, entry: directory.appendingPathComponent("\(id).html"))
            engine.register(runID: id)
        }
        engine.register(runID: "A")
        let html = "<title>原始</title><body>测试<script src='app.js'></script>"
        let options: [String: Any] = ["actions":[["op":"wait","ms":380]]]
        let a = Task { try await engine.test(html: html, options: options, runID: "A") }
        let b = Task { try await engine.test(html: html, options: options, runID: "B") }
        let manual = Task { try await engine.test(html: html, options: options) }
        try await Task.sleep(nanoseconds: 110_000_000)
        engine.reset()
        do { _ = try await manual.value; check(false, "切换时应终止手工检查") }
        catch is CancellationError { check(true, "切换课件只终止手工检查") }
        let one = try await a.value
        let two = try await b.value
        check(one["title"] as? String == "A" && two["title"] as? String == "B",
              "并行测试隔离同名资源，切换课件与重复注册不影响已注册任务")
        // 同 runID 并发两个离屏 PreviewPane（模拟并行 visual-critic 与 qa-verifier 同时 run_browser），互不取消且均成功
        let sameRun1 = Task { try await engine.test(html: html, options: ["width": 1194, "height": 834, "actions": [["op": "wait", "ms": 220]]], runID: "A") }
        let sameRun2 = Task { try await engine.test(html: html, options: ["width": 768, "height": 1024, "actions": [["op": "wait", "ms": 220]]], runID: "A") }
        let (sr1, sr2) = try await (sameRun1.value, sameRun2.value)
        check(sr1["title"] as? String == "A" && sr1["width"] as? Int == 1194 &&
              sr2["title"] as? String == "A" && sr2["width"] as? Int == 768,
              "同 runID 并发多个 run_browser 互不取消并各自返回正确视口结果")
        let empty = try await engine.test(html: "<body>空课件", options: ["actions":[
            ["op":"assert","code":"location.pathname==='/index.html'"]
        ]], runID: "empty")
        inspect(empty,"没有素材的后台任务不继承后来打开的笔记")
        let interrupted = Task { try await engine.test(html: html, options: options, runID: "A") }
        let interruptedSibling = Task { try await engine.test(html: html, options: options, runID: "A") }
        let retained = Task { try await engine.test(html: html, options: options, runID: "B") }
        let foreground = Task { try await engine.test(html: html, options: options) }
        try await Task.sleep(nanoseconds: 120_000_000)
        engine.stop(runID: "")
        do { _ = try await foreground.value; check(false, "应终止前台测试") }
        catch is CancellationError { check(true, "空 ID 只终止手工检查") }
        engine.stop(runID: "A")
        do { _ = try await interrupted.value; check(false,"应终止指定任务") }
        catch is CancellationError { check(true,"只终止指定后台任务") }
        do { _ = try await interruptedSibling.value; check(false,"应终止同 runID 并发兄弟检查") }
        catch is CancellationError { check(true,"stop(runID:) 统一关闭同 runID 下全部并发 PreviewPane") }
        check(try await retained.value["title"] as? String == "B", "其他后台任务不受停止操作影响")
        engine.unregister(runID: "empty")
        engine.stop()
        for id in ["A", "B", "empty", "unknown"] {
            do { _ = try await engine.test(html: html, options: [:], runID: id); check(false, "未注册的任务不能继续") }
            catch is CancellationError { check(true, "拒绝已终止或未注册的测试任务 \(id)") }
        }
    }

    private static func exerciseDSHAndScripts(_ engine: PreviewEngine) async throws {
        let html = #"""
        <!doctype html>
        <input aria-label="答案"><select aria-label="单位"><option>角度</option><option>弧度</option></select>
        <div id="host"></div><canvas id="graph" width="300" height="100"></canvas><p id="status">初始</p>
        <script>
          const control=document.querySelector('#host').attachShadow({mode:'open'});
          control.innerHTML='<button>下一题</button>';
          control.firstChild.onclick=()=>setTimeout(()=>document.querySelector('#status').textContent='已翻页',140);
          const canvas=document.querySelector('canvas');
          window.path=[];
          for (const event of ['pointerdown','pointermove','pointerup']) canvas.addEventListener(event,e=>{
            window.path.push([event,e.clientX-canvas.getBoundingClientRect().left])
          });
        </script>
        """#
        let steps:[[String:Any]] = [
            ["op":"read"],
            ["op":"fill","role":"textbox","name":"答案","value":"2π"],
            ["op":"select","role":"combobox","name":"单位","value":"弧度"],
            ["op":"click","role":"button","name":"下一题"],
            ["op":"waitFor","code":"document.querySelector('#status').textContent === '已翻页'","ms":1000],
            ["op":"text","selector":"#status","text":"已翻页"],
            ["op":"evaluate","code":"[document.querySelector('input').value, document.querySelector('select').value]"],
            ["op":"script","code":"await new Promise(r=>setTimeout(r,20)); window.testValue=42; return {answer:window.testValue}"],
            ["op":"drag","selector":"canvas","x":0.1,"y":0.4,"toX":0.75,"toY":1.0],
            ["op":"assert","code":"window.testValue===42 && path.length===14 && path[0][0]==='pointerdown' && path.at(-1)[0]==='pointerup' && Math.abs(path.at(-1)[1]-225)<=1"],
            ["op":"assert","code":"typeof __dshBrowser==='undefined' && !window.webkit?.messageHandlers && !navigator.clipboard && !navigator.mediaDevices && typeof RTCPeerConnection==='undefined'"],
            ["op":"assert","code":"await fetch('https://preview.invalid/network').then(()=>false,()=>true)"]
        ]
        let report=try await engine.test(html:html,options:["actions":steps])
        inspect(report,"DSH 真实控件操作、Shadow DOM、异步脚本、画布拖动与逐步断言")
        let checks=report["checks"] as? [[String:Any]] ?? []
        check(checks.compactMap{$0["op"] as? String} == steps.compactMap{$0["op"] as? String}, "脚本与隔离世界操作按顺序执行")
        if checks.count == steps.count {
            check((checks[0]["output"] as? String ?? "").contains("下一题") &&
                  (checks[6]["output"] as? String ?? "") == #"["2π","弧度"]"# &&
                  (checks[7]["output"] as? String ?? "") == #"{"answer":42}"#, "DSH 读快照、操作可验证且脚本输出可回传")
        }
        let negative:[[String:Any]]=[
            ["op":"assert","code":"typeof testValue === 'undefined'"],
            ["op":"script","code":"throw Error('自定义脚本错误')"],
            ["op":"script","code":"await new Promise(()=>{})","ms":90],
            ["op":"waitFor","code":"false","ms":80],
            ["op":"assert","code":"'false'"],
            ["op":"evaluate","code":"1 +"],
            ["op":"evaluate","code":"'界'.repeat(10000)"],
            ["op":"click","role":"button","name":"重名"],
            ["op":"exists","selector":"button"]
        ]
        let failed=try await engine.test(html:"<button>重名</button><button>重名</button>",options:["actions":negative])
        inspect(failed,"错误、超时、重名与断言失败都阻止通过",expectOK:false)
        let failedChecks=failed["checks"] as? [[String:Any]] ?? []
        check(failedChecks.compactMap{$0["ok"] as? Bool} == [true,false,false,false,false,false,true,false,true],
              "每次检查状态独立，脚本异常不吞掉后续检查")
        if failedChecks.count == negative.count {
            check((failedChecks[1]["output"] as? String)=="自定义脚本错误" &&
                  (failedChecks[2]["detail"] as? String ?? "").contains("超时") &&
                  (failedChecks[6]["output"] as? String)?.count==4000,"脚本错误和超时有诊断，长输出已截断")
        }
    }

    private static func exerciseActions(_ engine: PreviewEngine) async throws {
        let forms = #"""
        <!doctype html><title>输入测试</title>
        <input id="field"><select id="topic"><option value="a">第一课</option>
        <optgroup disabled><option value="b">不可用</option></optgroup><option value="b">第二课</option></select>
        <input id="flag" type="checkbox"><input id="choice" type="radio" name="choice">
        <textarea id="memo">待清空</textarea><input id="number" type="number"><input id="range" type="range" max="10">
        <p id="result"></p><p id="cleared"></p><p id="numbers"></p>
        <script>
        const byID=id=>document.getElementById(id), events=[];
        byID('field').addEventListener('beforeinput',e=>{ if(e.data==='拒绝输入') e.preventDefault(); });
        document.addEventListener('input',e=>events.push(e.target.id+'-i'));
        document.addEventListener('change',e=>{
          if(e.target.id==='topic' && events.includes('topic-c')) document.title='选项重复变更';
          events.push(e.target.id+'-c');
          if (e.target.id==='memo' && !e.target.value && !byID('flag').checked) byID('cleared').textContent='清空成功';
          if (e.target.id==='range') byID('numbers').textContent=byID('number').value+'/'+e.target.value;
        });
        document.addEventListener('keydown',e=>events.push(e.key));
        document.addEventListener('keyup',e=>{
          events.push(e.target.localName+'-'+e.code);
          if(e.code==='ArrowRight' && byID('field').value==='π <答>' && byID('topic').selectedIndex===2 &&
              byID('flag').checked && byID('choice').checked) byID('result').textContent=events.join('/');
        });
        </script>
        """#
        let steps: [[String: Any]] = [
            ["op":"fill","selector":"#field","value":"π <答>"],
            ["op":"select","selector":"#topic","value":"b"],
            ["op":"check","selector":"#flag","checked":true],
            ["op":"check","selector":"#flag","checked":true],
            ["op":"check","selector":"#choice","checked":true],
            ["op":"press","selector":"#field","key":"Enter"], ["op":"press","key":"ArrowRight"],
            ["op":"inspect","selector":"#flag"],
            ["op":"text","selector":"#result","text":"field-i/field-c/topic-i/topic-c/flag-i/flag-c/choice-i/choice-c/Enter/input-Enter/ArrowRight/body-ArrowRight"],
            ["op":"check","selector":"#flag","checked":false],
            ["op":"fill","selector":"#memo","value":""], ["op":"text","selector":"#cleared","text":"清空成功"]
        ]
        let report=try await engine.test(html:forms,options:["actions":steps])
        inspect(report,"表单事件顺序、单选、重复勾选、按键目标、清空与取消勾选")
        let checks=report["checks"] as? [[String:Any]] ?? []
        let flag=checks.first { $0["op"] as? String=="inspect" }?["element"] as? [String:Any]
        check(checks.count==12 && flag?["checked"] as? Bool==true, "逐步记录操作当时的控件状态")
        let numeric=try await engine.test(html:forms,options:["actions":[
            ["op":"fill","selector":"#number","value":"7"],["op":"fill","selector":"#range","value":"4"],
            ["op":"text","selector":"#numbers","text":"7/4"],
            ["op":"select","selector":"#topic","value":"b"],["op":"select","selector":"#topic","value":"b"],
            ["op":"fill","selector":"#field","value":"'); document.title='误执行'; //"]
        ]])
        inspect(numeric,"数字、滑块及重复选择")
        check(numeric["title"] as? String=="输入测试" && !(numeric["text"] as? String ?? "").contains("误执行"),
              "输入参数不作为脚本执行或通过输入框回传")
        let cancelled=try await engine.test(html:forms,options:["actions":[
            ["op":"fill","selector":"#field","value":"拒绝输入"]
        ]])
        let cancelledCheck=(cancelled["checks"] as? [[String:Any]])?.first
        check(cancelledCheck?["ok"] as? Bool==false && (cancelledCheck?["detail"] as? String)?.contains("取消")==true,
              "页面通过 beforeinput 取消输入时不继续填写")
        let invalid: [[String:Any]] = [
            ["op":"fill","selector":"#disabled","value":"x"],["op":"fill","selector":"#readonly","value":"x"],
            ["op":"fill","selector":"#password","value":"x"],["op":"fill","selector":"#file","value":"x"],
            ["op":"fill","selector":"#number","value":"x"],["op":"fill","selector":"#behind","value":"x"],
            ["op":"select","selector":"#select","value":"blocked"],["op":"select","selector":"#select","value":"missing"],
            ["op":"check","selector":"#cancel","checked":true],["op":"check","selector":"#radio","checked":false],
            ["op":"press","selector":"#behind","key":"Enter"],["op":"scroll","selector":"#hidden"]
        ]
        let blocked=try await engine.test(html:#"""
        <!doctype html><title>未改变</title>
        <input disabled id="disabled"><input readonly id="readonly"><input type="password" id="password">
        <input type="file" id="file"><input type="number" id="number">
        <select id="select"><option>默认</option><option disabled value="blocked">禁用</option></select>
        <input id="cancel" type="checkbox" onclick="event.preventDefault()"><input id="radio" type="radio" checked>
        <div hidden id="hidden">隐藏</div>
        <input id="behind" style="position:fixed;top:200px;left:0">
        <div style="position:fixed;top:190px;left:0;width:400px;height:100px;background:black"></div>
        <script>for(const key of ['input','change','keydown']) document.addEventListener(key,()=>document.title='误触发')</script>
        """#,options:["actions":invalid])
        let failures=(blocked["checks"] as? [[String:Any]] ?? []).filter { $0["ok"] as? Bool==false }
        check(failures.count==invalid.count && blocked["title"] as? String=="未改变",
              "拒绝受限、无效或被遮挡的控件操作，事件被取消也不报成功")
    }

    private static func exerciseInspection(_ engine: PreviewEngine) async throws {
        let report = try await engine.test(html:#"""
        <!doctype html><title>诊断</title>
        <style>body{margin:0}.probe{width:150px;height:42px;overflow:hidden;background:#123456;font-size:18px}
        #cover{position:absolute;top:0;left:0;width:170px;height:50px;background:white}</style>
        <div id="panel" class="probe first"><span id="child" style="display:block;width:300px">被遮挡</span></div>
        <div id="cover">遮挡</div><div id="hidden" hidden>隐藏</div>
        <input id="locked" type="password" value="隐藏值" data-info="内部标记" disabled>
        <div style="height:1300px"></div><button id="below" class="probe" onclick="this.textContent='点击成功'">下一项</button>
        <script>
        console.warn('数量',0,false,{get message(){document.title='误调用';return '不应读取'}},new Error('示例'));
        console.warn('图片', 'data:image/png;base64,AAAA');
        document.querySelectorAll=()=>[];
        Element.prototype.getBoundingClientRect=()=>({width:7});
        </script>
        """#, options:["width":390, "height":360,"actions":[
            ["op":"inspect"],["op":"inspect","selector":".probe"],["op":"inspect","selector":"#locked"],
            ["op":"inspect","selector":"#below"],["op":"scroll","selector":"#below"],
            ["op":"inspect","selector":"#below"],["op":"click","selector":"#below"],["op":"text","text":"点击成功"],
            ["op":"inspect","selector":"#hidden"]
        ]])
        inspect(report, "隔离环境读取布局、滚入视口后点击")
        let elements=(report["checks"] as? [[String:Any]] ?? []).compactMap { $0["element"] as? [String:Any] }
        guard elements.count==6 else { check(false,"六次元素检查都有结果"); return }
        let panel=elements[1], bounds=panel["rect"] as? [String:Int], css=panel["style"] as? [String:String]
        let cover=panel["centerCoveredBy"] as? [String:Any], children=panel["children"] as? [[String:Any]]
        check(elements[0]["tag"] as? String=="body" && panel["matches"] as? Int==2 && panel["id"] as? String=="panel" &&
              panel["classes"] as? [String]==["probe","first"] && bounds?["width"]==150 && bounds?["height"]==42 &&
              css?["fontSize"]=="18px" && css?["overflowX"]=="hidden" && panel["scrollWidth"] as? Int==300 &&
              children?.first?["id"] as? String=="child" && cover?["id"] as? String=="cover" && panel["visible"] as? Bool==false,
              "实际 CSS、匹配数、子节点、溢出和遮挡元素均可诊断")
        check(elements[3]["visible"] as? Bool==false && elements[4]["visible"] as? Bool==true, "记录滚动前后可见性")
        check(elements[5]["centerCoveredBy"]==nil && elements[5]["visible"] as? Bool==false, "隐藏元素不误报遮挡")
        let payload=String(decoding:try JSONSerialization.data(withJSONObject:report),as:UTF8.self)
        check(elements[2]["disabled"] as? Bool==true && !payload.contains("隐藏值") && !payload.contains("内部标记"),
              "元素摘要不带表单值或任意数据属性")
        let warnings=(report["warnings"] as? [String] ?? []).joined()
        check(report["title"] as? String=="诊断" && warnings.contains("数量 0 false [对象] 示例") &&
              !warnings.contains("base64"), "控制台保留多参数摘要，不展开对象和数据地址")
    }

    // 通过 AppKit 的真实事件分发测试原生遮罩，避免直接调用网页脚本来伪造手势。
    private static func gesture(_ window: NSWindow, _ engine: PreviewEngine, _ points: [CGPoint]) async throws -> [String: Any] {
        let view = engine.view
        let task = Task { try await engine.pick(mode: points.count == 1 ? "point" : "lasso") }
        await Task.yield()
        for _ in 0..<40 where (window.firstResponder as? NSView)?.superview !== view {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard let first = points.first, let last = points.last, let overlay = window.firstResponder as? NSView,
              overlay.superview === view, view.hitTest(view.convert(first, to: view.superview)) === overlay else {
            engine.cancelPick()
            check(false, "等待选取手势时由原生覆盖层命中")
            return [:]
        }
        for (i, p) in (points + [last]).enumerated() {
            let type: NSEvent.EventType = i == 0 ? .leftMouseDown : i == points.count ? .leftMouseUp : .leftMouseDragged
            let event = NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: i + 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        let watchdog = Task { try await Task.sleep(nanoseconds: 4_000_000_000); engine.cancelPick() }
        defer { watchdog.cancel() }
        return try await task.value
    }

    private static func exercisePicks(window: NSWindow, engine: PreviewEngine) async throws {
        let view = engine.view
        window.setContentSize(NSSize(width: 960, height: 640))
        let html = #"""
        <!doctype html><title>选取测试</title>
        <style>*{box-sizing:border-box}body{margin:0;height:1500px;background:white}
        #target{position:absolute;top:90px;left:100px;width:180px;height:80px;background:red;font-size:26px;color:white;border:none}
        #outside{position:absolute;top:167px;left:335px;width:90px;height:100px;background:blue}
        #graph{position:absolute;top:292px;left:350px;width:70px;height:60px;background:green}
        #words{position:absolute;top:90px;left:500px;font:24px/30px monospace}
        #secret{position:absolute;top:210px;left:510px;width:160px;height:40px}
        #lower{position:absolute;top:650px;left:108px;width:200px;height:100px;background:green}
        </style>
        <section class="slide" data-slide="0" style="display:none">第一页</section>
        <section class="slide is-active" data-slide="1"><h1>第二页</h1>
        <button id="target">测试目标<span hidden>隐藏答案</span></button>
        <div id="outside">凹口外的答案</div><div id="words">AAA BBB CCC</div>
        <input id="secret" value="禁止读取表单值">
        <canvas id="graph" width=70 height=60></canvas>
        <div style="position:absolute;left:540px;top:310px;width:140px;height:110px;overflow:hidden">
        <canvas id="giant" style="position:absolute;left:-300px;top:-100px;width:1200px;height:500px;background:red"></canvas></div>
        <div id="data:image/png;base64,AAAA" style="position:absolute;left:510px;top:470px;width:300px;height:50px;overflow:hidden;white-space:nowrap"></div>
        <canvas id="lower" width=200 height=100></canvas></section>
        <script>
        document.getElementById('data:image/png;base64,AAAA').textContent='data:image/png;base64,' + 'A'.repeat(100000);
        window.touches=0;
        for(const event of ['pointerdown','mousedown','mouseup','click']) window.addEventListener(event,()=>window.touches++);
        document.elementFromPoint=()=>document.querySelector('#outside');
        </script>
        """#
        inspect(try await engine.display(html: html), "载入选取页面")
        func selectors(_ info: [String: Any]) -> [String] {
            (info["elements"] as? [[String: Any]])?.compactMap { $0["selector"] as? String } ?? []
        }
        func bitmap(_ info: [String: Any]) -> NSBitmapImageRep? {
            let prefix = "data:image/jpeg;base64,"
            guard let image = info["thumbnail"] as? String, image.hasPrefix(prefix),
                  let data = Data(base64Encoded: String(image.dropFirst(prefix.count))), data.count < 128 * 1024 else { return nil }
            return NSBitmapImageRep(data: data)
        }
        let point = try await gesture(window, engine, [CGPoint(x: 155, y: 121)])
        check(point["mode"] as? String == "point" && point["page"] as? Int == 2 && point["anchor"] as? String == "data-slide=\"1\"" &&
              point["selected"] as? String == "测试目标" && selectors(point) == ["#target"] &&
              (point["point"] as? [String: Int]) == ["x": 155, "y": 121],
              "隔离环境点选命中真实按钮，保留页码与坐标，排除隐藏内容")
        check(bitmap(point).map { max($0.pixelsWide, $0.pixelsHigh) <= 480 } == true, "点选仅附受限局部缩略图")

        let polygon = [CGPoint(x: 72, y: 70), CGPoint(x: 292, y: 70), CGPoint(x: 292, y: 278),
                       CGPoint(x: 450, y: 278), CGPoint(x: 450, y: 360), CGPoint(x: 72, y: 360)]
        let region = try await gesture(window, engine, polygon)
        check(region["mode"] as? String == "lasso" && (region["polygon"] as? [[Double]])?.count == 6 &&
              (region["rect"] as? [String: Int]) == ["x": 72, "y": 70, "width": 378, "height": 290] &&
              selectors(region) == ["#target", "#graph"] && region["selected"] as? String == "测试目标",
              "自由圈选自动闭合，保留按钮与画布，排除外接矩形内的圈外元素")
        let masked = bitmap(region).flatMap { $0.colorAt(x: $0.pixelsWide * 4 / 5, y: $0.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) }
        check(masked.map { $0.redComponent > 0.95 && $0.greenComponent > 0.95 && $0.blueComponent > 0.95 } == true,
              "圈选缩略图遮掉凹口外的蓝色区域")
        let partial = try await gesture(window, engine, [.init(x: 498, y: 80), .init(x: 548, y: 80),
                                                         .init(x: 548, y: 125), .init(x: 498, y: 125)])
        check(partial["selected"] as? String == "AAA", "同段文字只提取圈内字符")
        let field = try await gesture(window, engine, [.init(x: 522, y: 222)])
        check(field["selected"] as? String == "" && field["thumbnail"] == nil && selectors(field) == ["#secret"],
              "选取控件不返回表单值和截图")
        _ = try await view.evaluateJavaScript("document.getElementById('secret').select()")
        let inputRef = try await engine.reference()
        check(inputRef["selected"] as? String == "", "引用当前页时跳过正在输入的表单选区")
        _ = try await view.evaluateJavaScript("""
        (()=>{
          document.activeElement.blur();
          const region=document.createElement('div');region.id='editable-fixture';
          region.innerHTML='公开文字<span contenteditable="true">不应发送的填写内容</span>公开结尾';
          document.body.append(region);
          const s=getSelection();s.removeAllRanges();s.selectAllChildren(region.firstElementChild);
        })()
        """)
        let editableRef = try await engine.reference()
        check(editableRef["selected"] as? String == "", "引用当前页时跳过可编辑区域的文字")
        _ = try await view.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('editable-fixture'))")
        let crossing = try await engine.reference()
        check(crossing["selected"] as? String == "", "跨过填写区域的选区不发送")
        _ = try await view.evaluateJavaScript("document.getElementById('editable-fixture').remove();getSelection().selectAllChildren(document.getElementById('words'))")
        let paragraph = try await engine.reference()
        check(paragraph["selected"] as? String == "AAA BBB CCC", "普通段落仍可正常引用")
        _ = try await view.evaluateJavaScript("getSelection().removeAllRanges()")
        let large = try await gesture(window, engine, [.init(x: 600, y: 360)])
        let media = (large["elements"] as? [[String: Any]])?.first?["media"] as? [String: Any]
        check(selectors(large) == ["#giant"] && (large["rect"] as? [String: Int]) == ["x": 540, "y": 310, "width": 140, "height": 110] &&
              (media?["point"] as? [String: Double]) == ["x": 0.3, "y": 0.3],
              "父级裁剪大画布时区分视口可见部分和原图内相对位置")
        let tiny = try await gesture(window, engine, [.init(x: 599, y: 359), .init(x: 605, y: 359),
                                                      .init(x: 605, y: 365), .init(x: 599, y: 365)])
        check(selectors(tiny) == ["#giant"] && (tiny["rect"] as? [String: Int])?["width"] == 6,
              "小范围圈选精确定位大画布局部")
        do {
            _ = try await gesture(window, engine, [.init(x: 100, y: 100), .init(x: 170, y: 170)])
            check(false, "无面积的直线应拒绝")
        } catch { check(error.localizedDescription.contains("圈选"), "拒绝无面积的误触笔迹") }
        var encoded = try await gesture(window, engine, [.init(x: 518, y: 481)])
        encoded.removeValue(forKey: "thumbnail")
        let payload = try JSONSerialization.data(withJSONObject: encoded)
        check(selectors(encoded).first?.isEmpty == false && payload.count < 2000 &&
              !String(decoding: payload, as: UTF8.self).contains("base64"),
              "大节点摘要有界，内嵌数据不能经文本或选择器带出")
        let touches = try await view.evaluateJavaScript("window.touches")
        check(touches as? Int == 0, "手势不会触发课件的指针、按下、抬起或点击动作")

        view.pageZoom = 1.5
        _ = try await view.evaluateJavaScript("window.scrollTo(0, 490)")
        try await Task.sleep(nanoseconds: 100_000_000)
        let zoomed = try await gesture(window, engine, [.init(x: 240, y: 285)])
        let hit = zoomed["point"] as? [String: Double] ?? [:]
        check(selectors(zoomed) == ["#lower"] && abs((hit["x"] ?? 0) - 160) < 1 &&
              abs((hit["y"] ?? 0) - 190) < 1 && bitmap(zoomed) != nil,
              "滚动与页面缩放后采用当前可见视口的 CSS 像素")
        view.pageZoom = 1
        let pending = Task { try await engine.pick(mode: "lasso") }
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = try await engine.pick(mode: "cancel")
        check(try await pending.value["cancelled"] as? Bool == true, "取消圈选立即结束等待")
        let stale = Task { try await engine.pick(mode: "point") }
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = try await engine.display(html: #"""
        <!doctype html><title>另一篇课件</title><h1 hidden>未展示的标题</h1>
        <div id="wide" style="height:400px;text-align:right">远处的文字</div>
        """#)
        check(try await stale.value["cancelled"] as? Bool == true, "预览更换后丢弃过时选取")
        let blank = try await gesture(window, engine, [.init(x: 32, y: 28)])
        check(blank["title"] as? String == "另一篇课件" && blank["selected"] as? String == "" && selectors(blank) == ["#wide"],
              "大容器点选不带出远处的文本或隐藏标题")
    }

    private static func exerciseReset(window: NSWindow, sample: String) async throws {
        let engine = PreviewEngine()
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 920, height: 680))
        window.contentView = host
        let frame = CGRect(x: 22, y: 34, width: 760, height: 540)
        let old = engine.view
        old.frame = frame
        host.addSubview(old)
        var terminations = 0
        engine.onTerminated = { [weak engine] in
            terminations += 1
            engine?.reset()
        }
        let visible = Task { try await engine.display(html: sample) }
        let checking = Task { try await engine.test(html: sample, options: ["actions":[["op":"wait","ms":1400]]]) }
        try await Task.sleep(nanoseconds: 25_000_000)
        engine.reset()
        do { _ = try await visible.value; check(false, "重置应取消旧主预览") }
        catch is CancellationError { check(true, "重置取消旧主预览") }
        do { _ = try await checking.value; check(false, "重置应取消旧离屏任务") }
        catch is CancellationError { check(true, "重置取消旧离屏任务") }
        check(terminations == 0 && old.superview == nil && old.navigationDelegate == nil && old.uiDelegate == nil,
              "主动重置移除旧视图和代理，不触发终止回调")
        let fresh = engine.view
        check(fresh !== old && fresh.isHidden && fresh.frame == frame &&
              fresh.configuration.websiteDataStore !== old.configuration.websiteDataStore,
              "新视图保持位置，使用全新临时网站数据且默认隐藏")
        host.addSubview(fresh)
        let report = try await engine.display(html: sample)
        inspect(report, "隐藏状态下主预览仍能完成加载和诊断")
        check(fresh.isHidden && report["width"] as? Int == 760 && report["height"] as? Int == 540,
              "主预览不擅自显示或改变挂载尺寸")
        fresh.isHidden = false
        _ = try await fresh.evaluateJavaScript("document.querySelector('#advance').click()")
        let text = try await fresh.evaluateJavaScript("document.querySelector('#n').textContent")
        check(text as? String == "第二题：平行线", "显示重置后的预览即可点击")
        // 直接触发标准委托入口，避免杀死系统或其他应用使用的 WebKit 进程。
        fresh.navigationDelegate?.webViewWebContentProcessDidTerminate?(fresh)
        check(terminations == 1 && fresh.superview == nil && engine.view !== fresh && engine.view.isHidden,
              "预览已加载后进程终止仍通知宿主，可在回调中立即重建")
        host.addSubview(engine.view)
        inspect(try await engine.display(html: sample), "进程终止后可在新视图恢复")
        let hasReleasedView = { [weak previous = engine.view] in previous == nil }
        engine.reset()
        for _ in 0..<40 where !hasReleasedView() {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        check(hasReleasedView(), "已加载的旧主预览在重置后释放")
    }
}
#endif
