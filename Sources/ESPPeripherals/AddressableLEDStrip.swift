import ESPCore
import CESPRMT

/// Drives a chain of WS2812-compatible addressable RGB LEDs through one RMT
/// TX channel.
///
/// `AddressableLEDStrip` owns the RMT TX channel and bytes encoder, configures
/// the channel's output GPIO, and keeps a wire-format pixel buffer in
/// green-red-blue order (most significant bit first, 10 MHz RMT resolution):
///
/// ```swift
/// let strip = try AddressableLEDStrip(gpio: 8, pixelCount: 24)
/// try strip.setAll(RGBColor(red: 16, green: 16, blue: 16))
/// try strip.refresh()
/// try strip.turnOff()
/// ```
///
/// Pixel updates (`setPixel`, `setAll`) only change the buffer. Call
/// ``refresh()`` to transmit the whole chain and block until the frame is
/// latched (about 100 microseconds after the RMT transfer completes).
///
/// `AddressableLEDStrip` is not thread-safe: call its methods from one task,
/// or serialize access externally. Call ``stop()`` to release the RMT channel
/// and encoder; `deinit` calls `stop()` when needed.
///
/// Signature note: throwing methods use plain `throws` rather than
/// `throws(EspError)` because they also throw the domain error
/// `PeripheralError.stopped`/`invalidPin`; driver failures are `EspError`
/// values as documented per method.
public final class AddressableLEDStrip {
    private let logger = Logger(label: "ESPPeripherals")
    private var channel: rmt_channel_handle_t?
    private var encoder: rmt_encoder_handle_t?
    private var channelDisabled = false
    private var pixels: [UInt8]

    /// Number of pixels in the chain.
    public let pixelCount: Int

    /// Creates a driver for a chain of `pixelCount` addressable RGB LEDs wired
    /// to `gpio`.
    ///
    /// Initialization allocates and enables an RMT TX channel at 10 MHz with
    /// WS2812 bit timings (0.3 us high / 0.9 us low for a zero bit, 0.9 us
    /// high / 0.3 us low for a one bit) and starts with an all-off buffer; call
    /// ``turnOff()`` if the attached LEDs should be cleared immediately.
    ///
    /// - Parameters:
    ///   - gpio: GPIO number connected to the first LED's data-in pin.
    ///   - pixelCount: Number of LEDs in the chain (1...1024).
    /// - Throws: `PeripheralError.invalidPin` if `gpio` is negative or cannot
    ///   be routed to an RMT TX channel; `EspError.invalidArg` if `pixelCount`
    ///   is outside 1...1024; `EspError` if the RMT driver fails to allocate,
    ///   configure or enable the channel/encoder.
    public init(gpio: Int, pixelCount: Int) throws {
        guard gpio >= 0, let rawPin = Int32(exactly: gpio) else {
            logger.error("Invalid GPIO \(gpio) for addressable LED strip")
            throw PeripheralError.invalidPin(gpio)
        }
        guard pixelCount >= 1, pixelCount <= 1024 else {
            logger.error("Invalid addressable LED strip pixel count \(pixelCount)")
            throw EspError.invalidArg
        }

        var channelConfig = rmt_tx_channel_config_t()
        channelConfig.gpio_num = gpio_num_t(rawPin)
        channelConfig.clk_src = RMT_CLK_SRC_DEFAULT
        channelConfig.resolution_hz = 10_000_000  // 100 ns per RMT tick
        channelConfig.mem_block_symbols = 48
        channelConfig.trans_queue_depth = 4

        var newChannel: rmt_channel_handle_t?
        let channelResult = rmt_new_tx_channel(&channelConfig, &newChannel)
        guard channelResult == EspError.ok.code, let createdChannel = newChannel else {
            logger.error("Failed to create RMT TX channel on GPIO \(gpio) (error \(channelResult))")
            if channelResult == EspError.invalidArg.code {
                throw PeripheralError.invalidPin(gpio)
            }
            throw EspError(
                code: channelResult == EspError.ok.code ? EspError.fail.code : channelResult
            )
        }

        var encoderConfig = rmt_bytes_encoder_config_t()
        // WS2812 timings at 10 MHz: T0H=0.3us, T0L=0.9us; T1H=0.9us, T1L=0.3us.
        encoderConfig.bit0.val = 0x0009_8003
        encoderConfig.bit1.val = 0x0003_8009
        encoderConfig.flags.msb_first = 1

        var newEncoder: rmt_encoder_handle_t?
        let encoderResult = rmt_new_bytes_encoder(&encoderConfig, &newEncoder)
        guard encoderResult == EspError.ok.code, let createdEncoder = newEncoder else {
            _ = rmt_del_channel(createdChannel)
            logger.error("Failed to create RMT bytes encoder (error \(encoderResult))")
            throw EspError(
                code: encoderResult == EspError.ok.code ? EspError.fail.code : encoderResult
            )
        }

        let enableResult = rmt_enable(createdChannel)
        guard enableResult == EspError.ok.code else {
            _ = rmt_del_encoder(createdEncoder)
            _ = rmt_del_channel(createdChannel)
            logger.error("Failed to enable RMT TX channel on GPIO \(gpio) (error \(enableResult))")
            throw EspError(code: enableResult)
        }

        self.channel = createdChannel
        self.encoder = createdEncoder
        self.pixelCount = pixelCount
        self.pixels = [UInt8](repeating: 0, count: pixelCount * 3)
    }

