import ESPCore
import CESPLEDC

/// One of the LEDC (LED PWM controller) output channels.
///
/// ESP32-C6 has six low-speed LEDC channels. A channel can drive one GPIO with
/// a PWM signal whose frequency and resolution are shared by every channel
/// attached to the same LEDC timer.
public enum PWMChannel: Int, Sendable, CaseIterable {
    /// LEDC channel 0.
    case channel0 = 0
    /// LEDC channel 1.
    case channel1 = 1
    /// LEDC channel 2.
    case channel2 = 2
    /// LEDC channel 3.
    case channel3 = 3
    /// LEDC channel 4.
    case channel4 = 4
    /// LEDC channel 5.
    case channel5 = 5

    var raw: ledc_channel_t {
        switch self {
            case .channel0: return LEDC_CHANNEL_0
            case .channel1: return LEDC_CHANNEL_1
            case .channel2: return LEDC_CHANNEL_2
            case .channel3: return LEDC_CHANNEL_3
            case .channel4: return LEDC_CHANNEL_4
            case .channel5: return LEDC_CHANNEL_5
        }
    }
}

/// PWM duty resolution in bits (1...13 on ESP32-C6).
///
/// Higher resolutions give finer duty control at the cost of a lower maximum
/// PWM frequency for a given timer clock.
public struct PWMResolution: Sendable, Equatable {
    /// Number of duty bits, from 1 to 13.
    public let bits: UInt32

    /// Creates a duty resolution with `bits` bits.
    ///
    /// - Parameter bits: Number of duty bits, from 1 to 13.
    public init(bits: UInt32) {
        self.bits = bits
    }

    /// The maximum duty value for this resolution (`(1 << bits) - 1`).
    public var maximumDuty: UInt32 {
        guard bits > 0, bits < 32 else { return 0 }
        return (UInt32(1) << bits) - 1
    }

    /// 13-bit duty resolution (8191 maximum duty), the resolution used by the
    /// upstream LEDC examples.
    public static let bits13 = PWMResolution(bits: 13)
}

/// An LEDC PWM output connected to one GPIO.
///
/// `PWMLED` configures an LEDC timer (shared by channels with the same
/// frequency and resolution), configures one output channel on `gpio`, and
/// provides immediate duty updates as well as hardware-timed fades:
///
/// ```swift
/// let pwm = try PWMLED(channel: .channel0, gpio: 2, frequency: 4_000)
/// try pwm.setDuty(4096)                 // 50% of 8192 steps
/// try pwm.setBrightness(0.5)            // same, with a 0...1 fraction
/// try pwm.fade(toDuty: 0, milliseconds: 3_000)
/// pwm.stop()
/// ```
///
/// Initialization configures the channel with duty 0; a busy channel or
/// invalid frequency is reported as `EspError.invalidState`/`invalidArg`
/// (`PeripheralError.invalidPin` for a negative pin).
///
/// Driver calls from ``setDuty(_:)``, ``setBrightness(_:)``, the fade methods
/// and ``stop()`` are serialized by an internal mutex, so they may be called
/// from different tasks. ``stop()`` wakes a task blocked in
/// ``waitForFade(timeoutMilliseconds:)``, which then throws
/// `PeripheralError.stopped`. Call `stop()` to turn the output off and release
/// the channel and timer slot; `deinit` calls `stop()` when needed.
///
/// Signature note: throwing methods use plain `throws` rather than
/// `throws(EspError)` because they also throw the domain error
/// `PeripheralError.stopped` (and `invalidPin` from `init`); driver failures
/// are `EspError` values as documented per method.
public final class PWMLED {
    private let logger = Logger(label: "ESPPeripherals")
    private let channel: PWMChannel
    private let gpio: Int
    private let frequency: UInt32
    private let resolution: PWMResolution
    private let timerIndex: Int32
    private let mutex = ESP.Mutex()
    /// Immutable fade-completion box shared with the LEDC fade ISR. Created
    /// once in `init` and deleted only from the box's `deinit` (which runs
    /// after `stop()` has unregistered the callback), so a blocked
    /// `waitForFade` and the ISR never touch a freed semaphore.
    private let fadeBox: PWMFadeBox
    private var fadeServiceHeld = false
    private var fadeConfigured = false
    private var stopped = false

