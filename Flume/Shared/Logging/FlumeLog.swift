import OSLog

/// Centralized `os.Logger` categories for Flume under subsystem `"com.flume.app"`.
nonisolated enum FlumeLog {
    private static let subsystem = "com.flume.app"

    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let ui = Logger(subsystem: subsystem, category: "ui")
}
