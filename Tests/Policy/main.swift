import Foundation

let mib = RangePolicy.mib
for (total, width) in [(-1, 1), (0, 1), (8 * mib - 1, 1), (8 * mib, 2),
                       (64 * mib - 1, 2), (64 * mib, 4), (512 * mib, 4)] as [(Int64, Int)] {
    precondition(RangePolicy(total: total).width == width)
}
func feed(_ policy: inout RangePolicy, _ rates: [Double], left: Int64 = 400 * mib) {
    for rate in rates { policy.observe(rate: rate * Double(mib), remaining: left, active: policy.width) }
}

var fast = RangePolicy(total: 1024 * mib)
feed(&fast, [5, 5, 5])
precondition(fast.width == 6)
feed(&fast, [7, 7.1, 7, 7, 7, 7])
precondition(fast.width == 8)
feed(&fast, [9, 9, 9, 9, 9, 9])
precondition(fast.width == 8)

var limited = RangePolicy(total: 512 * mib)
feed(&limited, [10, 10, 10, 10, 10, 10, 10, 10, 10])
precondition(limited.width == 4)
var unstable = RangePolicy(total: 600 * mib)
feed(&unstable, [1, 10, 3, 3, 8, 14])
precondition(unstable.width == 4)
feed(&unstable, [3, 3, 3], left: 10 * mib)
precondition(unstable.width == 4)
var smaller = RangePolicy(total: 512 * mib - 1)
feed(&smaller, [10, 10, 10])
precondition(smaller.width == 4)
var capped = RangePolicy(total: 1024 * mib, maximum: 1)
feed(&capped, [2, 2, 2])
precondition(capped.width == 1)
print("Policy OK: thresholds, steady growth, rollback, bandwidth variation, short tail and hard caps")
