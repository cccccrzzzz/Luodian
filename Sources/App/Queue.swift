import Foundation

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
    case invalidLink, unavailable, invalidStore
    var errorDescription: String? {
        switch self {
        case .invalidLink: return "请输入可直接下载的 HTTP 或 HTTPS 链接。"
        case .unavailable: return "找不到可用的文件名，请换一个文件夹。"
        case .invalidStore: return "无法读取本地任务记录。为保留原记录，本次未写入任何更改。"
        }
    }
}

/// Called on the main thread. Persist only transitions, never individual chunks.
final class DownloadQueue {
    private(set) var jobs = [Job]()
    private var running = [UUID: Transfer]()
    private let store: URL
    private var stopping = false
    private var whenStopped: (() -> Void)?
    var changed: () -> Void = {}
    var updated: (Job) -> Void = { _ in }
    var showError: (Error) -> Void = { _ in }
    var busy: Bool { !running.isEmpty }
    var allDone: Bool { !jobs.isEmpty && jobs.allSatisfy { $0.complete } }

    init(directory: URL) throws {
        store = directory.appendingPathComponent("queue.json")
        guard FileManager.default.fileExists(atPath: store.path) else { return }
        do {
            let list = try JSONDecoder().decode([Job].self, from: Data(contentsOf: store))
            guard Set(list.map(\.id)).count == list.count, list.allSatisfy({
                $0.target.isFileURL && ($0.complete || ($0.source.map(Transfer.validURL) ?? false))
            }) else { throw QueueIssue.invalidStore }
            for job in list where !job.complete {
                if job.phase != .failed { job.phase = .paused }
                let recovery = job.files.recovery
                job.bytes = recovery?.bytes ?? 0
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

    private func target(_ url: URL, in folder: URL) throws -> URL {
        let name = Self.fileName(for: url)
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

    func add(_ raw: String, folder: URL) throws {
        let links = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !links.isEmpty, !stopping else { throw QueueIssue.invalidLink }
        let before = jobs
        do {
            for text in links {
                guard let url = URL(string: text), Transfer.validURL(url) else { throw QueueIssue.invalidLink }
                jobs.append(Job(url, target: try target(url, in: folder)))
            }
            try save()
        } catch { jobs = before; throw error }
        schedule()
    }

    func pause(_ job: Job) {
        if let transfer = running[job.id] { transfer.pause() }
        else if job.phase == .queued { job.phase = .paused; transition() }
    }

    func retry(_ job: Job, fromStart: Bool = false) {
        guard job.phase == .paused || job.phase == .failed else { return }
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
        jobs.removeAll { $0.id == job.id }
        transition()
    }

    func clearFinished() {
        jobs.removeAll { $0.complete }
        transition()
    }

    private func schedule() {
        if !stopping {
            for job in jobs where job.phase == .queued && running.count < 2 {
                guard let source = job.source else { continue }
                job.phase = .active
                let transfer = Transfer(source: source, files: job.files, progress: { [weak self] sample in
                    job.bytes = sample.bytes
                    job.total = sample.total
                    job.rate = sample.rate
                    job.streams = sample.streams
                    self?.updated(job)
                }, completion: { [weak self] result, sample in
                    guard let self else { return }
                    self.running[job.id] = nil
                    job.bytes = sample.bytes
                    job.total = sample.total
                    job.rate = 0
                    job.streams = nil
                    switch result {
                    case .finished:
                        job.phase = .done
                        job.source = nil // Discard signed URLs once the file is saved.
                        job.total = sample.bytes
                    case .paused: job.phase = .paused
                    case .failed(let message): job.phase = .failed; job.note = message
                    }
                    self.schedule()
                })
                running[job.id] = transfer
                transfer.start()
            }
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
        for job in jobs where job.phase == .queued { job.phase = .paused }
        running.values.forEach { $0.pause() }
        if !busy { transition(); whenStopped = nil; finished() }
    }
}
