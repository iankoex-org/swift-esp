//
//  Restart.swift
//  ESPStorage
//

import ESPCore

/// Restarts the chip immediately (software reset).
///
/// - Important: This helper now lives in `ESPCore` as `ESP.restart()`, next to
///   the other chip-wide helpers (`ESP.delay`, sleep, watchdog). `restartChip()`
///   is retained as a source-compatibility shim for early adopters; new code
///   should call `ESP.restart()`.
public func restartChip() -> Never {
    ESP.restart()
}
