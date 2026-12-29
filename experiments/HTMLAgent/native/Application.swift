#if os(macOS)
import AppKit

@main
@MainActor
final class LabApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var host: LabHost!

    static func main() {
        let app = NSApplication.shared
        let delegate = LabApp()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        let bounds = NSScreen.main?.visibleFrame.size ?? CGSize(width:1380,height:900)
        let size = CGSize(width:min(1480,max(900,bounds.width-96)), height:min(960,max(620,bounds.height-90)))
        let rect = CGRect(origin:.zero,size:size)
        window = NSWindow(contentRect:rect, styleMask:[.titled,.closable,.miniaturizable,.resizable],
                          backing:.buffered,defer:false)
        window.title = "墨页课件工坊"
        window.minSize = CGSize(width:740,height:540)
        window.isReleasedWhenClosed = false
        window.delegate = self
        #if LAB_QA
        let testRoot = FileManager.default.temporaryDirectory.appendingPathComponent("LabQA-\(UUID().uuidString)")
        host = LabHost(frame:rect, library:LabLibrary(root:testRoot), gateway:ModelGateway(testProtocol:FixtureProtocol.self))
        #else
        host = LabHost(frame:rect)
        window.setFrameAutosaveName("InkHTMLLab001")
        #endif
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        #if LAB_QA
        Task { @MainActor in await exerciseLab(window:window,host:host,root:testRoot) }
        #endif
    }

    private var exitAttempt: UUID?
    private var readyToQuit = false
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard let host, !readyToQuit else { return .terminateNow }
        guard exitAttempt == nil else { return .terminateCancel }
        let id = UUID()
        exitAttempt = id
        window.makeFirstResponder(nil)
        // An unresponsive editor process must not keep AppKit waiting indefinitely.
        let timeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            finishExit(id, confirmed:false, application:sender)
        }
        Task { @MainActor in
            defer { timeout.cancel() }
            do {
                try await host.flushBeforeLeaving(stop:true)
                finishExit(id, confirmed:true, application:sender)
            } catch {
                finishExit(id, confirmed:false, application:sender)
            }
        }
        // Keep WebKit and the main actor on the normal run loop until the write completes.
        // AppKit's modal terminateLater loop can starve the WebKit-to-Swift save callback.
        return .terminateCancel
    }

    private func finishExit(_ id: UUID, confirmed: Bool, application: NSApplication) {
        guard exitAttempt == id else { return }
        // Disallow a late completion from replying a second time during the modal loop.
        exitAttempt = UUID()
        var leave = confirmed
        if !confirmed {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法确认最后的修改已经保存"
            alert.informativeText = "可以返回编辑器导出当前 HTML，也可以退出并保留上次保存的版本。"
            alert.addButton(withTitle:"返回编辑器")
            alert.addButton(withTitle:"仍然退出")
            leave = alert.runModal() == .alertSecondButtonReturn
        }
        exitAttempt = nil
        if leave {
            readyToQuit = true
            application.terminate(nil)
        }
    }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ name:String) -> NSMenu {
            let m = NSMenu(title:name)
            let item = bar.addItem(withTitle:name,action:nil,keyEquivalent:"")
            item.submenu = m
            return m
        }
        func cmd(_ target:NSMenu, _ title:String, _ key:String, _ name:String) {
            let item = target.addItem(withTitle:title,action:#selector(invoke(_:)),keyEquivalent:key)
            item.representedObject = name
            item.target = self
        }
        let app = menu("课件工坊")
        cmd(app,"关于课件工坊","","about")
        cmd(app,"编程模型设置…",",","settings")
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏课件工坊",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出课件工坊",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = menu("文件")
        cmd(file,"新建课件…","n","new")
        cmd(file,"打开副本…","o","open")
        cmd(file,"我的课件","","projects")
        file.addItem(.separator())
        cmd(file,"保存工作副本","s","save")
        cmd(file,"导出 HTML…","e","export")
        file.addItem(.separator())
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = menu("编辑")
        for (name,key,sel) in [("撤销","z","undo:"),("重做","Z","redo:"),("剪切","x","cut:"),
                             ("复制","c","copy:"),("粘贴","v","paste:"),("全选","a","selectAll:")] {
            edit.addItem(withTitle:name,action:Selector(sel),keyEquivalent:key)
        }
        cmd(edit,"查找源码…","f","find")
        let assistant = menu("编程助手")
        cmd(assistant,"新建对话","N","newChat")
        cmd(assistant,"目标与进度…","g","goal")
        cmd(assistant,"Git 分支…","b","branches")
        assistant.addItem(.separator())
        cmd(assistant,"添加引用…","","addContext")
        cmd(assistant,"思考方式…","","thinking")
        cmd(assistant,"上下文设置…","","context")
        cmd(assistant,"常用提示词…","","presets")
        let view = menu("视图")
        cmd(view,"切换对话与课件","","toggleChat")
        cmd(view,"内置浏览器","l","browser")
        cmd(view,"刷新预览","r","refresh")
        cmd(view,"运行检查","t","test")
        cmd(view,"查看版本","","history")
        view.addItem(withTitle:"进入全屏幕",action:#selector(NSWindow.toggleFullScreen(_:)),keyEquivalent:"f")
            .keyEquivalentModifierMask = [.control,.command]
        let win = menu("窗口")
        win.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        win.addItem(withTitle:"缩放",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        NSApp.windowsMenu = win
        NSApp.mainMenu = bar
    }

    @objc private func invoke(_ item: NSMenuItem) {
        if let name = item.representedObject as? String { host?.command(name) }
    }
}
#else
import UIKit

@main
class LabApp: UIResponder, UIApplicationDelegate {
    func application(_ application:UIApplication, configurationForConnecting session:UISceneSession,
                     options:UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name:"Lab",sessionRole:session.role)
        configuration.delegateClass = LabScene.self
        return configuration
    }
}

class LabScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private weak var editor: LabHost?
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options connectionOptions:UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene:scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .white
        window = w
        w.rootViewController = controller
        #if LAB_DEVICE_CHECK
        if let check=DeviceSmoke.startIfRequested(frame:controller.view.bounds, completion:{[weak self,weak controller] in
            guard let self,let controller else {return}
            self.editor?.removeFromSuperview()
            self.mount(LabHost(frame:controller.view.bounds),in:controller)
        }) {
            mount(check,in:controller)
            w.makeKeyAndVisible()
            return
        }
        #endif
        mount(LabHost(frame:controller.view.bounds),in:controller)
        w.makeKeyAndVisible()
    }

    private func mount(_ host:LabHost,in controller:UIViewController) {
        editor = host
        host.presenter = controller
        host.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(host)
        let area = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo:area.leadingAnchor),host.trailingAnchor.constraint(equalTo:area.trailingAnchor),
            host.topAnchor.constraint(equalTo:area.topAnchor),host.bottomAnchor.constraint(equalTo:area.bottomAnchor)
        ])
    }

    func sceneWillResignActive(_ scene: UIScene) {
        guard let editor else { return }
        Task { @MainActor in try? await editor.flushBeforeLeaving(stop:false) }
    }
}
#endif
