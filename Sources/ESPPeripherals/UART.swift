import ESPCore
import CESPUART

/// One of the ESP32-C6 UART peripherals.
public enum UARTPort: Int, Sendable, Equatable, CaseIterable {
    /// UART0 (the default console UART on most boards).
    case zero = 0
    /// UART1.
    case one = 1
    /// UART2.
    case two = 2
}

/// Serial-line configuration for a ``UART`` driver.
///
/// The ESP-IDF driver is installed with 8 data bits, no parity, 1 stop bit and
/// no hardware flow control; only the baud rate is configurable here.
public struct UARTConfiguration: Sendable, Equatable {
    /// Baud rate in bits per second.
    public var baudRate: UInt32

    /// Creates a UART configuration.
    ///
    /// - Parameter baudRate: Baud rate in bits per second (default 115200).
    public init(baudRate: UInt32 = 115_200) {
        self.baudRate = baudRate
    }
}

/// A UART peripheral with an installed ESP-IDF driver.
///
/// `UART` installs the interrupt-driven driver in 8-N-1 mode with the
/// requested receive/transmit ring buffers and provides blocking byte reads
/// and writes. Initialization does **not** assign any GPIO pins: the ESP-IDF
/// pin routing configured at boot stays in effect until ``setPins(tx:rx:rts:cts:)``
/// is called, which is the only way to route TX/RX/RTS/CTS on this type.
///
/// ```swift
/// let uart = try UART(
///     port: .zero,
///     configuration: UARTConfiguration(baudRate: 115_200),
///     receiveBufferSize: 2_048
/// )
/// try uart.setPins(tx: 2, rx: 3)
/// let session = try uart.openVFSSession()
/// if try session.waitForReadable(timeoutMilliseconds: 5_000) {
///     let byte = try session.readByte()
/// }
/// session.close()
/// uart.stop()
/// ```
///
/// `stop()` deletes the driver and is idempotent; `deinit` calls it when
/// needed. `stop()` is not synchronized with in-flight blocking calls: it
/// must only be called after all tasks using the port have quiesced (no
/// in-flight `write`, `read`, `setPins`, `openVFSSession`, or
/// ``UARTVFSSession`` `waitForReadable`/`readByte` call, and every VFS
/// session has been closed). Calling `stop()` while another task is still
/// inside a driver or VFS call deletes the driver and buffers underneath it,
/// which is undefined behavior.
public final class UART {
    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private var installed = false
    private var stopped = false

    /// The UART peripheral controlled by this object.
    public let port: UARTPort

    /// Installs the UART driver and applies the 8-N-1 line configuration.
    ///
    /// No GPIO pins are assigned by this initializer; call ``setPins(tx:rx:rts:cts:)``
    /// to route the UART signals.
    ///
    /// The ESP-IDF driver rejects ring buffers no larger than the UART
    /// hardware FIFO (128 bytes on ESP32-C6): `receiveBufferSize` must be
    /// greater than 128, and `transmitBufferSize` must be `0` (no transmit
    /// ring buffer, the default) or greater than 128.
    ///
    /// - Parameters:
    ///   - port: UART peripheral to use.
    ///   - configuration: Baud rate configuration (default 115200).
    ///   - receiveBufferSize: Receive ring-buffer size in bytes (must be
    ///     greater than 128; defaults to 1024).
    ///   - transmitBufferSize: Transmit ring-buffer size in bytes; 0 disables
    ///     the transmit ring buffer (default), otherwise it must be greater
    ///     than 128.
    /// - Throws: `EspError.invalidArg` for an invalid baud rate or buffer
    ///   size (validated before the driver is installed); the ESP-IDF driver
    ///   error if installation or configuration fails.
    public init(
        port: UARTPort,
        configuration: UARTConfiguration = UARTConfiguration(),
        receiveBufferSize: Int = 1_024,
        transmitBufferSize: Int = 0
    ) throws(EspError) {
        guard configuration.baudRate > 0,
              let baudRate = Int32(exactly: configuration.baudRate),
              receiveBufferSize > Self.hardwareFIFOLength,
              let rxBuffer = Int32(exactly: receiveBufferSize),
              transmitBufferSize == 0 || transmitBufferSize > Self.hardwareFIFOLength,
              let txBuffer = Int32(exactly: transmitBufferSize)
        else {
            logger.error("Invalid UART configuration for port \(port.rawValue)")
            throw EspError.invalidArg
        }
        let result = shim_uart_install(
            Int32(port.rawValue),
            UInt32(baudRate),
            rxBuffer,
            txBuffer
        )
        guard result == EspError.ok.code else {
            logger.error("Failed to install UART\(port.rawValue) driver (error \(result))")
            throw EspError(code: result)
        }
        self.port = port
        self.installed = true
    }

