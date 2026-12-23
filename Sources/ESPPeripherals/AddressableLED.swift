import ESPCore
import CESPRMT

/// Drives a single WS2812-compatible addressable RGB LED through an RMT TX
/// channel.
///
/// The class owns the RMT TX channel and bytes encoder, and configures the
/// RMT channel's output GPIO. It hides the RMT configuration, timing and wire
/// format from callers:
///
/// ```swift
/// let led = try AddressableLED(gpio: 8)
/// try led.setColor(RGBColor(red: 16, green: 16, blue: 16))
/// try led.turnOff()
/// ```
///
/// Initialization clears the LED (sends an off frame) so it starts in a known
/// state. Each color update blocks until the 24-bit frame has been transmitted
/// and latched (about 100 microseconds after the RMT transfer completes).
///
/// Driver failures are thrown as `EspError` from `ESPCore`; callers that
/// want to name that type directly can `import ESPCore` alongside
/// `ESPPeripherals`.
///
/// `AddressableLED` is not thread-safe: call `setColor(_:)`, `turnOff()` and
/// `stop()` from one task, or serialize access externally. Call `stop()` to
/// release the RMT channel and encoder; `deinit` calls `stop()` when needed.
///
/// Signature note: throwing methods use plain `throws` rather than
/// `throws(EspError)` because they also throw the domain error
/// `PeripheralError.stopped`/`invalidPin`; driver failures are `EspError`
/// values as documented per method.
public final class AddressableLED {
    private let logger = Logger(label: "ESPPeripherals")
    private var channel: rmt_channel_handle_t?
    private var encoder: rmt_encoder_handle_t?
    private var channelDisabled = false

    /// Creates a driver for an addressable RGB LED wired to `gpio`.
    ///
    /// Initialization allocates and enables an RMT TX channel at 10 MHz with
    /// WS2812 bit timings (0.3 us high / 0.9 us low for a zero bit, 0.9 us
    /// high / 0.3 us low for a one bit), then sends an off frame.
    ///
    /// - Parameter gpio: GPIO number connected to the LED's data-in pin.
    /// - Throws: `PeripheralError.invalidPin` if `gpio` is negative or cannot
    ///   be routed to an RMT TX channel; `EspError` if the RMT driver fails to
    ///   allocate, configure, enable or transmit on the channel.
    public init(gpio: Int) throws {
        guard gpio >= 0, let rawPin = Int32(exactly: gpio) else {
            logger.error("Invalid GPIO \(gpio) for addressable LED")
            throw PeripheralError.invalidPin(gpio)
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
        // The C structs use bitfields; setting the union's raw value keeps the
        // Swift side simple and matches the hardware layout.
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

        do {
            try turnOff()
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
    }

    /// Sets the LED to `color` and blocks until the frame is latched.
    ///
    /// The 24-bit color is sent in WS2812 green-red-blue order, most
    /// significant bit first, followed by the latch delay required before the
    /// LED updates.
    ///
    /// - Parameter color: The RGB color to display. Use `RGBColor.off` or
    ///   `turnOff()` to turn the LED off.
    /// - Throws: `PeripheralError.stopped` if `stop()` has been called;
    ///   `EspError` if the RMT transfer fails or times out. On timeout the
    ///   RMT channel is disabled to abort the transfer (so the frame buffer
    ///   never outlives this call with a transfer still streaming from it);
    ///   the LED is then stopped and ``stop()`` should be called to release
    ///   the handles.
    public func setColor(_ color: RGBColor) throws {
        guard let channel, let encoder, channelDisabled == false else {
            logger.error("Addressable LED has been stopped")
            throw PeripheralError.stopped
        }

        // WS2812 expects green, red, blue, most significant bit first.
        // A tuple keeps the three bytes inline (no heap allocation). The
        // payload memory must stay valid until the RMT transfer completes, so
        // transmit, wait and latch all run inside `withUnsafeBytes`.
        var grb = (color.green, color.red, color.blue)
        var transmitConfig = rmt_transmit_config_t()
        transmitConfig.loop_count = 0

        try withUnsafeBytes(of: &grb) { buffer in
            let result = rmt_transmit(
                channel, encoder, buffer.baseAddress, buffer.count, &transmitConfig
            )
            if result != EspError.ok.code {
                logger.error("Failed to transmit addressable LED frame (error \(result))")
                throw EspError(code: result)
            }

            var waitResult = rmt_tx_wait_all_done(channel, 1000)
            if waitResult != EspError.ok.code {
                // A timed-out transfer may still be streaming the frame from
                // `grb` in the background. Never let the buffer lifetime end
                // while a transfer is in flight: disable the channel to abort
                // it (the object is then stopped), or — if disabling fails —
                // wait for completion before leaving this closure.
                let disableResult = rmt_disable(channel)
                if disableResult == EspError.ok.code {
                    channelDisabled = true
                    logger.error("Addressable LED transmission timed out (error \(waitResult)); RMT channel disabled")
                    throw EspError(code: waitResult)
                }
                logger.warning("RMT channel disable failed (error \(disableResult)); waiting for LED transfer to finish")
                waitResult = rmt_tx_wait_all_done(channel, -1)
                guard waitResult == EspError.ok.code else {
                    logger.error("Addressable LED transmission timed out (error \(waitResult))")
                    throw EspError(code: waitResult)
                }
            }

            // Latch time: WS2812 needs the data line low for more than 50 us.
            ESP.delay(microseconds: 100)
        }
    }

    /// Turns the LED off by sending `RGBColor.off`.
    ///
    /// - Throws: `PeripheralError.stopped` if `stop()` has been called;
    ///   `EspError` if the RMT transfer fails or times out.
    public func turnOff() throws {
        try setColor(.off)
    }

    /// Disables the RMT channel and releases the channel and encoder.
    ///
    /// Safe to call more than once. After `stop()`, `setColor(_:)` and
    /// `turnOff()` throw `PeripheralError.stopped`. If the driver reports an
    /// error while releasing a handle, that handle is kept and the release is
    /// retried by the next `stop()` call (including from `deinit`) instead of
    /// being dropped. The LED keeps its last color until power is removed, so
    /// call `turnOff()` first if it should be dark after release.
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
        // Delete the channel only after the encoder is gone. Any handle whose
        // release failed stays owned so a later stop()/deinit can retry it.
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
