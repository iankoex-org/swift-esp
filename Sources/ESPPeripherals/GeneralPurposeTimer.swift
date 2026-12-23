import ESPCore
import CESPGPTIMER

/// Counting direction of a general-purpose timer.
public enum TimerCountDirection: Sendable {
    /// Count up from the reload value.
    case up
    /// Count down toward zero.
    case down
}

/// Alarm configuration for a ``GeneralPurposeTimer``.
public struct TimerAlarm: Sendable, Equatable {
    /// Counter value at which the alarm fires.
    public var count: UInt64
    /// Counter value loaded when the alarm fires and auto-reload is enabled.
    public var reloadCount: UInt64
    /// Whether the hardware reloads the counter and keeps firing on each alarm.
    public var autoReload: Bool

    /// Creates an alarm configuration.
    ///
    /// - Parameters:
    ///   - count: Counter value at which the alarm fires.
    ///   - reloadCount: Counter value loaded on an auto-reload alarm.
    ///   - autoReload: Whether the alarm reloads automatically.
    public init(count: UInt64, reloadCount: UInt64 = 0, autoReload: Bool = false) {
        self.count = count
        self.reloadCount = reloadCount
        self.autoReload = autoReload
    }
}

/// Snapshot of one timer alarm event.
public struct TimerAlarmEvent: Sendable, Equatable {
    /// Counter value captured when the alarm fired.
    public let countValue: UInt64
    /// Alarm target value that fired.
    public let alarmValue: UInt64

    /// Creates an alarm event snapshot.
    ///
    /// - Parameters:
    ///   - countValue: Counter value captured at the alarm.
    ///   - alarmValue: Configured alarm target value.
    public init(countValue: UInt64, alarmValue: UInt64) {
        self.countValue = countValue
        self.alarmValue = alarmValue
    }
}

/// Shared dispatch state for a ``GeneralPurposeTimer``.
///
/// The timer, the dispatch task closure and the C alarm callback all reference
/// this box — never the timer itself — so dropping the last timer reference
/// without calling ``GeneralPurposeTimer/close()`` still lets `deinit` run
/// (no retain cycle) while the ISR callback keeps a valid target until the
/// timer is deleted. The queue is immutable and is deleted only from this
/// box's `deinit`, which runs after the timer has been deleted and the
/// dispatch task has been joined.
final class GPTimerDispatchState: @unchecked Sendable {
    let mutex = ESP.Mutex()
    /// Alarm event queue. Immutable: created before either reference is
    /// published and deleted only when this state is destroyed, after the
    /// owning timer and dispatch task have both released it.
    let queue: QueueHandle_t
    private var handler: ((TimerAlarmEvent) -> Void)?
    private var closed = false

    init(queue: QueueHandle_t) {
        self.queue = queue
    }

    deinit {
        shim_gptimer_queue_delete(queue)
    }

    var isClosed: Bool {
        mutex.lock()
        let value = closed
        mutex.unlock()
        return value
    }

    /// Marks the state closed (idempotently) and releases the handler.
    ///
    /// - Returns: `true` on the first call.
    func markClosed() -> Bool {
        mutex.lock()
        let first = !closed
        closed = true
        handler = nil
        mutex.unlock()
        return first
    }

    func setHandler(_ newHandler: ((TimerAlarmEvent) -> Void)?) {
        mutex.lock()
        if !closed {
            handler = newHandler
        }
        mutex.unlock()
    }

    func currentHandler() -> ((TimerAlarmEvent) -> Void)? {
        mutex.lock()
        let value = handler
        mutex.unlock()
        return value
    }

    /// Called from the timer ISR; enqueues the event without allocating.
    func enqueueFromISR(countValue: UInt64, alarmValue: UInt64) -> Bool {
        var event = shim_gptimer_alarm_event_t()
        event.count_value = countValue
        event.alarm_value = alarmValue
        return shim_gptimer_queue_send_from_isr(queue, &event)
    }

    /// Dispatch loop run on the SDK-owned task. Reads the immutable queue
    /// handle directly and snapshots the handler/closed flag under the lock
    /// each iteration; the current handler itself runs without any lock held.
    func runDispatchLoop() {
        while true {
            if isClosed { return }

            var event = shim_gptimer_alarm_event_t()
            let received = shim_gptimer_queue_receive(
                queue,
                &event,
                ESP.ticks(fromMilliseconds: 20)
            )
            if !received { continue }

            let handler = currentHandler()
            if isClosed { return }
            handler?(TimerAlarmEvent(countValue: event.count_value, alarmValue: event.alarm_value))
        }
    }
}