    deinit {
        stop()
    }

    /// Routes the UART transmit, receive and optional flow-control signals to
    /// GPIO pins.
    ///
    /// Passing `nil` for a pin keeps its current assignment. The driver must
    /// already be installed.
    ///
    /// - Parameters:
    ///   - tx: GPIO for the transmit output, or `nil` to keep the current pin.
    ///   - rx: GPIO for the receive input, or `nil` to keep the current pin.
    ///   - rts: GPIO for the RTS output, or `nil` to keep the current pin.
    ///   - cts: GPIO for the CTS input, or `nil` to keep the current pin.
    /// - Throws: `EspError.invalidArg` for a negative or out-of-range pin;
    ///   `EspError.invalidState` if the driver is stopped; the ESP-IDF driver
    ///   error if routing fails.
    public func setPins(
        tx: Int? = nil,
        rx: Int? = nil,
        rts: Int? = nil,
        cts: Int? = nil
    ) throws(EspError) {
        let txPin = try Self.pinValue(tx)
        let rxPin = try Self.pinValue(rx)
        let rtsPin = try Self.pinValue(rts)
        let ctsPin = try Self.pinValue(cts)
        mutex.lock()
        let active = installed && !stopped
        mutex.unlock()
        guard active else {
            throw EspError.invalidState
        }
        let result = shim_uart_set_pins(Int32(port.rawValue), txPin, rxPin, rtsPin, ctsPin)
        guard result == EspError.ok.code else {
            logger.error("Failed to set UART\(port.rawValue) pins (error \(result))")
            throw EspError(code: result)
        }
    }

    /// Writes bytes to the UART.
    ///
    /// Blocks until all bytes are copied into the driver transmit buffer or
    /// FIFO, as `uart_write_bytes` does.
    ///
    /// - Parameter bytes: Bytes to transmit.
    /// - Returns: Number of bytes written.
    /// - Throws: `EspError.invalidState` if the driver is stopped; the
    ///   ESP-IDF driver error if writing fails.
    public func write(_ bytes: [UInt8]) throws(EspError) -> Int {
        try requireActive()
        if bytes.isEmpty {
            return 0
        }
        let written = bytes.withUnsafeBytes { rawBuffer -> Int32 in
            Int32(shim_uart_write(Int32(port.rawValue), rawBuffer.baseAddress, rawBuffer.count))
        }
        guard written >= 0 else {
            logger.error("Failed to write to UART\(port.rawValue)")
            throw EspError.fail
        }
        return Int(written)
    }

    /// Reads bytes from the UART, blocking up to the timeout.
    ///
    /// - Parameters:
    ///   - maxLength: Maximum number of bytes to read (must be positive).
    ///   - timeoutMilliseconds: Maximum time to wait for data.
    /// - Returns: The bytes read (possibly empty on timeout).
    /// - Throws: `EspError.invalidArg` if `maxLength` is not positive;
    ///   `EspError.invalidState` if the driver is stopped; the ESP-IDF driver
    ///   error if reading fails.
    public func read(maxLength: Int, timeoutMilliseconds: UInt32) throws(EspError) -> [UInt8] {
        guard maxLength > 0, let length = UInt32(exactly: maxLength) else {
            throw EspError.invalidArg
        }
        try requireActive()
        var buffer = [UInt8](repeating: 0, count: Int(length))
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
            Int32(shim_uart_read(
                Int32(port.rawValue),
                rawBuffer.baseAddress,
                length,
                timeoutMilliseconds
            ))
        }
        guard count >= 0 else {
            logger.error("Failed to read from UART\(port.rawValue)")
            throw EspError.fail
        }
        return Array(buffer.prefix(Int(count)))
    }

    /// Opens a VFS session for the UART so callers can wait for input with
    /// `select`-style timeouts and read individual bytes.
    ///
    /// The ESP-IDF UART driver must already be installed. Close the returned
    /// session when finished.
    ///
    /// - Returns: A ``UARTVFSSession`` bound to this UART's `/dev/uart/N`.
    /// - Throws: `EspError.invalidState` if the driver is stopped;
    ///   `EspError.fail` if the VFS device cannot be opened.
    public func openVFSSession() throws(EspError) -> UARTVFSSession {
        try requireActive()
        return try UARTVFSSession(port: port)
    }

    /// Deletes the UART driver and releases its buffers and interrupt.
    ///
    /// Safe to call more than once; failures are logged as warnings and do not
    /// throw. Methods throw `EspError.invalidState` after `stop()`.
    ///
    /// - Important: `stop()` must not be called concurrently with in-flight
    ///   blocking calls on other tasks (`write`, `read`, `setPins`,
    ///   `openVFSSession`, or any ``UARTVFSSession`` operation). Quiesce all
    ///   tasks using the port and close every VFS session before calling it;
    ///   otherwise the driver is deleted while the other call still uses it.
    public func stop() {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        let wasInstalled = installed
        installed = false
        mutex.unlock()
        guard wasInstalled else { return }
        let result = shim_uart_delete(Int32(port.rawValue))
        if result != EspError.ok.code {
            logger.warning("Failed to delete UART\(port.rawValue) driver (error \(result))")
        }
    }

    private func requireActive() throws(EspError) {
        mutex.lock()
        let active = installed && !stopped
        mutex.unlock()
        guard active else {
            throw EspError.invalidState
        }
    }

    /// ESP32-C6 UART hardware FIFO length (`UART_HW_FIFO_LEN`).
    private static let hardwareFIFOLength = 128

    private static func pinValue(_ pin: Int?) throws(EspError) -> Int32 {
        guard let pin else {
            return -1
        }
        guard pin >= 0, let value = Int32(exactly: pin), value <= Int32(Int16.max) else {
            throw EspError.invalidArg
        }
        return value
    }
}