    /// Creates a PWM output on `gpio`.
    ///
    /// Reuses an existing LEDC timer configured with the same `frequency` and
    /// `resolution`, or configures a free low-speed timer when none matches.
    ///
    /// - Parameters:
    ///   - channel: LEDC channel to use.
    ///   - gpio: GPIO number driven by the channel (must be non-negative).
    ///   - frequency: PWM frequency in hertz.
    ///   - resolution: Duty resolution in bits (default 13 bits).
    ///   - inverted: When true, the output waveform is inverted.
    /// - Throws: `PeripheralError.invalidPin` if `gpio` is negative;
    ///   `EspError.invalidArg` if `resolution` is outside 1...13;
    ///   `EspError.invalidState` if the channel is already in use or no LEDC
    ///   timer is free; or the ESP-IDF error from timer/channel configuration.
    public init(
        channel: PWMChannel,
        gpio: Int,
        frequency: UInt32,
        resolution: PWMResolution = .bits13,
        inverted: Bool = false
    ) throws {
        guard gpio >= 0, let rawPin = Int32(exactly: gpio) else {
            logger.error("Invalid GPIO \(gpio) for PWM output")
            throw PeripheralError.invalidPin(gpio)
        }
        guard resolution.bits >= 1, resolution.bits <= 13, frequency > 0 else {
            logger.error("Invalid PWM configuration (frequency \(frequency) Hz, \(resolution.bits) bits)")
            throw EspError.invalidArg
        }

        guard let newFadeSemaphore = shim_ledc_fade_semaphore_create() else {
            logger.error("Failed to allocate PWM fade semaphore")
            throw EspError.noMem
        }
        let fadeBox = PWMFadeBox(semaphore: newFadeSemaphore)

        let acquiredTimer: Int32
        do {
            acquiredTimer = try LEDCTimerPool.shared.acquire(
                channel: channel,
                frequency: frequency,
                resolutionBits: resolution.bits
            )
        } catch {
            throw error
        }

        var channelConfig = ledc_channel_config_t()
        channelConfig.gpio_num = rawPin
        channelConfig.speed_mode = LEDC_LOW_SPEED_MODE
        channelConfig.channel = channel.raw
        channelConfig.timer_sel = ledc_timer_t(rawValue: UInt32(acquiredTimer))
        channelConfig.duty = 0
        channelConfig.hpoint = 0
        channelConfig.flags.output_invert = inverted ? 1 : 0

        let channelResult = ledc_channel_config(&channelConfig)
        guard channelResult == EspError.ok.code else {
            // Release both the timer reference and the channel slot acquired
            // by `LEDCTimerPool.acquire`; releasing only the timer would leak
            // the channel as forever in-use.
            LEDCTimerPool.shared.releaseChannel(channel, timerIndex: acquiredTimer)
            logger.error("Failed to configure LEDC channel \(channel.rawValue) on GPIO \(gpio) (error \(channelResult))")
            throw EspError(code: channelResult)
        }

        self.channel = channel
        self.gpio = gpio
        self.frequency = frequency
        self.resolution = resolution
        self.timerIndex = acquiredTimer
        self.fadeBox = fadeBox
    }

    deinit {
        stop()
    }

    /// The maximum duty value for this channel's resolution.
    public var maximumDuty: UInt32 {
        resolution.maximumDuty
    }

    /// The channel's PWM frequency in hertz.
    public var pwmFrequency: UInt32 {
        frequency
    }

