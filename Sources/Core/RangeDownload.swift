import Foundation

/// Only the transfer's serial delegate queue mutates lanes and the writer.
final class RangeDownload {
    enum Problem: Error {
        case restartSingle
        case failed(String)
        case temporary(String, TimeInterval?)
    }

    private final class Lane {
        let task: URLSessionDataTask
        let requested: ByteGap
        let primary: Bool
        var accepted: Bool
        var position: Int64
        var end: Int64  // Can shrink when a free lane takes over the tail.
        var sampledPosition: Int64
        var rate = 0.0
        let started = ProcessInfo.processInfo.systemUptime
        var lastReceived = ProcessInfo.processInfo.systemUptime
        var remaining: Int64 { end - position }

        init(_ task: URLSessionDataTask, _ gap: ByteGap, primary: Bool = false) {
            self.task = task
            requested = gap
            self.primary = primary
            accepted = primary
            position = gap.start
            sampledPosition = gap.start
            end = gap.end
        }
    }

    private let files: PartialFile
    private let session: URLSession
    private var endpoint: URL
    private var record: RangeRecord
    private var writer: UnsafeMutableRawPointer?
    private var policy: RangePolicy
    private var pending: [ByteGap]
    private let requestLimit: Int64?
    private var lanes = [Int: Lane]()
    private var confirmed = false
    private var rescuedStall = false
    private var previousSample = ProcessInfo.processInfo.systemUptime
    private var previousBytes: Int64
    private var savedAt = ProcessInfo.processInfo.systemUptime
    private let checkpoints = RangeCheckpoints()
    private(set) var bytes: Int64
    var total: Int64 { record.total }
    var inode: UInt64 { record.inode }
    var streams: Int { confirmed ? lanes.count : 1 }
    var complete: Bool { lanes.isEmpty && pending.isEmpty && bytes == total }

    init?(files: PartialFile, session: URLSession, endpoint: URL, record: RangeRecord,
          maximumStreams: Int, primary: URLSessionDataTask? = nil, requestLimit: Int64? = nil) {
        self.files = files
        self.session = session
        self.endpoint = endpoint
        self.record = record
        self.requestLimit = maximumStreams == 1 ? requestLimit : nil
        policy = RangePolicy(total: record.total, maximum: maximumStreams)
        pending = record.missing
        bytes = record.completed
        previousBytes = bytes
        guard !pending.isEmpty, primary == nil || policy.width > 1 || self.requestLimit != nil else { return nil }
        var identity = record.inode
        guard let handle = ld_open_ranges(files.part.path, record.total, &identity) else { return nil }
        writer = handle
        if let primary {
            self.record.inode = identity
            // Establish the map before writing any out-of-order bytes.
            do { try self.record.save(to: files.metadata) } catch {
                ld_close(handle)
                writer = nil
                return nil
            }
            let lead = Lane(primary, pending.removeFirst(), primary: true)
            lanes[primary.taskIdentifier] = lead
            if let limit = self.requestLimit {
                // Keep the first GET. At its boundary the next request uses
                // the same strong ETag and strict range checks as every lane.
                confirmed = true
                if limit < total {
                    lead.end = limit
                    pending.append(ByteGap(start: limit, end: total))
                }
                return
            }
            // Only the leading GET is open-ended. Give the other lanes exact
            // bounds from the outset, even when the initial width is four.
            let piece = total / Int64(policy.width)
            lead.end = piece
            for i in 1..<policy.width {
                let start = Int64(i) * piece
                let end = i == policy.width - 1 ? total : start + piece
                pending.append(ByteGap(start: start, end: end))
            }
            request(pending.removeLast())
        } else {
            // Validate one pending interval against the origin before opening more.
            request(pending.removeFirst())
        }
    }

    func owns(_ task: URLSessionTask) -> Bool { lanes[task.taskIdentifier] != nil }

    private func request(_ original: ByteGap) {
        var gap = original
        if let limit = requestLimit, gap.count > limit, pending.count + 2 <= RangePolicy.limit {
            gap.end = gap.start + limit
            pending.insert(ByteGap(start: gap.end, end: original.end), at: 0)
        }
        var req = URLRequest(url: endpoint)
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("bytes=\(gap.start)-\(gap.end - 1)", forHTTPHeaderField: "Range")
        req.setValue(record.tag, forHTTPHeaderField: "If-Range")
        let task = session.dataTask(with: req)
        lanes[task.taskIdentifier] = Lane(task, gap)
        task.resume()
    }

    private func split(_ lane: Lane) {
        let boundary = lane.position + lane.remaining / 2
        let tail = ByteGap(start: boundary, end: lane.end)
        lane.end = boundary
        request(tail)
    }

    private func fillSlots(initial: Bool = false) {
        guard confirmed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        while lanes.count < policy.width {
            if !pending.isEmpty {
                request(pending.removeFirst())
                continue
            }
            // One idle worker can take over a stalled tail, even a tiny one.
            // Bound this to one replacement to avoid retry storms during an outage.
            if !initial, !rescuedStall, let stuck = lanes.values.first(where: {
                $0.remaining > 0 && now - $0.lastReceived >= 5
            }) {
                rescuedStall = true
                lanes.removeValue(forKey: stuck.task.taskIdentifier)
                stuck.task.cancel()
                request(ByteGap(start: stuck.position, end: stuck.end))
                continue
            }
            // Opening another request rarely pays off for a nearly finished tail.
            let minimumWait = policy.width > 4 ? 2.0 : 1.0
            func wait(_ lane: Lane) -> Double {
                if initial { return Double(lane.remaining) }
                let elapsed = max(0.001, now - lane.started)
                let earlyRate = Double(lane.position - lane.requested.start) / elapsed
                let speed = lane.rate > 0 ? lane.rate : earlyRate
                return Double(lane.remaining) / max(speed, 1)
            }
            let eligible = lanes.values.filter {
                $0.remaining >= 2 * RangePolicy.minimumPiece &&
                    (initial || ($0.accepted && $0.position > $0.requested.start && wait($0) > minimumWait))
            }
            guard let slow = eligible.max(by: { wait($0) < wait($1) }) else { return }
            split(slow)
        }
    }

