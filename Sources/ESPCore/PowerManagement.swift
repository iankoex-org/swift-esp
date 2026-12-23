import CESPIDF
import CESPShims

extension ESP {
    /// Frequencies and automatic light sleep for `configurePowerManagement`.
    ///
    /// Frequencies must be values supported on the target (on ESP32-C6:
    /// 10, 20, 40, 80, 120 or 160 MHz, with minimum not above maximum).
    /// Requires `CONFIG_PM_ENABLE=y`; automatic light sleep additionally
    /// requires `CONFIG_FREERTOS_USE_TICKLESS_IDLE=y`.
    public struct PowerManagementConfiguration: Sendable {
        /// CPU frequency (MHz) while a CPU-maximum lock is held.
        public let maximumFrequencyMegahertz: Int
        /// CPU frequency (MHz) when no lock is held.
        public let minimumFrequencyMegahertz: Int
        /// Whether the chip may enter light sleep when idle and unlocked.
        public let lightSleepEnabled: Bool

        public init(
            maximumFrequencyMegahertz: Int,
            minimumFrequencyMegahertz: Int,
            lightSleepEnabled: Bool
        ) {
            self.maximumFrequencyMegahertz = maximumFrequencyMegahertz
            self.minimumFrequencyMegahertz = minimumFrequencyMegahertz
            self.lightSleepEnabled = lightSleepEnabled
        }
    }

    /// Applies a power-management configuration (`esp_pm_configure`).
    ///
    /// - Throws: `EspError` when power management is not enabled in
    ///   sdkconfig, a frequency is unsupported, or ESP-IDF rejects the
    ///   configuration.
    public static func configurePowerManagement(
        _ configuration: PowerManagementConfiguration
    ) throws(EspError) {
        var config = esp_pm_config_t()
        config.max_freq_mhz = Int32(configuration.maximumFrequencyMegahertz)
        config.min_freq_mhz = Int32(configuration.minimumFrequencyMegahertz)
        config.light_sleep_enable = configuration.lightSleepEnabled
        let result = esp_pm_configure(&config)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// The currently applied power-management configuration, or `nil` when
    /// ESP-IDF cannot report one (power management not enabled).
    public static var powerManagementConfiguration: PowerManagementConfiguration? {
        var config = esp_pm_config_t()
        guard esp_pm_get_configuration(&config) == EspError.ok.code else { return nil }
        return PowerManagementConfiguration(
            maximumFrequencyMegahertz: Int(config.max_freq_mhz),
            minimumFrequencyMegahertz: Int(config.min_freq_mhz),
            lightSleepEnabled: config.light_sleep_enable
        )
    }

    /// Prints statistics for every created power-management lock to the
    /// console (`esp_pm_dump_locks` on stdout). Requires
    /// `CONFIG_PM_PROFILING=y` for the full table.
    public static func dumpPowerManagementLocks() {
        _ = shim_pm_dump_locks()
    }

    /// What a `PowerManagementLock` prevents while it is acquired.
    public enum PowerManagementLockKind: Sendable {
        /// Holds the CPU at the configured maximum frequency.
        case cpuFrequencyMaximum
        /// Holds the APB bus at its maximum frequency.
        case apbFrequencyMaximum
        /// Prevents automatic light sleep.
        case noLightSleep

        /// The ESP-IDF lock type for this kind.
        var cType: esp_pm_lock_type_t {
            switch self {
            case .cpuFrequencyMaximum: return ESP_PM_CPU_FREQ_MAX
            case .apbFrequencyMaximum: return ESP_PM_APB_FREQ_MAX
            case .noLightSleep: return ESP_PM_NO_LIGHT_SLEEP
            }
        }
    }

    /// A power-management lock (`esp_pm_lock`).
    ///
    /// Acquiring a lock raises the floor (or blocks light sleep) until it
    /// is released; locks nest by acquire count. The lock must stay alive
    /// while held: `deinit` releases any outstanding acquisitions and
    /// deletes the lock.
    public final class PowerManagementLock {
        private var handle: esp_pm_lock_handle_t?
        // Stable, heap-owned C string for the lock name. esp_pm_lock_create
        // stores the pointer without copying, so the buffer must outlive the
        // create call and the lock's lifetime. Freed in deinit.
        private let nameStorage: UnsafeMutablePointer<CChar>
        private var acquisitions = 0

        /// Creates (but does not acquire) a lock.
        ///
        /// - Parameters:
        ///   - kind: What holding the lock prevents.
        ///   - name: Short name shown by `dumpPowerManagementLocks()`. It is
        ///     copied into storage owned by the lock.
        /// - Throws: `EspError` when ESP-IDF cannot allocate the lock.
        public init(kind: PowerManagementLockKind, name: String) throws(EspError) {
            self.handle = nil
            let utf8 = Array(name.utf8CString)
            let storage = UnsafeMutablePointer<CChar>.allocate(capacity: utf8.count)
            utf8.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    storage.initialize(from: base, count: utf8.count)
                }
            }
            self.nameStorage = storage
            var created: esp_pm_lock_handle_t?
            let result = esp_pm_lock_create(kind.cType, 0, storage, &created)
            guard result == EspError.ok.code, let created else {
                storage.deallocate()
                throw EspError(
                    code: result == EspError.ok.code ? EspError.fail.code : result
                )
            }
            self.handle = created
        }

        deinit {
            if let handle {
                while acquisitions > 0 {
                    _ = esp_pm_lock_release(handle)
                    acquisitions -= 1
                }
                _ = esp_pm_lock_delete(handle)
                self.handle = nil
            }
            nameStorage.deallocate()
        }

        /// Acquires the lock once; pair every acquire with a `release()`.
        ///
        /// - Throws: `EspError` if the lock was deleted or ESP-IDF rejects
        ///   the acquire.
        public func acquire() throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let result = esp_pm_lock_acquire(handle)
            guard result == EspError.ok.code else { throw EspError(code: result) }
            acquisitions += 1
        }

        /// Releases one acquisition.
        ///
        /// - Throws: `EspError` if the lock was deleted, was not acquired,
        ///   or ESP-IDF rejects the release.
        public func release() throws(EspError) {
            guard let handle, acquisitions > 0 else { throw EspError.invalidState }
            let result = esp_pm_lock_release(handle)
            guard result == EspError.ok.code else { throw EspError(code: result) }
            acquisitions -= 1
        }
    }
}
