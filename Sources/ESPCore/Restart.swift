//
//  Restart.swift
//  ESPCore
//

import CESPIDF

extension ESP {
    /// Restarts the chip immediately (software reset).
    ///
    /// Wraps `esp_restart()`. Does not return.
    public static func restart() -> Never {
        esp_restart()
    }
}
