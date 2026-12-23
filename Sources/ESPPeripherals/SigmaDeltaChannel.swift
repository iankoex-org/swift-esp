import ESPCore
import CESPSDM
import CESPGPTIMER
import CESPRMT

/// Waveform playback state read by the timer ISR.
///
/// Kept in a separate box retained by ``SigmaDeltaChannel`` so the ISR user
/// context stays valid for the timer's whole lifetime. The fields are written
/// before the timer starts, and cleared only after the timer has been stopped,
/// disabled and deleted (see
/// ``SigmaDeltaChannel/stopWaveform()``), so the ISR never reads freed storage
/// or a deleted channel handle. The ISR neither locks nor allocates.
final class SigmaDeltaWaveformState: @unchecked Sendable {
    /// Sample buffer owned by the channel; valid only while a timer exists.
    var samples: UnsafeMutablePointer<Int8>?
    /// Number of samples in `samples`.
    var sampleCount = 0
    /// Index of the next sample to play. Written before the timer starts and
    /// afterwards only by the ISR.
    var index = 0
    /// Whether the timer ISR should advance the waveform. Cleared first when
    /// quiescing (before stop/disable/delete), set last before timer start.
    var active = false
    /// Sigma-delta channel handle. Published before the timer starts and
    /// cleared only after the timer is deleted.
    var handle: sdm_channel_handle_t?

    /// Advances one sample. Runs in the timer ISR: reads the published state
    /// without locking or allocating.
    func advanceFromISR() {
        guard active, let handle, let samples, sampleCount > 0 else {
            return
        }
        let current = index
        _ = sdm_channel_set_pulse_density(handle, samples[current])
        var next = current + 1
        if next >= sampleCount {
            next = 0
        }
        index = next
    }
}

/// A sigma-delta modulation (SDM) output channel on one GPIO.
///
/// A sigma-delta channel emits a high-frequency pulse-density modulated bit
/// stream. Changing the pulse density changes the average output level; with an
/// external low-pass filter the output behaves like a simple DAC, and without
/// one it can dim an LED:
///
/// ```swift
/// let channel = try SigmaDeltaChannel(gpio: 0, sampleRateHz: 1_000_000)
/// try channel.setDensity(32)
/// channel.stop()
/// ```
///
/// ``startWaveform(samples:intervalMicroseconds:)`` plays a precomputed table
/// of densities with a hardware timer so the pulse density is updated at a
/// fixed interval (for example a 100 Hz sine wave). ``stop()`` releases the
/// channel, timer and waveform buffer; `deinit` calls `stop()` when needed.
///
/// Configuration and teardown methods (``startWaveform(samples:intervalMicroseconds:)``,
/// ``stopWaveform()``, ``stop()``) are serialized by an internal lock and also
/// quiesce the waveform timer before freeing its sample buffer or deleting the
/// channel, so they may be called from any task. Waveform sample state itself
/// is touched only by the timer ISR between publish and quiesce.
///
/// Signature note: throwing methods use plain `throws` rather than
/// `throws(EspError)` because they also throw the domain error
/// `PeripheralError.stopped` (and `invalidPin` from `init`); driver failures
/// are `EspError` values as documented per method.
public final class SigmaDeltaChannel {
    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private let waveformState = SigmaDeltaWaveformState()
    private var handle: sdm_channel_handle_t?
    private var timerHandle: gptimer_handle_t?
    private var stopped = false

    /// Creates and enables a sigma-delta channel on `gpio`.
    ///
    /// - Parameters:
    ///   - gpio: GPIO number used for the SDM output (must be non-negative).
    ///   - sampleRateHz: Over-sample rate in hertz (default 1 MHz).
    ///   - inverted: When true, the output bit stream is inverted.
    /// - Throws: `PeripheralError.invalidPin` if `gpio` is negative;
    ///   `EspError.invalidArg` if `sampleRateHz` is zero; or the ESP-IDF error
    ///   from `sdm_new_channel` / `sdm_channel_enable`.
    public init(gpio: Int, sampleRateHz: UInt32 = 1_000_000, inverted: Bool = false) throws {
        guard gpio >= 0, let rawPin = Int32(exactly: gpio) else {
            logger.error("Invalid GPIO \(gpio) for sigma-delta output")
            throw PeripheralError.invalidPin(gpio)
        }
        guard sampleRateHz > 0 else {
            logger.error("Invalid sigma-delta sample rate 0 Hz")
            throw EspError.invalidArg
        }

        var config = sdm_config_t()
        config.gpio_num = gpio_num_t(rawPin)
        config.clk_src = SDM_CLK_SRC_DEFAULT
        config.sample_rate_hz = sampleRateHz
        config.flags.invert_out = inverted ? 1 : 0

        var newChannel: sdm_channel_handle_t?
        let createResult = sdm_new_channel(&config, &newChannel)
        guard createResult == EspError.ok.code, let createdChannel = newChannel else {
            logger.error("Failed to create sigma-delta channel on GPIO \(gpio) (error \(createResult))")
            if createResult == EspError.invalidArg.code {
                throw PeripheralError.invalidPin(gpio)
            }
            throw EspError(
                code: createResult == EspError.ok.code ? EspError.fail.code : createResult
            )
        }

        let enableResult = sdm_channel_enable(createdChannel)
        guard enableResult == EspError.ok.code else {
            _ = sdm_del_channel(createdChannel)
            logger.error("Failed to enable sigma-delta channel (error \(enableResult))")
            throw EspError(code: enableResult)
        }

        self.handle = createdChannel
    }

