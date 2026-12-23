import CESPIDF

extension Logger {
    /// Restores or changes the runtime log level for every log tag.
    ///
    /// This calls the ESP-IDF global log-level API with the `"*"` wildcard.
    /// It is useful when the project lowers `CONFIG_LOG_DEFAULT_LEVEL` at
    /// build time (for example to shorten boot time) and wants info-level
    /// logging back at runtime.
    ///
    /// Side effect: in ESP-IDF the `"*"` wildcard also clears every per-tag
    /// level previously set with ``setLevel(_:forLabel:)``, so per-tag
    /// overrides made before this call are lost and all tags fall back to
    /// `level` until re-applied.
    ///
    /// - Parameter level: The log level to apply to all tags.
    public static func setDefaultLevel(_ level: Level) {
        esp_log_level_set("*", level.espLevel)
    }

    /// Changes the runtime log level for one log tag.
    ///
    /// - Parameters:
    ///   - level: The log level to apply to `label`.
    ///   - label: The ESP-IDF log tag (the logger's `label`).
    public static func setLevel(_ level: Level, forLabel label: String) {
        esp_log_level_set(label, level.espLevel)
    }
}
