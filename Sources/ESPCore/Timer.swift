import CESPIDF
import CESPShims

/// C callback trampoline for `esp_timer`. The timer argument is the owning
/// `ESP.Timer` passed with `Unmanaged.passUnretained`.
private func espTimerTrampoline(_ argument: UnsafeMutableRawPointer?) {
    guard let argument else { return }
    let timer = Unmanaged<ESP.Timer>.fromOpaque(argument).takeUnretainedValue()
    timer.fire()
}

extension ESP {
    /// Microseconds elapsed since boot, from the high-resolution timer.
    public static var microsecondsSinceBoot: UInt64 {
        let value = esp_timer_get_time()
        return value > 0 ? UInt64(value) : 0
    }

    /// Prints debugging information about all active timers to the console.
    ///
    /// The detailed columns depend on `CONFIG_ESP_TIMER_PROFILING`.
    public static func dumpTimers() {
        _ = shim_esp_timer_dump()
    }

    /// Enters light sleep for `milliseconds`, waking on the timer.
    ///
    /// Timekeeping continues during light sleep, so `microsecondsSinceBoot`
    /// and timers advance across the sleep interval. Only the calling task is
    /// suspended; other tasks and interrupts may wake the chip early.
    ///
    /// - Parameter milliseconds: Wake-up delay in milliseconds (0 is rejected
    ///   by ESP-IDF).
    /// - Throws: `EspError` when the wake-up source cannot be configured or
    ///   light sleep is rejected.
    public static func lightSleep(milliseconds: UInt32) throws(EspError) {
        let enableResult = esp_sleep_enable_timer_wakeup(UInt64(milliseconds) * 1000)
        guard enableResult == EspError.ok.code else {
            throw EspError(code: enableResult)
        }
        let sleepResult = esp_light_sleep_start()
        guard sleepResult == EspError.ok.code else {
            throw EspError(code: sleepResult)
        }
    }

    /// A high-resolution ESP-IDF timer (`esp_timer`).
    ///
    /// A timer runs a closure either once or periodically. Callbacks are
    /// dispatched from the ESP-IDF `esp_timer` task, never from an ISR, so they
    /// may call `stop()`, `restart...` and log; keep them short.
    ///
    /// The timer must stay alive while it is started: keep a reference until
    /// `stop()` or `delete()` completes. `deinit` stops (blocking until an
    /// in-flight callback returns) and deletes the timer.
    ///
    /// ```swift
    /// let timer = try ESP.Timer(name: "heartbeat")
    /// try timer.startPeriodic(periodMilliseconds: 500) {
    ///     logger.info("tick")
    /// }
    /// ```
    public final class Timer {
        private var handle: esp_timer_handle_t?
        private let nameBytes: [CChar]
        private let mutex = ESP.Mutex()
        private var handler: (() -> Void)?

        /// Creates a stopped timer.
        ///
        /// - Parameter name: Name shown by `ESP.dumpTimers()`. Keep it short;
        ///   the timer object retains the name bytes for its lifetime and
        ///   passes their pointer to ESP-IDF (which stores the pointer
        ///   without copying).
        /// - Throws: `EspError` when ESP-IDF cannot allocate the timer.
        public init(name: String = "timer") throws(EspError) {
            self.handle = nil
            self.nameBytes = Array(name.utf8CString)
            var args = esp_timer_create_args_t()
            args.callback = espTimerTrampoline
            args.arg = Unmanaged.passUnretained(self).toOpaque()
            args.dispatch_method = ESP_TIMER_TASK
            args.skip_unhandled_events = false
            var created: esp_timer_handle_t?
            let result = nameBytes.withUnsafeBufferPointer { buffer -> esp_err_t in
                args.name = buffer.baseAddress
                return esp_timer_create(&args, &created)
            }
            guard result == EspError.ok.code, let created else {
                throw EspError(
                    code: result == EspError.ok.code ? EspError.fail.code : result
                )
            }
            self.handle = created
        }

        deinit {
            if let handle {
                // Best-effort cleanup: deinit cannot throw, so the results
                // are deliberately ignored here. If a callback is still
                // running past the blocking wait, stop/delete fail and the
                // C timer leaks; callers that need certainty should stop
                // and delete() explicitly before releasing the timer.
                _ = esp_timer_stop_blocking(handle, shim_ms_to_ticks(1000))
                _ = esp_timer_delete(handle)
                self.handle = nil
            }
        }

        /// Runs `handler` once after `milliseconds`.
        ///
        /// Replaces any previously stored handler.
        ///
        /// - Throws: `EspError` if the timer was deleted or ESP-IDF rejects
        ///   the start request.
        public func startOnce(
            afterMilliseconds milliseconds: UInt32,
            handler: @escaping () -> Void
        ) throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let previousHandler = mutex.withLock { self.handler }
            setHandler(handler)
            let result = esp_timer_start_once(handle, UInt64(milliseconds) * 1000)
            guard result == EspError.ok.code else {
                setHandler(previousHandler)
                throw EspError(code: result)
            }
        }

        /// Runs `handler` periodically every `periodMilliseconds`, starting one
        /// period from now.
        ///
        /// - Throws: `EspError` if the timer was deleted or ESP-IDF rejects
        ///   the start request.
        public func startPeriodic(
            periodMilliseconds: UInt32,
            handler: @escaping () -> Void
        ) throws(EspError) {
            try startPeriodic(
                periodMilliseconds: periodMilliseconds,
                firstFireAfterMilliseconds: periodMilliseconds,
                handler: handler
            )
        }

