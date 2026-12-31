import Foundation
import CryptoKit

let args = CommandLine.arguments
guard args.count == 3 || args.count == 4, let source = URL(string: args[1]) else { exit(1) }
let dest = URL(fileURLWithPath: args[2])
let id = SHA256.hash(data: Data((args[1] + "\n" + dest.path).utf8)).map { String(format: "%02x", $0) }.joined()
let limit = Int(ProcessInfo.processInfo.environment["LUODIAN_TEST_STREAMS"] ?? "") ?? RangePolicy.limit
let budget = BandwidthBudget()
let cap = Int64(ProcessInfo.processInfo.environment["NIBBLE_TEST_MIB_S"] ?? "") ?? 0
budget.setRate(cap * RangePolicy.mib)
var peak = 0
let transfer = Transfer(source: source, files: PartialFile(target: dest, id: id),
                        pauseAt: args.count == 4 ? Int64(args[3]) : nil,
                        maximumStreams: cap > 0 ? 1 : limit, budget: budget,
                        progress: { peak = max(peak, $0.streams) }) { result, sample in
    switch result {
    case .finished: print("ok", sample.bytes, "peak", peak); exit(0)
    case .paused: print("paused", sample.bytes); exit(3)
    case .failed(let message), .temporary(let message, _): print("failed", message); exit(1)
    }
}
transfer.start()
dispatchMain()
