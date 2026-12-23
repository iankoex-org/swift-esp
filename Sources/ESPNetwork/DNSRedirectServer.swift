import CESPNetwork
import ESPCore

/// A small UDP DNS server that answers type-A queries with a fixed IPv4
/// address, for captive portal setups.
///
/// Mirrors the upstream `protocols/http_server/captive_portal` DNS component:
/// binds UDP port 53 on all interfaces, receives DNS queries on a background
/// FreeRTOS task, and replies with an A record pointing at the supplied
/// address for every type-A question. The reply mirrors upstream's wildcard
/// `*` behavior: the answer count and reserved reply length cover every
/// question, and for questions whose type is not A the reserved answer slot is
/// left zero-filled rather than pointing at an address (so those queries get
/// no usable answer, matching upstream). Non-standard opcodes produce a
/// zero-length reply (logged as a failed DNS reply), as upstream.
///
/// ```swift
/// let dns = DNSRedirectServer(
///     address: IPv4Address("192.168.4.1")!,
///     logger: Logger(label: "example_dns_redirect_server")
/// )
/// try dns.start()
/// ```
///
/// ``start()`` creates and binds the socket synchronously (throwing on
/// failure) and then starts a FreeRTOS task (priority 5, 8192-byte stack) that
/// waits for datagrams and sends replies. The task polls the socket with a
/// 100 ms timeout so it notices a stop request and exits on its own: ``stop()``
/// never deletes a running task while it may hold a mutex or logger lock; it
/// marks the server stopped and waits (bounded at about 2 seconds) for the
/// task to clear its state, close the socket and signal exit before the task
/// deletes itself. The caller must keep the server alive until ``stop()``
/// returns; if the bounded wait ever times out, the task may still be running
/// and a later ``deinit`` would be unsafe until another ``stop()``/wait
/// succeeds (the task also self-deletes with `vTaskDelete(nil)`, which
/// bypasses ARC cleanup of the task's locals once per run — bounded and
/// accepted). Compile the app with `REQUIRES lwip`.
public final class DNSRedirectServer {
    /// The IPv4 address returned in A records.
    public let address: IPv4Address

    /// UDP port the server binds (53 by default).
    public let port: UInt16

    private static let receiveTimeoutMilliseconds: UInt32 = 100
    private static let taskStackSize: UInt32 = 8192
    private static let taskPriority: UInt32 = 5

    private let logger: Logger
    private let controlMutex = ESP.Mutex()
    private let stateMutex = ESP.Mutex()
    // A fresh signal per task run: a restarted server must never consume the
    // exit signal of a previous (already exited) task.
    private var taskExited = ESP.Signal()
    private var generation: UInt64 = 0
    private var socketDescriptor: Int32 = -1
    private var taskHandle: TaskHandle_t?
    private var running = false
    private var stopped = false

    /// Creates a DNS redirect server.
    ///
    /// The socket is not created until ``start()`` is called.
    ///
    /// - Parameters:
    ///   - address: IPv4 address to return for every type-A question.
    ///   - port: UDP port to bind, 1...65535. Defaults to 53 (DNS).
    ///   - logger: Logger used for lifecycle and error messages (the upstream
    ///     example's tag is `example_dns_redirect_server`). Logs:
    ///     `Socket created`, `Socket bound, port <port>`, `Waiting for data`,
    ///     and per-query `Received <n> bytes from <ip> | DNS reply with len: <n>`.
    /// - Throws: `EspError.invalidArg` when `port` is 0.
    public init(
        address: IPv4Address,
        port: UInt16 = 53,
        logger: Logger = Logger(label: "ESPNetwork")
    ) throws(EspError) {
        guard port > 0 else {
            throw EspError.invalidArg
        }
        self.address = address
        self.port = port
        self.logger = logger
    }

