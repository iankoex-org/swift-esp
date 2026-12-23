import ESPCore
import CESPI2S

/// Number of bits per sample in an I2S slot.
public enum I2SDataBitWidth: Int, Sendable, Equatable {
    /// 8-bit samples.
    case bits8 = 8
    /// 16-bit samples.
    case bits16 = 16
    /// 24-bit samples.
    case bits24 = 24
    /// 32-bit samples.
    case bits32 = 32
}

/// Mono or stereo slot layout for an I2S channel.
public enum I2SSlotMode: Sendable, Equatable {
    /// One slot per frame (mono).
    case mono
    /// Two slots per frame (stereo).
    case stereo
}

/// Master clock (MCLK) multiplier relative to the sample rate.
public enum I2SMCLKMultiple: UInt32, Sendable, Equatable {
    /// 128 × sample rate.
    case multiple128 = 128
    /// 192 × sample rate.
    case multiple192 = 192
    /// 256 × sample rate.
    case multiple256 = 256
    /// 384 × sample rate.
    case multiple384 = 384
    /// 512 × sample rate.
    case multiple512 = 512
    /// 576 × sample rate.
    case multiple576 = 576
    /// 768 × sample rate.
    case multiple768 = 768
    /// 1024 × sample rate.
    case multiple1024 = 1024
    /// 1152 × sample rate.
    case multiple1152 = 1152
}

/// An I2S controller channel (transmitter, receiver or duplex pair).
///
/// The channel is created with one of the factory methods, which allocate an
/// ESP-IDF I2S controller and initialize it in the requested mode:
///
/// ```swift
/// let i2s = try I2SChannel.standardDuplex(
///     sampleRateHz: 16_000,
///     dataBitWidth: .bits32,
///     slotMode: .stereo,
///     bclkPin: 2,
///     wsPin: 3,
///     dataOutPin: 4,
///     dataInPin: 4
/// )
/// try i2s.enableTransmit()
/// try i2s.enableReceive()
/// try i2s.write(bytes)
/// let received = try i2s.read(maxLength: 2048)
/// i2s.close()
/// ```
///
/// In duplex modes both directions share one controller and the BCLK/WS
/// clocks. Binding `dataInPin` to the same GPIO as `dataOutPin` loops the
/// transmitter back into the receiver inside the chip, so no external wiring
/// is needed for a self-contained transfer.
///
/// State changes (`enable*`, `disable*`, `close`) are serialized by an internal
/// lock; blocking `write`/`read`/`preload` calls do not hold the lock, so a
/// transmitter and receiver can run concurrently on separate tasks.
///
/// `close()` is idempotent and `deinit` calls it when needed. After `close()`,
/// data methods throw `EspError.invalidState`.
///
/// - Important: `close()` is not synchronized with in-flight blocking calls.
///   It must only be called after all `write`, `read`, and `preload` calls on
///   other tasks have returned (and after any concurrent `enable*`/`disable*`
///   call has finished); closing while another task is still blocked inside
///   the driver deletes the channel handle that call is using, which is
///   undefined behavior. Quiesce (stop and join) worker tasks before closing,
///   or close only when no task was started.
///
/// - Note: Initialization validates arguments and throws `EspError.invalidArg`
///   for empty data, invalid pin numbers, out-of-range TDM slots or a zero
///   sample rate; driver failures are reported as `EspError` with the
///   ESP-IDF error code.
public final class I2SChannel {
    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private var transmitHandle: i2s_chan_handle_t?
    private var receiveHandle: i2s_chan_handle_t?
    private var transmitEnabled = false
    private var receiveEnabled = false
    private var closed = false

    private init(transmit: i2s_chan_handle_t?, receive: i2s_chan_handle_t?) {
        self.transmitHandle = transmit
        self.receiveHandle = receive
    }

    deinit {
        close()
    }

