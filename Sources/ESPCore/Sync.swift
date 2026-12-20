//
//  Sync.swift
//  ESPCore
//
//  FreeRTOS mutex and signal wrappers over the CESPShims C helpers.
//

import CESPShims

extension ESP {
    /// A FreeRTOS mutex for guarding state shared between tasks.
    ///
    /// ```swift
    /// let mutex = ESP.Mutex()
    /// mutex.withLock {
    ///     counter += 1
    /// }
    /// ```
    public final class Mutex: @unchecked Sendable {
        private let raw: OpaquePointer

        public init() {
            raw = shim_mutex_create()
        }

        deinit {
            shim_mutex_destroy(raw)
        }

        /// Blocks until the mutex is acquired.
        public func lock() {
            shim_mutex_lock(raw)
        }

        /// Releases the mutex.
        public func unlock() {
            shim_mutex_unlock(raw)
        }

        /// Runs `body` while holding the mutex.
        public func withLock<T>(_ body: () throws -> T) rethrows -> T {
            lock()
            defer { unlock() }
            return try body()
        }
    }

    /// A binary semaphore for cross-task signalling: one task waits, another
    /// (often an event-handler callback) sends.
    ///
    /// ```swift
    /// let gotIP = ESP.Signal()
    /// // ... in an event callback: gotIP.send()
    /// if gotIP.wait(milliseconds: 1000) { ... }
    /// ```
    public final class Signal: @unchecked Sendable {
        private let raw: OpaquePointer

        public init() {
            raw = shim_signal_create()
        }

        deinit {
            shim_signal_destroy(raw)
        }

        /// Wakes one waiter.
        public func send() {
            shim_signal_send(raw)
        }

        /// Blocks up to `milliseconds` for a send. Returns false on timeout.
        @discardableResult
        public func wait(milliseconds: UInt32) -> Bool {
            shim_signal_wait(raw, shim_ms_to_ticks(milliseconds)) == pdTRUE
        }
    }
}
