import Foundation
import os

/// Diagnostics go to the unified log (Console.app, subsystem
/// "io.github.maxim-lipatnikov.debrief") and to stderr, so they are visible
/// both when launched from Finder and when run from a terminal.
enum Log {
    private static let logger = Logger(
        subsystem: "io.github.maxim-lipatnikov.debrief", category: "app"
    )

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("\(message)\n".utf8))
    }

    static func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("warning: \(message)\n".utf8))
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    }
}