    /// Sets the duty immediately and applies it to the output.
    ///
    /// - Parameter duty: Duty value from `0` through ``maximumDuty``.
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.invalidArg` if `duty` is out of range; or the ESP-IDF error
    ///   from the LEDC driver.
    public func setDuty(_ duty: UInt32) throws {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped else {
            logger.error("PWM output has been stopped")
            throw PeripheralError.stopped
        }
        guard duty <= resolution.maximumDuty else {
            logger.error("PWM duty \(duty) exceeds maximum \(resolution.maximumDuty)")
            throw EspError.invalidArg
        }
        let dutyResult = ledc_set_duty(LEDC_LOW_SPEED_MODE, channel.raw, duty)
        guard dutyResult == EspError.ok.code else {
            logger.error("Failed to set LEDC duty (error \(dutyResult))")
            throw EspError(code: dutyResult)
        }
        let updateResult = ledc_update_duty(LEDC_LOW_SPEED_MODE, channel.raw)
        guard updateResult == EspError.ok.code else {
            logger.error("Failed to update LEDC duty (error \(updateResult))")
            throw EspError(code: updateResult)
        }
    }

    /// Sets the duty from a brightness fraction between `0` and `1`.
    ///
    /// - Parameter fraction: Brightness from `0` (off) through `1` (full
    ///   scale); values outside this range are rejected.
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.invalidArg` if `fraction` is outside `0...1`; or the
    ///   ESP-IDF error from the LEDC driver.
    public func setBrightness(_ fraction: Double) throws {
        guard fraction >= 0, fraction <= 1 else {
            logger.error("PWM brightness \(fraction) is outside 0...1")
            throw EspError.invalidArg
        }
        let scaled = fraction * Double(resolution.maximumDuty + 1) + 0.5
        var duty = UInt32(scaled)
        if duty > resolution.maximumDuty {
            duty = resolution.maximumDuty
        }
        try setDuty(duty)
    }

    /// Starts a hardware-timed fade to `duty` and returns immediately.
    ///
    /// Use ``waitForFade(timeoutMilliseconds:)`` to wait for completion. The
    /// fade service is installed on first use and released by ``stop()`` when
    /// no other `PWMLED` uses it.
    ///
    /// - Parameters:
    ///   - duty: Target duty from `0` through ``maximumDuty``.
    ///   - milliseconds: Fade duration in milliseconds (must be positive and
    ///     at most `2_147_483_647`, the LEDC driver's signed 32-bit limit).
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.invalidArg` for an out-of-range duty or duration; or
    ///   the ESP-IDF error from the LEDC fade driver.
    public func startFade(toDuty duty: UInt32, milliseconds: UInt32) throws {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped else {
            logger.error("PWM output has been stopped")
            throw PeripheralError.stopped
        }
        guard duty <= resolution.maximumDuty,
              milliseconds > 0,
              milliseconds <= UInt32(Int32.max) else {
            logger.error("Invalid PWM fade target \(duty) over \(milliseconds) ms")
            throw EspError.invalidArg
        }
        if !fadeServiceHeld {
            do {
                try LEDCFadeService.shared.acquire()
            } catch {
                throw error
            }
            fadeServiceHeld = true
        }
        if !fadeConfigured {
            var callbacks = ledc_cbs_t()
            callbacks.fade_cb = pwmLedFadeCallback
            // The ISR user context is the immutable fade box (retained by
            // this object), never `self`: the ISR only gives the box's
            // semaphore and cannot race `stop()` nil-ing a stored property.
            let registerResult = ledc_cb_register(
                LEDC_LOW_SPEED_MODE,
                channel.raw,
                &callbacks,
                Unmanaged.passUnretained(fadeBox).toOpaque()
            )
            guard registerResult == EspError.ok.code else {
                logger.error("Failed to register LEDC fade callback (error \(registerResult))")
                throw EspError(code: registerResult)
            }
            fadeConfigured = true
        }
        fadeBox.drain()
        let setResult = ledc_set_fade_with_time(
            LEDC_LOW_SPEED_MODE,
            channel.raw,
            duty,
            Int32(milliseconds)
        )
        guard setResult == EspError.ok.code else {
            logger.error("Failed to configure LEDC fade (error \(setResult))")
            throw EspError(code: setResult)
        }
        let startResult = ledc_fade_start(LEDC_LOW_SPEED_MODE, channel.raw, LEDC_FADE_NO_WAIT)
        guard startResult == EspError.ok.code else {
            logger.error("Failed to start LEDC fade (error \(startResult))")
            throw EspError(code: startResult)
        }
    }

    /// Starts a hardware-timed fade to a brightness fraction and returns
    /// immediately.
    ///
    /// - Parameters:
    ///   - fraction: Target brightness from `0` through `1`.
    ///   - milliseconds: Fade duration in milliseconds (must be positive).
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.invalidArg` for an invalid fraction or zero duration; or
    ///   the ESP-IDF error from the LEDC fade driver.
    public func startFade(toBrightness fraction: Double, milliseconds: UInt32) throws {
        guard fraction >= 0, fraction <= 1 else {
            logger.error("PWM fade brightness \(fraction) is outside 0...1")
            throw EspError.invalidArg
        }
        let scaled = fraction * Double(resolution.maximumDuty + 1) + 0.5
        var duty = UInt32(scaled)
        if duty > resolution.maximumDuty {
            duty = resolution.maximumDuty
        }
        try startFade(toDuty: duty, milliseconds: milliseconds)
    }

