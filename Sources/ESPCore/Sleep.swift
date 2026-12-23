import CESPIDF
import CESPShims

extension ESP {
    /// The set of wake-up sources that fired, from
    /// `esp_sleep_get_wakeup_causes`. Read it after `lightSleep()` returns
    /// or at the start of `app_main` after a deep-sleep reset to learn why
    /// the chip woke.
    public struct WakeupCauses: OptionSet, Sendable {
        /// Raw bitmask mirroring ESP-IDF's wake-up cause bits.
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        /// The boot was not caused by exiting deep sleep (power-on reset).
        public static let undefined = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_UNDEFINED.rawValue)
        )
        /// External signal on an EXT0 wake-up pin.
        public static let external0 = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_EXT0.rawValue)
        )
        /// External signal on one of the EXT1 wake-up pins.
        public static let external1 = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_EXT1.rawValue)
        )
        /// The RTC timer programmed with `enableTimerWakeup` expired.
        public static let timer = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_TIMER.rawValue)
        )
        /// A touch pad (targets with a touch sensor).
        public static let touchpad = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_TOUCHPAD.rawValue)
        )
        /// The ultra-low-power co-processor program.
        public static let ulp = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_ULP.rawValue)
        )
        /// A GPIO enabled with `enableGpioWakeup`.
        public static let gpio = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_GPIO.rawValue)
        )
        /// Activity on UART0 (light sleep only).
        public static let uart0 = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_UART0.rawValue)
        )
        /// Activity on UART1 (light sleep only).
        public static let uart1 = WakeupCauses(
            rawValue: 1 << UInt32(ESP_SLEEP_WAKEUP_UART1.rawValue)
        )
    }

    /// A value retained across deep sleep (not across power-on reset or power
    /// loss). Used to carry small amounts of state — such as the sleep entry
    /// timestamp — through a deep-sleep cycle. Power-on reset yields 0.
    public static var retainedAcrossDeepSleep: Int64 {
        get { shim_rtc_retained_load() }
        set { shim_rtc_retained_store(newValue) }
    }

    /// Why the chip most recently woke from light or deep sleep.
    public static var wakeupCauses: WakeupCauses {
        WakeupCauses(rawValue: esp_sleep_get_wakeup_causes())
    }

    /// Wall-clock time in microseconds from `gettimeofday`.
    ///
    /// With `CONFIG_LIBC_TIME_SYSCALL_USE_RTC_HRT=y` and
    /// `CONFIG_RTC_CLK_SRC_INT_RC=y` the RTC timer keeps counting across
    /// deep sleep, so differences between two readings measure time spent
    /// asleep. Absolute values are not a calendar epoch on bare metal.
    public static var wallClockMicroseconds: Int64 {
        shim_wall_clock_microseconds()
    }

    /// Blocks until the console UART transmit FIFO is empty.
    ///
    /// Call before entering a sleep mode that powers down the console UART
    /// so the last log line is fully sent instead of truncated. Assumes the
    /// default console UART0 (`CONFIG_ESP_CONSOLE_UART_NUM=0`).
    public static func flushConsoleOutput() {
        _ = shim_uart_wait_tx_idle(0)
    }

    /// Programs the RTC timer to wake the chip after `milliseconds`.
    ///
    /// The source stays programmed for later sleeps until another wake-up
    /// source supersedes it; each `lightSleep()` / `enterDeepSleep()` reuses
    /// it. A delay of 0 is rejected.
    ///
    /// - Throws: `EspError` when ESP-IDF rejects the configuration.
    public static func enableTimerWakeup(afterMilliseconds milliseconds: UInt32) throws(EspError) {
        guard milliseconds > 0 else { throw EspError.invalidArg }
        let result = esp_sleep_enable_timer_wakeup(UInt64(milliseconds) * 1000)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Internal pull resistor selection for `enableGpioWakeup`.
    public enum GpioPull: Sendable {
        /// No internal pull resistor (pin must be biased externally).
        case none
        /// Enable the internal pull-up.
        case up
        /// Enable the internal pull-down.
        case down
    }

    /// - Parameters:
    ///   - pin: GPIO number (0...63).
    ///   - wakesWhenHigh: `true` wakes when the pin goes high, `false` when
    ///     it goes low (for example a BOOT button to ground).
    ///   - pull: Internal pull resistor applied to the pin. Defaults to
    ///     `.none` so callers must bias the pin externally (or pass
    ///     `.up`/`.down`); ESP-IDF does not enable pulls automatically and
    ///     an un-biased input may float and trigger spurious wake-ups.
    public static func enableGpioWakeup(
        pin: Int,
        wakesWhenHigh: Bool,
        pull: GpioPull = .none
    ) throws(EspError) {
        guard (0...63).contains(pin) else { throw EspError.invalidArg }
        var config = gpio_config_t()
        config.pin_bit_mask = UInt64(1) << UInt64(pin)
        config.mode = GPIO_MODE_INPUT
        config.pull_up_en = (pull == .up) ? GPIO_PULLUP_ENABLE : GPIO_PULLUP_DISABLE
        config.pull_down_en = (pull == .down) ? GPIO_PULLDOWN_ENABLE : GPIO_PULLDOWN_DISABLE
        config.intr_type = GPIO_INTR_DISABLE
        let gpioNumber = gpio_num_t(Int32(pin))
        var result = gpio_config(&config)
        guard result == EspError.ok.code else { throw EspError(code: result) }
        result = gpio_wakeup_enable(
            gpioNumber,
            wakesWhenHigh ? GPIO_INTR_HIGH_LEVEL : GPIO_INTR_LOW_LEVEL
        )
        guard result == EspError.ok.code else { throw EspError(code: result) }
        result = esp_sleep_enable_gpio_wakeup()
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// The current logic level of `pin` (`true` when high).
    ///
    /// Out-of-range pins read as low; ESP-IDF truncates the level query.
    public static func isGpioHigh(_ pin: Int) -> Bool {
        guard (0...63).contains(pin) else { return false }
        return gpio_get_level(gpio_num_t(Int32(pin))) != 0
    }

    /// Enables EXT1 deep-sleep wake-up: any of `pins` going high wakes the
    /// chip. Each pin also gets an internal pull-down so a floating pin
    /// cannot trigger a spurious wake-up while unconnected.
    ///
    /// - Parameter pins: Non-empty list of GPIO numbers valid for EXT1 on
    ///   the target (0...7 on ESP32-C6).
    /// - Throws: `EspError.invalidArg` for an empty list or out-of-range
    ///   pin, `EspError.notSupported` on targets without EXT1 wake-up (for
    ///   example ESP32-C3), or the ESP-IDF error when wake-up cannot be
    ///   configured.
    public static func enableExternalWakeup(pins: [Int]) throws(EspError) {
        // EXT1 wake-up on ESP32-C6 is limited to RTC GPIOs 0...7.
        guard !pins.isEmpty, pins.allSatisfy({ (0...7).contains($0) }) else {
            throw EspError.invalidArg
        }
        var mask: UInt64 = 0
        for pin in pins {
            mask |= UInt64(1) << UInt64(pin)
        }
        var result = shim_enable_ext1_wakeup_any_high(mask)
        guard result == EspError.ok.code else { throw EspError(code: result) }
        for pin in pins {
            result = gpio_pulldown_en(gpio_num_t(Int32(pin)))
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }
    }

    /// The EXT1 pin that woke the chip from deep sleep, or `nil` when no
    /// EXT1 wake-up was recorded.
    public static var externalWakeupPin: Int? {
        let mask = esp_sleep_get_ext1_wakeup_status()
        guard mask != 0 else { return nil }
        return mask.trailingZeroBitCount
    }

    /// Enters light sleep with the wake-up sources configured so far.
    ///
    /// Execution stops until a configured source fires (timer, GPIO, ...),
    /// then returns; `wakeupCauses` says which source fired. Memory,
    /// peripherals and timekeeping are preserved. Prefer
    /// `lightSleep(milliseconds:)` for a one-off timed sleep; this form is
    /// for loops that configure sources once with `enableTimerWakeup` /
    /// `enableGpioWakeup` and then sleep repeatedly.
    ///
    /// - Throws: `EspError` when light sleep is rejected (for example no
    ///   wake-up source is enabled).
    public static func lightSleep() throws(EspError) {
        let result = esp_light_sleep_start()
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Enters deep sleep with the wake-up sources configured so far.
    ///
    /// Flushes the console UART first, then never returns: the CPU and most
    /// RAM/peripherals power off and the chip reboots from the bootloader
    /// when a wake-up source fires. Anything that must survive the sleep
    /// (such as the sleep entry time) has to be persisted beforehand, for
    /// example in `retainedAcrossDeepSleep` (RTC memory) or NVS.
    public static func enterDeepSleep() -> Never {
        flushConsoleOutput()
        esp_deep_sleep_start()
    }
}
