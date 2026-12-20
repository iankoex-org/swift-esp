import CESPShims

/// Swift-facing wrappers over the C shims in `CESPShims`.
public enum ESP {
    /// Blocks the current FreeRTOS task.
    public static func delay(milliseconds: UInt32) {
        shim_delay_ms(milliseconds)
    }

    /// Busy-waits using the ROM delay loop.
    public static func delay(microseconds: UInt32) {
        esp_rom_delay_us(microseconds)
    }

    /// Converts milliseconds to FreeRTOS ticks (`pdMS_TO_TICKS`).
    public static func ticks(fromMilliseconds milliseconds: UInt32) -> UInt32 {
        shim_ms_to_ticks(milliseconds)
    }

    /// Converts FreeRTOS ticks to milliseconds (`pdTICKS_TO_MS`).
    public static func milliseconds(fromTicks ticks: UInt32) -> UInt32 {
        shim_ticks_to_ms(ticks)
    }
}
