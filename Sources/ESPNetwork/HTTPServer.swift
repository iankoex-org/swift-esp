import CESPNetwork
import ESPCore

/// An HTTP request method handled by ``HTTPServer``.
public enum HTTPMethod: Sendable, Equatable {
    /// `GET`
    case get
    /// `POST`
    case post
    /// `PUT`
    case put
    /// `DELETE`
    case delete
    /// Any other or unrecognized request method.
    case unknown

    init(cValue: Int32) {
        switch cValue {
        case Int32(HTTP_GET.rawValue):
            self = .get
        case Int32(HTTP_POST.rawValue):
            self = .post
        case Int32(HTTP_PUT.rawValue):
            self = .put
        case Int32(HTTP_DELETE.rawValue):
            self = .delete
        default:
            self = .unknown
        }
    }

    var cValue: httpd_method_t? {
        switch self {
        case .get: return HTTP_GET
        case .post: return HTTP_POST
        case .put: return HTTP_PUT
        case .delete: return HTTP_DELETE
        case .unknown: return nil
        }
    }
}

/// A parsed HTTP request passed to a server handler.
///
/// A request value is only valid for the duration of its handler call. Copy
/// any fields you need to keep.
public struct HTTPRequest: Sendable {
    /// The request method.
    public let method: HTTPMethod

    /// The request URI (for example `"/hello"`).
    public let uri: String

    /// Declared request body length in bytes.
    public let contentLength: Int

    init(method: HTTPMethod, uri: String, contentLength: Int) {
        self.method = method
        self.uri = uri
        self.contentLength = contentLength
    }
}

/// The response to an HTTP request, passed to a server handler.
///
/// Response objects are created by the SDK for each request and are only valid
/// inside the handler that received them. Methods are not thread-safe and must
/// be called from that handler (the HTTP server task).
public final class HTTPResponse {
    private let request: UnsafeMutablePointer<httpd_req_t>
    private var retainedStrings: [UnsafeMutablePointer<CChar>] = []

    init(request: UnsafeMutablePointer<httpd_req_t>) {
        self.request = request
    }

    deinit {
        for pointer in retainedStrings {
            pointer.deallocate()
        }
    }

    private static func containsLineBreak(_ text: String) -> Bool {
        for byte in text.utf8 {
            if byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n") {
                return true
            }
        }
        return false
    }

    private func retain(_ text: String) -> UnsafePointer<CChar> {
        let bytes = Array(text.utf8)
        let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count + 1)
        for (index, byte) in bytes.enumerated() {
            pointer[index] = CChar(bitPattern: byte)
        }
        pointer[bytes.count] = 0
        retainedStrings.append(pointer)
        return UnsafePointer(pointer)
    }

    /// Sets the HTTP status line, for example `"303 See Other"`.
    ///
    /// The default status is `"200 OK"`. The status is sent with the next
    /// ``send(_:)`` call. Status text containing CR or LF is rejected.
    ///
    /// - Parameter status: Non-empty status code and reason phrase without
    ///   line breaks.
    /// - Throws: `EspError.invalidArg` for empty or line-breaking text;
    ///   otherwise `EspError` when the HTTP server rejects the status text.
    public func setStatus(_ status: String) throws(EspError) {
        guard !status.isEmpty, !HTTPResponse.containsLineBreak(status) else {
            throw EspError.invalidArg
        }
        let result = httpd_resp_set_status(request, retain(status))
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }

    /// Sets the `Content-Type` response header, for example `"text/html"`.
    ///
    /// Content type text containing CR or LF is rejected.
    ///
    /// - Parameter contentType: Non-empty MIME type text without line breaks.
    /// - Throws: `EspError.invalidArg` for empty or line-breaking text;
    ///   otherwise `EspError` when the HTTP server rejects the content type.
    public func setContentType(_ contentType: String) throws(EspError) {
        guard !contentType.isEmpty, !HTTPResponse.containsLineBreak(contentType) else {
            throw EspError.invalidArg
        }
        let result = httpd_resp_set_type(request, retain(contentType))
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }

    /// Adds a response header field.
    ///
    /// The header name and value must be non-empty and must not contain CR or
    /// LF characters.
    ///
    /// - Parameters:
    ///   - name: Header field name (for example `"Location"`).
    ///   - value: Header field value (for example `"/"`).
    /// - Throws: `EspError.invalidArg` for empty or line-breaking name/value;
    ///   otherwise `EspError` when the header limit is exceeded or the header
    ///   is invalid.
    public func setHeader(name: String, value: String) throws(EspError) {
        guard !name.isEmpty, !value.isEmpty,
            !HTTPResponse.containsLineBreak(name),
            !HTTPResponse.containsLineBreak(value) else {
            throw EspError.invalidArg
        }
        let result = httpd_resp_set_hdr(request, retain(name), retain(value))
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }

    /// Sends the complete response body as UTF-8 text.
    ///
    /// The response is finished after this call; do not send again for the
    /// same request.
    ///
    /// - Parameter body: Response body text (UTF-8).
    /// - Throws: `EspError` if the response cannot be sent.
    public func send(_ body: String) throws(EspError) {
        let bytes = Array(body.utf8)
        let result = bytes.withUnsafeBufferPointer { buffer -> esp_err_t in
            guard let baseAddress = buffer.baseAddress else {
                return httpd_resp_send(request, nil, 0)
            }
            return httpd_resp_send(
                request,
                UnsafeRawPointer(baseAddress).assumingMemoryBound(to: CChar.self),
                buffer.count
            )
        }
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }
}

