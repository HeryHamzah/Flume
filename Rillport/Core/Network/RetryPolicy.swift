import Foundation

/// Exponential-backoff retry policy distinguishing transient network/server faults from fatal 4xx errors.
nonisolated struct RetryPolicy: Sendable, Equatable {
    let maxRetries: Int
    let baseDelay: Duration
    let maxDelay: Duration

    init(
        maxRetries: Int = 3,
        baseDelay: Duration = .milliseconds(200),
        maxDelay: Duration = .seconds(10)
    ) {
        self.maxRetries = max(0, maxRetries)
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    func isTransient(_ error: Error) -> Bool {
        if error is CancellationError {
            return false
        }
        if let probeError = error as? HTTPProbeError {
            switch probeError {
            case .httpStatus(let code):
                return Self.isTransientStatus(code)
            case .invalidResponse:
                return false
            }
        }
        if let workerError = error as? SegmentWorkerError {
            switch workerError {
            case .unexpectedStatusCode(let code):
                return Self.isTransientStatus(code)
            case .missingRangeSupport:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .cannotConnectToHost, .networkConnectionLost,
                 .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable,
                 .cannotFindHost:
                return true
            default:
                return false
            }
        }
        return false
    }

    func delay(forAttempt attempt: Int) -> Duration {
        let clampedAttempt = min(max(0, attempt), 10)
        let multiplier = Int64(1 << clampedAttempt)
        let candidate = baseDelay * multiplier
        return min(candidate, maxDelay)
    }

    private static func isTransientStatus(_ statusCode: Int) -> Bool {
        statusCode == 429 || (500...599).contains(statusCode)
    }
}
