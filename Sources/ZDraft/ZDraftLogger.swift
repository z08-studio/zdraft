import OSLog

enum ZDraftLogger {
    static let polish = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "zdraft",
        category: "Polish"
    )
}
