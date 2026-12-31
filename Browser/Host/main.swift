import AppKit

// Chrome launches this executable for a message or for the lifetime of the popup.
let origin = "chrome-extension://algiahdmicglfchgckhoahhphmlopaoe/"
guard CommandLine.arguments.dropFirst().first == origin else { exit(2) }
let home = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
func setting(_ file: String) -> String? {
    (try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
guard let name = setting("channel"), let id = UUID(uuidString: name), let path = setting("application"),
      path.hasPrefix("/") else { exit(3) }
let portName = "local.nibble." + id.uuidString
let appURL = URL(fileURLWithPath: path)

func encode(_ value: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
}
let failure = encode(["ok": false, "message": "无法连接 Nibble，请检查浏览器连接并重启应用"])

func readExactly(_ amount: Int) -> Data? {
    var data = Data()
    while data.count < amount {
        guard let chunk = try? FileHandle.standardInput.read(upToCount: amount - data.count), !chunk.isEmpty
        else { return nil }
        data.append(chunk)
    }
    return data
}

func connect(launch: Bool) -> CFMessagePort? {
    if let port = CFMessagePortCreateRemote(nil, portName as CFString) { return port }
    guard launch, Bundle(url: appURL)?.bundleIdentifier == "local.chenruizi.Luodian" else { return nil }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.addsToRecentItems = false
    NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
    let deadline = Date().addingTimeInterval(5)
    repeat {
        if !RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.08)) {
            Thread.sleep(forTimeInterval: 0.08)
        }
        if let port = CFMessagePortCreateRemote(nil, portName as CFString) { return port }
    } while Date() < deadline
    return nil
}

/// A conservative, anonymous HEAD before automatic hand-off. Ambiguous
/// responses (including redirects and authentication) stay in the browser.
final class Probe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    private let done = DispatchSemaphore(value: 0)
    private var matches = false

    func check(_ url: URL, size: Int64) -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        session.dataTask(with: request) { [self] _, response, error in
            defer { done.signal() }
            guard error == nil, let http = response as? HTTPURLResponse,
                  http.statusCode == 200, http.expectedContentLength == size,
                  http.mimeType != "text/html", http.mimeType != "application/xhtml+xml",
                  ["", "identity"].contains(http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "")
            else { return }
            matches = true
        }.resume()
        return done.wait(timeout: .now() + 6) == .success && matches
    }
}

func handle(_ data: Data) -> Data {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let type = object["type"] as? String,
          ["status", "open", "add", "prepare", "take"].contains(type) else { return failure }
    if ["add", "prepare", "take"].contains(type) {
        guard let raw = object["url"] as? String, raw.utf8.count <= 16384, !raw.contains(where: \.isWhitespace),
              let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased()),
              url.user == nil, url.password == nil, let host = url.host, !host.isEmpty else { return failure }
        if type == "prepare" {
            guard let size = object["size"] as? Int64, size >= 1048576 else { return failure }
            return encode(["ok": Probe().check(url, size: size)])
        }
    }
    guard let port = connect(launch: type != "status") else {
        return type == "status" ? encode(["ok": true, "running": false]) : failure
    }
    var response: Unmanaged<CFData>?
    let result = CFMessagePortSendRequest(port, 1, data as CFData, 1, 4, CFRunLoopMode.defaultMode.rawValue, &response)
    guard result == kCFMessagePortSuccess, let response else { return failure }
    return response.takeRetainedValue() as Data
}

while let header = readExactly(4) {
    let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    guard (1...65536).contains(length), let bytes = readExactly(Int(length)) else { exit(4) }
    let response = autoreleasepool { handle(bytes) }
    var size = UInt32(response.count)
    do {
        try FileHandle.standardOutput.write(contentsOf: Data(bytes: &size, count: 4))
        try FileHandle.standardOutput.write(contentsOf: response)
    } catch { exit(0) }
}