/// A URI handler registered on an ``HTTPServer``.
///
/// Runs on the HTTP server task, never in an ISR. Keep it short; it must not
/// block and must not call ``HTTPServer/stop()``. Throwing ends the response
/// with the thrown error code.
public typealias HTTPRequestHandler = (HTTPRequest, HTTPResponse) throws(EspError) -> Void

private final class HTTPURIHandlerBox {
    let uriPointer: UnsafeMutablePointer<CChar>
    let handler: HTTPRequestHandler

    init(uri: String, handler: @escaping HTTPRequestHandler) {
        let bytes = Array(uri.utf8)
        let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count + 1)
        for (index, byte) in bytes.enumerated() {
            pointer[index] = CChar(bitPattern: byte)
        }
        pointer[bytes.count] = 0
        self.uriPointer = pointer
        self.handler = handler
    }

    deinit {
        uriPointer.deallocate()
    }
}

/// Per-start callback token shared by an ``HTTPServer`` and the registry.
///
/// The registry must not strongly retain the server (or `deinit`/implicit
/// cleanup could never run), and Embedded Swift has no `weak` references. The
/// token breaks the cycle instead: it owns the 404 closure and the URI handler
/// boxes (C URI strings, `user_ctx` contexts and handler closures), the server
/// owns the token, and the registry owns the token until ``HTTPServer/stop()``
/// unregisters it after `httpd_stop`. In-flight callbacks retain the token and
/// boxes, never the server. If `httpd_stop` fails during `deinit`, the token
/// (with its boxes) intentionally stays alive in the registry so the still
/// possibly-running HTTPD task can never see dangling URI/`user_ctx` pointers.
private final class HTTPServerErrorToken: @unchecked Sendable {
    private let mutex = ESP.Mutex()
    private var handler: HTTPRequestHandler?
    // Only mutated by register() under the server's controlMutex and freed
    // when the token is released (after a successful httpd_stop + unregister,
    // or intentionally leaked with the token if httpd_stop failed in deinit).
    private var handlerBoxes: [HTTPURIHandlerBox] = []

    func replaceHandler(_ newHandler: HTTPRequestHandler?) -> HTTPRequestHandler? {
        mutex.lock()
        defer { mutex.unlock() }
        let previous = handler
        handler = newHandler
        return previous
    }

    func currentHandler() -> HTTPRequestHandler? {
        mutex.lock()
        defer { mutex.unlock() }
        return handler
    }

    func appendHandlerBox(_ box: HTTPURIHandlerBox) {
        handlerBoxes.append(box)
    }
}

private final class HTTPServerRegistryEntry {
    let handle: httpd_handle_t
    let token: HTTPServerErrorToken

    init(handle: httpd_handle_t, token: HTTPServerErrorToken) {
        self.handle = handle
        self.token = token
    }
}

private final class HTTPServerRegistryState: @unchecked Sendable {
    var entries: [HTTPServerRegistryEntry] = []
}

/// Registry mapping `httpd_handle_t` values to per-start callback tokens for
/// the 404 error trampoline and URI handler boxes. Entries retain the token
/// (and therefore the boxes), not the server, so a server can deinit (and
/// unregister itself from `stop()`) even if it was never stopped explicitly.
/// Entries are removed by identity after a successful `httpd_stop`, and a new
/// server reusing a handle replaces any stale entry.
private enum HTTPServerRegistry {
    static let mutex = ESP.Mutex()
    static let state = HTTPServerRegistryState()

