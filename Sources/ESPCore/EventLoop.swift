import CESPIDF
import CESPShims

/// Interned storage for one event-base name. ESP-IDF compares event bases by
/// raw `const char*` pointer and never copies or interns them, so every
/// `EventBase` with the same name must hand ESP-IDF the identical buffer
/// address. The registry below keeps one box per name for the lifetime of
/// the process (a small, bounded leak per distinct name), which gives equal
/// names one stable C string.
private final class EventBaseBox: @unchecked Sendable {
    let storage: [CChar]

    init(name: String) {
        self.storage = Array(name.utf8CString)
    }
}

private final class EventBaseRegistryState: @unchecked Sendable {
    // A small linear list instead of a Dictionary<String, ...>: interning only
    // happens when an EventBase is created, the number of distinct names is a
    // handful, and byte comparison avoids pulling Swift's String hashing and
    // Unicode normalization tables into the firmware image (which cost
    // >100 KB of rodata).
    var boxes: [EventBaseBox] = []
}

/// Compares two NUL-terminated C-string byte arrays without String hashing or
/// Unicode normalization.
private func eventBaseNamesEqual(_ lhs: [CChar], _ rhs: [CChar]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var index = 0
    while index < lhs.count {
        if lhs[index] != rhs[index] { return false }
        index += 1
    }
    return true
}

private enum EventBaseRegistry {
    static let mutex = ESP.Mutex()
    static let state = EventBaseRegistryState()

    static func intern(_ name: String) -> EventBaseBox {
        mutex.lock()
        defer { mutex.unlock() }
        let candidate = Array(name.utf8CString)
        var index = 0
        while index < state.boxes.count {
            let existing = state.boxes[index]
            if eventBaseNamesEqual(existing.storage, candidate) {
                return existing
            }
            index += 1
        }
        let box = EventBaseBox(name: name)
        state.boxes.append(box)
        return box
    }
}

/// Identifies an event family (an ESP-IDF `esp_event_base_t`).
///
/// Names are interned process-wide: two `EventBase` values created with the
/// same name share the same underlying C string, so registering a handler
/// with one value and posting with another (freshly constructed) value still
/// dispatches, just like the `ESP_EVENT_DEFINE_BASE` symbol in C examples.
public struct EventBase: Sendable {
    private let box: EventBaseBox

    /// Creates an event base with the given name.
    ///
    /// - Parameter name: Event base identifier, for example `"TIMER_EVENTS"`.
    public init(_ name: String) {
        self.box = EventBaseRegistry.intern(name)
    }

    fileprivate func withPointer<T>(_ body: (UnsafePointer<CChar>?) -> T) -> T {
        box.storage.withUnsafeBufferPointer { buffer in
            body(buffer.baseAddress)
        }
    }
}

/// An event delivered to an event-loop handler.
public struct Event: Sendable {
    /// The name of the event base that posted the event.
    public let base: String

    /// The event identifier within `base`.
    public let id: Int32

    /// The 32-bit payload posted with the event, or `nil` when the event was
    /// posted without data.
    public let intValue: Int32?

    init(base: String, id: Int32, intValue: Int32?) {
        self.base = base
        self.id = id
        self.intValue = intValue
    }
}

/// Storage for a Swift event handler. ESP-IDF keeps only an unretained
/// pointer to it, so the owning ``EventHandlerToken`` retains the box until
/// the handler is unregistered.
private final class EventHandlerBox {
    let handler: (Event) -> Void

    init(handler: @escaping (Event) -> Void) {
        self.handler = handler
    }
}

private func espEventHandlerTrampoline(
    _ argument: UnsafeMutableRawPointer?,
    _ eventBase: UnsafePointer<CChar>?,
    _ eventID: Int32,
    _ eventData: UnsafeMutableRawPointer?
) {
    guard let argument else { return }
    let box = Unmanaged<EventHandlerBox>.fromOpaque(argument).takeUnretainedValue()
    let baseName = eventBase.map { String(cString: $0) } ?? ""
    var intValue: Int32?
    if let eventData {
        let bytes = eventData.assumingMemoryBound(to: UInt8.self)
        let value = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        intValue = Int32(bitPattern: value)
    }
    // ESP-IDF passes the box pointer back unretained; retain it for the whole
    // callback so a concurrent removeHandler()/token release from another
    // task cannot free the box or its closure underneath this invocation.
    withExtendedLifetime(box) {
        box.handler(Event(base: baseName, id: eventID, intValue: intValue))
    }
}