        /// Runs `handler` periodically every `periodMilliseconds`, with the
        /// first callback `firstFireAfterMilliseconds` from now.
        ///
        /// - Throws: `EspError` if the timer was deleted or ESP-IDF rejects
        ///   the start request.
        public func startPeriodic(
            periodMilliseconds: UInt32,
            firstFireAfterMilliseconds: UInt32,
            handler: @escaping () -> Void
        ) throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let previousHandler = mutex.withLock { self.handler }
            setHandler(handler)
            let first = ESP.microsecondsSinceBoot
                + UInt64(firstFireAfterMilliseconds) * 1000
            let result = esp_timer_start_periodic_at(
                handle,
                UInt64(periodMilliseconds) * 1000,
                first
            )
            guard result == EspError.ok.code else {
                setHandler(previousHandler)
                throw EspError(code: result)
            }
        }

        /// Restarts a one-shot timer to fire after `milliseconds`.
        ///
        /// - Throws: `EspError` if the timer was deleted or ESP-IDF rejects
        ///   the restart request.
        public func restartOnce(
            afterMilliseconds milliseconds: UInt32,
            handler: (() -> Void)? = nil
        ) throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let previousHandler = mutex.withLock { self.handler }
            if let handler {
                setHandler(handler)
            }
            let result = esp_timer_restart(handle, UInt64(milliseconds) * 1000)
            guard result == EspError.ok.code else {
                if handler != nil {
                    setHandler(previousHandler)
                }
                throw EspError(code: result)
            }
        }

        /// Restarts a periodic timer with a new period, starting one period
        /// from now.
        ///
        /// - Parameters:
        ///   - periodMilliseconds: New period in milliseconds.
        ///   - handler: Optional replacement callback; pass `nil` to keep the
        ///     existing handler.
        /// - Throws: `EspError` if the timer was deleted or ESP-IDF rejects
        ///   the restart request.
        public func restartPeriodic(
            periodMilliseconds: UInt32,
            handler: (() -> Void)? = nil
        ) throws(EspError) {
            try restartPeriodic(
                periodMilliseconds: periodMilliseconds,
                firstFireAfterMilliseconds: periodMilliseconds,
                handler: handler
            )
        }

        /// Restarts a periodic timer with a new period and first callback time.
        ///
        /// - Parameters:
        ///   - periodMilliseconds: New period in milliseconds.
        ///   - firstFireAfterMilliseconds: Delay from now until the first
        ///     callback.
        ///   - handler: Optional replacement callback; pass `nil` to keep the
        ///     existing handler.
        /// - Throws: `EspError` if the timer was deleted or ESP-IDF rejects
        ///   the restart request.
        public func restartPeriodic(
            periodMilliseconds: UInt32,
            firstFireAfterMilliseconds: UInt32,
            handler: (() -> Void)? = nil
        ) throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let previousHandler = mutex.withLock { self.handler }
            if let handler {
                setHandler(handler)
            }
            let first = ESP.microsecondsSinceBoot
                + UInt64(firstFireAfterMilliseconds) * 1000
            let result = esp_timer_restart_at(
                handle,
                UInt64(periodMilliseconds) * 1000,
                first
            )
            guard result == EspError.ok.code else {
                if handler != nil {
                    setHandler(previousHandler)
                }
                throw EspError(code: result)
            }
        }

        /// Stops the timer.
        ///
        /// - Throws: `EspError.invalidState` when the timer is not running or
        ///   was deleted; otherwise an `EspError` from ESP-IDF.
        public func stop() throws(EspError) {
            guard let handle else { throw EspError.invalidState }
            let result = esp_timer_stop(handle)
            guard result == EspError.ok.code else { throw EspError(code: result) }
        }

        /// Stops, deletes and invalidates the timer.
        ///
        /// Safe to call more than once. After a successful `delete()`,
        /// start/restart/stop throw `EspError.invalidState` and the callback
        /// handler is released. If stopping or deleting fails (for example a
        /// callback still running past the blocking wait), `delete()` throws
        /// and the handle and handler are retained so the caller can retry;
        /// the timer is not reported deleted until `esp_timer_delete`
        /// succeeds.
        ///
        /// - Throws: `EspError` from `esp_timer_stop_blocking` or
        ///   `esp_timer_delete` if ESP-IDF fails to delete the timer.
        public func delete() throws(EspError) {
            guard let handle else { return }
            let stopResult = esp_timer_stop_blocking(handle, shim_ms_to_ticks(1000))
            guard stopResult == EspError.ok.code else {
                throw EspError(code: stopResult)
            }
            let result = esp_timer_delete(handle)
            guard result == EspError.ok.code else {
                throw EspError(code: result)
            }
            self.handle = nil
            setHandler(nil)
        }

        /// Whether the timer is currently armed.
        public var isActive: Bool {
            guard let handle else { return false }
            return esp_timer_is_active(handle)
        }

        private func setHandler(_ handler: (() -> Void)?) {
            mutex.withLock {
                self.handler = handler
            }
        }

        fileprivate func fire() {
            let callback: (() -> Void)? = mutex.withLock { handler }
            callback?()
        }
    }
}