    static func register(handle: httpd_handle_t, token: HTTPServerErrorToken) {
        mutex.lock()
        if let index = state.entries.firstIndex(where: { $0.handle == handle }) {
            state.entries.remove(at: index)
        }
        state.entries.append(HTTPServerRegistryEntry(handle: handle, token: token))
        mutex.unlock()
    }

    static func unregister(handle: httpd_handle_t, token: HTTPServerErrorToken) {
        mutex.lock()
        if let index = state.entries.firstIndex(where: {
            $0.handle == handle && $0.token === token
        }) {
            state.entries.remove(at: index)
        }
        mutex.unlock()
    }

    static func token(for handle: httpd_handle_t) -> HTTPServerErrorToken? {
        mutex.lock()
        defer { mutex.unlock() }
        return state.entries.first(where: { $0.handle == handle })?.token
    }
}

/// C-compatible URI handler callback invoked by `esp_http_server` on its task.
private func httpURIHandlerTrampoline(
    _ request: UnsafeMutablePointer<httpd_req_t>?
) -> esp_err_t {
    guard let request else {
        return EspError.invalidArg.code
    }
    guard let context = request.pointee.user_ctx else {
        return EspError.invalidState.code
    }
    let box = Unmanaged<HTTPURIHandlerBox>.fromOpaque(context).takeUnretainedValue()
    let uriPointer = shim_network_httpd_req_uri(request)
    let uri = uriPointer.map { String(cString: $0) } ?? ""
    let httpRequest = HTTPRequest(
        method: HTTPMethod(cValue: request.pointee.method),
        uri: uri,
        contentLength: request.pointee.content_len
    )
    let response = HTTPResponse(request: request)
    do {
        try box.handler(httpRequest, response)
        return EspError.ok.code
    } catch {
        Logger(label: "ESPNetwork").error("HTTP handler failed (error \(error.code))")
        return error.code
    }
}

/// C-compatible 404 error handler callback invoked by `esp_http_server`.
private func httpErrorHandlerTrampoline(
    _ request: UnsafeMutablePointer<httpd_req_t>?,
    _ error: httpd_err_code_t
) -> esp_err_t {
    guard let request else {
        return EspError.invalidArg.code
    }
    guard let token = HTTPServerRegistry.token(for: request.pointee.handle),
        let handler = token.currentHandler()
    else {
        return error.rawValue == HTTPD_404_NOT_FOUND.rawValue
            ? EspError.notFound.code
            : EspError.fail.code
    }
    let uriPointer = shim_network_httpd_req_uri(request)
    let uri = uriPointer.map { String(cString: $0) } ?? ""
    let httpRequest = HTTPRequest(
        method: HTTPMethod(cValue: request.pointee.method),
        uri: uri,
        contentLength: request.pointee.content_len
    )
    let response = HTTPResponse(request: request)
    do {
        try handler(httpRequest, response)
        return EspError.ok.code
    } catch {
        Logger(label: "ESPNetwork").error("HTTP error handler failed (error \(error.code))")
        return error.code
    }
}

/// A high-level HTTP server backed by ESP-IDF's `esp_http_server`.
///
/// Typical use:
///
/// ```swift
/// let server = try HTTPServer(port: 80, maxOpenSockets: 13, purgeLeastRecentlyUsed: true)
/// try server.start()
/// try server.register(uri: "/hello", method: .get) { _, response throws(EspError) in
///     try response.send("Hello World!")
/// }
/// try server.registerNotFound { _, response throws(EspError) in
///     try response.setStatus("303 See Other")
///     try response.setHeader(name: "Location", value: "/")
///     try response.send("Redirect to the captive portal")
/// }
/// ```
///
/// ``start()`` starts the HTTP server task with an 8192-byte stack (the
/// ESP-IDF default of 4096 bytes is too small for Embedded Swift handlers and
/// logging); it does not require any network interface to be up itself, but
/// clients can only reach it once an interface has an address. Handlers run on
/// the HTTP server task, never in an ISR. Compile the app with
/// `REQUIRES esp_http_server` (the ESP-IDF component).
///
/// Lifecycle methods (`start`, `register`, `registerNotFound`, `stop`) are
/// serialized; handlers run concurrently on the HTTP server task and must use
/// their own synchronization for shared state. URI handler boxes (C URI
/// strings and `user_ctx` closures) and the 404 handler live in a per-start
/// token retained by the registry until ``stop()`` completes `httpd_stop`,
/// then are released. A handler that captures the server creates a retain
/// cycle; call ``stop()`` on the owning task when the server is no longer
/// needed. `deinit` calls ``stop()`` so an unreferenced server releases its
/// HTTPD task even without an explicit stop; if `httpd_stop` fails during
/// `deinit`, the token and handler boxes intentionally remain alive in the
/// registry (safe bounded leak) rather than freeing callback state the HTTPD
/// task might still reference.
public final class HTTPServer {
    /// TCP port the server listens on.
    public let port: UInt16