    /// Creates a duplex Standard I2S controller.
    ///
    /// Both directions use the MSB-aligned default slot format at the same
    /// sample rate, data width, slot mode, BCLK, WS and MCLK settings.
    ///
    /// - Parameters:
    ///   - sampleRateHz: Audio sample rate in Hz (for example 16_000).
    ///   - dataBitWidth: Bits per sample.
    ///   - slotMode: Mono or stereo slot layout.
    ///   - bclkPin: GPIO routed to the bit clock.
    ///   - wsPin: GPIO routed to the word-select (LRCK) clock.
    ///   - dataOutPin: GPIO routed to the serial data output.
    ///   - dataInPin: GPIO routed to the serial data input; pass `dataOutPin`
    ///     for an internal loopback.
    ///   - mclkPin: Optional GPIO routed to the master clock.
    ///   - mclkMultiple: Master clock multiplier (defaults to 256).
    /// - Returns: An initialized `I2SChannel` ready to be enabled.
    /// - Throws: `EspError.invalidArg` for invalid arguments; the ESP-IDF
    ///   driver error if allocation or initialization fails.
    public static func standardDuplex(
        sampleRateHz: UInt32,
        dataBitWidth: I2SDataBitWidth = .bits32,
        slotMode: I2SSlotMode = .stereo,
        bclkPin: Int,
        wsPin: Int,
        dataOutPin: Int,
        dataInPin: Int,
        mclkPin: Int? = nil,
        mclkMultiple: I2SMCLKMultiple = .multiple256
    ) throws(EspError) -> I2SChannel {
        try validate(sampleRateHz: sampleRateHz, pins: [bclkPin, wsPin, dataOutPin, dataInPin], optionalPins: [mclkPin])
        var tx: i2s_chan_handle_t?
        var rx: i2s_chan_handle_t?
        let result = shim_i2s_new_std_duplex(
            sampleRateHz,
            Int32(dataBitWidth.rawValue),
            slotMode == .stereo,
            mclkMultiple.rawValue,
            Int32(bclkPin),
            Int32(wsPin),
            Int32(dataOutPin),
            Int32(dataInPin),
            Int32(mclkPin ?? -1),
            &tx,
            &rx
        )
        guard result == EspError.ok.code, let tx, let rx else {
            throw EspError(code: result == EspError.ok.code ? EspError.fail.code : result)
        }
        return I2SChannel(transmit: tx, receive: rx)
    }

    /// Creates a duplex TDM I2S controller.
    ///
    /// Both directions use the MSB-aligned default TDM slot format with the
    /// given active slot mask.
    ///
    /// - Parameters:
    ///   - sampleRateHz: Audio sample rate in Hz.
    ///   - dataBitWidth: Bits per sample.
    ///   - slotMode: Mono or stereo slot layout.
    ///   - slots: Active slot indices (`0...15`); defaults to slots 0 through 3.
    ///   - bclkPin: GPIO routed to the bit clock.
    ///   - wsPin: GPIO routed to the word-select clock.
    ///   - dataOutPin: GPIO routed to the serial data output.
    ///   - dataInPin: GPIO routed to the serial data input; pass `dataOutPin`
    ///     for an internal loopback.
    ///   - mclkPin: Optional GPIO routed to the master clock.
    ///   - mclkMultiple: Master clock multiplier (defaults to 512, as
    ///     recommended when more than two TDM slots are active).
    /// - Returns: An initialized `I2SChannel` ready to be enabled.
    /// - Throws: `EspError.invalidArg` for invalid arguments; the ESP-IDF
    ///   driver error if allocation or initialization fails.
    public static func tdmDuplex(
        sampleRateHz: UInt32,
        dataBitWidth: I2SDataBitWidth = .bits32,
        slotMode: I2SSlotMode = .stereo,
        slots: [Int] = [0, 1, 2, 3],
        bclkPin: Int,
        wsPin: Int,
        dataOutPin: Int,
        dataInPin: Int,
        mclkPin: Int? = nil,
        mclkMultiple: I2SMCLKMultiple = .multiple512
    ) throws(EspError) -> I2SChannel {
        try validate(sampleRateHz: sampleRateHz, pins: [bclkPin, wsPin, dataOutPin, dataInPin], optionalPins: [mclkPin])
        guard !slots.isEmpty else {
            throw EspError.invalidArg
        }
        var mask: UInt32 = 0
        for slot in slots {
            guard slot >= 0, slot < 16 else {
                throw EspError.invalidArg
            }
            mask |= (UInt32(1) << UInt32(slot))
        }
        var tx: i2s_chan_handle_t?
        var rx: i2s_chan_handle_t?
        let result = shim_i2s_new_tdm_duplex(
            sampleRateHz,
            Int32(dataBitWidth.rawValue),
            slotMode == .stereo,
            mask,
            mclkMultiple.rawValue,
            Int32(bclkPin),
            Int32(wsPin),
            Int32(dataOutPin),
            Int32(dataInPin),
            Int32(mclkPin ?? -1),
            &tx,
            &rx
        )
        guard result == EspError.ok.code, let tx, let rx else {
            throw EspError(code: result == EspError.ok.code ? EspError.fail.code : result)
        }
        return I2SChannel(transmit: tx, receive: rx)
    }