    deinit {
        stop()
    }

    /// Sets the pulse density immediately.
    ///
    /// - Parameter density: Quantized pulse density from `-128` through `127`;
    ///   ESP-IDF recommends `-90...90` for better randomness.
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called; otherwise
    ///   the ESP-IDF error from `sdm_channel_set_pulse_density`.
    public func setDensity(_ density: Int8) throws {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped, let handle else {
            logger.error("Sigma-delta channel has been stopped")
            throw PeripheralError.stopped
        }
        let result = sdm_channel_set_pulse_density(handle, density)
        guard result == EspError.ok.code else {
            logger.error("Failed to set sigma-delta pulse density (error \(result))")
            throw EspError(code: result)
        }
    }

    /// Plays `samples` repeatedly, updating the pulse density every
    /// `intervalMicroseconds` with a dedicated 1 MHz general-purpose timer.
    ///
    /// The sample table is copied into SDK-owned storage; the caller may
    /// release its array afterwards. Calling this method while a waveform is
    /// already playing quiesces and replaces the previous waveform.
    ///
    /// - Parameters:
    ///   - samples: Non-empty table of pulse densities in playback order.
    ///   - intervalMicroseconds: Time between samples in microseconds (at
    ///     least 7).
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.invalidArg` if `samples` is empty or the interval is too
    ///   short; or the ESP-IDF error from the timer/SDM driver.
    public func startWaveform(samples: [Int8], intervalMicroseconds: UInt32) throws {
        guard !samples.isEmpty, intervalMicroseconds >= 7 else {
            logger.error("Invalid sigma-delta waveform (count \(samples.count), interval \(intervalMicroseconds) us)")
            throw EspError.invalidArg
        }

        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped, let channelHandle = handle else {
            logger.error("Sigma-delta channel has been stopped")
            throw PeripheralError.stopped
        }

        // Quiesce any previous waveform before touching shared state.
        stopWaveformLocked()

        let buffer = UnsafeMutablePointer<Int8>.allocate(capacity: samples.count)
        for index in 0..<samples.count {
            buffer[index] = samples[index]
        }

        var timerConfig = gptimer_config_t()
        timerConfig.clk_src = GPTIMER_CLK_SRC_DEFAULT
        timerConfig.direction = GPTIMER_COUNT_UP
        timerConfig.resolution_hz = 1_000_000
        timerConfig.intr_priority = 0

        var newTimer: gptimer_handle_t?
        let createResult = gptimer_new_timer(&timerConfig, &newTimer)
        guard createResult == EspError.ok.code, let createdTimer = newTimer else {
            buffer.deallocate()
            logger.error("Failed to create sigma-delta timer (error \(createResult))")
            throw EspError(
                code: createResult == EspError.ok.code ? EspError.fail.code : createResult
            )
        }

        var alarmConfig = gptimer_alarm_config_t()
        alarmConfig.alarm_count = UInt64(intervalMicroseconds)
        alarmConfig.reload_count = 0
        alarmConfig.flags.auto_reload_on_alarm = 1
        let alarmResult = gptimer_set_alarm_action(createdTimer, &alarmConfig)
        guard alarmResult == EspError.ok.code else {
            _ = gptimer_del_timer(createdTimer)
            buffer.deallocate()
            logger.error("Failed to configure sigma-delta timer alarm (error \(alarmResult))")
            throw EspError(code: alarmResult)
        }

        // Publish all ISR-read state before the timer can fire. The ISR user
        // context is the waveform state box, retained by this channel.
        waveformState.samples = buffer
        waveformState.sampleCount = samples.count
        waveformState.index = 0
        waveformState.handle = channelHandle
        timerHandle = createdTimer

        var callbacks = gptimer_event_callbacks_t()
        callbacks.on_alarm = sigmaDeltaWaveformAlarmHandler
        let registerResult = gptimer_register_event_callbacks(
            createdTimer,
            &callbacks,
            Unmanaged.passUnretained(waveformState).toOpaque()
        )
        guard registerResult == EspError.ok.code else {
            cleanupFailedWaveform(timer: createdTimer)
            logger.error("Failed to register sigma-delta timer callback (error \(registerResult))")
            throw EspError(code: registerResult)
        }

        let countResult = gptimer_set_raw_count(createdTimer, 0)
        guard countResult == EspError.ok.code else {
            cleanupFailedWaveform(timer: createdTimer)
            logger.error("Failed to reset sigma-delta timer count (error \(countResult))")
            throw EspError(code: countResult)
        }
        let enableResult = gptimer_enable(createdTimer)
        guard enableResult == EspError.ok.code else {
            cleanupFailedWaveform(timer: createdTimer)
            logger.error("Failed to enable sigma-delta timer (error \(enableResult))")
            throw EspError(code: enableResult)
        }
        // Arm the ISR last, immediately before starting the timer.
        waveformState.active = true
        let startResult = gptimer_start(createdTimer)
        guard startResult == EspError.ok.code else {
            waveformState.active = false
            _ = gptimer_disable(createdTimer)
            cleanupFailedWaveform(timer: createdTimer)
            logger.error("Failed to start sigma-delta timer (error \(startResult))")
            throw EspError(code: startResult)
        }
    }

    /// Stops and releases the waveform timer and sample buffer.
    ///
    /// Safe to call when no waveform is playing. The sigma-delta channel stays
    /// enabled at its last pulse density until ``stop()`` is called.
    public func stopWaveform() {
        mutex.lock()
        defer { mutex.unlock() }
        stopWaveformLocked()
    }

    /// Disables and deletes the sigma-delta channel and stops any waveform.
    ///
    /// Safe to call more than once. After `stop()`, density and waveform
    /// methods throw `PeripheralError.stopped`.
    public func stop() {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        let channel = handle
        handle = nil
        mutex.unlock()

        // Quiesce (and delete) the waveform timer and free its buffer before
        // disabling/deleting the channel the ISR may still be using. The
        // channel handle was already detached above, so no new task-side
        // density update can race the delete.
        stopWaveform()
        guard let channel else { return }
        let disableResult = sdm_channel_disable(channel)
        if disableResult != EspError.ok.code {
            logger.warning("Failed to disable sigma-delta channel (error \(disableResult))")
        }
        let deleteResult = sdm_del_channel(channel)
        if deleteResult != EspError.ok.code {
            logger.warning("Failed to delete sigma-delta channel (error \(deleteResult))")
        }
    }

    /// Quiesces the waveform. Caller must hold `mutex`.
    ///
    /// Order matters on this single-core target: clear `active` first (any
    /// already-running ISR completes before this task resumes, and any ISR
    /// firing later sees `active == false` and touches nothing), then stop,
    /// disable and delete the timer, and only then free the sample buffer and
    /// clear the published channel handle.
    private func stopWaveformLocked() {
        waveformState.active = false
        if let timer = timerHandle {
            timerHandle = nil
            _ = gptimer_stop(timer)
            _ = gptimer_disable(timer)
            let deleteResult = gptimer_del_timer(timer)
            if deleteResult != EspError.ok.code {
                logger.warning("Failed to delete sigma-delta timer (error \(deleteResult))")
            }
        }
        if let buffer = waveformState.samples {
            buffer.deallocate()
        }
        waveformState.samples = nil
        waveformState.sampleCount = 0
        waveformState.index = 0
        waveformState.handle = nil
    }

    /// Releases a waveform whose timer creation failed midway. Caller must
    /// hold `mutex`; the timer was never (successfully) started, so no ISR
    /// can be in flight.
    private func cleanupFailedWaveform(timer: gptimer_handle_t) {
        waveformState.active = false
        _ = gptimer_del_timer(timer)
        if let buffer = waveformState.samples {
            buffer.deallocate()
        }
        waveformState.samples = nil
        waveformState.sampleCount = 0
        waveformState.index = 0
        waveformState.handle = nil
        timerHandle = nil
    }
}

/// C-compatible gptimer alarm callback used for sigma-delta waveform playback.
/// Runs in the timer ISR; advances the waveform state box without allocating
/// or locking.
func sigmaDeltaWaveformAlarmHandler(
    _ timer: gptimer_handle_t?,
    _ eventData: UnsafePointer<gptimer_alarm_event_data_t>?,
    _ userContext: UnsafeMutableRawPointer?
) -> Bool {
    guard let userContext else { return false }
    let state = Unmanaged<SigmaDeltaWaveformState>.fromOpaque(userContext).takeUnretainedValue()
    state.advanceFromISR()
    return false
}