    /// Creates and binds the UDP socket and starts the receive task.
    ///
    /// `start()` and ``stop()`` are serialized. Calling `start()` while
    /// already running has no effect; it returns only after the task handle
    /// has been published.
    ///
    /// - Throws: `EspError.invalidState` after ``stop()``; otherwise `EspError`
    ///   with the socket creation/bind/task failure code.
    public func start() throws(EspError) {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        stateMutex.lock()
        if stopped {
            stateMutex.unlock()
            throw EspError.invalidState
        }
        if running {
            stateMutex.unlock()
            return
        }
        stateMutex.unlock()

        let descriptor = shim_network_udp_open()
        guard descriptor >= 0 else {
            logger.error("Unable to create socket")
            throw EspError.fail
        }
        let bindResult = shim_network_udp_bind(descriptor, port)
        guard bindResult == 0 else {
            logger.error("Socket unable to bind: port \(Int(port))")
            _ = shim_network_close(descriptor)
            throw EspError.fail
        }
        logger.info("Socket created")
        logger.info("Socket bound, port \(Int(port))")

        // Hold the state lock across task creation and handle publication so
        // the new task (which starts by taking the state lock) cannot exit and
        // clear `taskHandle` before `start()` stores it.
        stateMutex.lock()
        socketDescriptor = descriptor
        running = true
        generation &+= 1
        taskExited = ESP.Signal()
        var createdTask: TaskHandle_t?
        let taskResult = shim_network_task_create(
            dnsRedirectTaskEntry,
            "dns_server",
            Self.taskStackSize,
            Unmanaged.passUnretained(self).toOpaque(),
            Self.taskPriority,
            &createdTask
        )
        guard taskResult == 1, let createdTask else {
            running = false
            socketDescriptor = -1
            stateMutex.unlock()
            logger.error("Failed to create DNS server task")
            _ = shim_network_close(descriptor)
            throw EspError.noMem
        }
        taskHandle = createdTask
        stateMutex.unlock()
    }

    /// Stops the receive task and closes the UDP socket.
    ///
    /// Idempotent and serialized with ``start()``. Sets the running flag and
    /// waits for the receive task to finish on its own (the 100 ms socket poll
    /// bounds the normal wait; the wait itself is bounded at about 2 seconds).
    /// The task clears the published task handle and closes the socket before
    /// signalling exit. It never deletes a task while it may hold a mutex or
    /// logger lock. The caller must keep the server alive until `stop()`
    /// returns: if the bounded wait times out, the task may still be running,
    /// so keep the server alive and retry `stop()` rather than deallocating it
    /// (a later `deinit` while the task is still live would be unsafe). Each
    /// task run self-deletes with `vTaskDelete(nil)`, bypassing ARC cleanup of
    /// the task's locals once per run (bounded, accepted). Must be called from
    /// the owning task, not from a callback.
    public func stop() {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        stateMutex.lock()
        if stopped && taskHandle == nil {
            // A previous stop already finished the task; the task itself owns
            // closing the socket on exit, so this only covers stop-after-
            // failed-start paths where no task ever ran.
            let descriptor = socketDescriptor
            socketDescriptor = -1
            stateMutex.unlock()
            if descriptor >= 0 {
                _ = shim_network_close(descriptor)
            }
            return
        }
        // Either first stop, or a retry after a timed-out wait (stopped is
        // already true but the task is still running): (re)wait for the task.
        stopped = true
        running = false
        let pendingTask = taskHandle
        let exitSignal = pendingTask != nil ? taskExited : nil
        stateMutex.unlock()

        if let exitSignal {
            if !exitSignal.wait(milliseconds: 2000) {
                logger.warning("Timed out waiting for the DNS server task to stop")
            }
        }

        stateMutex.lock()
        let descriptor = socketDescriptor
        let taskStillRunning = taskHandle != nil
        if !taskStillRunning {
            socketDescriptor = -1
        }
        stateMutex.unlock()

        if descriptor >= 0 && !taskStillRunning {
            _ = shim_network_close(descriptor)
        }
    }

    deinit {
        stop()
    }