    /// Creates a PDM transmitter channel (codec line mode, 16-bit mono PCM
    /// input converted to a 1-bit PDM bitstream).
    ///
    /// The transmitter auto-clears its DMA buffers so underruns emit silence.
    ///
    /// - Parameters:
    ///   - sampleRateHz: PCM sample rate in Hz (defaults to 16_000).
    ///   - clockPin: GPIO routed to the PDM clock output.
    ///   - dataOutPin: GPIO routed to the PDM data output.
    /// - Returns: An initialized `I2SChannel` ready to be enabled.
    /// - Throws: `EspError.invalidArg` for invalid arguments; the ESP-IDF
    ///   driver error if allocation or initialization fails.
    public static func pdmTransmitter(
        sampleRateHz: UInt32 = 16_000,
        clockPin: Int,
        dataOutPin: Int
    ) throws(EspError) -> I2SChannel {
        try validate(sampleRateHz: sampleRateHz, pins: [clockPin, dataOutPin], optionalPins: [])
        var tx: i2s_chan_handle_t?
        let result = shim_i2s_new_pdm_tx(
            sampleRateHz,
            Int32(clockPin),
            Int32(dataOutPin),
            &tx
        )
        guard result == EspError.ok.code, let tx else {
            throw EspError(code: result == EspError.ok.code ? EspError.fail.code : result)
        }
        return I2SChannel(transmit: tx, receive: nil)
    }

    /// Whether this channel has a transmitter.
    public var hasTransmitter: Bool {
        mutex.withLock { transmitHandle != nil }
    }

    /// Whether this channel has a receiver.
    public var hasReceiver: Bool {
        mutex.withLock { receiveHandle != nil }
    }

