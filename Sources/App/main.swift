import AppKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var panel: Panel?
    var eventMonitor: Any?
    var browser: BrowserLink?
    func applicationWillFinishLaunching(_ notification: Notification) {
        if DownloadOptions.load(.standard).notify { UNUserNotificationCenter.current().delegate = self }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent(AppIdentity.supportDirectory, isDirectory: true)
            let queue = try DownloadQueue(directory: directory, options: .load(.standard))
            let ui = Panel(queue: queue)
            panel = ui
            installMainMenu(for: ui)
            browser = BrowserLink(directory: directory, panel: ui)
            ui.notificationPreferenceChanged = { [weak self] enabled in
                if enabled { self?.requestNotifications() }
            }
            queue.completed = { [weak self] job in self?.notify(job) }
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(timeChanged),
                                                              name: NSWorkspace.didWakeNotification, object: nil)
            for name in [NSNotification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
                NotificationCenter.default.addObserver(self, selector: #selector(timeChanged), name: name, object: nil)
            }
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

    @objc private func timeChanged(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in self?.panel?.queue.timeChanged() }
    }

    private func requestNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { [weak self] granted, _ in
            guard !granted else { return }
            DispatchQueue.main.async {
                guard let panel = self?.panel else { return }
                var options = panel.queue.options
                options.notify = false
                options.save(.standard)
                panel.queue.configure(options)
                panel.alert("通知未获允许。可在系统设置的「通知」中允许 Nibble 后重新开启。")
            }
        }
    }

    private func notify(_ job: Job) {
        guard panel?.queue.options.notify == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "下载完成"
        content.body = job.name
        content.threadIdentifier = "downloads"
        let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler handler: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            defer { handler() }
            guard let panel = self?.panel, response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
            let id = response.notification.request.identifier
            if let job = panel.queue.jobs.first(where: { $0.id.uuidString == id && $0.complete }),
               FileManager.default.fileExists(atPath: job.target.path) {
                NSWorkspace.shared.activateFileViewerSelecting([job.target])
            } else { panel.show() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.show()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let queue = panel?.queue, queue.busy else { return .terminateNow }
        // A purely scheduled queue stops synchronously. Reply only after
        // AppKit has received .terminateLater, even in that case.
        queue.stop { DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) } }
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
