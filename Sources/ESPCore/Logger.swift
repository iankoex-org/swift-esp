import CESPIDF
import CESPShims

/// Logs messages through ESP-IDF's `esp_log` subsystem.
///
/// Each message is formatted as `<message> • <function> <file>:<line>`, where
/// `<file>` is the file name without its directory.
///
/// ```swift
/// let logger = Logger(label: "MyApp")
/// logger.info("Application started")
/// logger.error("An error occurred")
/// ```
public struct Logger {
    let defaultConfiguration: Configuration
    let label: String

    /// Creates a logger with the given ESP-IDF log tag.
    ///
    /// - Parameters:
    ///   - label: Tag attached to log messages.
    ///   - configuration: Default configuration; each log method selects its own level.
    public init(label: String, configuration: Configuration = Configuration()) {
        self.label = label
        self.defaultConfiguration = configuration
    }
}

extension Logger {
    /// Writes a message through the ESP-IDF logging shim.
    private func _log(configuration: Configuration, message: String) {
        shim_esp_log_level_local(configuration.logLevel.espLevel, label, message)
    }

    /// Writes a message at `level` using the default configuration.
    private func _log(level: Level, message: String) {
        var configuration = defaultConfiguration
        configuration.logLevel = level
        self._log(configuration: configuration, message: message)
    }

    /// Logs message parts at `level`, joined with `", "`, followed by the
    /// caller's function, file name and line.
    public func log(
        level: Level,
        message: String...,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let messageString = "\(message.joined(separator: ", ")) • \(function) \(lastComponent(of: file)):\(line)"
        self._log(level: level, message: messageString)
    }

    /// Logs an error message.
    public func error(
        _ message: String...,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let messageString = "\(message.joined(separator: ", ")) • \(function) \(lastComponent(of: file)):\(line)"
        self._log(level: .error, message: messageString)
    }

    /// Logs a warning message.
    public func warning(
        _ message: String...,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let messageString = "\(message.joined(separator: ", ")) • \(function) \(lastComponent(of: file)):\(line)"
        self._log(level: .warning, message: messageString)
    }

    /// Logs an informational message.
    public func info(
        _ message: String...,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let messageString = "\(message.joined(separator: ", ")) • \(function) \(lastComponent(of: file)):\(line)"
        self._log(level: .info, message: messageString)
    }

    /// Logs a debug message.
    public func debug(
        _ message: String...,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let messageString = "\(message.joined(separator: ", ")) • \(function) \(lastComponent(of: file)):\(line)"
        self._log(level: .debug, message: messageString)
    }

    /// Logs a verbose message.
    public func verbose(
        _ message: String...,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let messageString = "\(message.joined(separator: ", ")) • \(function) \(lastComponent(of: file)):\(line)"
        self._log(level: .verbose, message: messageString)
    }
}

extension Logger {
    /// Logging severity levels, matching ESP-IDF's `esp_log_level_t`.
    public enum Level: Int {
        case none = 0
        case error = 1
        case warning = 2
        case info = 3
        case debug = 4
        case verbose = 5
        case max = 6

        var espLevel: esp_log_level_t {
            esp_log_level_t(rawValue: UInt32(self.rawValue))
        }
    }
}

extension Logger {

    /// Logger configuration. The log level is selected per call; the remaining
    /// fields are reserved for future ESP-IDF log configuration support.
    public struct Configuration {
        public var logLevel: Logger.Level = .info
        public var constrainedEnvironment: Bool = false
        public var requireFormatting: Bool = true
        public var disableColor: Bool = false
        public var disableTimestamp: Bool = false
        public var binaryMode: Bool = true
        public var reserved: Int = 0

        public init(
            logLevel: Level = .info,
            constrainedEnvironment: Bool = false,
            requireFormatting: Bool = true,
            disableColor: Bool = false,
            disableTimestamp: Bool = false,
            binaryMode: Bool = true,
            reserved: Int = 0
        ) {
            self.logLevel = logLevel
            self.constrainedEnvironment = constrainedEnvironment
            self.requireFormatting = requireFormatting
            self.disableColor = disableColor
            self.disableTimestamp = disableTimestamp
            self.binaryMode = binaryMode
            self.reserved = reserved
        }
    }
}

extension Logger {
    /// Returns the substring after the final `/` or `\` in `path`.
    ///
    /// Uses a byte scan instead of `split`/`range(of:)` to avoid pulling in
    /// unnecessary Unicode machinery in Embedded Swift.
    private func lastComponent(of path: String) -> String {
        let utf8View = path.utf8
        var lastSlashOffset: Int?
        var offset = 0
        for byte in utf8View {
            if byte == UInt8(ascii: "/") || byte == UInt8(ascii: "\\") {
                lastSlashOffset = offset
            }
            offset += 1
        }
        guard let slashOffset = lastSlashOffset else {
            return path
        }
        let startOffset = slashOffset + 1
        let startIndex = String.Index(utf16Offset: startOffset, in: path)
        return String(path[startIndex...])
    }
}
