import Foundation
import Network

enum Phase: String, Codable {
    case queued, active, paused, failed, done
}

final class Job: Codable {
    let id: UUID
    var source: URL?
    let target: URL
    var phase: Phase = .queued
    var bytes: Int64 = 0
    var total: Int64 = -1
    var note = ""
    var rate: Double = 0
    var streams: Int?
    var expectedSHA256: String?
    var expectedSize: Int64?
    var files: PartialFile { PartialFile(target: target, id: id.uuidString) }
    var complete: Bool { phase == .done }
    var name: String { target.lastPathComponent }

    init(_ url: URL, target: URL) {
        id = UUID()
        source = url
        self.target = target
    }
}

enum QueueIssue: LocalizedError {
    case invalidLink, unavailable, invalidStore, invalidDigest, conflictingDigest, unsafeFolder
    var errorDescription: String? {
        switch self {
        case .invalidLink: return "请输入可直接下载的 HTTP 或 HTTPS 链接。"
        case .invalidDigest: return "SHA-256 应为 64 位十六进制字符。"
        case .conflictingDigest: return "同一链接已有不同的校验要求，请检查任务。"
        case .unsafeFolder: return "分类目录不可用，请检查同名文件或符号链接。"
        case .unavailable: return "找不到可用的文件名，请换一个文件夹。"
        case .invalidStore: return "无法读取本地任务记录。为保留原记录，本次未写入任何更改。"
        }
    }
}

/// Called on the main thread. Persist only transitions, never individual chunks.
final class DownloadQueue {
    private(set) var jobs = [Job]()
    private var running = [UUID: Transfer]()
    private let budget = BandwidthBudget()
    private var retryCount = [UUID: Int]()
    private var retryAt = [UUID: Date]()
    private var automaticPause = Set<UUID>()
    private var manualPause = Set<UUID>()
    private var timer: Timer?
    private var monitor: NWPathMonitor?
    private var offline = false
    private(set) var options: DownloadOptions
    var completed: (Job) -> Void = { _ in }
    private let store: URL
    private var stopping = false
    private var whenStopped: (() -> Void)?
    var changed: () -> Void = {}
    var updated: (Job) -> Void = { _ in }
    var showError: (Error) -> Void = { _ in }
    var busy: Bool { !running.isEmpty || jobs.contains { $0.phase == .queued } }
    var canResume: Bool { jobs.contains { $0.phase == .paused } }
    var allDone: Bool { !jobs.isEmpty && jobs.allSatisfy { $0.complete } }

    init(directory: URL, options: DownloadOptions = DownloadOptions()) throws {
        self.options = options
        budget.setRate(options.bytesPerSecond)
        store = directory.appendingPathComponent("queue.json")
        guard FileManager.default.fileExists(atPath: store.path) else { return }
        do {
            let list = try JSONDecoder().decode([Job].self, from: Data(contentsOf: store))
            guard Set(list.map(\.id)).count == list.count, list.allSatisfy({
                $0.target.isFileURL && ($0.complete || ($0.source.map(Transfer.validURL) ?? false)) &&
                    ($0.expectedSHA256.map(FileDigest.valid) ?? true)
            }) else { throw QueueIssue.invalidStore }
            for job in list where !job.complete {
                if job.phase != .failed { job.phase = .paused; job.note = "" }
                let recovery = job.files.recovery
                job.bytes = job.expectedSHA256.flatMap(job.files.pendingCheck) ?? recovery?.bytes ?? 0
                if case .ranges(let record) = recovery { job.total = record.total }
                job.rate = 0
                job.streams = nil
            }
            jobs = list
        } catch { throw QueueIssue.invalidStore }
    }

    private func save() throws {
        let manager = FileManager.default
        let directory = store.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(jobs)
        try data.write(to: store, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path)
    }

    private func transition() {
        do { try save() } catch { showError(error) }
        changed()
    }

