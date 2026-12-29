import Foundation

/// No background polling. Each active download supplies one throughput sample per second.
struct RangePolicy {
    static let limit = 8
    static let mib: Int64 = 1 << 20
    static let minimumPiece = 2 * mib

    private(set) var width: Int
    private let ceiling: Int
    private var samples: [Double] = []
    private var baseline: (width: Int, rate: Double)?
    private var settled = false

    init(total: Int64, maximum: Int = limit) {
        let initial = total < 8 * Self.mib ? 1 : (total < 64 * Self.mib ? 2 : 4)
        ceiling = min(max(1, maximum), total < 512 * Self.mib ? initial : Self.limit)
        width = min(initial, ceiling)
    }

    mutating func observe(rate: Double, remaining: Int64, active: Int) {
        guard !settled, width < ceiling || baseline != nil else { return }
        guard active == width, rate > 0 else {
            samples.removeAll(keepingCapacity: true)
            return
        }
        samples.append(rate)
        guard samples.count >= 3 else { return }
        let average = samples.reduce(0, +) / Double(samples.count)
        if let trial = baseline {
            // Require a meaningful gain, or stop assigning work to the extra lanes.
            let gain = 0.4 * Double(width - trial.width) / Double(trial.width)
            if average < trial.rate * (1 + gain) {
                width = trial.width
                settled = true
            }
            baseline = nil
            samples.removeAll(keepingCapacity: true)
        } else if samples.allSatisfy({ abs($0 - average) <= average * 0.20 }),
                  Double(remaining) > max(average * 6, Double(32 * Self.mib)) {
            baseline = (width, average)
            width = min(ceiling, width + 2)
            samples.removeAll(keepingCapacity: true)
        } else {
            samples.removeFirst()
        }
    }
}