/// A general-purpose hardware timer (`gptimer`) with alarm callbacks.
///
/// `GeneralPurposeTimer` owns one timer handle and a small dispatch task. The
/// timer's ISR copies each alarm event into a queue; the dispatch task then
/// invokes the closure registered with ``onAlarm(_:)``:
///
/// ```swift
/// let timer = try GeneralPurposeTimer(resolutionHz: 1_000_000)
/// timer.onAlarm { event in
///     logger.info("alarm at \(event.countValue)")
/// }
/// try timer.setAlarm(TimerAlarm(count: 1_000_000, reloadCount: 0, autoReload: true))
/// try timer.enable()
/// try timer.start()
/// ```
///
/// Alarm closures run on the SDK dispatch task, never in an ISR, so they may
/// log, block briefly and call timer methods (including ``stop()`` and
/// ``setAlarm(_:)``). Keep them short: alarms that arrive while the queue is
/// full are dropped. Calling ``close()`` from an alarm closure is not
/// supported; close the timer from the owning task instead.
///
/// Methods are serialized by an internal lock. ``close()`` stops and deletes
/// the timer first (so no further ISR can fire), then joins the dispatch task
/// and releases the queue; `deinit` calls `close()` when needed. The dispatch
/// state is held by both the timer and its dispatch task — and never the other
/// way around — so dropping the last reference without `close()` still runs
/// `deinit` and releases the timer, task and queue.
public final class GeneralPurposeTimer {
    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private let state: GPTimerDispatchState
    private var handle: gptimer_handle_t?
    private var dispatchTask: ESP.Task?

    /// Creates a timer with the given counter resolution and direction.
    ///
    /// The timer starts in the disabled/stopped state. Register an alarm
    /// handler with ``onAlarm(_:)`` before enabling the timer.
    ///
    /// - Parameters:
    ///   - resolutionHz: Counter resolution in hertz (for example `1_000_000`
    ///     for 1 microsecond per tick).
    ///   - direction: Counting direction (default up).
    /// - Throws: `EspError.invalidArg` if `resolutionHz` is zero;
    ///   `EspError.noMem` if the alarm queue or dispatch task cannot be
    ///   allocated; or the ESP-IDF error from `gptimer_new_timer` /
    ///   callback registration.
    public init(resolutionHz: UInt32, direction: TimerCountDirection = .up) throws(EspError) {
        guard resolutionHz > 0 else {
            logger.error("Timer resolution must be positive")
            throw EspError.invalidArg
        }
        guard let newQueue = shim_gptimer_queue_create(16) else {
            logger.error("Failed to allocate timer alarm queue")
            throw EspError.noMem
        }
        let sharedState = GPTimerDispatchState(queue: newQueue)

        var timerConfig = gptimer_config_t()
        timerConfig.clk_src = GPTIMER_CLK_SRC_DEFAULT
        timerConfig.direction = direction == .up ? GPTIMER_COUNT_UP : GPTIMER_COUNT_DOWN
        timerConfig.resolution_hz = resolutionHz
        timerConfig.intr_priority = 0

        var newTimer: gptimer_handle_t?
        let createResult = gptimer_new_timer(&timerConfig, &newTimer)
        guard createResult == EspError.ok.code, let createdTimer = newTimer else {
            logger.error("Failed to create general-purpose timer (error \(createResult))")
            throw EspError(
                code: createResult == EspError.ok.code ? EspError.fail.code : createResult
            )
        }

        self.state = sharedState
        self.handle = createdTimer

        var callbacks = gptimer_event_callbacks_t()
        callbacks.on_alarm = generalPurposeTimerAlarmHandler
        // The ISR target is the shared state box, which is retained by this
        // timer and by the dispatch task for the timer's whole lifetime.
        let registerResult = gptimer_register_event_callbacks(
            createdTimer,
            &callbacks,
            Unmanaged.passUnretained(sharedState).toOpaque()
        )
        guard registerResult == EspError.ok.code else {
            _ = gptimer_del_timer(createdTimer)
            self.handle = nil
            logger.error("Failed to register timer alarm callback (error \(registerResult))")
            throw EspError(code: registerResult)
        }

        do {
            // The closure captures only the shared state box — not `self` —
            // so there is no Timer -> Task -> Box -> closure -> Timer cycle
            // and `deinit` (which calls `close()`) still runs when the last
            // external reference is dropped.
            let task = try ESP.Task(
                name: "gptimer",
                stackSize: 4096,
                priority: 5
            ) {
                sharedState.runDispatchLoop()
            }
            self.dispatchTask = task
        } catch {
            _ = gptimer_del_timer(createdTimer)
            self.handle = nil
            _ = sharedState.markClosed()
            logger.error("Failed to create timer dispatch task")
            throw error
        }
    }