    /// Starts the transmitter.
    ///
    /// - Throws: `EspError.invalidState` if the channel has no transmitter,
    ///   was closed or the transmitter is already running; the ESP-IDF driver
    ///   error if enabling fails.
    public func enableTransmit() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let handle = transmitHandle, !transmitEnabled else {
            throw EspError.invalidState
        }
        let result = i2s_channel_enable(handle)
        guard result == EspError.ok.code else {
            logger.error("Failed to enable I2S transmitter (error \(result))")
            throw EspError(code: result)
        }
        transmitEnabled = true
    }

    /// Stops the transmitter.
    ///
    /// - Throws: `EspError.invalidState` if the channel has no transmitter,
    ///   was closed or the transmitter is not running; the ESP-IDF driver
    ///   error if disabling fails.
    public func disableTransmit() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let handle = transmitHandle, transmitEnabled else {
            throw EspError.invalidState
        }
        let result = i2s_channel_disable(handle)
        guard result == EspError.ok.code else {
            logger.error("Failed to disable I2S transmitter (error \(result))")
            throw EspError(code: result)
        }
        transmitEnabled = false
    }

    /// Starts the receiver.
    ///
    /// - Throws: `EspError.invalidState` if the channel has no receiver, was
    ///   closed or the receiver is already running; the ESP-IDF driver error
    ///   if enabling fails.
    public func enableReceive() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let handle = receiveHandle, !receiveEnabled else {
            throw EspError.invalidState
        }
        let result = i2s_channel_enable(handle)
        guard result == EspError.ok.code else {
            logger.error("Failed to enable I2S receiver (error \(result))")
            throw EspError(code: result)
        }
        receiveEnabled = true
    }

    /// Stops the receiver.
    ///
    /// - Throws: `EspError.invalidState` if the channel has no receiver, was
    ///   closed or the receiver is not running; the ESP-IDF driver error if
    ///   disabling fails.
    public func disableReceive() throws(EspError) {
        mutex.lock()
        defer { mutex.unlock() }
        guard !closed, let handle = receiveHandle, receiveEnabled else {
            throw EspError.invalidState
        }
        let result = i2s_channel_disable(handle)
        guard result == EspError.ok.code else {
            logger.error("Failed to disable I2S receiver (error \(result))")
            throw EspError(code: result)
        }
        receiveEnabled = false
    }

    /// Preloads transmit data into the DMA buffers before enabling the
    /// transmitter so valid samples are sent immediately when it starts.
    ///
    /// Call repeatedly until it returns fewer bytes than `bytes.count`.
    ///
    /// - Parameter bytes: Bytes to load into the transmit DMA buffers.
    /// - Returns: Number of bytes loaded by this call.
    /// - Throws: `EspError.invalidArg` if `bytes` is empty;
    ///   `EspError.invalidState` if there is no transmitter or the channel was
    ///   closed; the ESP-IDF driver error if preloading fails.
    ///
    /// - Important: Must not be in flight on another task when ``close()`` is
    ///   called.
    public func preload(_ bytes: [UInt8]) throws(EspError) -> Int {
        guard !bytes.isEmpty else {
            throw EspError.invalidArg
        }
        mutex.lock()
        let handle = closed ? nil : transmitHandle
        mutex.unlock()
        guard let handle else {
            throw EspError.invalidState
        }
        var loaded = 0
        let result = bytes.withUnsafeBytes { rawBuffer -> Int32 in
            i2s_channel_preload_data(handle, rawBuffer.baseAddress, rawBuffer.count, &loaded)
        }
        guard result == EspError.ok.code else {
            logger.error("Failed to preload I2S transmit data (error \(result))")
            throw EspError(code: result)
        }
        return loaded
    }

    /// Writes bytes to the transmitter and blocks until they are queued or
    /// the timeout expires.
    ///
    /// - Parameters:
    ///   - bytes: Sample bytes to transmit.
    ///   - timeoutMilliseconds: Maximum time to wait for DMA space.
    /// - Returns: Number of bytes written.
    /// - Throws: `EspError.invalidArg` if `bytes` is empty;
    ///   `EspError.invalidState` if there is no transmitter, it is not enabled
    ///   or the channel was closed; the ESP-IDF driver error if writing fails.
    ///
    /// - Important: Must not be in flight on another task when ``close()`` is
    ///   called.
    public func write(_ bytes: [UInt8], timeoutMilliseconds: UInt32 = 1_000) throws(EspError) -> Int {
        guard !bytes.isEmpty else {
            throw EspError.invalidArg
        }
        mutex.lock()
        let handle = (closed || !transmitEnabled) ? nil : transmitHandle
        mutex.unlock()
        guard let handle else {
            throw EspError.invalidState
        }
        var written = 0
        let result = bytes.withUnsafeBytes { rawBuffer -> Int32 in
            i2s_channel_write(handle, rawBuffer.baseAddress, rawBuffer.count, &written, timeoutMilliseconds)
        }
        guard result == EspError.ok.code else {
            logger.error("Failed to write I2S transmit data (error \(result))")
            throw EspError(code: result)
        }
        return written
    }

    /// Reads up to `maxLength` bytes from the receiver, blocking until that
    /// many bytes arrive or the timeout expires.
    ///
    /// - Parameters:
    ///   - maxLength: Maximum number of bytes to read.
    ///   - timeoutMilliseconds: Maximum time to wait for data.
    /// - Returns: The bytes read (may be fewer than `maxLength`).
    /// - Throws: `EspError.invalidArg` if `maxLength` is not positive;
    ///   `EspError.invalidState` if there is no receiver, it is not enabled or
    ///   the channel was closed; the ESP-IDF driver error if reading fails.
    ///
    /// - Important: Must not be in flight on another task when ``close()`` is
    ///   called.
    public func read(maxLength: Int, timeoutMilliseconds: UInt32 = 1_000) throws(EspError) -> [UInt8] {
        guard maxLength > 0, let length = UInt32(exactly: maxLength) else {
            throw EspError.invalidArg
        }
        mutex.lock()
        let handle = (closed || !receiveEnabled) ? nil : receiveHandle
        mutex.unlock()
        guard let handle else {
            throw EspError.invalidState
        }
        var buffer = [UInt8](repeating: 0, count: Int(length))
        var received = 0
        let result = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
            i2s_channel_read(handle, rawBuffer.baseAddress, rawBuffer.count, &received, timeoutMilliseconds)
        }
        guard result == EspError.ok.code else {
            logger.error("Failed to read I2S receive data (error \(result))")
            throw EspError(code: result)
        }
        return Array(buffer.prefix(received))
    }

    /// Stops and releases the I2S channel(s).
    ///
    /// Disables any running transmitter/receiver and deletes both handles.
    /// Safe to call more than once and from `deinit`; failures are logged as
    /// warnings and do not throw. Other methods throw `EspError.invalidState`
    /// once the channel is closed.
    ///
    /// - Important: Must not be called concurrently with in-flight `write`,
    ///   `read`, `preload`, `enable*` or `disable*` calls on other tasks.
    ///   Quiesce and join worker tasks first, or only close when no task was
    ///   started; otherwise the handles are deleted while another task is
    ///   still using them.
    public func close() {
        mutex.lock()
        if closed && transmitHandle == nil && receiveHandle == nil {
            mutex.unlock()
            return
        }
        closed = true
        let tx = transmitHandle
        let rx = receiveHandle
        let wasTxEnabled = transmitEnabled
        let wasRxEnabled = receiveEnabled
        transmitHandle = nil
        receiveHandle = nil
        transmitEnabled = false
        receiveEnabled = false
        mutex.unlock()

        if let tx {
            if wasTxEnabled {
                let result = i2s_channel_disable(tx)
                if result != EspError.ok.code {
                    logger.warning("Failed to disable I2S transmitter while closing (error \(result))")
                }
            }
        }
        if let rx {
            if wasRxEnabled {
                let result = i2s_channel_disable(rx)
                if result != EspError.ok.code {
                    logger.warning("Failed to disable I2S receiver while closing (error \(result))")
                }
            }
        }
        if let tx {
            let result = i2s_del_channel(tx)
            if result != EspError.ok.code {
                logger.warning("Failed to delete I2S transmitter (error \(result))")
            }
        }
        if let rx {
            let result = i2s_del_channel(rx)
            if result != EspError.ok.code {
                logger.warning("Failed to delete I2S receiver (error \(result))")
            }
        }
    }

    private static func validate(
        sampleRateHz: UInt32,
        pins: [Int],
        optionalPins: [Int?]
    ) throws(EspError) {
        guard sampleRateHz > 0 else {
            throw EspError.invalidArg
        }
        for pin in pins {
            guard pin >= 0, let value = Int32(exactly: pin) else {
                throw EspError.invalidArg
            }
            guard value <= Int32(Int16.max) else {
                throw EspError.invalidArg
            }
        }
        for pin in optionalPins {
            if let pin {
                guard pin >= 0, let value = Int32(exactly: pin), value <= Int32(Int16.max) else {
                    throw EspError.invalidArg
                }
            }
        }
    }
}
