import CESPIDF
import CESPShims

/// Holds the closure and completion signal of a created FreeRTOS task. The
/// `ESP.Task` object and the task trampoline each keep a reference to it, so
/// it stays alive until the closure returns and completion is signalled.
private final class TaskBox {
    let body: () -> Void
    let completion = ESP.Signal()

    init(body: @escaping () -> Void) {
        self.body = body
    }
}

/// C entry point passed to `xTaskCreate`. Takes ownership of the retained
/// `TaskBox` argument.
///
/// FreeRTOS requires a task function to never return; after the closure
/// returns and completion is signalled, the task deletes itself with
/// `vTaskDelete(NULL)` instead of returning to the scheduler.
private func espTaskTrampoline(_ argument: UnsafeMutableRawPointer?) {
    guard let argument else {
        shim_task_delete_current()
        return
    }
    let box = Unmanaged<TaskBox>.fromOpaque(argument).takeRetainedValue()
    box.body()
    box.completion.send()
    // Keep `box` (closure and completion signal) alive until this task deletes
    // itself; this call does not return.
    withExtendedLifetime(box) {
        shim_task_delete_current()
    }
}

extension ESP {
    /// The priority of the calling FreeRTOS task.
    public static var currentTaskPriority: UInt32 {
        UInt32(shim_task_priority(nil))
    }

    /// The name of the calling FreeRTOS task.
    public static var currentTaskName: String {
        guard let name = shim_task_name(nil) else { return "" }
        return String(cString: name)
    }

    /// Free stack bytes remaining on the calling task's high-water mark, as
    /// reported by `uxTaskGetStackHighWaterMark`.
    public static var currentTaskFreeStackBytes: UInt32 {
        shim_task_stack_high_water_mark(nil)
    }

    /// A numeric identifier for the calling task, suitable for logging.
    public static var currentTaskIdentifier: UInt {
        UInt(shim_task_handle_id(shim_current_task_handle()))
    }

    /// A FreeRTOS task created from a Swift closure.
    ///
    /// The closure runs on its own task and may block or loop. When the
    /// closure returns, the task signals completion and then deletes itself
    /// (it never returns to the FreeRTOS scheduler); call ``join()`` (or
    /// ``waitForCompletion(timeoutMilliseconds:)``) to wait for that moment.
    /// After completion the stored task handle is stale and must not be
    /// passed to operations that dereference it (for example
    /// ``ESP/printHeapOverview(for:)``).
    ///
    /// ```swift
    /// let worker = try ESP.Task(name: "worker", stackSize: 3072) {
    ///     ESP.delay(milliseconds: 500)
    /// }
    /// worker.join()
    /// ```
    public final class Task {
        /// Raw task handle, used internally by `ESPCore` helpers.
        let handle: TaskHandle_t?
        private let box: TaskBox
        private let joinedMutex = ESP.Mutex()
        private var joined = false

        /// Creates and starts a task.
        ///
        /// - Parameters:
        ///   - name: FreeRTOS task name (copied by FreeRTOS).
        ///   - stackSize: Stack size in bytes (ESP-IDF measures task stacks
        ///     in bytes, not words).
        ///   - priority: FreeRTOS priority, higher numbers run first.
        ///   - body: Closure executed on the new task. When it returns, the
        ///     task signals completion and deletes itself.
        /// - Throws: `EspError` when FreeRTOS cannot allocate the task.
        public init(
            name: String,
            stackSize: Int = 4096,
            priority: UInt32 = 5,
            body: @escaping () -> Void
        ) throws(EspError) {
            guard stackSize > 0, let stackSize32 = UInt32(exactly: stackSize) else {
                throw EspError.invalidArg
            }
            let box = TaskBox(body: body)
            let argument = Unmanaged.passRetained(box).toOpaque()
            let nameBytes = Array(name.utf8CString)
            var created: TaskHandle_t?
            let result = nameBytes.withUnsafeBufferPointer { buffer -> BaseType_t in
                shim_x_task_create(
                    espTaskTrampoline,
                    buffer.baseAddress,
                    stackSize32,
                    argument,
                    priority,
                    &created
                )
            }
            guard result == 1 else {
                Unmanaged<TaskBox>.fromOpaque(argument).release()
                throw EspError(code: EspError.fail.code)
            }
            self.box = box
            self.handle = created
        }

