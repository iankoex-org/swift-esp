import CESPShims

extension ESP {
    /// A fixed-capacity FreeRTOS queue carrying `Int32` messages between
    /// tasks, mirroring POSIX message-queue send/receive semantics for a
    /// single integer payload.
    ///
    /// Messages are copied by value into the queue; the queue is safe to use
    /// from multiple tasks. `send` and `receive` block the calling task until
    /// a slot/message is available or the timeout expires.
    ///
    /// ```swift
    /// let queue = try ESP.MessageQueue(capacity: 10)
    /// queue.send(42) // returns true when queued
    /// let value = queue.receive(timeoutMilliseconds: 1000)
    /// ```
    public final class MessageQueue {
        private let mutex = ESP.Mutex()
        private var raw: OpaquePointer?
        private var isClosed = false
        private var inFlightCount = 0

        /// Creates an empty queue.
        ///
        /// - Parameter capacity: Maximum number of pending messages (at least
        ///   1).
        /// - Throws: `EspError.invalidArg` when capacity is not positive,
        ///   `EspError.noMem` when FreeRTOS cannot allocate the queue.
        public init(capacity: Int) throws(EspError) {
            guard capacity > 0, let length = UInt32(exactly: capacity) else {
                throw EspError.invalidArg
            }
            guard let created = shim_queue_create(
                length,
                UInt32(MemoryLayout<Int32>.size)
            ) else {
                throw EspError.noMem
            }
            self.raw = created
        }

        deinit {
            close()
        }

        /// Claims the raw queue for one send/receive call, or returns `nil`
        /// when closed. The claim is released by `release()` so `close()`
        /// never deletes the queue underneath an in-flight call.
        private func claim() -> OpaquePointer? {
            mutex.withLock {
                guard !isClosed, let raw else { return nil }
                inFlightCount += 1
                return raw
            }
        }

        private func release() {
            mutex.withLock {
                inFlightCount -= 1
            }
        }

        /// Sends one message, waiting up to `timeoutMilliseconds` when full.
        ///
        /// - Parameters:
        ///   - value: The message to enqueue.
        ///   - timeoutMilliseconds: Maximum block time, or `nil` to wait until
        ///     space is available. `0` tries once without blocking. An explicit
        ///     `UInt32.max` also means wait forever (the queue shim's
        ///     `portMAX_DELAY` sentinel), exactly like `nil`.
        /// - Returns: `true` when the message was queued, `false` on timeout
        ///   or when the queue has been closed.
        @discardableResult
        public func send(
            _ value: Int32,
            timeoutMilliseconds: UInt32? = nil
        ) -> Bool {
            guard let raw = claim() else { return false }
            defer { release() }
            var message = value
            let ticks = timeoutMilliseconds ?? UInt32.max
            return shim_queue_send(raw, &message, ticks) == 1
        }

        /// Receives one message, waiting up to `timeoutMilliseconds`.
        ///
        /// - Parameter timeoutMilliseconds: Maximum block time, or `nil` to
        ///   wait until a message arrives. `0` polls without blocking. An
        ///   explicit `UInt32.max` also means wait forever (the queue shim's
        ///   `portMAX_DELAY` sentinel), exactly like `nil`.
        /// - Returns: The received message, or `nil` on timeout, or when the
        ///   queue was already closed before this call started.
        public func receive(timeoutMilliseconds: UInt32? = nil) -> Int32? {
            guard let raw = claim() else { return nil }
            defer { release() }
            var message: Int32 = 0
            let ticks = timeoutMilliseconds ?? UInt32.max
            guard shim_queue_receive(raw, &message, ticks) == 1 else {
                return nil
            }
            return message
        }

        /// Deletes the queue.
        ///
        /// Safe to call more than once; after `close()`, `send` returns
        /// `false` and `receive` returns `nil` without touching the deleted
        /// queue. `close()` first marks the queue closed so no new call
        /// starts, then waits for calls already in flight to return before
        /// deleting it.
        ///
        /// Important: `vQueueDelete` does **not** wake tasks blocked in
        /// `send`/`receive`, so `close()` cannot interrupt a blocked caller;
        /// it waits until that call returns on its own (message/slot
        /// available or its timeout expires). Do not call `close()` while a
        /// task is blocked in `send`/`receive` with no timeout expecting it
        /// to wake up — use a bounded timeout for such calls, or quiesce the
        /// waiters first.
        public func close() {
            let rawToDelete: OpaquePointer? = mutex.withLock {
                if isClosed {
                    return nil
                }
                isClosed = true
                let current = raw
                raw = nil
                return current
            }
            guard let rawToDelete else { return }
            // Poll with a tick-safe delay: 1 ms is 0 ticks at 100 Hz and
            // would spin without yielding; 10 ms is at least one tick.
            while mutex.withLock({ inFlightCount }) > 0 {
                ESP.delay(milliseconds: 10)
            }
            shim_queue_delete(rawToDelete)
        }
    }
}
