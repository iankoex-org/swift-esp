import ESPCore
import CESPTSENS

/// Why a temperature threshold interrupt fired.
public enum TemperatureThresholdCondition: Sendable, Equatable {
    /// Die temperature rose above the configured high threshold.
    case aboveHighThreshold

    /// Die temperature fell below the configured low threshold.
    case belowLowThreshold
}

/// Snapshot of one temperature threshold interrupt.
public struct TemperatureThresholdEvent: Sendable, Equatable {
    /// Die temperature in degrees Celsius when the interrupt fired.
    public let celsiusValue: Int

    /// Whether the high or low threshold was crossed.
    public let condition: TemperatureThresholdCondition

    /// Creates a threshold event snapshot.
    public init(celsiusValue: Int, condition: TemperatureThresholdCondition) {
        self.celsiusValue = celsiusValue
        self.condition = condition
    }
}

/// Box holding the threshold handler invoked by the C callback trampoline.
///
/// Retained by ``TemperatureSensor`` for the sensor's whole lifetime, so the
/// user context passed to ESP-IDF stays valid until the sensor is stopped
/// (which disables the sensor and unregisters the callbacks before
/// uninstalling the driver).
final class TemperatureThresholdState: @unchecked Sendable {
    /// Handler read by the trampoline in ISR context. Written only before
    /// ``TemperatureSensor/enable()`` and cleared in ``TemperatureSensor/stop()``
    /// before the sensor is disabled. The trampoline tolerates a nil handler.
    var handler: ((TemperatureThresholdEvent) -> Void)?
}

/// The on-chip die temperature sensor.
///
/// `TemperatureSensor` installs the ESP-IDF temperature sensor driver for a
/// configured measurement range, reads the die temperature in degrees
/// Celsius, and can report threshold crossings through
/// ``onThreshold(_:)``:
///
/// ```swift
/// let sensor = try TemperatureSensor(minimumCelsius: 10, maximumCelsius: 50)
/// try sensor.enable()
/// let temperature = try sensor.celsius()
/// sensor.stop()
/// ```
///
/// `init` only installs the driver. Call ``enable()`` before reading, and
/// register a threshold handler with ``onThreshold(_:)`` (plus a threshold
/// with ``setAbsoluteThreshold(highCelsius:lowCelsius:)`` or
/// ``setDeltaThreshold(increaseCelsius:decreaseCelsius:)``) before enabling
/// if interrupt reporting is wanted. ``stop()`` disables the sensor,
/// unregisters callbacks and uninstalls the driver; `deinit` calls `stop()`
/// when needed.
///
/// Threshold handlers run in ISR context: they must return promptly and must
/// not block, allocate heavily, or call non-ISR-safe APIs such as `Logger`.
/// They are not placed in IRAM, so this API is incompatible with
/// `CONFIG_TEMP_SENSOR_ISR_IRAM_SAFE` (which requires an IRAM-resident
/// callback); leave that option disabled when using Swift callbacks.
/// The trampoline performs only a handler lookup and call, minimizing
/// allocations in the ISR path.
/// To log from task context, record the event in the handler and report it
/// from the calling task.
///
/// Configuration and teardown methods are serialized by an internal lock.
public final class TemperatureSensor {
    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private let thresholdState = TemperatureThresholdState()
    private var handle: temperature_sensor_handle_t?
    private var enabled = false
    private var callbacksRegistered = false
    private var stopped = false

    /// Installs the temperature sensor driver for the given range.
    ///
    /// The sensor is not enabled yet; call ``enable()`` before reading.
    ///
    /// - Parameters:
    ///   - minimumCelsius: Lowest temperature in degrees Celsius to measure.
    ///   - maximumCelsius: Highest temperature in degrees Celsius to measure.
    /// - Throws: `EspError.invalidArg` if the range is empty or out of
    ///   range; or the ESP-IDF error from `temperature_sensor_install`.
    public init(minimumCelsius: Int = 10, maximumCelsius: Int = 50) throws(EspError) {
        guard minimumCelsius < maximumCelsius,
              let rangeMinimum = Int32(exactly: minimumCelsius),
              let rangeMaximum = Int32(exactly: maximumCelsius)
        else {
            logger.error("Invalid temperature sensor range \(minimumCelsius)~\(maximumCelsius) °C")
            throw EspError.invalidArg
        }

        var config = temperature_sensor_config_t()
        config.range_min = rangeMinimum
        config.range_max = rangeMaximum
        config.clk_src = TEMPERATURE_SENSOR_CLK_SRC_DEFAULT
        config.flags.allow_pd = 0

        var newSensor: temperature_sensor_handle_t?
        let installResult = temperature_sensor_install(&config, &newSensor)
        guard installResult == EspError.ok.code, let createdSensor = newSensor else {
            logger.error("Failed to install temperature sensor (error \(installResult))")
            throw EspError(
                code: installResult == EspError.ok.code ? EspError.fail.code : installResult
            )
        }
        self.handle = createdSensor
    }