        /// A numeric identifier for this task (its FreeRTOS task handle),
        /// suitable for logging.
        public var identifier: UInt {
            handle.map { UInt(shim_task_handle_id($0)) } ?? 0
        }

        /// Waits until the task's closure has returned and completion has been
        /// signalled.
        ///
        /// Blocks the calling task. The task deletes itself immediately after
        /// signalling completion, so once this returns the stored FreeRTOS
        /// handle is stale. Calling `join()` more than once has no further
        /// effect.
        public func join() {
            _ = waitForCompletion(timeoutMilliseconds: nil)
        }

        /// Waits up to `timeoutMilliseconds` for the task's closure to return
        /// and completion to be signalled.
        ///
        /// The task deletes itself right after signalling, so a `true` result
        /// means the closure has finished (the self-delete may still be
        /// completing); the stored FreeRTOS handle must not be used
        /// afterwards.
        ///
        /// - Parameter timeoutMilliseconds: Maximum wait, or `nil` to wait
        ///   indefinitely.
        /// - Returns: `true` if the task has completed, `false` on timeout.
        public func waitForCompletion(timeoutMilliseconds: UInt32? = nil) -> Bool {
            if isJoined { return true }
            if let timeoutMilliseconds {
                let deadline = ESP.microsecondsSinceBoot
                    &+ UInt64(timeoutMilliseconds) * 1000
                while true {
                    if isJoined { return true }
                    let now = ESP.microsecondsSinceBoot
                    if now >= deadline {
                        if box.completion.wait(milliseconds: 0) {
                            markJoined()
                            return true
                        }
                        return isJoined
                    }
                    let remainingMilliseconds = (deadline - now + 999) / 1000
                    let slice = UInt32(min(UInt64(250), remainingMilliseconds))
                    if box.completion.wait(milliseconds: slice) {
                        markJoined()
                        return true
                    }
                }
            }
            while !isJoined {
                if box.completion.wait(milliseconds: 250) {
                    markJoined()
                    return true
                }
            }
            return true
        }

        private var isJoined: Bool {
            joinedMutex.withLock { joined }
        }

        private func markJoined() {
            joinedMutex.withLock { joined = true }
        }
    }

    /// Prints the per-task heap overview for every tracked task.
    ///
    /// Output goes to the console via `stdout`, matching ESP-IDF's
    /// `heap_caps_print_all_task_stat_overview`. Requires
    /// `CONFIG_HEAP_TASK_TRACKING=y`.
    public static func printAllTaskHeapOverview() {
        shim_heap_print_all_task_stat_overview()
    }

    /// Prints the per-task heap overview for `task`.
    ///
    /// Requires `CONFIG_HEAP_TASK_TRACKING=y`. The task self-deletes as soon
    /// as its closure returns, and FreeRTOS may recycle the stored handle, so
    /// call this only while the task is still running (before
    /// `join()`/`waitForCompletion` reports completion); afterwards the handle
    /// may refer to a different task or to nothing.
    public static func printHeapOverview(for task: Task) {
        guard let handle = task.handle else { return }
        shim_heap_print_single_task_stat_overview(handle)
    }

    /// Prints detailed per-task heap statistics for every tracked task.
    ///
    /// Requires `CONFIG_HEAP_TASK_TRACKING=y`. Deleted tasks are included when
    /// `CONFIG_HEAP_TRACK_DELETED_TASKS=y`.
    public static func printAllTaskHeapStatistics() {
        shim_heap_print_all_task_stat()
    }

    /// Prints detailed per-task heap statistics for `task`.
    ///
    /// Requires `CONFIG_HEAP_TASK_TRACKING=y`. The task self-deletes as soon
    /// as its closure returns, and FreeRTOS may recycle the stored handle, so
    /// call this only while the task is still running (before
    /// `join()`/`waitForCompletion` reports completion); afterwards the handle
    /// may refer to a different task or to nothing.
    public static func printHeapStatistics(for task: Task) {
        guard let handle = task.handle else { return }
        shim_heap_print_single_task_stat(handle)
    }

    /// Returns a 32-bit hardware random value (`esp_random`).
    public static func random() -> UInt32 {
        esp_random()
    }
}
