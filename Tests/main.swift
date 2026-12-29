import Foundation
import CryptoKit

let args = CommandLine.arguments
guard args.count == 3 || args.count == 4, let source = URL(string: args[1]) else { exit(1) }
let dest = URL(fileURLWithPath: args[2])
let id = SHA256.hash(data: Data((args[1] + "\n" + dest.path).utf8)).map { String(format: "%02x", $0) }.joined()
let transfer = Transfer(source: source, files: PartialFile(target: dest, id: id),
                        pauseAt: args.count == 4 ? Int64(args[3]) : nil, progress: { _ in }) { result, sample in
    switch result {
    case .finished: print("ok", sample.bytes); exit(0)
    case .paused: print("paused", sample.bytes); exit(3)
    case .failed(let message): print("failed", message); exit(1)
    }
}
transfer.start()
dispatchMain()
