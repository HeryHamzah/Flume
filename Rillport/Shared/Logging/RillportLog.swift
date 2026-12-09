import OSLog

/// Centralized `os.Logger` categories for Rillport under subsystem `"com.rillport.app"`.
nonisolated enum RillportLog {
    private static let subsystem = "com.rillport.app"

    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let ui = Logger(subsystem: subsystem, category: "ui")
}
