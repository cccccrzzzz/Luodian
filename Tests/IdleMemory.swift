import AppKit
import Darwin
let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Nibble.app")
let bundleID = "local.chenruizi.Luodian"
guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { print("App already running. Skipping."); exit(0) }
let options = NSWorkspace.OpenConfiguration()
options.activates = false
options.hides = true
options.createsNewApplicationInstance = true
options.addsToRecentItems = false
NSWorkspace.shared.openApplication(at: url, configuration: options) { app, err in
    guard let app, app.bundleIdentifier == bundleID, app.bundleURL?.standardizedFileURL == url.standardizedFileURL else {
        print(err?.localizedDescription ?? "Unexpected identifier"); exit(1)
    }
    let pid = app.processIdentifier
    print("Testing",pid)
    var readings = [Double]()
    DispatchQueue.main.asyncAfter(deadline: .now()+2) {
        Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { t in
            if app.isTerminated { print("exited unexpectedly"); exit(1) }
            var info = rusage_info_v0()
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
            }
            if result != 0 { app.terminate(); exit(2) }
            readings.append(Double(info.ri_phys_footprint)/1048576.0)
            if readings.count == 9 {
                t.invalidate()
                print("hidden",app.isHidden,"sampled MiB",readings,"median",readings.sorted()[4])
                print("quit requested",app.terminate())
                DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { print("quit",app.isTerminated); exit(app.isTerminated ? 0 : 3) }
            }
        }
    }
}
RunLoop.main.run(until:Date().addingTimeInterval(17))
exit(4)
