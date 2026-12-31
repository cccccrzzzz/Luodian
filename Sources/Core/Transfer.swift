import Foundation
import Darwin

enum TransferResult {
    case finished, paused, failed(String)
    case temporary(String, TimeInterval?)
}

struct ProgressSample {
    var bytes: Int64
    var total: Int64
    var rate: Double
    var streams: Int = 1
    var verifying = false
}

/// Each transfer has a serial delegate queue. Only snapshots and the final result reach the UI.
final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: URL
    private let files: PartialFile
    private let notify: (ProgressSample) -> Void
    private let completion: (TransferResult, ProgressSample) -> Void
    private let pauseAt: Int64?
    private let maximumStreams: Int
    private let ticket: BandwidthBudget.Ticket
    private let expectedSHA256: String?
    private let expectedSize: Int64?
    private let worker = OperationQueue()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var writer: UnsafeMutableRawPointer?
    private var requestedOffset: Int64 = 0
    private var validator = ""
    private var parallel: RangeDownload?
    private var allowRanges = true
    private var current = ProgressSample(bytes: 0, total: -1, rate: 0)
    private var lastTime = 0.0
    private var lastBytes: Int64 = 0
    private var ended = false

    init(source: URL, files: PartialFile, pauseAt: Int64? = nil, maximumStreams: Int = RangePolicy.limit,
         budget: BandwidthBudget = BandwidthBudget(), sha256: String? = nil, expectedSize: Int64? = nil,
         progress: @escaping (ProgressSample) -> Void,
         completion: @escaping (TransferResult, ProgressSample) -> Void) {
        self.source = source
        self.files = files
        self.notify = progress
        self.completion = completion
        self.pauseAt = pauseAt
        ticket = BandwidthBudget.Ticket(budget)
        expectedSHA256 = sha256
        self.expectedSize = expectedSize
        self.maximumStreams = min(max(1, maximumStreams), RangePolicy.limit)
        super.init()
        worker.maxConcurrentOperationCount = 1
        worker.qualityOfService = .utility
    }

    static func validURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    static func usableTag(_ raw: String) -> Bool {
        raw.utf8.count >= 2 && raw.first == "\"" && raw.last == "\"" &&
            raw.dropFirst().dropLast().utf8.allSatisfy { $0 == 33 || (35...126).contains($0) }
    }

    static func usableDate(_ raw: String) -> Bool {
        guard raw.utf8.count == 29 else { return false }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: raw).map { format.string(from: $0) == raw } ?? false
    }

    func start() {
        guard Self.validURL(source) else {
            completion(.failed("请输入有效的 HTTP 或 HTTPS 直链"), current)
            return
        }
        worker.addOperation { [self] in
            guard !ended else { return }
            if let expectedSHA256, let size = files.pendingCheck(expectedSHA256) {
                current = ProgressSample(bytes: size, total: size, rate: 0)
                finish(.finished)
                return
            }
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.httpMaximumConnectionsPerHost = maximumStreams
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 60 * 60 * 24
            let s = URLSession(configuration: config, delegate: self, delegateQueue: worker)
            session = s
            switch files.recovery {
            case .ranges(let record):
                guard let download = RangeDownload(files: files, session: s, endpoint: source,
                                                   record: record, maximumStreams: maximumStreams,
                                                   requestLimit: ticket.rangeSize) else {
                    finish(.failed("分段文件已变化，请从头下载"))
                    return
                }
                parallel = download
                update(download, reset: true)
            case .prefix(let offset, let tag):
                request(offset: offset, tag: tag)
            case nil:
                request()
            }
        }
    }

    private func request(offset: Int64 = 0, tag: String = "") {
        requestedOffset = offset
        current.bytes = offset
        validator = tag
        var req = URLRequest(url: source)
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 {
            req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            req.setValue(tag, forHTTPHeaderField: "If-Range")
        }
        task = session?.dataTask(with: req)
        task?.resume()
    }

    func pause() {
        ticket.cancel()
        worker.addOperation { [weak self] in self?.stop() }
    }

    private func stop() {
        if writer != nil && current.total >= 0 && current.bytes == current.total {
            finish(.finished)
        } else {
            finish(.paused)
        }
    }

    private func owns(_ candidate: URLSessionTask) -> Bool {
        !ended && (candidate === task || parallel?.owns(candidate) == true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard owns(task) else { completionHandler(nil); return }
        guard let next = request.url, Self.validURL(next),
              !(response.url?.scheme?.lowercased() == "https" && next.scheme?.lowercased() == "http") else {
            completionHandler(nil)
            finish(.failed("已拦截不安全的跳转"))
            return
        }
        var redirected = request
        for key in ["Accept-Encoding", "Range", "If-Range"] {
            redirected.setValue(task.originalRequest?.value(forHTTPHeaderField: key), forHTTPHeaderField: key)
        }
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        func reject(_ message: String) {
            completionHandler(.cancel)
            finish(.failed(message))
        }
        guard owns(dataTask) else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse else { reject("响应无效"); return }
        if let parallel {
            do {
                let accepted = try parallel.accept(dataTask, http)
                completionHandler(accepted ? .allow : .cancel)
                update(parallel)
            } catch {
                completionHandler(.cancel)
                handle(error)
            }
            return
        }

        let header = { (key: String) in http.value(forHTTPHeaderField: key) ?? "" }
        let code = http.statusCode
        if RetryPolicy.temporary(code) {
            completionHandler(.cancel)
            finish(.temporary("HTTP \(code) · 服务器暂时不可用", RetryPolicy.retryAfter(http)))
            return
        }
        guard code == 200 || code == 206 else { reject("HTTP \(code) · 请检查链接"); return }
        guard ["", "identity"].contains(header("Content-Encoding").lowercased()) else {
            reject("暂不支持服务器返回的压缩传输"); return
        }
        let tag = header("ETag")
        let date = header("Last-Modified")
        let responseValidator = Self.usableTag(tag) ? tag : (Self.usableDate(date) ? date : "")
        var total: Int64 = -1
        let plan = ld_plan(Int32(code), requestedOffset, http.expectedContentLength,
                           header("Content-Range"), validator, responseValidator, &total)
        guard plan == 1 || plan == 2 else { reject("续传信息不一致，请从头下载"); return }
        if let expectedSize, total != expectedSize || http.mimeType == "text/html" {
            reject("与浏览器中的文件不一致，请在浏览器中下载")
            return
        }
        let offset: Int64 = plan == 2 ? requestedOffset : 0
        if plan == 1 {
            // Never pair stale bytes with a new validator across a crash.
            do { try files.clearMetadata() }
            catch { reject("无法清理旧的续传记录"); return }
        }

        let accepts = header("Accept-Ranges").lowercased()
        let limit = maximumStreams == 1 && accepts == "bytes" && total >= 8 * RangePolicy.mib ? ticket.rangeSize : nil
        if code == 200, allowRanges, let url = http.url, Self.usableTag(tag), tag.utf8.count <= 4096,
           accepts != "none", limit != nil || RangePolicy(total: total, maximum: maximumStreams).width > 1 {
            let record = RangeRecord(version: 1, total: total, inode: 0, tag: tag,
                                     resource: RangeRecord.fingerprint(url), missing: [ByteGap(start: 0, end: total)])
            if let download = RangeDownload(files: files, session: session, endpoint: url, record: record,
                                            maximumStreams: maximumStreams, primary: dataTask, requestLimit: limit) {
                parallel = download
                task = nil
                update(download, reset: true)
                completionHandler(.allow)
                return
            }
        }

        guard let handle = ld_open(files.part.path, offset) else { reject("无法写入，请检查保存位置"); return }
        writer = handle
        if plan == 1 && !responseValidator.isEmpty && responseValidator.utf8.count <= 4096 {
            try? Data(responseValidator.utf8).write(to: files.metadata, options: [.atomic])
        }
        current = ProgressSample(bytes: offset, total: total, rate: 0)
        sample(reset: true)
        completionHandler(.allow)
    }

    private func sample(reset: Bool = false, changedStreams: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastTime
        if reset || elapsed >= 0.25 || current.bytes < lastBytes {
            current.rate = reset || current.bytes < lastBytes ? 0 : Double(current.bytes - lastBytes) / elapsed
            lastBytes = current.bytes
            lastTime = now
        } else if !changedStreams { return }
        let value = current
        DispatchQueue.main.async { [notify] in notify(value) }
    }

    private func update(_ download: RangeDownload, reset: Bool = false) {
        let previous = current.streams
        current.bytes = download.bytes
        current.total = download.total
        current.streams = download.streams
        if download.complete { finish(.finished); return }
        if let pauseAt, current.bytes >= pauseAt { stop(); return }
        sample(reset: reset, changedStreams: previous != current.streams)
    }

    private func handle(_ error: Error) {
        switch error {
        case RangeDownload.Problem.restartSingle:
            // A changed or noncompliant server gets at most one clean, non-range attempt.
            guard let parallel, parallel.close(preserve: true) else {
                self.parallel = nil
                finish(.failed("无法保存分段进度"))
                return
            }
            self.parallel = nil
            allowRanges = false
            current = ProgressSample(bytes: 0, total: -1, rate: 0)
            sample(reset: true)
            request()
        case RangeDownload.Problem.failed(let message): finish(.failed(message))
        case RangeDownload.Problem.temporary(let message, let delay): finish(.temporary(message, delay))
        default: finish(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard owns(dataTask), !data.isEmpty else { return }
        // A loopback or cached response may arrive in a single large callback.
        // Limit individual waits to ~100 ms even at the lowest speed setting.
        var offset = data.startIndex
        while offset < data.endIndex && owns(dataTask) {
            let length = ticket.chunkSize(data.endIndex - offset)
            let end = offset + length
            let chunk = length == data.count ? data : data[offset..<end]
            receive(chunk, dataTask)
            offset = end
        }
    }

    private func receive(_ data: Data, _ dataTask: URLSessionDataTask) {
        guard ticket.receive(data.count, task: dataTask) else { stop(); return }
        if let parallel {
            do {
                try parallel.receive(dataTask, data)
                update(parallel)
            } catch { handle(error) }
            return
        }
        guard let handle = writer else { return }
        let count = Int64(data.count)
        guard current.total < 0 || count <= current.total - current.bytes else {
            finish(.failed("实际数据超过文件声明大小")); return
        }
        let rc = data.withUnsafeBytes { buf in
            ld_write(handle, buf.bindMemory(to: UInt8.self).baseAddress, buf.count)
        }
        guard rc == 0 else { finish(.failed("写入失败，请检查磁盘空间")); return }
        current.bytes += count
        if let pauseAt, current.bytes >= pauseAt { stop(); return }
        sample()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard owns(task) else { return }
        if let parallel {
            do {
                try parallel.finished(task, error: error)
                update(parallel)
            } catch { handle(error) }
        } else if let error {
            finish(RetryPolicy.temporary(error) ? .temporary(error.localizedDescription, nil) : .failed(error.localizedDescription))
        } else if writer == nil || (current.total >= 0 && current.bytes != current.total) {
            finish(.temporary("文件未接收完整，可重试", nil))
        } else {
            finish(.finished)
        }
    }

    private func finish(_ outcome: TransferResult) {
        guard !ended else { return }
        ended = true
        var result = outcome
        let success: Bool
        if case .finished = outcome { success = true } else { success = false }
        if let parallel {
            if !parallel.close(preserve: !success) {
                result = .failed("无法保存分段文件，请检查磁盘或保存位置")
            }
            self.parallel = nil
        }
        if let handle = writer, ld_close(handle) != 0 {
            result = .failed("无法保存文件，请检查磁盘空间")
        }
        writer = nil
        task = nil
        session?.invalidateAndCancel()
        session = nil
        if case .finished = result { result = publish() }
        current.rate = 0
        current.streams = 0
        let snapshot = current
        let final = result
        DispatchQueue.main.async { [completion] in completion(final, snapshot) }
    }

    private func publish() -> TransferResult {
        if let expectedSize, expectedSize != current.bytes {
            return .failed("文件大小与浏览器不一致")
        }
        if let expectedSHA256 {
            current.verifying = true
            current.streams = 0
            sample(reset: true)
            do {
                // A paused verification can restart without another network request.
                try files.markForCheck(expectedSHA256)
                let digest = try FileDigest.sha256(files.part, cancelled: { self.ticket.stopped })
                guard digest == expectedSHA256 else {
                    files.discard()
                    current.bytes = 0
                    return .failed("SHA-256 不匹配，已丢弃损坏的文件")
                }
            } catch is CancellationError { return .paused }
            catch { return .failed("无法读取文件以校验 SHA-256") }
        }
        // Mark internet downloads before making the completed file visible to Finder.
        let value = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));\(AppIdentity.name);\(UUID().uuidString)"
        let marked = value.withCString { bytes in
            setxattr(files.part.path, "com.apple.quarantine", bytes, strlen(bytes), 0, XATTR_NOFOLLOW)
        }
        guard marked == 0 else { return .failed("保存位置不支持 macOS 下载标记，请换用本机目录") }
        switch ld_publish(files.part.path, files.target.path, current.bytes) {
        case 0:
            try? files.clearMetadata()
            return .finished
        case 2: return .failed("已有同名文件，请换名下载")
        default: return .failed("无法保存完整文件，请检查目标目录")
        }
    }
}
