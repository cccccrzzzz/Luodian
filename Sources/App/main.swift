import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var panel: Panel?
    var eventMonitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let queue = try DownloadQueue(directory: support.appendingPathComponent("Luodian", isDirectory: true))
            let ui = Panel(queue: queue)
            panel = ui
            menus(ui)
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown,.leftMouseDown,.rightMouseDown,.scrollWheel]) { [weak ui] event in
                ui?.noteActivity()
                return event
            }
            ui.window.makeKeyAndOrderFront(nil)
        } catch {
            let a = NSAlert(error: error)
            a.runModal()
            NSApp.terminate(self)
        }
    }

    private func menus(_ panel: Panel) {
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = bar.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: name)
            item.submenu = sub
            return sub
        }
        let app = submenu("落点")
        app.addItem(withTitle: "关于落点", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏落点", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出落点", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("文件")
        file.addItem(withTitle: "新建下载", action: #selector(Panel.focusURL), keyEquivalent: "n").target = panel
        file.addItem(withTitle: "选择保存位置…", action: #selector(Panel.chooseFolder), keyEquivalent: "o").target = panel
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu("编辑")
        for (title, action, key) in [("撤销","undo:","z"), ("重做","redo:","Z"), ("剪切","cut:","x"),
                                     ("复制","copy:","c"), ("粘贴","paste:","v"), ("全选","selectAll:","a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        let windows = submenu("窗口")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "显示下载", action: #selector(Panel.focusURL), keyEquivalent: "l").target = panel
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.show()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let queue = panel?.queue, queue.busy else { return .terminateNow }
        queue.stop { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