    /// Maximum number of open client sockets, including the internal ones.
    public let maxOpenSockets: Int

    /// Whether the least recently used session is purged when the socket limit
    /// is reached.
    public let purgeLeastRecentlyUsed: Bool

    private static let minimumTaskStackSize = 8192

    private let logger = Logger(label: "ESPNetwork")
    private let controlMutex = ESP.Mutex()
    private let stateMutex = ESP.Mutex()
    private var handle: httpd_handle_t?
    private var errorToken: HTTPServerErrorToken?
    private var hasStopped = false

    /// Creates an HTTP server description.
    ///
    /// The server is not started until ``start()`` is called.
    ///
    /// - Parameters:
    ///   - port: TCP listening port, 1...65535. Defaults to 80.
    ///   - maxOpenSockets: Maximum simultaneous client sockets, at least 4
    ///     (three sockets are reserved by `esp_http_server`). Defaults to 7,
    ///     the ESP-IDF default.
    ///   - purgeLeastRecentlyUsed: Purge the least recently used session when
    ///     the socket limit is reached. Defaults to `false`.
    /// - Throws: `EspError.invalidArg` when `port` or `maxOpenSockets` is out
    ///   of range.
    public init(
        port: UInt16 = 80,
        maxOpenSockets: Int = 7,
        purgeLeastRecentlyUsed: Bool = false
    ) throws(EspError) {
        guard port > 0 else {
            logger.error("Invalid HTTP server port")
            throw EspError.invalidArg
        }
        guard maxOpenSockets >= 4, maxOpenSockets <= Int(UInt16.max) else {
            logger.error("Invalid HTTP server socket limit")
            throw EspError.invalidArg
        }
        self.port = port
        self.maxOpenSockets = maxOpenSockets
        self.purgeLeastRecentlyUsed = purgeLeastRecentlyUsed
    }

    /// Starts the HTTP server task.
    ///
    /// Serialized with ``stop()`` and handler registration. Calling `start()`
    /// while the server is already running has no effect.
    ///
    /// - Throws: `EspError.invalidState` if the server has been stopped;
    ///   otherwise the ESP-IDF error code if the server cannot be started.
    public func start() throws(EspError) {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        stateMutex.lock()
        if handle != nil {
            stateMutex.unlock()
            return
        }
        if hasStopped {
            stateMutex.unlock()
            throw EspError.invalidState
        }
        let port = self.port
        let maxOpenSockets = self.maxOpenSockets
        let purge = self.purgeLeastRecentlyUsed
        stateMutex.unlock()

        var config = shim_network_httpd_default_config()
        config.server_port = port
        config.max_open_sockets = UInt16(maxOpenSockets)
        config.lru_purge_enable = purge
        if config.stack_size < Self.minimumTaskStackSize {
            config.stack_size = Self.minimumTaskStackSize
        }

        var newHandle: httpd_handle_t?
        let result = httpd_start(&newHandle, &config)
        guard result == EspError.ok.code, let newHandle else {
            logger.error("Failed to start the HTTP server (error \(result))")
            throw EspError(code: result)
        }

        // controlMutex is held across httpd_start, registry publication and
        // handle storage, so stop() cannot race the newly started server.
        let token = HTTPServerErrorToken()
        HTTPServerRegistry.register(handle: newHandle, token: token)
        stateMutex.lock()
        handle = newHandle
        errorToken = token
        stateMutex.unlock()
    }