/// A token returned by ``EventLoop/addHandler(for:eventID:handler:)``.
///
/// Keep the token until the handler is no longer needed, then call ``remove()``
/// (or release the token) to unregister it. Tokens created by a loop that is
/// later destroyed are invalidated by ``EventLoop/destroy()``.
public final class EventHandlerToken {
    fileprivate let box: EventHandlerBox
    fileprivate var instance: esp_event_handler_instance_t?
    private let eventBase: EventBase?
    private let eventID: Int32
    // Stored unretained to avoid the retain cycle EventLoop -> tokens -> loop;
    // Embedded Swift does not allow `weak`. EventLoop.deinit calls destroy(),
    // which invalidates outstanding tokens (clearing this pointer).
    private var loopPointer: UnsafeMutableRawPointer?
    private var isActive = true

    fileprivate var resolvedLoop: EventLoop? {
        guard let pointer = loopPointer else { return nil }
        return Unmanaged<EventLoop>.fromOpaque(pointer).takeUnretainedValue()
    }

    fileprivate init(
        box: EventHandlerBox,
        instance: esp_event_handler_instance_t?,
        eventBase: EventBase?,
        eventID: Int32,
        loop: EventLoop
    ) {
        self.box = box
        self.instance = instance
        self.eventBase = eventBase
        self.eventID = eventID
        self.loopPointer = Unmanaged.passUnretained(loop).toOpaque()
    }

    deinit {
        remove()
    }

    /// Unregisters the handler.
    ///
    /// Safe to call more than once. Does not block for a callback that is
    /// already running.
    public func remove() {
        let owningLoop = resolvedLoop
        owningLoop?.removeHandler(self)
    }

    fileprivate func unregister() {
        guard isActive else { return }
        isActive = false
        defer {
            instance = nil
            loopPointer = nil
        }
        guard let instance, let loop = resolvedLoop else { return }
        if let eventBase {
            eventBase.withPointer { basePointer in
                if loop.isDefaultLoop {
                    _ = esp_event_handler_instance_unregister(
                        basePointer,
                        eventID,
                        instance
                    )
                } else if let handle = loop.handle {
                    _ = esp_event_handler_instance_unregister_with(
                        handle,
                        basePointer,
                        eventID,
                        instance
                    )
                }
            }
        } else {
            if loop.isDefaultLoop {
                _ = esp_event_handler_instance_unregister(nil, eventID, instance)
            } else if let handle = loop.handle {
                _ = esp_event_handler_instance_unregister_with(
                    handle,
                    nil,
                    eventID,
                    instance
                )
            }
        }
    }

    fileprivate func invalidate() {
        isActive = false
        instance = nil
        loopPointer = nil
    }
}

/// An ESP-IDF event loop (`esp_event`), either a user loop created with
/// ``init(queueSize:taskName:taskPriority:taskStackSize:taskCore:)`` or the
/// default loop from ``createDefault()``.
///
/// Handlers run on the loop's dedicated task when one is configured, or on
/// whichever task calls ``run(timeoutMilliseconds:)`` for a loop without a
/// task. Handlers are plain Swift closures and must return promptly; do not
/// block in them.
///
/// Event payloads are optional 32-bit integers (`intValue`). Posting copies
/// the value into the event loop queue.
public final class EventLoop {
    fileprivate var handle: esp_event_loop_handle_t?
    fileprivate let isDefaultLoop: Bool
    private let mutex = ESP.Mutex()
    private var tokens: [EventHandlerToken] = []
    private var destroyed = false
    // ESP-IDF keeps `loop->name` pointing at the task_name passed to
    // esp_event_loop_create(); retain the bytes for the loop's lifetime so
    // profiling/dump paths never read freed memory (FreeRTOS itself copies
    // the task name).
    private let retainedTaskNameBytes: [CChar]?

