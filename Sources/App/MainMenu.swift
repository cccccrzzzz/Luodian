import AppKit

private extension NSMenu {
    func submenu(_ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    // Standard commands use the responder chain, including the current field editor
    // and the active sheet. Only download commands have an explicit target.
    @discardableResult
    func command(_ title: String, _ action: Selector, _ key: String = "",
                 modifiers: NSEvent.ModifierFlags = .command, target: Panel? = nil) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = target
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }
}

func installMainMenu(for panel: Panel) {
    let bar = NSMenu()
    let name = AppIdentity.name
    let app = bar.submenu(name)
    app.command("关于 \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
    app.addItem(.separator())
    app.command("设置…", #selector(Panel.showSettings), ",", target: panel)
    app.command("完成后自动退出", #selector(Panel.toggleAutoFromMenu), target: panel)
    app.addItem(.separator())
    let services = app.submenu("服务")
    app.addItem(.separator())
    app.command("隐藏 \(name)", #selector(NSApplication.hide(_:)), "h")
    app.command("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", modifiers: [.command, .option])
    app.command("全部显示", #selector(NSApplication.unhideAllApplications(_:)))
    app.addItem(.separator())
    app.command("退出 \(name)", #selector(NSApplication.terminate(_:)), "q")

    let file = bar.submenu("文件")
    file.command("新建下载", #selector(Panel.focusURL), "n", target: panel)
    file.command("批量添加与校验…", #selector(Panel.showBatch), "n", modifiers: [.command, .shift], target: panel)
    file.command("粘贴下载链接", #selector(Panel.pasteLink), target: panel)
    file.command("选择保存位置…", #selector(Panel.chooseFolder), "o", target: panel)
    file.addItem(.separator())
    file.command("全部暂停", #selector(Panel.pauseAll), target: panel)
    file.command("继续已暂停的下载", #selector(Panel.resumeAll), target: panel)
    file.addItem(.separator())
    file.command("清除已完成的记录", #selector(Panel.clearFinished), target: panel)
    file.addItem(.separator())
    file.command("关闭窗口", #selector(NSWindow.performClose(_:)), "w")

    let edit = bar.submenu("编辑")
    edit.command("撤销", Selector(("undo:")), "z")
    edit.command("重做", Selector(("redo:")), "z", modifiers: [.command, .shift])
    edit.addItem(.separator())
    edit.command("剪切", #selector(NSText.cut(_:)), "x")
    edit.command("复制", #selector(NSText.copy(_:)), "c")
    edit.command("粘贴", #selector(NSText.paste(_:)), "v")
    edit.command("删除", #selector(NSText.delete(_:)))
    edit.command("全选", #selector(NSText.selectAll(_:)), "a")

    let view = bar.submenu("显示")
    for (index, name) in Panel.filterNames.enumerated() {
        let title = index == 0 ? "全部下载" : name + "的下载"
        view.command(title, #selector(Panel.selectFilter(_:)), String(index + 1), target: panel).tag = index
    }
    view.addItem(.separator())
    view.command("隐藏工具栏", #selector(NSWindow.toggleToolbarShown(_:)), "t", modifiers: [.command, .option])
    view.addItem(.separator())
    view.command("进入全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", modifiers: [.command, .control])

    let windows = bar.submenu("窗口")
    windows.command("最小化", #selector(NSWindow.performMiniaturize(_:)), "m")
    windows.command("缩放", #selector(NSWindow.performZoom(_:)))
    windows.addItem(.separator())
    windows.command("显示下载窗口", #selector(Panel.focusURL), "l", target: panel)
    windows.addItem(.separator())
    windows.command("前置全部窗口", #selector(NSApplication.arrangeInFront(_:)))

    let help = bar.submenu("帮助")
    help.command("\(name) 帮助", #selector(Panel.showHelp), "?", target: panel)

    NSApp.mainMenu = bar
    NSApp.servicesMenu = services
    NSApp.windowsMenu = windows
    NSApp.helpMenu = help
}
