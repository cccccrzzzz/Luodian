import Foundation
import CryptoKit
import Darwin

/// Pending bytes are always half-open. A part's apparent length includes sparse holes.
struct ByteGap: Codable, Equatable {
    var start: Int64
    var end: Int64
    var count: Int64 { end - start }
}

struct RangeRecord: Codable {
    let version: Int
    let total: Int64
    var inode: UInt64
    let tag: String
    let resource: String
    var missing: [ByteGap]

    var completed: Int64 { missing.reduce(total) { $0 - $1.count } }

    // A validator is only meaningful for the same representation. Do not store a
    // second copy of the URL (which can contain a temporary access token).
    static func fingerprint(_ url: URL) -> String {
        digest(Data(url.absoluteString.utf8))
    }

    private static func digest(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private struct Saved: Codable {
        let record: RangeRecord
        let checksum: String
    }

    private func checksum() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Self.digest(try encoder.encode(self))
    }

    func save(to url: URL) throws {
        let data = try JSONEncoder().encode(Saved(record: self, checksum: checksum()))
        try data.write(to: url, options: .atomic)
    }

    static func read(_ data: Data, size: Int64, inode: UInt64) -> RangeRecord? {
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        let r = saved.record
        guard r.version == 1, r.total == size, size > 0, inode != 0, r.inode == inode,
              r.tag.utf8.count <= 4096, Transfer.usableTag(r.tag),
              (1...RangePolicy.limit).contains(r.missing.count),
              (try? r.checksum()) == saved.checksum else { return nil }
        var previous: Int64 = 0
        for gap in r.missing {
            guard gap.start >= previous, gap.start < gap.end, gap.end <= size else { return nil }
            previous = gap.end
        }
        return r
    }
}

/// Flush only bytes already included in an immutable snapshot. Newer writes
/// may also reach disk, but a crash can never credit them to an older map.
final class RangeCheckpoints: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Luodian.checkpoints", qos: .utility)
    private var healthy = true  // Accessed only on queue.

    func drain() -> Bool { queue.sync { healthy } }

    func save(_ record: RangeRecord, to url: URL, writer: UnsafeMutableRawPointer) -> Bool {
        guard drain() else { return false }  // At most one snapshot in flight.
        let fd = ld_checkpoint_fd(writer)
        guard fd >= 0 else { return false }
        queue.async { [self] in
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try file.synchronize()
                try file.close()
                try record.save(to: url)
            } catch {
                healthy = false
            }
        }
        return true
    }
}

enum Recovery {
    case prefix(Int64, String)
    case ranges(RangeRecord)

    var bytes: Int64 {
        switch self {
        case .prefix(let offset, _): return offset
        case .ranges(let record): return record.completed
        }
    }
}

struct PartialFile {
    let target: URL
    let part: URL
    let metadata: URL

    init(target: URL, id: String) {
        self.target = target
        let base = target.deletingLastPathComponent().appendingPathComponent(AppIdentity.partialPrefix + id)
        part = base.appendingPathExtension("part")
        metadata = base.appendingPathExtension("resume")
    }

    private func regularFile(_ url: URL) -> [FileAttributeKey: Any]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              a[.type] as? FileAttributeType == .typeRegular,
              (a[.referenceCount] as? NSNumber)?.intValue == 1 else { return nil }
        return a
    }

    func matches(inode: UInt64, size: Int64) -> Bool {
        guard let a = regularFile(part) else { return false }
        return (a[.systemFileNumber] as? NSNumber)?.uint64Value == inode
            && (a[.size] as? NSNumber)?.int64Value == size
    }

    func markForCheck(_ expected: String) throws {
        try Data(("check:" + expected).utf8).write(to: metadata, options: .atomic)
    }

    func pendingCheck(_ expected: String) -> Int64? {
        guard let item = regularFile(part), let m = regularFile(metadata),
              (m[.size] as? NSNumber)?.intValue == 70,
              (try? Data(contentsOf: metadata)) == Data(("check:" + expected).utf8) else { return nil }
        return (item[.size] as? NSNumber)?.int64Value
    }

    var recovery: Recovery? {
        guard let a = regularFile(part), let m = regularFile(metadata),
              let size = (a[.size] as? NSNumber)?.int64Value, size > 0,
              let length = (m[.size] as? NSNumber)?.intValue, (1...65536).contains(length),
              let data = try? Data(contentsOf: metadata), data.count == length else { return nil }
        if data.first == 0x7b {
            guard let inode = (a[.systemFileNumber] as? NSNumber)?.uint64Value,
                  let record = RangeRecord.read(data, size: size, inode: inode) else { return nil }
            return .ranges(record)
        }
        // The original single-stream format is a bare ETag or HTTP date.
        guard length <= 4096, let text = String(data: data, encoding: .utf8),
              Transfer.usableTag(text) || Transfer.usableDate(text) else { return nil }
        return .prefix(size, text)
    }

    func clearMetadata() throws {
        // unlink cannot recursively remove a directory at the sidecar path.
        if unlink(metadata.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func discard() {
        for url in [part, metadata] {
            if let a = try? FileManager.default.attributesOfItem(atPath: url.path),
               a[.type] as? FileAttributeType == .typeRegular {
                _ = unlink(url.path)
            }
        }
    }
}