    /// Creates a user event loop.
    ///
    /// - Parameters:
    ///   - queueSize: Maximum number of queued events (at least 1).
    ///   - taskName: Name of the dedicated dispatch task. Pass `nil` to create
    ///     a loop without a task; dispatch it manually with
    ///     ``run(timeoutMilliseconds:)``.
    ///   - taskPriority: Priority of the dispatch task.
    ///   - taskStackSize: Stack size of the dispatch task in bytes.
    ///   - taskCore: Core to pin the dispatch task to, or `nil` for no
    ///     affinity.
    /// - Throws: `EspError` when ESP-IDF cannot create the loop or its task.
    public init(
        queueSize: Int = 16,
        taskName: String? = nil,
        taskPriority: UInt32 = 5,
        taskStackSize: Int = 3072,
        taskCore: Int? = nil
    ) throws(EspError) {
        guard queueSize > 0, let queueSize32 = Int32(exactly: queueSize) else {
            throw EspError.invalidArg
        }
        guard let stackSize = UInt32(exactly: taskStackSize) else {
            throw EspError.invalidArg
        }
        let resolvedCore: BaseType_t
        if let taskCore {
            guard let core = Int32(exactly: taskCore) else {
                throw EspError.invalidArg
            }
            resolvedCore = core
        } else {
            resolvedCore = shim_task_no_affinity()
        }
        var args = esp_event_loop_args_t()
        args.queue_size = queueSize32
        args.task_priority = taskPriority
        args.task_stack_size = stackSize
        args.task_core_id = resolvedCore
        var created: esp_event_loop_handle_t?
        let result: esp_err_t
        let nameBytes = taskName.map { Array($0.utf8CString) }
        if let nameBytes {
            result = nameBytes.withUnsafeBufferPointer { buffer -> esp_err_t in
                args.task_name = buffer.baseAddress
                return esp_event_loop_create(&args, &created)
            }
        } else {
            args.task_name = nil
            result = esp_event_loop_create(&args, &created)
        }
        guard result == EspError.ok.code, let created else {
            throw EspError(
                code: result == EspError.ok.code ? EspError.fail.code : result
            )
        }
        self.handle = created
        self.isDefaultLoop = false
        self.retainedTaskNameBytes = nameBytes
    }

    private init(defaultLoop token: Void) {
        _ = token
        self.handle = nil
        self.isDefaultLoop = true
        self.retainedTaskNameBytes = nil
    }

    deinit {
        destroy()
    }

    /// Creates (or returns a wrapper for) the process-wide default event loop.
    ///
    /// - Throws: `EspError` when ESP-IDF cannot create the default loop, for
    ///   example because it already exists.
    public static func createDefault() throws(EspError) -> EventLoop {
        let result = esp_event_loop_create_default()
        guard result == EspError.ok.code else { throw EspError(code: result) }
        return EventLoop(defaultLoop: ())
    }

    /// Registers `handler` for events from `base` with `eventID`.
    ///
    /// - Parameters:
    ///   - base: The event base to listen to, or `nil` for events from any
    ///     base.
    ///   - eventID: The event identifier, or `nil` for any event of `base`.
    ///   - handler: Closure invoked for each matching event. Runs on the
    ///     loop's dispatch task (or the task calling `run`).
    /// - Returns: A token that unregisters the handler in `remove()`/`deinit`.
    /// - Throws: `EspError` when the loop is destroyed or ESP-IDF rejects the
    ///   registration.
    public func addHandler(
        for base: EventBase? = nil,
        eventID: Int32? = nil,
        handler: @escaping (Event) -> Void
    ) throws(EspError) -> EventHandlerToken {
        mutex.lock()
        defer { mutex.unlock() }
        guard !destroyed else { throw EspError.invalidState }
        let resolvedID = eventID ?? -1
        let box = EventHandlerBox(handler: handler)
        let boxPointer = Unmanaged.passUnretained(box).toOpaque()
        var instance: esp_event_handler_instance_t?
        let result: esp_err_t
        if isDefaultLoop {
            if let base {
                result = base.withPointer { basePointer in
                    esp_event_handler_instance_register(
                        basePointer,
                        resolvedID,
                        espEventHandlerTrampoline,
                        boxPointer,
                        &instance
                    )
                }
            } else {
                result = esp_event_handler_instance_register(
                    nil,
                    resolvedID,
                    espEventHandlerTrampoline,
                    boxPointer,
                    &instance
                )
            }
        } else if let handle {
            if let base {
                result = base.withPointer { basePointer in
                    esp_event_handler_instance_register_with(
                        handle,
                        basePointer,
                        resolvedID,
                        espEventHandlerTrampoline,
                        boxPointer,
                        &instance
                    )
                }
            } else {
                result = esp_event_handler_instance_register_with(
                    handle,
                    nil,
                    resolvedID,
                    espEventHandlerTrampoline,
                    boxPointer,
                    &instance
                )
            }
        } else {
            throw EspError.invalidState
        }
        guard result == EspError.ok.code, let instance else {
            throw EspError(
                code: result == EspError.ok.code ? EspError.fail.code : result
            )
        }
        let token = EventHandlerToken(
            box: box,
            instance: instance,
            eventBase: base,
            eventID: resolvedID,
            loop: self
        )
        tokens.append(token)
        return token
    }

