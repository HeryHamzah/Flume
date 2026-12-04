import Foundation

/// Token-bucket bandwidth limiter shared across segments or globally across downloads.
actor SpeedLimiter {
    private var bytesPerSecondLimit: Int64?
    private var availableTokens: Double = 0
    private var lastRefill: ContinuousClock.Instant = .now
    private let clock = ContinuousClock()

    init(bytesPerSecondLimit: Int64? = nil) {
        self.bytesPerSecondLimit = bytesPerSecondLimit
        if let limit = bytesPerSecondLimit, limit > 0 {
            self.availableTokens = Self.burstCapacity(for: limit)
        }
    }

    func setLimit(_ bytesPerSecond: Int64?) {
        self.bytesPerSecondLimit = bytesPerSecond
        self.lastRefill = clock.now
        if let bytesPerSecond, bytesPerSecond > 0 {
            self.availableTokens = min(self.availableTokens, Self.burstCapacity(for: bytesPerSecond))
        } else {
            self.availableTokens = 0
        }
    }

    func currentLimit() -> Int64? {
        bytesPerSecondLimit
    }

    /// Consumes `byteCount` tokens, sleeping proportionally when the bucket is depleted.
    func consume(_ byteCount: Int64) async throws {
        guard byteCount > 0, let limit = bytesPerSecondLimit, limit > 0 else {
            return
        }

        while true {
            try Task.checkCancellation()
            refill(limit: limit)

            let needed = Double(byteCount)
            if availableTokens >= needed {
                availableTokens -= needed
                return
            }

            let deficit = needed - availableTokens
            let waitSeconds = deficit / Double(limit)
            let waitDuration = Duration.nanoseconds(Int64(max(1_000_000, waitSeconds * 1_000_000_000)))
            try await Task.sleep(for: waitDuration)
        }
    }

    private func refill(limit: Int64) {
        let now = clock.now
        let elapsed = lastRefill.duration(to: now)
        lastRefill = now

        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return }

        let capacity = Self.burstCapacity(for: limit)
        availableTokens = min(capacity, availableTokens + seconds * Double(limit))
    }

    /// Caps initial burst to 32 KB (or `limit / 2` for very low limits) so short transfers
    /// cannot bypass throttling with a large initial token reserve.
    private static func burstCapacity(for limit: Int64) -> Double {
        Double(min(limit / 2, 32 * 1024))
    }
}
