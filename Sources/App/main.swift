import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var panel: Panel?
    var eventMonitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let queue = try DownloadQueue(directory: support.appendingPathComponent(AppIdentity.supportDirectory, isDirectory: true))
            let ui = Panel(queue: queue)
            panel = ui
            installMainMenu(for: ui)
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
// All downloads share one window. There is no document to open in another tab.
NSWindow.allowsAutomaticWindowTabbing = false
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