/// A session on the UART VFS device (`/dev/uart/N`) backed by the installed
/// UART driver.
///
/// `UARTVFSSession` wraps the POSIX file descriptor used by ESP-IDF's UART
/// VFS layer. `waitForReadable(timeoutMilliseconds:)` mirrors `select()` with
/// a timeout, and `readByte()` mirrors a one-byte `read()`. The session is
/// not thread-safe; use it from one task, and do not call `close()` while
/// another task is blocked in `waitForReadable` or `readByte` (the descriptor
/// would be closed while that call is still using it). Quiesce the session
/// first.
public final class UARTVFSSession {
    private let logger = Logger(label: "ESPPeripherals")
    private let mutex = ESP.Mutex()
    private var fd: Int32?
    private let port: UARTPort

    init(port: UARTPort) throws(EspError) {
        self.port = port
        let opened = shim_uart_vfs_open(Int32(port.rawValue))
        guard opened >= 0 else {
            logger.error("Failed to open /dev/uart/\(port.rawValue)")
            throw EspError.fail
        }
        self.fd = opened
    }

    deinit {
        close()
    }

    /// Waits until a byte can be read from the UART or the timeout expires.
    ///
    /// - Parameter timeoutMilliseconds: Maximum time to wait.
    /// - Returns: `true` if input is readable, `false` if the timeout elapsed.
    /// - Throws: `EspError.invalidState` if the session is closed;
    ///   `EspError.fail` if `select()` fails.
    public func waitForReadable(timeoutMilliseconds: UInt32) throws(EspError) -> Bool {
        let descriptor = mutex.withLock { fd }
        guard let descriptor else {
            throw EspError.invalidState
        }
        let result = shim_uart_vfs_wait_readable(descriptor, timeoutMilliseconds)
        if result < 0 {
            logger.error("UART\(port.rawValue) select failed")
            throw EspError.fail
        }
        return result == 1
    }

    /// Reads one byte from the UART.
    ///
    /// - Returns: The byte read.
    /// - Throws: `EspError.invalidState` if the session is closed;
    ///   `EspError.fail` on EOF or if `read()` fails.
    public func readByte() throws(EspError) -> UInt8 {
        let descriptor = mutex.withLock { fd }
        guard let descriptor else {
            throw EspError.invalidState
        }
        var byte: UInt8 = 0
        let result = shim_uart_vfs_read_byte(descriptor, &byte)
        guard result > 0 else {
            logger.error("UART\(port.rawValue) read failed")
            throw EspError.fail
        }
        return byte
    }

    /// Closes the VFS file descriptor.
    ///
    /// Safe to call more than once. After closing, `waitForReadable` and
    /// `readByte` throw `EspError.invalidState`.
    ///
    /// - Important: Do not call `close()` concurrently with an in-flight
    ///   `waitForReadable` or `readByte` call on another task; the descriptor
    ///   is closed while that call still uses it.
    public func close() {
        mutex.lock()
        let descriptor = fd
        fd = nil
        mutex.unlock()
        guard let descriptor else { return }
        shim_uart_vfs_close(descriptor)
    }
}
