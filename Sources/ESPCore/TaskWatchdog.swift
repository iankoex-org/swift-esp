import CESPIDF
import CESPShims

extension ESP {
    /// A named user of the Task Watchdog Timer (TWDT).
    ///
    /// A user is a software component that feeds the watchdog independently of
    /// the task it runs in. Create it with ``TaskWatchdog/addUser(named:)``,
    /// call ``reset()`` periodically and call ``remove()`` (or release the
    /// object) when done. `deinit` removes a still-registered user.
    public final class TaskWatchdogUser {
        private var handle: esp_task_wdt_user_handle_t?
        // ESP-IDF stores the user-name pointer verbatim in its heap entry and
        // reads it later in timeout diagnostics, so the bytes must stay alive
        // for the whole user lifetime (freed only when this object deinits,
        // after the user has been removed).
        private let nameBytes: [CChar]

        fileprivate init(handle: esp_task_wdt_user_handle_t, nameBytes: [CChar]) {
            self.handle = handle
            self.nameBytes = nameBytes
        }

        deinit {
            if let handle {
                _ = esp_task_wdt_delete_user(handle)
                self.handle = nil
            }
        }

        /// Feeds the watchdog for this user.
        ///
        /// - Throws: `EspError` from `esp_task_wdt_reset_user` (for example
        ///   `EspError.invalidState` after ``remove()``).
        public func reset() throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let result = esp_task_wdt_reset_user(handle)
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Unregisters this user from the watchdog.
        ///
        /// Safe to call more than once.
        ///
        /// - Throws: `EspError` from `esp_task_wdt_delete_user`.
        public func remove() throws(EspError) {
            guard let handle else { return }
            let result = esp_task_wdt_delete_user(handle)
            guard result == EspError.ok.code else { throw EspError(code: result) }
            self.handle = nil
        }
    }

    /// Control and subscription API for ESP-IDF's Task Watchdog Timer.
    ///
    /// The TWDT resets the chip (or invokes the panic handler) when a
    /// subscribed task or user stops feeding it. In ESP-IDF the idle task is
    /// usually subscribed at startup; use ``addCurrentTask()`` and
    /// ``addUser(named:)`` to monitor application work.
    ///
    /// All functions are called from a task, never an ISR. Subscription
    /// handles belong to the task that created them.
    public enum TaskWatchdog {
        /// Configures and initializes the TWDT.
        ///
        /// Needed only when `CONFIG_ESP_TASK_WDT_INIT` is disabled; otherwise
        /// the TWDT is initialized automatically at startup.
        ///
        /// - Parameters:
        ///   - timeoutMilliseconds: Time without a feed before triggering.
        ///   - idleCoreMask: Bitmask of cores whose idle tasks are monitored
        ///     (`1 << core`).
        ///   - triggerPanic: Whether a timeout panics instead of resetting.
        /// - Throws: `EspError` from `esp_task_wdt_init`.
        public static func configure(
            timeoutMilliseconds: UInt32,
            idleCoreMask: UInt32,
            triggerPanic: Bool
        ) throws(EspError) {
            var config = esp_task_wdt_config_t()
            config.timeout_ms = timeoutMilliseconds
            config.idle_core_mask = idleCoreMask
            config.trigger_panic = triggerPanic
            let result = esp_task_wdt_init(&config)
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Deinitializes the TWDT.
        ///
        /// - Throws: `EspError` from `esp_task_wdt_deinit`.
        public static func deinitialize() throws(EspError) {
            let result = esp_task_wdt_deinit()
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Subscribes the calling task to the TWDT.
        ///
        /// - Throws: `EspError` from `esp_task_wdt_add`.
        public static func addCurrentTask() throws(EspError) {
            let result = esp_task_wdt_add(nil)
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Unsubscribes the calling task from the TWDT.
        ///
        /// - Throws: `EspError` from `esp_task_wdt_delete`.
        public static func removeCurrentTask() throws(EspError) {
            let result = esp_task_wdt_delete(nil)
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Feeds the watchdog on behalf of the calling task.
        ///
        /// - Throws: `EspError` from `esp_task_wdt_reset`.
        public static func resetCurrentTask() throws(EspError) {
            let result = esp_task_wdt_reset()
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Whether the calling task is currently subscribed to the TWDT.
        public static func currentTaskIsSubscribed() -> Bool {
            esp_task_wdt_status(nil) == EspError.ok.code
        }

        /// Registers a named user of the TWDT.
        ///
        /// - Parameter name: Display name used in timeout diagnostics.
        /// - Returns: A user handle that must be fed with `reset()`.
        /// - Throws: `EspError` from `esp_task_wdt_add_user`.
        public static func addUser(named name: String) throws(EspError) -> TaskWatchdogUser {
            let nameBytes = Array(name.utf8CString)
            var raw: esp_task_wdt_user_handle_t?
            let result = nameBytes.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_task_wdt_add_user(buffer.baseAddress, &raw)
            }
            guard result == EspError.ok.code, let raw else {
                throw EspError(
                    code: result == EspError.ok.code ? EspError.fail.code : result
                )
            }
            return TaskWatchdogUser(handle: raw, nameBytes: nameBytes)
        }
    }
}