    deinit {
        stop()
    }

    /// Enables the temperature sensor.
    ///
    /// - Throws: `EspError.invalidState` if the sensor was stopped or is
    ///   already enabled; or the ESP-IDF error from
    ///   `temperature_sensor_enable`.
    public func enable() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped, !enabled, let handle else {
            logger.error("Temperature sensor cannot be enabled in its current state")
            throw EspError.invalidState
        }
        let result = temperature_sensor_enable(handle)
        guard result == EspError.ok.code else {
            logger.error("Failed to enable temperature sensor (error \(result))")
            throw EspError(code: result)
        }
        enabled = true
    }

    /// Disables the temperature sensor.
    ///
    /// - Throws: `EspError.invalidState` if the sensor was stopped or is not
    ///   enabled; or the ESP-IDF error from `temperature_sensor_disable`.
    public func disable() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped, enabled, let handle else {
            logger.error("Temperature sensor cannot be disabled in its current state")
            throw EspError.invalidState
        }
        let result = temperature_sensor_disable(handle)
        guard result == EspError.ok.code else {
            logger.error("Failed to disable temperature sensor (error \(result))")
            throw EspError(code: result)
        }
        enabled = false
    }

    /// Reads the current die temperature in degrees Celsius.
    ///
    /// The sensor must be enabled. Must not be called from an ISR.
    ///
    /// - Returns: Die temperature in degrees Celsius.
    /// - Throws: `EspError.invalidState` if the sensor was stopped; or the
    ///   ESP-IDF error from `temperature_sensor_get_celsius`.
    public func celsius() throws(EspError) -> Float {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped, let handle else {
            throw EspError.invalidState
        }
        var value: Float = 0
        let result = temperature_sensor_get_celsius(handle, &value)
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
        return value
    }

    /// Sets absolute high/low thresholds for threshold interrupts.
    ///
    /// Register a handler with ``onThreshold(_:)`` to receive crossings.
    /// Absolute and delta modes are mutually exclusive in ESP-IDF; the most
    /// recent threshold call wins.
    ///
    /// - Parameters:
    ///   - highCelsius: Interrupt above this temperature in degrees Celsius.
    ///   - lowCelsius: Interrupt below this temperature in degrees Celsius.
    /// - Throws: `EspError.invalidArg` if `lowCelsius` is not below
    ///   `highCelsius`; `EspError.invalidState` if the sensor was stopped;
    ///   or the ESP-IDF error from
    ///   `temperature_sensor_set_absolute_threshold`.
    public func setAbsoluteThreshold(highCelsius: Float, lowCelsius: Float) throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard lowCelsius < highCelsius else {
            logger.error("Temperature thresholds must satisfy low < high")
            throw EspError.invalidArg
        }
        guard !stopped, let handle else {
            throw EspError.invalidState
        }
        var config = temperature_sensor_abs_threshold_config_t()
        config.high_threshold = highCelsius
        config.low_threshold = lowCelsius
        let result = temperature_sensor_set_absolute_threshold(handle, &config)
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }

    /// Sets delta thresholds for threshold interrupts.
    ///
    /// Register a handler with ``onThreshold(_:)`` to receive crossings.
    /// Absolute and delta modes are mutually exclusive in ESP-IDF; the most
    /// recent threshold call wins.
    ///
    /// - Parameters:
    ///   - increaseCelsius: Interrupt when temperature rises by more than
    ///     this many degrees Celsius between samples.
    ///   - decreaseCelsius: Interrupt when temperature falls by more than
    ///     this many degrees Celsius between samples.
    /// - Throws: `EspError.invalidArg` if either delta is not positive;
    ///   `EspError.invalidState` if the sensor was stopped; or the ESP-IDF
    ///   error from `temperature_sensor_set_delta_threshold`.
    public func setDeltaThreshold(increaseCelsius: Float, decreaseCelsius: Float) throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard increaseCelsius > 0, decreaseCelsius > 0 else {
            logger.error("Temperature deltas must be positive")
            throw EspError.invalidArg
        }
        guard !stopped, let handle else {
            throw EspError.invalidState
        }
        var config = temperature_sensor_delta_threshold_config_t()
        config.increase_delta = increaseCelsius
        config.decrease_delta = decreaseCelsius
        let result = temperature_sensor_set_delta_threshold(handle, &config)
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }

    /// Registers `handler` to receive temperature threshold events.
    ///
    /// The handler runs in ISR context: it must return promptly and must not
    /// block, allocate heavily, or call non-ISR-safe APIs such as `Logger`.
    /// Re-registering replaces the previous closure; the closure is released
    /// by ``stop()``. Register before calling ``enable()``.
    ///
    /// - Parameter handler: Closure invoked for each threshold crossing.
    /// - Throws: `EspError.invalidState` if the sensor was stopped; or the
    ///   ESP-IDF error from `temperature_sensor_register_callbacks`.
    public func onThreshold(_ handler: @escaping (TemperatureThresholdEvent) -> Void) throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !stopped, !enabled, let handle else {
            // Registration is only safe before ``enable()``: ESP-IDF requires
            // the sensor to be in the init state when callbacks are registered.
            throw EspError.invalidState
        }
        thresholdState.handler = handler
        if callbacksRegistered {
            return
        }
        var callbacks = temperature_sensor_event_callbacks_t()
        callbacks.on_threshold = temperatureThresholdHandler
        let result = temperature_sensor_register_callbacks(
            handle,
            &callbacks,
            Unmanaged.passUnretained(thresholdState).toOpaque()
        )
        guard result == EspError.ok.code else {
            thresholdState.handler = nil
            throw EspError(code: result)
        }
        callbacksRegistered = true
    }

    /// Disables the sensor, unregisters callbacks and uninstalls the driver.
    ///
    /// Safe to call more than once. After `stop()`, reading and threshold
    /// methods throw `EspError.invalidState`.
    public func stop() {
        mutex.lock()
        if stopped && handle == nil {
            // Fully torn down already.
            mutex.unlock()
            return
        }
        stopped = true
        let sensorHandle = handle
        let wasEnabled = enabled
        enabled = false
        let hadCallbacks = callbacksRegistered
        callbacksRegistered = false
        // Clear the handler under the mutex before disabling so an in-flight
        // ISR observes nil instead of a mutating closure.
        thresholdState.handler = nil
        mutex.unlock()

        guard let sensorHandle else { return }
        var disableSucceeded = true
        if wasEnabled {
            let disableResult = temperature_sensor_disable(sensorHandle)
            if disableResult != EspError.ok.code {
                logger.warning("Failed to disable temperature sensor (error \(disableResult))")
                disableSucceeded = false
            }
        }
        if hadCallbacks {
            var callbacks = temperature_sensor_event_callbacks_t()
            _ = temperature_sensor_register_callbacks(sensorHandle, &callbacks, nil)
        }
        let uninstallResult = temperature_sensor_uninstall(sensorHandle)
        if uninstallResult == EspError.ok.code {
            mutex.lock()
            handle = nil
            mutex.unlock()
        } else {
            logger.warning("Failed to uninstall temperature sensor (error \(uninstallResult))")
            // Keep the handle so a later stop()/deinit can retry uninstall.
            // If disable failed, keep enabled=true so the next attempt retries
            // disable before uninstall; otherwise IDF stays in ENABLE state and
            // uninstall keeps failing.
            mutex.lock()
            stopped = false
            handle = sensorHandle
            enabled = wasEnabled && !disableSucceeded
            callbacksRegistered = false
            mutex.unlock()
        }
    }
}

/// C-compatible temperature threshold callback used as the ESP-IDF interrupt
/// handler. Runs in ISR context; forwards the event to the registered
/// handler without allocating or locking.
func temperatureThresholdHandler(
    _ sensor: temperature_sensor_handle_t?,
    _ eventData: UnsafePointer<temperature_sensor_threshold_event_data_t>?,
    _ userContext: UnsafeMutableRawPointer?
) -> Bool {
    guard let userContext, let eventData else { return false }
    let state = Unmanaged<TemperatureThresholdState>.fromOpaque(userContext).takeUnretainedValue()
    // ESP-IDF reports either "below low threshold" or (for any other
    // condition, including above high threshold) the high case. An unknown
    // future condition is therefore reported as ``aboveHighThreshold``.
    let condition: TemperatureThresholdCondition =
        eventData.pointee.intr_condition == TEMPERATURE_VAL_LOWER_THAN_LOW_THRESHOLD
        ? .belowLowThreshold
        : .aboveHighThreshold
    let event = TemperatureThresholdEvent(
        celsiusValue: Int(eventData.pointee.celsius_value),
        condition: condition
    )
    state.handler?(event)
    return false
}
