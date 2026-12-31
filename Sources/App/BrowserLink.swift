import AppKit

/// Optional per-user Mach port. Its random name is shared with the installed
/// Native Messaging host through a private file. No HTTP listener or polling.
final class BrowserLink {
    private weak var panel: Panel?
    private var port: CFMessagePort?

    init?(directory: URL, panel: Panel) {
        let file = directory.appendingPathComponent("Browser/channel")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.panel = panel
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let name = "local.nibble." + id.uuidString
        guard let channel = CFMessagePortCreateLocal(nil, name as CFString, { _, _, data, pointer in
            guard let data, let pointer else { return nil }
            let link = Unmanaged<BrowserLink>.fromOpaque(pointer).takeUnretainedValue()
            return Unmanaged.passRetained(link.reply(data as Data) as CFData)
        }, &context, nil), let source = CFMessagePortCreateRunLoopSource(nil, channel, 0) else { return nil }
        port = channel
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit { if let port { CFMessagePortInvalidate(port) } }

    func reply(_ data: Data) -> Data {
        func json(_ object: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        }
        let rejected = json(["ok": false, "message": "无法接收此链接"])
        guard let panel, data.count <= 65536,
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = request["type"] as? String else { return rejected }
        switch type {
        case "status":
            // The extension never sees sources, paths, error details or completed history.
            let jobs = panel.queue.jobs.filter { !$0.complete }
            let ordered = jobs.filter { $0.phase == .active } + jobs.filter { $0.phase != .active }
            let rows: [[String: Any]] = ordered.prefix(8).map { job in
                ["name": job.name, "phase": job.phase.rawValue, "bytes": job.bytes, "total": job.total,
                 "rate": Int64(job.rate), "note": job.phase == .queued || job.phase == .active ? job.note : ""]
            }
            return json(["ok": true, "running": true, "count": jobs.count, "jobs": rows])
        case "open":
            panel.show()
            return json(["ok": true])
        case "add", "take":
            guard let link = request["url"] as? String, link.utf8.count <= 16384,
                  !link.contains(where: \.isWhitespace), let url = URL(string: link), Transfer.validURL(url)
            else { return rejected }
            let size = type == "take" ? request["size"] as? Int64 : nil
            if type == "take" && (size ?? 0) < 1048576 { return rejected }
            do {
                let added = try panel.enqueue(link, expectedSize: size)
                if type == "add" { panel.show() }
                return json(["ok": true, "added": added == 1])
            } catch {
                return json(["ok": false, "message": "未能加入队列，请检查保存位置"])
            }
        default: return rejected
        }
    }
}