    static func fileName(for url: URL) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
        let raw = url.hasDirectoryPath ? "" : url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        var name = raw.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while name.utf8.count > 180 { name.removeLast() }
        return name.isEmpty ? "下载文件" : name
    }

    private func target(_ url: URL, in root: URL) throws -> URL {
        let name = Self.fileName(for: url)
        var folder = root
        if options.categorize, let category = DownloadOptions.category(for: name) {
            folder = root.appendingPathComponent(category, isDirectory: true)
            let manager = FileManager.default
            if !manager.fileExists(atPath: folder.path) {
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            guard try manager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
                else { throw QueueIssue.unsafeFolder }
        }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for i in 0..<10000 {
            let suffix = ext.isEmpty ? "" : "." + ext
            let candidate = folder.appendingPathComponent(i == 0 ? name : "\(stem) (\(i))\(suffix)", isDirectory: false)
            if !jobs.contains(where: { !$0.complete && $0.target == candidate }) &&
                !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        throw QueueIssue.unavailable
    }

    /// Each line is a direct URL, optionally followed by its expected SHA-256.
    @discardableResult
    func add(_ raw: String, folder: URL, expectedSize: Int64? = nil) throws -> Int {
        let links = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !links.isEmpty, !stopping else { throw QueueIssue.invalidLink }
        var known = [String: String]()
        for job in jobs where !job.complete {
            if let url = job.source { known[url.absoluteString] = job.expectedSHA256 ?? "" }
        }
        var fresh = [(URL, String?)]()
        for line in links {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let text = parts.first, let url = URL(string: String(text)), Transfer.validURL(url)
                else { throw QueueIssue.invalidLink }
            let digest = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces).lowercased() : nil
            if let digest, !FileDigest.valid(digest) { throw QueueIssue.invalidDigest }
            if let existing = known[url.absoluteString] {
                if let digest, existing != digest { throw QueueIssue.conflictingDigest }
                continue
            }
            known[url.absoluteString] = digest ?? ""
            fresh.append((url, digest))
        }
        guard !fresh.isEmpty else { return 0 }
        let before = jobs
        do {
            for (url, digest) in fresh {
                let job = Job(url, target: try target(url, in: folder))
                job.expectedSHA256 = digest
                job.expectedSize = expectedSize
                jobs.append(job)
            }
            try save()
        } catch { jobs = before; throw error }
        schedule()
        return fresh.count
    }

    func pause(_ job: Job) {
        requestPause(job)
        schedule()
    }

    private func requestPause(_ job: Job) {
        clearRetry(job)
        if let transfer = running[job.id] {
            automaticPause.remove(job.id)
            manualPause.insert(job.id)
            transfer.pause()
        } else if job.phase == .queued {
            job.phase = .paused
            job.note = ""
        }
    }

    func pauseAll() {
        jobs.forEach(requestPause)
        schedule()
    }

    func resumeAll() {
        for job in jobs where job.phase == .paused { job.phase = .queued; job.note = "" }
        schedule()
    }

    func prioritize(_ job: Job) {
        guard job.phase == .queued, let index = jobs.firstIndex(where: { $0 === job }) else { return }
        jobs.insert(jobs.remove(at: index), at: 0)
        schedule()
    }

    func configure(_ options: DownloadOptions) {
        self.options = options
        budget.setRate(options.bytesPerSecond)
        if !options.retry {
            for job in jobs where retryAt[job.id] != nil {
                job.phase = .paused
                job.note = ""
                clearRetry(job)
            }
        }
        schedule()
    }

    func retry(_ job: Job, fromStart: Bool = false) {
        guard job.phase == .paused || job.phase == .failed else { return }
        clearRetry(job)
        if fromStart {
            job.files.discard()
            job.bytes = 0
            job.total = -1
        }
        job.phase = .queued
        job.note = ""
        schedule()
    }

    func remove(_ job: Job) {
        guard running[job.id] == nil else { return }
        if !job.complete { job.files.discard() }
        clearRetry(job)
        jobs.removeAll { $0.id == job.id }
        schedule()
    }

    func clearFinished() {
        jobs.removeAll { $0.complete }
        transition()
    }

    private func clearRetry(_ job: Job) {
        retryCount[job.id] = nil
        retryAt[job.id] = nil
    }

    private func watchConnectivity() {
        guard monitor == nil else { return }
        let path = NWPathMonitor()
        monitor = path
        path.pathUpdateHandler = { [weak self, weak path] state in
            guard let self, self.monitor === path, path != nil else { return }
            let lost = state.status == .unsatisfied
            guard self.offline != lost else { return }
            self.offline = lost
            self.schedule()
        }
        path.start(queue: .main)
    }

    private func resubmit(_ job: Job, _ message: String, _ after: TimeInterval?) {
        let count = retryCount[job.id, default: 0]
        guard options.retry, count < RetryPolicy.delays.count, (after ?? 0) < 86400 else {
            job.phase = .failed
            job.note = message
            return
        }
        retryCount[job.id] = count + 1
        retryAt[job.id] = Date().addingTimeInterval(max(RetryPolicy.delays[count], after ?? 0))
        job.phase = .queued
        watchConnectivity()
    }

    func timeChanged() {
        if busy { schedule() }
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        let now = Date()
        let allowed = options.window?.contains(now) ?? true
        var wake = options.window?.nextEdge(after: now)
        if !stopping && !allowed {
            for (id, transfer) in running where !manualPause.contains(id) && automaticPause.insert(id).inserted {
                transfer.pause()
            }
        }
        if !stopping {
            for job in jobs where job.phase == .queued {
                if !allowed {
                    job.note = "等待 " + (options.window?.startLabel ?? "")
                    continue
                }
                if let date = retryAt[job.id] {
                    if offline { job.note = "等待网络"; continue }
                    if date > now {
                        job.note = "等待重试"
                        wake = min(wake ?? date, date)
                        continue
                    }
                }
                job.note = ""
                guard running.count < 2 else { continue }
                guard let source = job.source else { continue }
                retryAt[job.id] = nil
                job.phase = .active
                let transfer = Transfer(source: source, files: job.files,
                                        maximumStreams: options.bytesPerSecond > 0 ? 1 : RangePolicy.limit,
                                        budget: budget, sha256: job.expectedSHA256, expectedSize: job.expectedSize,
                                        progress: { [weak self] sample in
                    job.bytes = sample.bytes
                    job.total = sample.total
                    job.rate = sample.rate
                    job.streams = sample.streams
                    job.note = sample.verifying ? "校验中" : ""
                    self?.updated(job)
                }, completion: { [weak self] result, sample in
                    guard let self else { return }
                    self.running[job.id] = nil
                    job.bytes = sample.bytes
                    job.total = sample.total
                    job.rate = 0
                    job.streams = nil
                    job.note = ""
                    let paused = self.manualPause.remove(job.id) != nil || self.stopping
                    let deferred = self.automaticPause.remove(job.id) != nil && !paused
                    switch result {
                    case .finished:
                        job.phase = .done
                        job.source = nil // Discard signed URLs once the file is saved.
                        job.total = sample.bytes
                    case .paused: job.phase = deferred ? .queued : .paused
                    case .temporary(let message, let delay):
                        if paused { job.phase = .paused }
                        else { self.resubmit(job, message, delay) }
                    case .failed(let message): job.phase = .failed; job.note = message
                    }
                    if job.phase != .queued { self.clearRetry(job) }
                    if job.complete { self.completed(job) }
                    self.schedule()
                })
                running[job.id] = transfer
                transfer.start()
            }
        }
        if retryAt.isEmpty {
            monitor?.cancel()
            monitor = nil
            offline = false
        }
        if !stopping, busy, let wake {
            let next = Timer(fire: wake, interval: 0, repeats: false) { [weak self] _ in self?.schedule() }
            timer = next
            RunLoop.main.add(next, forMode: .common)
        }
        transition()
        if stopping && !busy {
            let finish = whenStopped
            whenStopped = nil
            finish?()
        }
    }

    func stop(_ finished: @escaping () -> Void) {
        stopping = true
        whenStopped = finished
        jobs.forEach(requestPause)
        schedule()
    }
}
