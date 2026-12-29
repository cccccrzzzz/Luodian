import Foundation
import Darwin

struct PartialFile {
    let target: URL
    let part: URL
    let metadata: URL

    init(target: URL, id: String) {
        self.target = target
        let base = target.deletingLastPathComponent().appendingPathComponent(".luodian-" + id)
        part = base.appendingPathExtension("part")
        metadata = base.appendingPathExtension("resume")
    }

    var size: Int64 {
        guard let a = try? FileManager.default.attributesOfItem(atPath: part.path),
              a[.type] as? FileAttributeType == .typeRegular else { return 0 }
        return (a[.size] as? NSNumber)?.int64Value ?? 0
    }

    func discard() {
        for url in [part, metadata] {
            if let a = try? FileManager.default.attributesOfItem(atPath: url.path),
               a[.type] as? FileAttributeType == .typeRegular {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

enum TransferResult {
    case finished, paused, failed(String)
}

struct ProgressSample {
    var bytes: Int64
    var total: Int64
    var rate: Double
}

/// Each transfer has a serial delegate queue. Only snapshots and the final result reach the UI.
final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: URL
    private let files: PartialFile
    private let notify: (ProgressSample) -> Void
    private let completion: (TransferResult, ProgressSample) -> Void
    private let pauseAt: Int64?
    private let worker = OperationQueue()
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var writer: UnsafeMutableRawPointer?
    private var requestedOffset: Int64 = 0
    private var validator = ""
    private var current = ProgressSample(bytes: 0, total: -1, rate: 0)
    private var lastTime = 0.0
    private var lastBytes: Int64 = 0
    private var stopping = false
    private var failure: String?

    init(source: URL, files: PartialFile, pauseAt: Int64? = nil,
         progress: @escaping (ProgressSample) -> Void,
         completion: @escaping (TransferResult, ProgressSample) -> Void) {
        self.source = source
        self.files = files
        self.notify = progress
        self.completion = completion
        self.pauseAt = pauseAt
        super.init()
        worker.maxConcurrentOperationCount = 1
        worker.qualityOfService = .utility
    }

    static func validURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    private static func usableTag(_ raw: String) -> Bool {
        raw.utf8.count >= 2 && raw.first == "\"" && raw.last == "\"" &&
            raw.dropFirst().dropLast().utf8.allSatisfy { $0 == 33 || (35...126).contains($0) }
    }

    private static func usableDate(_ raw: String) -> Bool {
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
            let size = files.size
            if size > 0, let attributes = try? FileManager.default.attributesOfItem(atPath: files.metadata.path),
               attributes[.type] as? FileAttributeType == .typeRegular,
               let length = attributes[.size] as? NSNumber, length.intValue <= 4096,
               let saved = try? String(contentsOf: files.metadata, encoding: .utf8),
               Self.usableTag(saved) || Self.usableDate(saved) {
                requestedOffset = size
                validator = saved
            }
            current.bytes = size
            var req = URLRequest(url: source)
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if requestedOffset > 0 {
                req.setValue("bytes=\(requestedOffset)-", forHTTPHeaderField: "Range")
                req.setValue(validator, forHTTPHeaderField: "If-Range")
            }
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 60 * 60 * 24
            let s = URLSession(configuration: config, delegate: self, delegateQueue: worker)
            session = s
            task = s.dataTask(with: req)
            task?.resume()
        }
    }

    func pause() {
        worker.addOperation { [weak self] in
            self?.stopping = true
            self?.task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let next = request.url, Self.validURL(next),
              !(response.url?.scheme?.lowercased() == "https" && next.scheme?.lowercased() == "http") else {
            failure = "已拦截不安全的跳转"
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        func reject(_ message: String) {
            failure = failure ?? message
            completionHandler(.cancel)
        }
        guard !stopping else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse else { reject("响应无效"); return }
        let header = { (key: String) in http.value(forHTTPHeaderField: key) ?? "" }
        let code = http.statusCode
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
        let offset: Int64 = plan == 2 ? requestedOffset : 0
        if plan == 1 {
            // A crash between reset and saving the new validator must never pair stale bytes with a fresh tag.
            do { try FileManager.default.removeItem(at: files.metadata) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
            catch { reject("无法清理旧的续传记录"); return }
        }
        guard let handle = ld_open(files.part.path, offset) else { reject("无法写入，请检查保存位置"); return }
        writer = handle
        if plan == 1 && !responseValidator.isEmpty && responseValidator.utf8.count <= 4096 {
            try? Data(responseValidator.utf8).write(to: files.metadata, options: [.atomic])
        }
        current = ProgressSample(bytes: offset, total: total, rate: 0)
        lastTime = ProcessInfo.processInfo.systemUptime
        lastBytes = offset
        emit()
        completionHandler(.allow)
    }

    private func emit() {
        let value = current
        DispatchQueue.main.async { [notify] in notify(value) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle = writer, !stopping, failure == nil, !data.isEmpty else { return }
        let count = Int64(data.count)
        guard current.total < 0 || count <= current.total - current.bytes else {
            failure = "实际数据超过文件声明大小"; dataTask.cancel(); return
        }
        let rc = data.withUnsafeBytes { buf in
            ld_write(handle, buf.bindMemory(to: UInt8.self).baseAddress, buf.count)
        }
        guard rc == 0 else { failure = "写入失败，请检查磁盘空间"; dataTask.cancel(); return }
        current.bytes += count
        if let pauseAt, current.bytes >= pauseAt {
            stopping = true
            dataTask.cancel()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTime >= 0.25 {
            current.rate = Double(current.bytes - lastBytes) / (now - lastTime)
            lastBytes = current.bytes
            lastTime = now
            emit()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let hasWriter = writer != nil
        if let handle = writer, ld_close(handle) != 0 { failure = "无法保存文件，请检查磁盘空间" }
        writer = nil
        self.task = nil
        session.finishTasksAndInvalidate()
        self.session = nil
        current.rate = 0
        let result: TransferResult
        if let failure { result = .failed(failure) }
        else if stopping && !(current.total >= 0 && current.bytes == current.total && hasWriter) { result = .paused }
        else if let error, !stopping { result = .failed(error.localizedDescription) }
        else if !hasWriter || (current.total >= 0 && current.bytes != current.total) {
            result = .failed("文件未接收完整，可重试")
        } else {
            result = publish()
        }
        let snapshot = current
        DispatchQueue.main.async { [completion] in completion(result, snapshot) }
    }

    private func publish() -> TransferResult {
        // Mark internet downloads before making the completed file visible to Finder.
        let value = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));Luodian;\(UUID().uuidString)"
        let marked = value.withCString { bytes in
            setxattr(files.part.path, "com.apple.quarantine", bytes, strlen(bytes), 0, XATTR_NOFOLLOW)
        }
        guard marked == 0 else { return .failed("保存位置不支持 macOS 下载标记，请换用本机目录") }
        switch ld_publish(files.part.path, files.target.path, current.bytes) {
        case 0:
            try? FileManager.default.removeItem(at: files.metadata)
            return .finished
        case 2: return .failed("已有同名文件，请换名下载")
        default: return .failed("无法保存完整文件，请检查目标目录")
        }
    }
}