    /// Unregisters the handler represented by `token`.
    ///
    /// Safe to call more than once and from any task.
    public func removeHandler(_ token: EventHandlerToken) {
        mutex.lock()
        if let index = tokens.firstIndex(where: { $0 === token }) {
            tokens.remove(at: index)
        }
        mutex.unlock()
        token.unregister()
    }

    /// Posts an event without payload.
    ///
    /// Blocks until there is room in the loop queue.
    ///
    /// - Parameters:
    ///   - base: Event base to post under.
    ///   - eventID: Event identifier.
    /// - Throws: `EspError` when the loop is destroyed or the post fails.
    public func post(base: EventBase, eventID: Int32) throws(EspError) {
        guard !destroyed else { throw EspError.invalidState }
        let result = base.withPointer { basePointer -> esp_err_t in
            if isDefaultLoop {
                return esp_event_post(
                    basePointer,
                    eventID,
                    nil,
                    0,
                    UInt32.max
                )
            }
            guard let handle else { return EspError.invalidState.code }
            return esp_event_post_to(
                handle,
                basePointer,
                eventID,
                nil,
                0,
                UInt32.max
            )
        }
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Posts an event carrying one `Int32` value.
    ///
    /// Blocks until there is room in the loop queue. The value is copied by
    /// ESP-IDF and delivered as `Event.intValue`.
    ///
    /// - Parameters:
    ///   - base: Event base to post under.
    ///   - eventID: Event identifier.
    ///   - intValue: Payload value.
    /// - Throws: `EspError` when the loop is destroyed or the post fails.
    public func post(base: EventBase, eventID: Int32, intValue: Int32) throws(EspError) {
        guard !destroyed else { throw EspError.invalidState }
        var value = intValue
        let result = base.withPointer { basePointer -> esp_err_t in
            if isDefaultLoop {
                return esp_event_post(
                    basePointer,
                    eventID,
                    &value,
                    MemoryLayout<Int32>.size,
                    UInt32.max
                )
            }
            guard let handle else { return EspError.invalidState.code }
            return esp_event_post_to(
                handle,
                basePointer,
                eventID,
                &value,
                MemoryLayout<Int32>.size,
                UInt32.max
            )
        }
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Dispatches queued events for a loop created without a dedicated task.
    ///
    /// Blocks the calling task for up to `timeoutMilliseconds`, running
    /// handlers for events that arrive in that window.
    ///
    /// - Parameter timeoutMilliseconds: Maximum time to wait for an event.
    /// - Throws: `EspError` when the loop is destroyed or ESP-IDF fails.
    public func run(timeoutMilliseconds: UInt32) throws(EspError) {
        guard !destroyed, !isDefaultLoop, let handle else {
            throw EspError.invalidState
        }
        let result = esp_event_loop_run(handle, shim_ms_to_ticks(timeoutMilliseconds))
        guard result == EspError.ok.code else { throw EspError(code: result) }
    }

    /// Deletes the loop and invalidates all outstanding handler tokens.
    ///
    /// Safe to call more than once. For the default loop this deletes the
    /// ESP-IDF default loop; subsystems that rely on it stop receiving events.
    public func destroy() {
        mutex.lock()
        if destroyed {
            mutex.unlock()
            return
        }
        destroyed = true
        let outstanding = tokens
        tokens.removeAll()
        let handleToDelete = handle
        handle = nil
        mutex.unlock()
        for token in outstanding {
            token.invalidate()
        }
        if isDefaultLoop {
            _ = esp_event_loop_delete_default()
        } else if let handleToDelete {
            _ = esp_event_loop_delete(handleToDelete)
        }
    }
}
