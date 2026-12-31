import Foundation
import CryptoKit

/// Out-of-window work stays queued. The scheduler only needs one wake-up at the next edge.
struct DailyWindow: Codable, Equatable {
    let start: Int
    let end: Int

    init?(start: Int, end: Int) {
        guard (0..<1440).contains(start), (0..<1440).contains(end), start != end else { return nil }
        self.start = start
        self.end = end
    }

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return start < end ? (start..<end).contains(minute) : (minute >= start || minute < end)
    }

    func nextEdge(after date: Date, calendar: Calendar = .current) -> Date? {
        let minute = contains(date, calendar: calendar) ? end : start
        return calendar.nextDate(after: date, matching: DateComponents(hour: minute / 60, minute: minute % 60),
                                 matchingPolicy: .nextTime)
    }

    var startLabel: String { String(format: "%02d:%02d", start / 60, start % 60) }
}

struct DownloadOptions: Codable, Equatable {
    var categorize = false
    var notify = false
    var retry = true
    var bytesPerSecond: Int64 = 0
    var window: DailyWindow?

    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: "downloadOptions"),
              var options = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if let w = options.window { options.window = DailyWindow(start: w.start, end: w.end) }
        if !(65536...10_737_418_240).contains(options.bytesPerSecond) { options.bytesPerSecond = 0 }
        return options
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "downloadOptions")
    }

    static func category(for name: String) -> String? {
        switch (name as NSString).pathExtension.lowercased() {
        case "dmg", "pkg", "iso", "mpkg": return "安装包"
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "tgz", "zst": return "压缩包"
        case "mp4", "m4v", "mov", "mkv", "webm", "avi": return "视频"
        case "jpg", "jpeg", "png", "webp", "heic", "gif", "avif", "tiff": return "图片"
        case "mp3", "wav", "m4a", "flac", "ogg", "aac": return "音频"
        case "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "epub": return "文档"
        default: return nil
        }
    }
}

enum RetryPolicy {
    static let delays: [TimeInterval] = [2, 8, 30]

    static func temporary(_ code: Int) -> Bool {
        [408, 429, 500, 502, 503, 504].contains(code)
    }

    static func temporary(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
             .networkConnectionLost, .dnsLookupFailed, .resourceUnavailable: return true
        default: return false
        }
    }

    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let number = UInt(value) { return TimeInterval(number) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: value)?.timeIntervalSinceNow
    }
}

/// Shared by both jobs and all their lanes. Each chunk reserves time on one
/// monotonic timeline. Only the transfer delegate waits, never the main thread.
final class BandwidthBudget: @unchecked Sendable {
    private let condition = NSCondition()
    private var rate: Int64 = 0
    private var next = 0.0
    private var revision = 0

    func setRate(_ value: Int64) {
        condition.lock()
        defer { condition.unlock() }
        guard rate != value else { return }
        rate = value
        next = 0
        revision &+= 1
        condition.broadcast()
    }

    final class Ticket {
        private let budget: BandwidthBudget
        private var cancelled = false
        init(_ budget: BandwidthBudget) { self.budget = budget }

        func cancel() {
            budget.condition.lock()
            cancelled = true
            budget.condition.broadcast()
            budget.condition.unlock()
        }

        var stopped: Bool {
            budget.condition.lock()
            defer { budget.condition.unlock() }
            return cancelled
        }

        /// Bound CFNetwork read-ahead on fast mirrors, while allowing larger
        /// HTTP requests at higher caps. Uncapped downloads keep their existing plan.
        var rangeSize: Int64? {
            budget.condition.lock()
            defer { budget.condition.unlock() }
            guard budget.rate > 0 else { return nil }
            return min(8 * RangePolicy.mib, max(RangePolicy.minimumPiece, budget.rate / 4))
        }

        func chunkSize(_ length: Int) -> Int {
            budget.condition.lock()
            defer { budget.condition.unlock() }
            guard budget.rate > 0 else { return length }
            return min(length, max(4096, Int(budget.rate / 10)))
        }

        func receive(_ bytes: Int, task: URLSessionTask) -> Bool {
            let lock = budget.condition
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled, budget.rate > 0 else { return !cancelled }
            let revision = budget.revision
            let now = ProcessInfo.processInfo.systemUptime
            // Coalesce tiny reads, compensate for timer coalescing, and never
            // accumulate a large burst of unused tokens across an idle period.
            let start = now - budget.next > 0.5 ? now : max(now - 0.25, budget.next)
            budget.next = start + Double(bytes) / Double(budget.rate)
            let due = budget.next
            guard due - now >= 0.04 else { return true }
            // Backpressure prevents URLSession from queuing the whole file while we wait.
            task.suspend()
            while !cancelled && revision == budget.revision {
                let remaining = due - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { break }
                _ = lock.wait(until: Date().addingTimeInterval(remaining))
            }
            if !cancelled { task.resume() }
            return !cancelled
        }
    }
}

enum FileDigest {
    static func valid(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    static func sha256(_ url: URL, cancelled: () -> Bool = { false }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while !cancelled() {
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else {
                return hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
            hash.update(data: data)
        }
        throw CancellationError()
    }
}