    deinit {
        close()
    }

    /// Registers `handler` to receive alarm events.
    ///
    /// `handler` runs on the SDK dispatch task, never in an ISR. Re-registering
    /// replaces the previous closure; the closure is released by ``close()``.
    ///
    /// - Parameter handler: Closure invoked for each timer alarm.
    public func onAlarm(_ handler: @escaping (TimerAlarmEvent) -> Void) {
        state.setHandler(handler)
    }

    /// Configures the alarm target and reload behavior.
    ///
    /// May be called while the timer is disabled or running, including from an
    /// alarm closure.
    ///
    /// - Parameter alarm: Alarm target value and reload settings.
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_set_alarm_action`.
    public func setAlarm(_ alarm: TimerAlarm) throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        var config = gptimer_alarm_config_t()
        config.alarm_count = alarm.count
        config.reload_count = alarm.reloadCount
        config.flags.auto_reload_on_alarm = alarm.autoReload ? 1 : 0
        let result = gptimer_set_alarm_action(handle, &config)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Disables the alarm action so the timer no longer fires alarms.
    ///
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_set_alarm_action`.
    public func clearAlarm() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        let result = gptimer_set_alarm_action(handle, nil)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Enables the timer so it can start counting.
    ///
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_enable`.
    public func enable() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        let result = gptimer_enable(handle)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Disables the timer. Stop it first if it is running.
    ///
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_disable`.
    public func disable() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        let result = gptimer_disable(handle)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Starts the enabled timer counting.
    ///
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_start`.
    public func start() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        let result = gptimer_start(handle)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Stops the timer without disabling it.
    ///
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_stop`.
    public func stop() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        let result = gptimer_stop(handle)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Sets the raw counter value.
    ///
    /// - Parameter count: New counter value.
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_set_raw_count`.
    public func setCount(_ count: UInt64) throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        let result = gptimer_set_raw_count(handle, count)
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Reads the current raw counter value.
    ///
    /// - Returns: The captured counter value.
    /// - Throws: `EspError.invalidState` if the timer is closed; otherwise the
    ///   ESP-IDF error from `gptimer_get_raw_count`.
    public func count() throws(EspError) -> UInt64 {
        mutex.lock()
        defer { mutex.unlock() }
        guard !state.isClosed, let handle else { throw EspError.invalidState }
        var value: UInt64 = 0
        let result = gptimer_get_raw_count(handle, &value)
        guard result == EspError.ok.code else { throw EspError(code: result) }
        return value
    }

    /// Stops, disables and deletes the timer, then joins the dispatch task
    /// and releases the queue.
    ///
    /// Idempotent. Do not call from an alarm closure (it waits for the
    /// dispatch task to finish). After `close()`, all methods throw
    /// `EspError.invalidState`.
    public func close() {
        // Mark closed first so new method calls fail and the dispatch loop
        // exits. Only the first caller proceeds with teardown.
        guard state.markClosed() else { return }

        // Snapshot and clear the handle under the lock (methods hold the lock
        // across their driver calls), then stop/disable/delete the timer
        // *before* joining the dispatch task: once the timer is deleted no
        // ISR can enqueue to the queue, and the queue itself is deleted last,
        // from the shared state's `deinit`.
        mutex.lock()
        let handle = self.handle
        self.handle = nil
        mutex.unlock()

        if let handle {
            _ = gptimer_stop(handle)
            _ = gptimer_disable(handle)
            let deleteResult = gptimer_del_timer(handle)
            if deleteResult != EspError.ok.code {
                logger.warning("Failed to delete general-purpose timer (error \(deleteResult))")
            }
        }
        dispatchTask?.join()
        dispatchTask = nil
        // The shared state (and with it the queue) is released when this
        // object and the finished dispatch task both let go of it.
    }
}

/// C-compatible gptimer alarm callback. Runs in the timer ISR and forwards the
/// event data to the shared dispatch state's queue. The user context is the
/// ``GPTimerDispatchState`` box retained by the timer and its dispatch task,
/// so it stays valid for the timer's whole lifetime.
func generalPurposeTimerAlarmHandler(
    _ timer: gptimer_handle_t?,
    _ eventData: UnsafePointer<gptimer_alarm_event_data_t>?,
    _ userContext: UnsafeMutableRawPointer?
) -> Bool {
    guard let userContext, let eventData else { return false }
    let state = Unmanaged<GPTimerDispatchState>.fromOpaque(userContext).takeUnretainedValue()
    return state.enqueueFromISR(
        countValue: eventData.pointee.count_value,
        alarmValue: eventData.pointee.alarm_value
    )
}