    /// Blocks until a fade started with ``startFade(toDuty:milliseconds:)``
    /// completes.
    ///
    /// - Parameter timeoutMilliseconds: Maximum time to wait, in milliseconds.
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.timeout` if the fade did not complete in time; or the
    ///   ESP-IDF error from the LEDC fade service.
    public func waitForFade(timeoutMilliseconds: UInt32) throws {
        var remaining = timeoutMilliseconds
        while true {
            mutex.lock()
            let isStopped = stopped
            let configured = fadeConfigured
            mutex.unlock()
            guard !isStopped else {
                logger.error("PWM output has been stopped")
                throw PeripheralError.stopped
            }
            guard configured else {
                logger.error("PWM fade was not started")
                throw EspError.invalidState
            }
            let slice = remaining < 100 ? remaining : 100
            let signalled = fadeBox.take(ticks: ESP.ticks(fromMilliseconds: slice))
            // `stop()` gives the semaphore to wake waiters; re-check the
            // stopped flag after every wake so a wake-up caused by `stop()`
            // is reported as stopped, never mistaken for fade completion.
            mutex.lock()
            let stoppedNow = stopped
            mutex.unlock()
            if stoppedNow {
                logger.error("PWM output has been stopped")
                throw PeripheralError.stopped
            }
            if signalled { return }
            if slice == 0 || remaining <= slice {
                logger.error("Timed out waiting for LEDC fade to finish")
                throw EspError.timeout
            }
            remaining -= slice
        }
    }

    /// Starts a fade and blocks until it completes.
    ///
    /// - Parameters:
    ///   - duty: Target duty from `0` through ``maximumDuty``.
    ///   - milliseconds: Fade duration in milliseconds (must be positive).
    /// - Throws: Errors from ``startFade(toDuty:milliseconds:)`` and
    ///   ``waitForFade(timeoutMilliseconds:)``.
    public func fade(toDuty duty: UInt32, milliseconds: UInt32) throws {
        try startFade(toDuty: duty, milliseconds: milliseconds)
        let timeout = milliseconds < UInt32.max - 1000 ? milliseconds + 1000 : UInt32.max
        try waitForFade(timeoutMilliseconds: timeout)
    }

    /// Turns the output off, releases the LEDC channel and timer slot, and
    /// unregisters the fade callback.
    ///
    /// Safe to call more than once. After `stop()`, duty and fade methods
    /// throw `PeripheralError.stopped`.
    public func stop() {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        let heldFadeService = fadeServiceHeld
        fadeServiceHeld = false
        let wasConfigured = fadeConfigured
        fadeConfigured = false
        mutex.unlock()

        let stopResult = ledc_stop(LEDC_LOW_SPEED_MODE, channel.raw, 0)
        if stopResult != EspError.ok.code {
            logger.warning("Failed to stop LEDC channel (error \(stopResult))")
        }
        if wasConfigured {
            var callbacks = ledc_cbs_t()
            callbacks.fade_cb = nil
            let unregisterResult = ledc_cb_register(
                LEDC_LOW_SPEED_MODE,
                channel.raw,
                &callbacks,
                nil
            )
            if unregisterResult != EspError.ok.code {
                logger.warning("Failed to unregister LEDC fade callback (error \(unregisterResult))")
            }
        }
        // Wake any task blocked in `waitForFade` so it can re-check the
        // stopped flag and throw. The semaphore itself is owned by the
        // immutable fade box and is deleted only from the box's `deinit`
        // (after this object's `deinit` has called `stop()` and unregistered
        // the callback) — never while a waiter or the ISR can still use it.
        fadeBox.giveFromTask()
        if heldFadeService {
            LEDCFadeService.shared.release()
        }
        LEDCTimerPool.shared.releaseChannel(channel, timerIndex: timerIndex)
    }
}

/// Immutable fade-completion semaphore owned by one ``PWMLED``.
///
/// Created once in `PWMLED.init` and deleted only in this box's `deinit`.
/// `PWMLED.stop()` unregisters the ISR callback and gives the semaphore to
/// wake waiters, but never deletes it; deletion happens after the owning
/// object is gone, when no waiter or ISR can reference it.
final class PWMFadeBox: @unchecked Sendable {
    let semaphore: OpaquePointer

    init(semaphore: OpaquePointer) {
        self.semaphore = semaphore
    }

    deinit {
        shim_ledc_fade_semaphore_delete(semaphore)
    }

    /// Gives the semaphore from the LEDC fade ISR.
    func giveFromISR() -> Bool {
        shim_ledc_fade_semaphore_give_from_isr(semaphore)
    }

    /// Gives the semaphore from task context (used by `PWMLED.stop()`).
    @discardableResult
    func giveFromTask() -> Bool {
        shim_ledc_fade_semaphore_give(semaphore)
    }

    /// Waits up to `ticks` FreeRTOS ticks for the semaphore.
    func take(ticks: UInt32) -> Bool {
        shim_ledc_fade_semaphore_take(semaphore, ticks)
    }

    /// Clears any pending completion token without blocking.
    func drain() {
        while shim_ledc_fade_semaphore_take(semaphore, 0) {}
    }
}

/// C-compatible LEDC fade-end callback. Runs in the LEDC ISR and only gives
/// the owning channel's fade semaphore. The user context is the immutable
/// ``PWMFadeBox`` retained by the owning `PWMLED`.
func pwmLedFadeCallback(
    _ param: UnsafePointer<ledc_cb_param_t>?,
    _ userArgument: UnsafeMutableRawPointer?
) -> Bool {
    guard let param, let userArgument else { return false }
    if param.pointee.event.rawValue != LEDC_FADE_END_EVT.rawValue {
        return false
    }
    let box = Unmanaged<PWMFadeBox>.fromOpaque(userArgument).takeUnretainedValue()
    return box.giveFromISR()
}

/// Shared LEDC timer and channel bookkeeping.
///
/// LEDC timers are configured once per (frequency, resolution) pair and shared
/// by every channel with the same timing parameters. The low-speed clock
/// source is selected automatically by ESP-IDF.
final class LEDCTimerPool: @unchecked Sendable {
    static let shared = LEDCTimerPool()

    private struct TimerSlot {
        var configured = false
        var frequency: UInt32 = 0
        var resolutionBits: UInt32 = 0
        var references: Int = 0
    }

    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private var timers = [TimerSlot](repeating: TimerSlot(), count: 4)
    private var channelInUse = [Bool](repeating: false, count: 6)

    private init() {}

    func acquire(channel: PWMChannel, frequency: UInt32, resolutionBits: UInt32) throws -> Int32 {
        mutex.lock()
        defer { mutex.unlock() }
        let channelIndex = channel.rawValue
        guard channelIndex >= 0, channelIndex < channelInUse.count else {
            logger.error("Invalid LEDC channel \(channelIndex)")
            throw EspError.invalidArg
        }
        guard !channelInUse[channelIndex] else {
            logger.error("LEDC channel \(channelIndex) is already in use")
            throw EspError.invalidState
        }

        var chosen = -1
        for index in 0..<timers.count {
            if timers[index].configured,
               timers[index].frequency == frequency,
               timers[index].resolutionBits == resolutionBits {
                chosen = index
                break
            }
        }
        if chosen >= 0 {
            timers[chosen].references += 1
            channelInUse[channelIndex] = true
            return Int32(chosen)
        }

        for index in 0..<timers.count where !timers[index].configured {
            chosen = index
            break
        }
        guard chosen >= 0 else {
            logger.error("No free LEDC timer for \(frequency) Hz / \(resolutionBits) bits")
            throw EspError.invalidState
        }

        var timerConfig = ledc_timer_config_t()
        timerConfig.speed_mode = LEDC_LOW_SPEED_MODE
        timerConfig.duty_resolution = ledc_timer_bit_t(rawValue: resolutionBits)
        timerConfig.timer_num = ledc_timer_t(rawValue: UInt32(chosen))
        timerConfig.freq_hz = frequency
        timerConfig.clk_cfg = LEDC_AUTO_CLK
        let result = ledc_timer_config(&timerConfig)
        guard result == EspError.ok.code else {
            logger.error("Failed to configure LEDC timer \(chosen) (error \(result))")
            throw EspError(code: result)
        }

        timers[chosen].configured = true
        timers[chosen].frequency = frequency
        timers[chosen].resolutionBits = resolutionBits
        timers[chosen].references = 1
        channelInUse[channelIndex] = true
        return Int32(chosen)
    }

    func release(timerIndex: Int32) {
        mutex.lock()
        defer { mutex.unlock() }
        adjustTimerReference(timerIndex: timerIndex, delta: -1)
    }

    func releaseChannel(_ channel: PWMChannel, timerIndex: Int32) {
        mutex.lock()
        defer { mutex.unlock() }
        let channelIndex = channel.rawValue
        if channelIndex >= 0, channelIndex < channelInUse.count {
            channelInUse[channelIndex] = false
        }
        adjustTimerReference(timerIndex: timerIndex, delta: -1)
    }

    private func adjustTimerReference(timerIndex: Int32, delta: Int) {
        let index = Int(timerIndex)
        guard index >= 0, index < timers.count, timers[index].configured else { return }
        timers[index].references += delta
        if timers[index].references <= 0 {
            let pauseResult = ledc_timer_pause(
                LEDC_LOW_SPEED_MODE,
                ledc_timer_t(rawValue: UInt32(index))
            )
            if pauseResult != EspError.ok.code {
                logger.warning("Failed to pause LEDC timer \(index) (error \(pauseResult))")
            }
            var timerConfig = ledc_timer_config_t()
            timerConfig.speed_mode = LEDC_LOW_SPEED_MODE
            timerConfig.timer_num = ledc_timer_t(rawValue: UInt32(index))
            timerConfig.deconfigure = true
            let deconfigureResult = ledc_timer_config(&timerConfig)
            if deconfigureResult != EspError.ok.code {
                logger.warning("Failed to deconfigure LEDC timer \(index) (error \(deconfigureResult))")
            }
            timers[index] = TimerSlot()
        }
    }
}

/// Reference-counted installation of the LEDC fade service (ISR).
final class LEDCFadeService: @unchecked Sendable {
    static let shared = LEDCFadeService()

    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private var references = 0

    private init() {}

    func acquire() throws {
        mutex.lock()
        defer { mutex.unlock() }
        if references > 0 {
            references += 1
            return
        }
        let result = ledc_fade_func_install(0)
        guard result == EspError.ok.code else {
            logger.error("Failed to install LEDC fade service (error \(result))")
            throw EspError(code: result)
        }
        references = 1
    }

    func release() {
        mutex.lock()
        defer { mutex.unlock() }
        guard references > 0 else { return }
        references -= 1
        if references == 0 {
            ledc_fade_func_uninstall()
        }
    }
}