    // The original 200 is still an uninterrupted stream. All bytes beyond its
    // cursor will be overwritten, so even a rejected probe costs no second GET.
    private func keepOriginal() -> Bool {
        guard let lead = lanes.values.first(where: { $0.primary }) else { return false }
        for lane in lanes.values where !lane.primary { lane.task.cancel() }
        lanes = [lead.task.taskIdentifier: lead]
        lead.end = total
        pending.removeAll()
        confirmed = false
        bytes = lead.position
        previousBytes = bytes
        return true
    }

    func accept(_ task: URLSessionDataTask, _ response: HTTPURLResponse) throws -> Bool {
        guard let lane = lanes[task.taskIdentifier], !lane.accepted else { return false }
        let code = response.statusCode
        let header = { (key: String) in response.value(forHTTPHeaderField: key) ?? "" }
        guard code == 206, let url = response.url,
              RangeRecord.fingerprint(url) == record.resource, header("ETag") == record.tag,
              ["", "identity"].contains(header("Content-Encoding").lowercased()),
              !header("Content-Type").lowercased().hasPrefix("multipart/byteranges"),
              ld_match_range(header("Content-Range"), lane.requested.start, lane.requested.end,
                             total, response.expectedContentLength) == 1 else {
            if keepOriginal() { return false }
            if [200, 206, 400, 405, 416, 501].contains(code) { throw Problem.restartSingle }
            if RetryPolicy.temporary(code) {
                throw Problem.temporary("HTTP \(code) · 服务器暂时不可用", RetryPolicy.retryAfter(response))
            }
            throw Problem.failed("HTTP \(code) · 分段请求失败，可重试")
        }
        lane.accepted = true
        if !confirmed {
            // Use the already resolved URL for later lanes. Recheck it on every response.
            endpoint = url
            confirmed = true
            fillSlots(initial: true)
        }
        return true
    }

    func receive(_ task: URLSessionDataTask, _ data: Data) throws {
        guard let lane = lanes[task.taskIdentifier], let writer else { return }
        guard lane.accepted, Int64(data.count) <= lane.requested.end - lane.position else {
            throw Problem.restartSingle
        }
        if lane.primary && !confirmed && lanes.count > 1 && Int64(data.count) >= lane.remaining {
            // If the original stream outruns the first probe, just keep streaming.
            _ = keepOriginal()
        }
        let length = min(data.count, Int(lane.remaining))
        let rc = data.withUnsafeBytes {
            ld_write_at(writer, lane.position, $0.bindMemory(to: UInt8.self).baseAddress, length)
        }
        guard rc == 0 else { throw Problem.failed("写入失败，请检查磁盘空间") }
        let now = ProcessInfo.processInfo.systemUptime
        lane.lastReceived = now
        lane.position += Int64(length)
        bytes += Int64(length)
        if lane.remaining == 0 && lane.end < lane.requested.end {
            // An earlier request may still send its original tail after a split.
            // Retire its ID first, so queued data/completion callbacks are harmless.
            lanes.removeValue(forKey: task.taskIdentifier)
            task.cancel()
            fillSlots()
        }
        if confirmed && now - previousSample >= 1 {
            let elapsed = now - previousSample
            for item in lanes.values {
                item.rate = Double(item.position - item.sampledPosition) / elapsed
                item.sampledPosition = item.position
            }
            policy.observe(rate: Double(bytes - previousBytes) / elapsed,
                           remaining: total - bytes, active: streams)
            previousBytes = bytes
            previousSample = now
            fillSlots()
        }
        if !complete && now - savedAt >= 3 {
            guard checkpoints.save(snapshot(), to: files.metadata, writer: writer) else {
                throw Problem.failed("无法保存分段进度，请检查保存位置")
            }
            savedAt = now
        }
    }

    func finished(_ task: URLSessionTask, error: Error?) throws {
        guard let lane = lanes[task.taskIdentifier] else { return }
        guard error == nil, lane.accepted, lane.remaining == 0 else {
            if !lane.primary && keepOriginal() { return }
            if error.map(RetryPolicy.temporary) ?? true {
                throw Problem.temporary(error?.localizedDescription ?? "分段未接收完整", nil)
            }
            throw Problem.failed(error?.localizedDescription ?? "分段未接收完整，可重试")
        }
        lanes.removeValue(forKey: task.taskIdentifier)
        fillSlots()
    }

    private func snapshot() -> RangeRecord {
        var gaps = pending
        for lane in lanes.values {
            // A final byte awaiting the HTTP completion event must be revalidated on restart.
            let start = min(lane.position, lane.end - 1)
            gaps.append(ByteGap(start: start, end: lane.end))
        }
        var copy = record
        copy.missing = gaps.sorted { $0.start < $1.start }
        return copy
    }

    func close(preserve: Bool) -> Bool {
        guard let handle = writer else { return false }
        for lane in lanes.values { lane.task.cancel() }
        // No earlier checkpoint may race a pause, restart, or publication.
        let saved = checkpoints.drain()
        writer = nil
        guard ld_close(handle) == 0, saved, files.matches(inode: inode, size: total) else { return false }
        if preserve {
            do { try snapshot().save(to: files.metadata) } catch { return false }
        }
        return true
    }
}