    /// Receives datagrams until stopped or a socket error occurs, answering
    /// DNS queries. Runs on the SDK-created FreeRTOS task.
    fileprivate func runReceiveLoop() {
        // The task starts while `start()` still holds the state lock, so this
        // reads the generation and signal published for this task run.
        stateMutex.lock()
        let taskGeneration = generation
        stateMutex.unlock()

        var requestBytes = [UInt8](repeating: 0, count: 128)
        var replyBytes = [UInt8](repeating: 0, count: 256)
        var addressBytes = [CChar](repeating: 0, count: 128)
        // Mirror upstream: log "Waiting for data" before the first receive and
        // again after each datagram, but not on poll timeouts (the 100 ms poll
        // timeout exists only so stop requests are noticed promptly).
        var waitingForData = true

        while true {
            stateMutex.lock()
            let active = running
            let descriptor = socketDescriptor
            stateMutex.unlock()
            if !active || descriptor < 0 {
                break
            }
            if waitingForData {
                logger.info("Waiting for data")
                waitingForData = false
            }
            let waitResult = shim_network_udp_wait_readable(
                descriptor,
                Self.receiveTimeoutMilliseconds
            )
            if waitResult == 0 {
                // Poll timeout: loop back and re-check the running flag.
                continue
            }
            if waitResult < 0 {
                logger.error("recvfrom failed")
                break
            }
            var peer = shim_network_peer_t()
            let received = requestBytes.withUnsafeMutableBufferPointer { requestBuffer in
                addressBytes.withUnsafeMutableBufferPointer { addressBuffer in
                    shim_network_udp_receive(
                        descriptor,
                        requestBuffer.baseAddress,
                        requestBuffer.count - 1,
                        &peer,
                        addressBuffer.baseAddress,
                        addressBuffer.count
                    )
                }
            }
            if received < 0 {
                logger.error("recvfrom failed")
                break
            }
            waitingForData = true
            let requestLength = Int(received)
            var addressText = ""
            addressBytes.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    addressText = String(cString: base)
                }
            }