    deinit {
        stop()
    }

    /// Sets the color of the pixel at `index` in the buffer without
    /// transmitting.
    ///
    /// - Parameters:
    ///   - color: The RGB color to store.
    ///   - index: Zero-based pixel index, less than ``pixelCount``.
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError.invalidArg` if `index` is out of range.
    public func setPixel(_ color: RGBColor, at index: Int) throws {
        guard channel != nil, encoder != nil else {
            logger.error("Addressable LED strip has been stopped")
            throw PeripheralError.stopped
        }
        guard index >= 0, index < pixelCount else {
            logger.error("Addressable LED strip pixel index \(index) is out of range")
            throw EspError.invalidArg
        }
        let offset = index * 3
        // WS2812 expects green, red, blue, most significant bit first.
        pixels[offset] = color.green
        pixels[offset + 1] = color.red
        pixels[offset + 2] = color.blue
    }

    /// Fills the whole pixel buffer with `color` without transmitting.
    ///
    /// - Parameter color: The RGB color to store for every pixel.
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called.
    public func setAll(_ color: RGBColor) throws {
        guard channel != nil, encoder != nil else {
            logger.error("Addressable LED strip has been stopped")
            throw PeripheralError.stopped
        }
        var offset = 0
        while offset < pixels.count {
            pixels[offset] = color.green
            pixels[offset + 1] = color.red
            pixels[offset + 2] = color.blue
            offset += 3
        }
    }

    /// Transmits the current pixel buffer and blocks until the frame is
    /// latched.
    ///
    /// - Throws: `PeripheralError.stopped` if ``stop()`` was called;
    ///   `EspError` if the RMT transfer fails or times out. On timeout the
    ///   RMT channel is disabled to abort the transfer (so the pixel buffer
    ///   never outlives the closure with a transfer still streaming from it);
    ///   the strip is then stopped and ``stop()`` should be called to release
    ///   the handles.
    public func refresh() throws {
        guard let channel, let encoder, channelDisabled == false else {
            logger.error("Addressable LED strip has been stopped")
            throw PeripheralError.stopped
        }
        var transmitConfig = rmt_transmit_config_t()
        transmitConfig.loop_count = 0

        // The RMT bytes encoder may stream the pixel buffer across multiple
        // memory blocks in the background, so keep the buffer valid through
        // the completion wait and latch delay.
        try pixels.withUnsafeBufferPointer { buffer in
            let result = rmt_transmit(
                channel,
                encoder,
                buffer.baseAddress,
                buffer.count,
                &transmitConfig
            )
            if result != EspError.ok.code {
                logger.error("Failed to transmit addressable LED strip frame (error \(result))")
                throw EspError(code: result)
            }

            var waitResult = rmt_tx_wait_all_done(channel, 1000)
            if waitResult != EspError.ok.code {
                // A timed-out transfer may still be streaming pixels from
                // `buffer` in the background. Never let the buffer lifetime
                // end while a transfer is in flight: disable the channel to
                // abort it (the object is then stopped; `stop()` releases the
                // handles), or — if disabling fails — wait for completion.
                let disableResult = rmt_disable(channel)
                if disableResult == EspError.ok.code {
                    channelDisabled = true
                    logger.error("Addressable LED strip transmission timed out (error \(waitResult)); RMT channel disabled")
                    throw EspError(code: waitResult)
                }
                logger.warning("RMT channel disable failed (error \(disableResult)); waiting for LED strip transfer to finish")
                waitResult = rmt_tx_wait_all_done(channel, -1)
                guard waitResult == EspError.ok.code else {
                    logger.error("Addressable LED strip transmission timed out (error \(waitResult))")
                    throw EspError(code: waitResult)
                }
            }

            // Latch time: WS2812 needs the data line low for more than 50 us.
            ESP.delay(microseconds: 100)
        }
    }

    /// Clears the pixel buffer to off and transmits it.
    ///
    /// - Throws: Errors from ``setAll(_:)`` or ``refresh()``.
    public func turnOff() throws {
        try setAll(.off)
        try refresh()
    }

    /// Disables the RMT channel and releases the channel and encoder.
    ///
    /// Safe to call more than once. After `stop()`, pixel and refresh methods
    /// throw `PeripheralError.stopped`. Handles whose release fails stay owned
    /// and are retried by the next `stop()` call (including from `deinit`).
    public func stop() {
        if let channel, !channelDisabled {
            let disableResult = rmt_disable(channel)
            if disableResult == EspError.ok.code {
                channelDisabled = true
            } else {
                logger.warning("Failed to disable RMT TX channel (error \(disableResult))")
            }
        }
        if let encoder {
            let deleteResult = rmt_del_encoder(encoder)
            if deleteResult == EspError.ok.code {
                self.encoder = nil
            } else {
                logger.warning("Failed to delete RMT bytes encoder (error \(deleteResult))")
            }
        }
        guard self.encoder == nil else { return }
        if let channel {
            let deleteResult = rmt_del_channel(channel)
            if deleteResult == EspError.ok.code {
                self.channel = nil
                channelDisabled = false
            } else {
                logger.warning("Failed to delete RMT TX channel (error \(deleteResult))")
            }
        }
    }
}