    /// Registers a URI handler.
    ///
    /// Calling this after ``start()`` is supported and matches the upstream
    /// examples (start the server, then register handlers). Re-registering the
    /// same URI and method fails with the ESP-IDF error code.
    ///
    /// - Parameters:
    ///   - uri: URI path to match exactly; must start with `"/"` (for example
    ///     `"/"`).
    ///   - method: HTTP method to handle. Must not be `.unknown`. Defaults to
    ///     `.get`.
    ///   - handler: Closure invoked for each matching request on the HTTP
    ///     server task.
    /// - Throws: `EspError.invalidArg` for an invalid URI or method;
    ///   `EspError.invalidState` when the server is not running; otherwise the
    ///   ESP-IDF error code from handler registration.
    public func register(
        uri: String,
        method: HTTPMethod = .get,
        handler: @escaping HTTPRequestHandler
    ) throws(EspError) {
        guard uri.utf8.first == UInt8(ascii: "/") else {
            logger.error("HTTP URI must start with '/'")
            throw EspError.invalidArg
        }
        guard let methodValue = method.cValue else {
            logger.error("Unsupported HTTP method for URI registration")
            throw EspError.invalidArg
        }

        controlMutex.lock()
        defer { controlMutex.unlock() }

        stateMutex.lock()
        guard let currentHandle = handle, let token = errorToken else {
            stateMutex.unlock()
            throw EspError.invalidState
        }
        stateMutex.unlock()

        let box = HTTPURIHandlerBox(uri: uri, handler: handler)
        var uriHandler = httpd_uri_t()
        uriHandler.uri = UnsafePointer(box.uriPointer)
        uriHandler.method = methodValue
        uriHandler.handler = httpURIHandlerTrampoline
        uriHandler.user_ctx = Unmanaged.passUnretained(box).toOpaque()

        // controlMutex keeps stop() from unregistering the token/boxes while
        // the C call is in flight; the local `box` is also strongly retained
        // across it. Once registered, the token (also retained by the
        // registry) owns the box until after a successful httpd_stop.
        let result = httpd_register_uri_handler(currentHandle, &uriHandler)
        guard result == EspError.ok.code else {
            logger.error("Failed to register HTTP URI handler (error \(result))")
            throw EspError(code: result)
        }
        token.appendHandlerBox(box)
    }

    /// Registers the handler used for HTTP 404 (not found) responses.
    ///
    /// The handler replaces the default 404 response and is responsible for
    /// sending its own response (for example a `303 See Other` redirect).
    /// If registration fails, the previously registered 404 handler (if any)
    /// is restored.
    ///
    /// - Parameter handler: Closure invoked for unmatched requests on the HTTP
    ///   server task.
    /// - Throws: `EspError.invalidState` when the server is not running;
    ///   otherwise the ESP-IDF error code from handler registration.
    public func registerNotFound(
        _ handler: @escaping HTTPRequestHandler
    ) throws(EspError) {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        stateMutex.lock()
        guard let currentHandle = handle, let token = errorToken else {
            stateMutex.unlock()
            throw EspError.invalidState
        }
        stateMutex.unlock()

        let previousHandler = token.replaceHandler(handler)
        let result = httpd_register_err_handler(
            currentHandle,
            HTTPD_404_NOT_FOUND,
            httpErrorHandlerTrampoline
        )
        guard result == EspError.ok.code else {
            _ = token.replaceHandler(previousHandler)
            logger.error("Failed to register HTTP error handler (error \(result))")
            throw EspError(code: result)
        }
    }

    /// Stops the HTTP server and releases its handler closures.
    ///
    /// Idempotent and serialized with ``start()`` and registration. Calls
    /// `httpd_stop` first while the callback token still retains all URI
    /// handler boxes and the 404 handler, so in-flight callbacks remain valid;
    /// only after `httpd_stop` succeeds are the registry entry, token and
    /// handler boxes released. If `httpd_stop` fails, the handle, token,
    /// handler boxes and registry entry are kept so a later call can retry;
    /// if the server deallocates after a failed stop, the registry keeps the
    /// token and boxes alive (safe bounded leak) instead of freeing state the
    /// HTTPD task might still reference. Must be called from the owning task,
    /// not from a handler callback.
    public func stop() {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        stateMutex.lock()
        guard let currentHandle = handle, let currentToken = errorToken else {
            hasStopped = true
            stateMutex.unlock()
            return
        }
        stateMutex.unlock()

        // Keep the token (and the URI handler boxes and 404 handler it owns)
        // plus the registry entry alive until httpd_stop has stopped the
        // server task.
        let result = httpd_stop(currentHandle)
        guard result == EspError.ok.code else {
            logger.warning("Failed to stop the HTTP server (error \(result))")
            return
        }

        HTTPServerRegistry.unregister(handle: currentHandle, token: currentToken)
        stateMutex.lock()
        handle = nil
        errorToken = nil
        hasStopped = true
        stateMutex.unlock()
        // `currentToken` is the last reference here; its handler boxes are
        // released only after httpd_stop succeeded and the registry entry was
        // removed.
    }

    deinit {
        stop()
    }
}