            let replyLength = replyBytes.withUnsafeMutableBufferPointer { replyBuffer in
                requestBytes.withUnsafeBufferPointer { requestBuffer in
                    makeDNSReply(
                        request: requestBuffer,
                        requestLength: requestLength,
                        reply: replyBuffer,
                        replyCapacity: replyBuffer.count
                    )
                }
            }
            logger.info(
                "Received \(requestLength) bytes from \(addressText) | DNS reply with len: \(replyLength)"
            )
            if replyLength <= 0 {
                logger.error("Failed to prepare a DNS reply")
                continue
            }
            let sendResult = replyBytes.withUnsafeBufferPointer { replyBuffer in
                shim_network_udp_send(
                    descriptor,
                    replyBuffer.baseAddress,
                    replyLength,
                    &peer
                )
            }
            if sendResult < 0 {
                logger.error("Error occurred during sending")
                break
            }
        }

        // Publish task exit before self-deleting: no mutex or logger lock is
        // held here, and stop() waits on the signal for this run before
        // touching state. The task owns closing the socket exactly once: it
        // detaches the descriptor under the state lock (so stop() can never
        // double-close it), closes it, then signals. The generation check
        // keeps a stale task from clearing state, closing a later run's
        // socket, or signalling a later run.
        stateMutex.lock()
        let isCurrentGeneration = generation == taskGeneration
        var descriptorToClose: Int32 = -1
        if isCurrentGeneration {
            running = false
            taskHandle = nil
            descriptorToClose = socketDescriptor
            socketDescriptor = -1
        }
        let exitSignal = isCurrentGeneration ? taskExited : nil
        stateMutex.unlock()
        if descriptorToClose >= 0 {
            _ = shim_network_close(descriptorToClose)
        }
        if let exitSignal {
            exitSignal.send()
        }
        shim_network_task_delete(nil)
    }

    /// Builds the DNS response in `reply` (zero-padded to `replyCapacity`).
    ///
    /// Returns the reply length, `0` for a non-standard query (matching the
    /// upstream component), or `-1` when the query cannot be answered.
    private func makeDNSReply(
        request: UnsafeBufferPointer<UInt8>,
        requestLength: Int,
        reply: UnsafeMutableBufferPointer<UInt8>,
        replyCapacity: Int
    ) -> Int {
        guard requestLength <= replyCapacity, requestLength >= 12 else {
            return -1
        }
        for index in 0..<replyCapacity {
            reply[index] = 0
        }
        for index in 0..<requestLength {
            reply[index] = request[index]
        }

        let flags = (UInt16(reply[2]) << 8) | UInt16(reply[3])
        // Not a standard query (opcode != 0).
        if (flags & 0x7800) != 0 {
            return 0
        }
        // Set the question-response flag in network byte order.
        reply[2] |= 0x80

        let questionCount = Int((UInt16(reply[4]) << 8) | UInt16(reply[5]))
        // Answer count (network byte order): mirrors upstream, which reserves
        // questionCount answers.
        reply[6] = UInt8((questionCount >> 8) & 0xFF)
        reply[7] = UInt8(questionCount & 0xFF)

        let answerSize = 16
        let replyLength = requestLength + questionCount * answerSize
        if replyLength > replyCapacity {
            return -1
        }

        var answerOffset = requestLength
        var questionOffset = 12
        for _ in 0..<questionCount {
            guard let nameEnd = parseDNSName(in: reply, start: questionOffset, limit: requestLength) else {
                return -1
            }
            guard nameEnd + 4 <= requestLength else {
                return -1
            }
            let questionType = (UInt16(reply[nameEnd]) << 8) | UInt16(reply[nameEnd + 1])
            let questionClass = (UInt16(reply[nameEnd + 2]) << 8) | UInt16(reply[nameEnd + 3])
            let questionNameByte = questionOffset

            if questionType == 1 && answerOffset + answerSize <= replyCapacity {
                // Answer name pointer to the question name: 0xC000 | offset.
                let pointer = UInt16(0xC000) | UInt16(questionNameByte)
                reply[answerOffset] = UInt8((pointer >> 8) & 0xFF)
                reply[answerOffset + 1] = UInt8(pointer & 0xFF)
                reply[answerOffset + 2] = UInt8((questionType >> 8) & 0xFF)
                reply[answerOffset + 3] = UInt8(questionType & 0xFF)
                reply[answerOffset + 4] = UInt8((questionClass >> 8) & 0xFF)
                reply[answerOffset + 5] = UInt8(questionClass & 0xFF)
                // TTL 300 seconds.
                reply[answerOffset + 6] = 0
                reply[answerOffset + 7] = 0
                reply[answerOffset + 8] = 1
                reply[answerOffset + 9] = 44
                // Address length 4 and the IPv4 address.
                reply[answerOffset + 10] = 0
                reply[answerOffset + 11] = 4
                reply[answerOffset + 12] = address.octets[0]
                reply[answerOffset + 13] = address.octets[1]
                reply[answerOffset + 14] = address.octets[2]
                reply[answerOffset + 15] = address.octets[3]
                answerOffset += answerSize
            }
            questionOffset = nameEnd + 4
        }
        return replyLength
    }

    /// Returns the offset just past the zero-length root label of a DNS name.
    private func parseDNSName(
        in bytes: UnsafeMutableBufferPointer<UInt8>,
        start: Int,
        limit: Int
    ) -> Int? {
        var offset = start
        var nameLength = 0
        while true {
            guard offset < limit else { return nil }
            let labelLength = Int(bytes[offset])
            if labelLength == 0 {
                return offset + 1
            }
            if (labelLength & 0xC0) != 0 {
                return nil
            }
            nameLength += labelLength + 1
            if nameLength > 255 {
                return nil
            }
            offset += labelLength + 1
            if offset > limit {
                return nil
            }
        }
    }
}

/// C-compatible FreeRTOS task entry for a ``DNSRedirectServer``.
private func dnsRedirectTaskEntry(_ argument: UnsafeMutableRawPointer?) {
    guard let argument else { return }
    let server = Unmanaged<DNSRedirectServer>.fromOpaque(argument).takeUnretainedValue()
    server.runReceiveLoop()
}
