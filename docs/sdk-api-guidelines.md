# SDK API Guidelines

These guidelines define how high-level, user-facing Swift APIs are added to
`swift-esp`. They exist so that examples in `swift-esp-sdk-examples` stay plain
Swift: C interop, ESP-IDF setup and configuration boilerplate live in the SDK,
not in example sources.

> **Status:** design guidance. The API sketches below are illustrative, not
> frozen signatures. Tasks that introduce a module may adjust names and
> parameters to fit the underlying ESP-IDF component, as long as the rules here
> are followed.

## 1. Layering

Every high-level feature uses the same layering:

```
C target (CESP*)            Clang module over ESP-IDF headers, plus shims in
                            CESPShims for macros / variadics / callbacks.
                            Internal implementation detail.
        ↓
High-level Swift module     Plain Swift types, Swift errors, Swift closures,
                            no C names or pointers in the public surface.
                            Owns the natural ESP* module name (ESPWiFi,
                            ESPBluetooth, ESPPeripherals, ESPStorage, ...).
```

- The C target (`Sources/CESP<Component>/`) only includes headers and minimal
  `empty.c`/shim files. It contains no application logic.
- Macro-only or variadic ESP-IDF APIs get a small C shim in
  `Sources/CESPShims/` (or the component's own C target) instead of being
  worked around in Swift.
- **High-level modules own the natural `ESP*` names** and are what examples
  and applications import:

  | High-level module | Purpose | Example user-facing types |
  |---|---|---|
  | `ESPPeripherals` | GPIO, LED, PWM | `LED`, `PWMLED`, `DigitalInput` |
  | `ESPWiFi` | Wi-Fi station, scanner, access point | `WirelessNetwork`, `WirelessScanner`, `WirelessAccessPoint` |
  | `ESPBluetooth` | BLE advertising, GATT peripherals (future HID) | `BluetoothAdvertiser`, `BluetoothAdvertisement`, `BluetoothPeripheral`, `GATTService`, `GATTCharacteristic`, `BluetoothUUID` |
  | `ESPStorage` | NVS key-value store and flash partitions | `Nvs`, `NvsHandle`, `EspPartition`, `EspPartitionInfo`, `EspPartitionMapping` |

- **Raw C targets are internal; `ESPIDF` is the optional advanced escape
  hatch.** The SDK has no external users and no backward-compatibility
  obligation, so there are no parallel raw re-export modules for high-level
  domains: the high-level `ESPWiFi` module replaces the old raw re-export of
  `CESPWiFi`, and the high-level `ESPBluetooth` module replaced the raw
  `ESPBluetooth` re-export. The remaining raw re-export modules
  (`ESPGPIO`, `ESPI2C`, `ESPSPI`, `ESPUART`, `ESPLEDC`, `ESPADC`,
  `ESPSockets`, `ESPHTTP`, `ESP802154`, `ESPHID`, `ESPCxx`) are legacy/internal,
  are not extended with new features, and are not for examples. Truly
  low-level code should use the C headers directly or the optional `ESPIDF`
  raw escape hatch.
- **Example code imports only Swift-facing high-level/utility modules:**
  `ESPPeripherals`, `ESPWiFi`, `ESPBluetooth`, `ESPStorage`, and `ESPCore`
  (logging, errors, delay, mutex, signal, tick conversion). Examples do not
  import raw C targets, `ESPIDF`, or legacy raw re-export modules
  (`ESPGPIO`, `ESPI2C`, ...).
- High-level modules may internally depend on C targets and utility modules.
  They must **not** `@_exported import CESP*` (or re-export a raw low-level
  module), so raw C names never leak into example code.
- When a high-level module replaces a raw re-export of the same name, it
  updates that module in place (product, target and sources); no parallel
  low-level module is kept for compatibility.
- A high-level module should depend only on the C/Swift modules it needs, so
  linking an app that imports one feature does not pull in unrelated drivers.
- All modules (C, high-level, legacy) are registered in `Package.swift`;
  Swift-facing modules are also added to the header probe (section 6).

## 2. Swift API surface

### Plain Swift types

Public API uses ordinary Swift types and Swift naming:

- `struct` for value configuration and small snapshots (pin numbers, scan
  results, configuration).
- `enum` for closed sets of options, states and events (radio mode, error
  kinds). Prefer enums with associated values over type-erased payloads.
- `final class` for objects with identity, lifetime or C resources.
- Closures for callbacks and per-item handlers.
- Protocols only where a real abstraction is needed; prefer generics or
  concrete enums in Embedded Swift to avoid existential overhead.

No raw pointers, `Unsafe*`, `OpaquePointer`, `CChar`, `esp_*`/`shim_*`
identifiers, `_t` typedefs, C structs, C enums or `SCREAMING_SNAKE_CASE`
constants may appear in public declarations. If a C value must cross the API,
wrap it in a Swift `struct`/`enum` with descriptive members.

Example (low-level, not acceptable as a high-level API):

```swift
public func configure(_ config: ledc_timer_config_t) -> esp_err_t
```

Example (high-level):

```swift
public func setDutyCycle(_ fraction: Double) throws
```

### Embedded Swift availability

High-level APIs must compile with the pinned Embedded Swift toolchain and must
not depend on Foundation or POSIX (unavailable on bare metal):

- **No Foundation types in public signatures or stored properties:**
  `UUID`, `Data`, `Date`, `URL`, etc. are not available. Use SDK-owned value
  types or built-in types instead:
  - identifiers: `BluetoothServiceIdentifier` (wrapping bytes),
    `BluetoothPeerIdentifier`, or `[UInt8]`;
  - byte buffers: `[UInt8]`;
  - time: explicit units such as `milliseconds: UInt32`/`seconds: UInt32`, or
    an SDK-owned `Timeout`/`Duration` value type.
- **Confirm stdlib type availability before using it.** Do not put unverified
  stdlib types (for example `Duration` or `ContinuousClock`) in public
  signatures. Stick to types already proven in the SDK (`String`, `Int`,
  `UInt8`, `UInt32`, `Bool`, arrays, `struct`, `enum`, `final class`) until a
  type is verified on the device and in the header probe.
- `UUID`, `Data` and `Date` may be mentioned only as types that high-level
  APIs must *not* use.

### Naming

Follow the Swift API Design Guidelines:

- Clarity at the call site beats brevity. Method names read as phrases
  (`setDutyCycle`, `startScanning`, `connect(to:)`).
- Do not introduce ad-hoc abbreviations in user-facing names.
  - Avoid: `BleAdv`, `BleHid`, `WifiScan`, `PeriphCfg`, `NvsStore`.
  - Use: `BluetoothAdvertiser`, `BluetoothKeyboard`, `WirelessScanner`,
    `PeripheralConfiguration`, `KeyValueStore`.
- Remove words that merely repeat the type (`BluetoothAdvertiser.start()`,
  not `BluetoothAdvertiser.startAdvertising()` unless it disambiguates).
- Established acronyms are cased consistently: `HTTP`, `LED`, `GPIO`,
  `NVS`, `PWM`, `WiFi`, `BLE` (matching the `ESPWiFi` and `ESPBluetooth`
  module names). `URL` is a Foundation type and is not
  available in high-level signatures (see "Embedded Swift availability"). Lowercase them only when they are not
  the first word of a lower-camel-case name (`wifiMode`, `httpPort`,
  `ledChannel`), never invent mixed forms like `Wifi` in user-facing names.
- Product filesystem names are lowercased in enum cases and documented:
  `SPIFFS` → `.spiffs`, `littlefs` → `.littlefs`, `FAT` → `.fat`.
- Module names keep the existing `ESP` + component pattern and own the
  natural name for the domain (`ESPPeripherals`, `ESPWiFi`, `ESPBluetooth`,
  `ESPStorage`).
- Match argument labels to the underlying concept (`pin`, `channel`,
  `frequency`, `ssid`, `password`, `name`). Use the same label for the same
  concept across types (for example `name:` for a device/advertiser name).

### Errors

- Recoverable failures are reported with Swift errors: throwing methods (or a
  `Result`-returning API when the caller must handle failure inline).
- Use `EspError` (from `ESPCore`) for ESP-IDF error codes, or define a
  domain error enum conforming to `Error, Sendable` when callers need to
  distinguish cases that ESP-IDF flattens into one code. Wrap underlying
  `EspError` values with `underlying` where useful.
- Never return raw `esp_err_t` or `Int32` status codes from high-level APIs.
- Convert C returns at the boundary (`espCall { ... }` or an explicit check)
  and throw; do not let C error codes leak upward.
- `fatalError`, `assert`-style traps, `precondition` failures and `ESP.check`
  are not used inside the SDK for recoverable failures (bad arguments, missing
  hardware, timeout, busy state, I/O errors). They are only acceptable for
  unrecoverable programmer errors that cannot be expressed in the type
  system — and those should still throw when a caller could reasonably hit
  them at runtime.
- Log diagnostics through `Logger` (from `ESPCore`) at the appropriate level
  before throwing or when a background operation fails. Do not print with
  raw `print`/`printf` in SDK code.

### Documentation comments

Every public type, case, property, initializer and method gets a `///` doc
comment that states what it does, its parameters, thrown errors, and any
callback/threading guarantees. Document units in parameter names or comments
(`milliseconds`, `bytes`, `decibels`). Mention which ESP-IDF component backs
the API only when it helps the caller configure the project (`REQUIRES`).

## 3. Callbacks and execution context

ESP-IDF APIs take C function pointers plus user context (event handlers, ISR
handlers, driver callbacks). Public Swift API never does:

- **Hidden trampolines:** the SDK owns a top-level C-compatible trampoline
  function and a context pointer registered with ESP-IDF. The trampoline looks
  up the SDK-owned Swift closure box and calls the public closure.
- **Swift closures:** callers pass ordinary Swift closures, for example
  `onEvent: @escaping (Event) -> Void` or `onData: @escaping ([UInt8]) -> Void`.
- **Lifetime:** the SDK retains the closure box until the handler is
  unregistered or the owning object is deallocated; unregister and release in
  `deinit`/`stop()`. Document whether re-registering replaces the previous
  closure.
- **Execution context is documented:** every callback states whether it runs on
  a FreeRTOS task (and which kind: event loop, driver task, or a task the SDK
  creates), in ISR context, or is deferred. ISR callbacks must not allocate,
  log, block or call non-ISR-safe APIs; high-level APIs should avoid exposing
  ISR callbacks at all and instead deliver an event from a task.
- **Non-blocking handlers:** handlers run on the SDK/ESP-IDF task and must
  return promptly; document this and avoid calling user code while holding an
  SDK lock.
- **Cancellation:** provide `cancel()`/`stop()` that is safe to call from the
  owning task, and document what happens to events already queued.

Example contract in a doc comment:

```swift
/// Registers `onEvent` to receive driver events.
///
/// `onEvent` runs on the ESP-IDF default event loop task, never in an ISR.
/// Keep it short and do not block; dispatch long work to your own task.
public func setEventHandler(_ onEvent: @escaping (Event) -> Void)
```

## 4. Memory, lifetime and ownership

- The SDK owns every C allocation it creates and releases it in `deinit` (or
  an explicit `close()`/`deinit` pair). No leaked handles, timers, event
  registrations, netifs, tasks or driver resources.
- Initialization follows acquire-then-publish: if a step fails, release what
  was already acquired and throw; never leave a half-initialized object.
- Order-dependent teardown reverses initialization (stop work, unregister
  handlers, delete driver/timer, release memory).
- Use `final class` for stateful resources with identity and `deinit` cleanup.
- Use `~Copyable` for unique ownership types where copying would cause double
  release or double use (for example a storage handle or a radio lease).
  Non-copyable types make ownership a compile-time guarantee and can be
  consumed by `deinit`.
- Value types (`struct`) must not hide a C pointer that is released on copy or
  deinit; if a struct wraps a handle, it should be a non-copyable owner or a
  borrowed view whose lifetime is documented.
- Avoid per-event heap allocation in hot paths where a reusable buffer or
  inline storage suffices. Where allocation is unavoidable, document it.
- Shared state between tasks is guarded by `ESP.Mutex` or owned by a single
  task; callbacks and public methods should be safe with respect to each other
  and the concurrency guarantees documented.
- **Process-wide hardware owned by the SDK:** when ESP-IDF exposes a
  singleton — the Bluetooth controller and the Wi-Fi driver/netif stack — the
  SDK owns it and hands out reference-counted leases. The hardware is
  initialized/enabled on the first acquire and deinitialized/disabled only
  when the last owner releases it (`stop()`/`deinit`). Multiple high-level
  objects may coexist and share the singleton:
  - Bluetooth: `BluetoothAdvertiser`, `BluetoothKeyboard`, `BluetoothPeripheral`
    share the controller.
  - Wi-Fi: `WirelessNetwork` (station) and `WirelessAccessPoint` share the
    Wi-Fi driver and common netif/event-loop setup; `WirelessScanner` acquires
    the same lease around a scan.

  Each owner acquires a lease in `init` and releases it exactly once in
  `stop()`/`deinit`; a failed acquire throws instead of trapping. Per-owner
  resources (station/AP netif, event handlers, callbacks) are still created
  and destroyed by that owner.

## 5. Module organization

- **Module ownership:** high-level modules own the natural names
  (`ESPPeripherals`, `ESPWiFi`, `ESPBluetooth`, `ESPStorage`) so examples
  import only the high-level module and never see C names. Raw C targets are
  internal; `ESPIDF` remains the optional raw escape hatch. Legacy raw
  re-export modules (`ESPGPIO`, `ESPI2C`, ...) stay internal and are not
  extended; a high-level module replaces a raw re-export of the same name
  instead of coexisting with it. A high-level module imports its C target and
  utility modules internally and must not `@_exported import CESP*`.
- Split by responsibility, not by C header: a module may contain multiple
  files and subfolders (`Sources/ESPBluetooth/BluetoothAdvertiser.swift`,
  `Sources/ESPBluetooth/BluetoothPeripheral.swift`,
  `Sources/ESPBluetooth/BluetoothUUID.swift`,
  `Sources/ESPBluetooth/Internal/BluetoothController.swift`,
  `Sources/ESPBluetooth/Internal/BluetoothAdvertisingSession.swift`).
- Keep C-interop helpers and trampolines in internal files
  (`*+Interop.swift` or an `Internal/` folder) and the user-facing API in
  clearly named files.
- Keep public types small and focused; put shared configuration in a dedicated
  `struct`. One primary type per file is the default; small related enums may
  share a file.
- Internal code may import C targets, use `Unsafe*` and call `esp_*`/`shim_*`;
  mark such declarations `internal`/`private` so they never appear in the
  public API.
- New modules are added to `Package.swift` (product and target, with only the
  needed dependencies) and to the header probe (see below); when a high-level
  module becomes user-facing, add it to the README/USAGE module list.

## 6. Testability and registration

Every high-level API must be verifiable without hardware:

1. **Pure Swift core or compile probe.** Put parsing, state machines,
   validation, configuration mapping and error translation in plain Swift
   types that compile on the host and can be unit-tested, or — for thin
   hardware wrappers — provide a compile probe that exercises the public API.
2. **Header probe.** `sdk/swift-esp check-headers` builds a probe package from
   `Templates.probePackage(repoPath:)` and `Templates.probeSource` in
   `sdk/tooling/Sources/ESPSDKCore/Templates.swift`. Adding a module requires:
   - adding the product and target to `Package.swift`;
   - adding `.product(name: "<Module>", package: "swift-esp")` to the probe
     target dependencies in `probePackage`;
   - adding `import <Module>` and touching a representative public
     declaration in `probeSource`;
   - running `sdk/swift-esp check-headers` and the host tooling tests
     (`swift test --package-path sdk/tooling --build-system native`).
3. **Purity.** Example sources under `examples/` must pass
   `python3 Tools/check_example_purity.py --examples-root examples` in the
   examples repository (see section 7). Anything an example needs that the
   purity gate forbids is a sign the SDK is missing an API.
4. Example `REQUIRES` and `main/Package.swift` list only the products the
   example actually imports.

## 7. Example purity rules

`swift-esp-sdk-examples/Tools/check_example_purity.py` rejects, in example
Swift sources (comments and string literals excluded):

- any `import` other than `ESP*`, `Foundation*` or `Swift*`;
- `@_cdecl` except a single `@_cdecl("app_main")` per example;
- `esp_*` and `shim_*` identifiers;
- `Unsafe*` pointer APIs, `withUnsafe*`, `OpaquePointer`, `CChar`;
- `_t` C typedef names;
- `SCREAMING_SNAKE_CASE` C enum/constant names.

Examples import only high-level/utility Swift modules: `ESPPeripherals`,
`ESPWiFi`, `ESPBluetooth`, `ESPStorage`, and `ESPCore`. Raw C targets,
`ESPIDF`, and legacy raw re-export modules (`ESPGPIO`, ...) pass the import
rule but are not imported by examples.

The SDK absorbs these so the example stays plain Swift:

| Example needs | SDK provides |
|---|---|
| `gpio_set_direction`, `gpio_set_level` | `ESPPeripherals`: `LED`, `DigitalInput` |
| `ledc_*` PWM setup | `ESPPeripherals`: `PWMLED` |
| `esp_wifi_*`, event handlers, netif setup | `ESPWiFi`: `WirelessNetwork`, `WirelessScanner`, `WirelessAccessPoint` |
| `esp_bt_*`, `esp_gap_ble_*`, `esp_gatts_*`, controller init | `ESPBluetooth`: `BluetoothAdvertiser`, `BluetoothAdvertisement`, `BluetoothPeripheral`, `GATTService`, `GATTCharacteristic`, `BluetoothUUID`, `BluetoothPeerIdentifier` |
| `nvs_*`, `esp_vfs_*`, partition lookups | `ESPStorage`: `KeyValueStore`, `FileSystem`, `Partition` |
| C constants, `_t` enums, config structs | Swift enums/structs with defaults |
| `Unsafe*` buffers and C strings | Swift `String` and `[UInt8]` byte arrays (no `Data` dependency) |
| C callbacks and context pointers | Swift closures with hidden trampolines |
| `ESP_ERROR_CHECK`, abort-on-error | `throws` + `EspError`/domain errors, logged with `Logger` |

## 8. API sketches

These sketches show the intended shape of the high-level APIs. Exact names
may change as the modules are implemented.

Each sketch has a **user-facing snippet** (what an example writes; imported
module is the high-level module) and an **internal sketch** (public
declarations plus notes on hidden C interop). Every user snippet must match
its internal declarations: `try` only where the declaration is `throws`,
`var` only when calling a `mutating` method or assigning a property, and
exactly matching names, argument labels, cases and return types. Snippet
consistency is part of the review checklist (section 10).

### 8.1 `ESPPeripherals` — GPIO and LED

Layer: `CESPGPIO` + `CESPLEDC` (raw C targets, internal) → high-level
`ESPPeripherals`.

User-facing snippet:

```swift
import ESPPeripherals
import ESPCore   // Logger, ESP.delay

let logger = Logger(label: "Blink")

var led = try LED(gpio: 8)
try led.setOn()
ESP.delay(milliseconds: 500)
try led.setOff()
try led.toggle()

let button = try DigitalInput(gpio: 9, pull: .up)
if button.isHigh {
    logger.info("button pressed")
}

let pwm = try PWMLED(channel: .channel0, gpio: 8, frequency: 5_000)
try pwm.setBrightness(0.25)   // 0...1, not raw duty ticks
```

Internal sketch:

```swift
// C targets (CESPGPIO, CESPLEDC): raw gpio_set_level, ledc_*, etc.
// High-level (ESPPeripherals):
public enum ActiveLevel: Sendable { case high, low }
public enum PullMode: Sendable { case none, up, down }

public struct LED {                     // value type: pin + polarity
    public init(gpio: Int, activeLevel: ActiveLevel = .high, initiallyOn: Bool = false) throws
    public mutating func setOn() throws
    public mutating func setOff() throws
    public mutating func toggle() throws
}

public struct DigitalInput {            // value type: pin + pull mode
    public init(gpio: Int, pull: PullMode = .none) throws
    public var isHigh: Bool { get }
}

public enum LEDCChannel: Sendable { case channel0, channel1, channel2, channel3 }

public final class PWMLED {             // owns an LEDC channel/timer
    public init(channel: LEDCChannel, gpio: Int, frequency: UInt32) throws
    public func setBrightness(_ fraction: Double) throws   // validates 0...1
    public func stop()                                     // idempotent; releases channel/timer
    deinit { /* stop + release LEDC channel/timer if not already stopped */ }
}

// Internal (not public): validates gpio_num_t / LEDC channel ranges and
// frequency/resolution, translates esp_err_t -> EspError, owns
// ledc_timer_config_t/ledc_channel_config_t.
```

Design notes: pin numbers are validated Swift `Int`s converted once at the
boundary (throwing `PeripheralError.invalidPin`); LEDC timer/channel conflicts
and duty resolution are resolved by the SDK. `LED` and `DigitalInput` are value
types (`var led` is required for the `mutating` setters); `PWMLED` is a
reference type that owns its channel and stops it in `deinit`.

### 8.2 `ESPWiFi` — Wi-Fi

Layer: `CESPWiFi` (`esp_wifi`, `esp_netif`, `esp_event`) → high-level
`ESPWiFi` (replaces the old raw re-export). The SDK initializes NVS/netif/
event loop/Wi-Fi driver and owns the event handlers.

User-facing snippet:

```swift
import ESPWiFi
import ESPCore

let logger = Logger(label: "Wireless")

let wifi = try WirelessNetwork()
wifi.onStateChange { state in
    switch state {
    case .connected(let ipAddress): logger.info("IP: \(ipAddress)")
    case .disconnected: break
    default: break
    }
}
try wifi.connect(ssid: "MyNetwork", password: "secret")
try wifi.waitUntilConnected(timeoutMilliseconds: 15_000)

let scanner = WirelessScanner()
let networks = try scanner.scan()
for network in networks {
    logger.info("\(network.ssid) rssi=\(network.signalStrength)")
}

// Coexists with the station: both share the reference-counted Wi-Fi driver.
let accessPoint = try WirelessAccessPoint(ssid: "Swift-ESP", password: "secret-password")
try accessPoint.start()
```

Internal sketch:

```swift
// C target (CESPWiFi): raw esp_wifi_*, shim init config, esp_netif/
// esp_event headers.
public enum WirelessSecurity: Sendable { case open, wpa2Personal, wpa3Personal, other }

public enum WirelessConnectionState: Sendable {
    case disconnected, connecting, connected(ipAddress: String), failed(EspError)
}

public struct WirelessNetworkInfo: Sendable {
    public let ssid: String
    public let signalStrength: Int   // dBm
    public let channel: UInt8
    public let security: WirelessSecurity
}

// Internal: shared, reference-counted Wi-Fi driver/netif stack.
// Guarded by ESP.Mutex. First acquire: NVS, event loop, common netif, driver
// init + start; count += 1. Last release: driver stop + deinit, common netif
// and handlers torn down; count -= 1.
internal enum WirelessDriver {
    static func acquire() throws -> WirelessDriverLease
}
internal final class WirelessDriverLease {
    func release()   // releases once; last release tears down the shared stack
    deinit { /* release if not already released */ }
}

public final class WirelessNetwork: ~Copyable {     // owns station netif + handlers, holds shared lease
    private let lease: WirelessDriverLease            // acquired in init, released once
    public init() throws                              // lease acquire + station netif + handlers
    public func onStateChange(_ handler: @escaping (WirelessConnectionState) -> Void)
    public func connect(ssid: String, password: String) throws
    public func waitUntilConnected(timeoutMilliseconds: UInt32) throws
    public func disconnect() throws
    public func stop()                                // unregisters handlers, releases lease once (idempotent)
    deinit { /* stop station work, unregister handlers, destroy station netif, release lease once */ }
}

public final class WirelessScanner {
    public init()
    public func scan() throws -> [WirelessNetworkInfo]
    // Internal: acquires the shared WirelessDriver lease for the scan and
    // releases it when the scan ends; works with or without station/AP active.
}

public final class WirelessAccessPoint: ~Copyable {  // owns AP netif + handlers, holds shared lease
    private let lease: WirelessDriverLease            // acquired in init, released once
    public init(ssid: String, password: String, channel: UInt8 = 1) throws
    public func start() throws
    public func stop()                                // stops AP, unregisters handlers, releases lease once (idempotent)
    deinit { /* stop AP if running, unregister handlers, destroy AP netif, release lease once */ }
}
```

Design notes: `onStateChange` runs on the SDK's event-dispatch task, never in
an ISR; the SDK trampoline on the ESP-IDF event loop copies the event into an
SDK-owned queue and invokes the user closure from the dispatch task so users
may block briefly or call back into the API. `connect` validates SSID/password
lengths and throws `WirelessError` before touching C. Credentials are never
logged. The Wi-Fi driver and common netif/event-loop setup are a process-wide
singleton owned by the SDK: `WirelessNetwork` and `WirelessAccessPoint` each
acquire a reference-counted `WirelessDriverLease` in `init` and release it
exactly once in `stop()`/`deinit`. The driver is initialized/started on the
first acquire and stopped/deinitialized only when the last lease is released,
so a station and an access point (and a scan) can coexist; each object still
owns and tears down its own netif and handlers. There is no
`UUID`/`Duration`/Foundation type in the API: `timeoutMilliseconds` is a plain
`UInt32`.

### 8.3 `ESPBluetooth` — Bluetooth Low Energy

Layer: `CESPBluetooth` (controller, Bluedroid host, GAP/GATTS API, GATT
table-building and response shims) → high-level `ESPBluetooth` (replaces the
old raw re-export of `CESPBluetooth`). Bluedroid is the host stack; there is
no NimBLE backend yet.

User-facing snippet:

```swift
import ESPBluetooth
import ESPCore

let logger = Logger(label: "Bluetooth")

guard let serviceUUID = BluetoothUUID("6e400001-b5a3-f393-e0a9-e50e24dcca9e"),
      let receiveUUID = BluetoothUUID("6e400002-b5a3-f393-e0a9-e50e24dcca9e"),
      let transmitUUID = BluetoothUUID("6e400003-b5a3-f393-e0a9-e50e24dcca9e") else {
    return
}

// GATT peripheral: one service with receive (write) and transmit (notify)
// characteristics, plus callbacks.
let peripheral = try BluetoothPeripheral(name: "Swift-ESP")
peripheral.onConnect { peer in logger.info("connected: \(peer.address)") }
peripheral.onDisconnect { peer in logger.info("disconnected: \(peer.address)") }
peripheral.onWrite(to: receiveUUID) { _, data in
    try? peripheral.notify(transmitUUID, value: data)
}
try peripheral.addService(GATTService(uuid: serviceUUID, characteristics: [
    GATTCharacteristic(uuid: receiveUUID, properties: [.write, .writeWithoutResponse]),
    GATTCharacteristic(uuid: transmitUUID, properties: [.notify]),
]))
try peripheral.startAdvertising()

// Basic advertiser (on its own; only one advertisement can be active at once).
let advertiser = try BluetoothAdvertiser(name: "Swift-ESP-Adv")
try advertiser.start()
```

Internal sketch:

```swift
public struct BluetoothUUID: Sendable, Equatable, Hashable {
    public let bytes: [UInt8]                  // 2 or 16 bytes, canonical big-endian
    public init(value: UInt16)
    public init?(bytes: [UInt8])
    public init?(_ text: String)               // "180D", "0x180D", or 128-bit dashed form
    public var uuidString: String
    public static let batteryService: BluetoothUUID
}

public struct BluetoothPeerIdentifier: Sendable, Equatable, Hashable {
    public let bytes: [UInt8]                  // 6 bytes, big-endian display order
    public init?(bytes: [UInt8])
    public var address: String                 // "AA:BB:CC:DD:EE:FF"
}

public struct BluetoothAdvertisement: Sendable, Equatable {
    public let name: String                    // 1...26 UTF-8 bytes (23 with transmit power)
    public let serviceUUIDs: [BluetoothUUID]   // at most one, in the scan response
    public let includesTransmitPower: Bool
    public init(name: String, serviceUUIDs: [BluetoothUUID] = [],
                includesTransmitPower: Bool = false)
}

public struct GATTCharacteristicProperties: OptionSet, Sendable, Equatable {
    public let rawValue: UInt32
    public init(rawValue: UInt32)
    public static let broadcast, read, writeWithoutResponse, write, notify, indicate
}

public struct GATTCharacteristic: Sendable {
    public let uuid: BluetoothUUID
    public let properties: GATTCharacteristicProperties
    public let initialValue: [UInt8]
    public let maximumValueLength: Int         // 1...512, default 512
    public init(uuid: BluetoothUUID, properties: GATTCharacteristicProperties,
                initialValue: [UInt8] = [], maximumValueLength: Int = 512)
}

public struct GATTService: Sendable {
    public let uuid: BluetoothUUID
    public let characteristics: [GATTCharacteristic]
    public init(uuid: BluetoothUUID, characteristics: [GATTCharacteristic])
}

// Internal: shared, reference-counted controller/Bluedroid/NVS stack.
// Guarded by ESP.Mutex. First acquire: NVS init, controller init + enable
// (BLE), Bluedroid init + enable, GAP/GATTS callback registration, MTU 512.
// Last release tears down in reverse order (and NVS deinit); failed init
// rolls back partially acquired resources.
internal enum BluetoothController {
    static func acquire() throws(EspError) -> BluetoothControllerLease
}
internal final class BluetoothControllerLease { ... } // release() idempotent; deinit releases

public final class BluetoothAdvertiser {
    public let name: String
    public init(advertisement: BluetoothAdvertisement) throws(EspError)
    public convenience init(name: String, serviceUUIDs: [BluetoothUUID] = []) throws(EspError)
    public func start() throws(EspError)       // waits for ADV_START_COMPLETE_EVT (5 s timeout)
    public func stop()                         // idempotent; releases the lease once
    deinit { stop() }
}

public final class BluetoothPeripheral {
    public let name: String
    public init(name: String) throws(EspError)
    public func addService(_ service: GATTService) throws(EspError) // 1...8 unique chars; waits for attr table + start request
    public func startAdvertising() throws(EspError)
    public func onConnect(_ handler: @escaping (BluetoothPeerIdentifier) -> Void)
    public func onDisconnect(_ handler: @escaping (BluetoothPeerIdentifier) -> Void)
    public func onWrite(to characteristic: BluetoothUUID,
                        _ handler: @escaping (BluetoothPeerIdentifier, [UInt8]) -> Void)
    public func notify(_ characteristic: BluetoothUUID, value: [UInt8],
                       confirmationRequired: Bool = false) throws(EspError)
    public func stop()                         // idempotent; releases the lease once
    deinit { stop() }
}
```

Design notes: the controller/Bluedroid host/NVS stack is a process-wide
ESP-IDF singleton, so the SDK owns a shared reference-counted controller.
`BluetoothAdvertiser` and `BluetoothPeripheral` each acquire a lease in `init`
and release it exactly once in `stop()`/`deinit`; both are safe in either
order. The controller is enabled on the first acquire and Bluedroid/controller
are disabled and deinitialized (and NVS deinitialized) only when the last lease
is released. Only one legacy advertisement can be active at a time;
`start()`/`startAdvertising()` throw `EspError.invalidState` when another
session is advertising. A peripheral currently hosts one primary service with
1 to 8 characteristics with unique UUIDs (duplicates are rejected with
`EspError.invalidArg`); characteristics with `notify`/`indicate` get an
automatic CCCD. The peripheral supports one connected peer at a time: the
connection id, peer address and prepared-write reassembly buffer are
per-peripheral state, not per-connection state. `addService` and
`startAdvertising` block the calling task for the Bluedroid handshake (bounded
by a 5 second timeout) and must not be called from callbacks. `addService`
waits for `CREAT_ATTR_TAB_EVT`, records handles and queues
`esp_ble_gatts_start_service()`; it does not wait for `ESP_GATTS_START_EVT`.
Reads at an offset past the value return the GATT invalid-offset status.

Locking and lifetime: the controller uses a `lifecycleMutex` (serializes
acquire/release/init/teardown) and a separate short-lived `registryMutex`
(callback registries and the `isTearingDown` flag). Lock order is
`lifecycleMutex` -> `registryMutex`. No blocking ESP-IDF/Bluedroid/controller/
NVS call is made while holding `registryMutex`; teardown marks the runtime as
tearing down and clears registrations under `registryMutex`, releases it, then
disables/deinitializes Bluedroid and the controller while holding only
`lifecycleMutex`. Trampolines take `registryMutex` only briefly (check
tearing-down, look up and retain the target) and release it before invoking a
peripheral/session handler, so Bluedroid's disable/deinit waiting on BTC-task
events cannot deadlock. In `BluetoothPeripheral`, blocking public operations
(`addService`, `startAdvertising`) and the teardown part of `stop()` are
serialized by a `controlMutex`; `stop()` marks the peripheral stopped,
wakes/cancels an in-flight `startAdvertising`/`addService`, then waits on
`controlMutex` before unregistering and destroying the table. `notify` is
callback-safe and deliberately does **not** take `controlMutex`: it takes only
the short-lived peripheral state `mutex` to read stopped/service-ready state,
the characteristic handle and connection id, releases it, and calls
`esp_ble_gatts_send_indicate` outside all locks. A dedicated short
`notificationMutex` fences an in-flight send: `stop()` sets `stopped` under
`mutex`, then briefly locks/unlocks `notificationMutex` (never holding `mutex`
or any BTC-waiting lock) before unregistering the service and releasing the
controller lease. Lock order is `notificationMutex` -> peripheral state
`mutex`; callbacks can therefore call `notify` on the BTC task without
blocking behind `stop()`/teardown, and new calls after stop/not-ready throw
`EspError.invalidState` without touching Bluedroid. `addService` is the single
owner that destroys a registering/cancelled table, waiting (bounded) for an
in-flight `CREAT_ATTR_TAB_EVT` before freeing its buffers; stale semaphore
grants are drained at attempt start and waits loop on the actual
completion/state flags rather than trusting a single grant. `stop()` destroys
a ready table only after app unregister and only when `addService` is not in
progress. Reads at an offset past the value return the GATT invalid-offset
status; offsets are range-checked before slicing. GATT attribute tables are
built and owned by helpers in
`Sources/CESPBluetooth/shim.c` (Bluedroid only copies the table struct array
and keeps UUID/value pointers until the stack consumes them), so no C structs
or pointers appear in the public API. Prepared writes for the connected peer
are reassembled up to the characteristic's maximum length and delivered on
Execute Write.

All GAP/GATTS C callbacks are SDK-owned top-level trampolines; the
`registryMutex`-guarded registry maps the GATTS application id/interface to
the peripheral (retained during dispatch) so `stop()` can unregister safely.
`onConnect`, `onDisconnect` and `onWrite` run on the Bluedroid BTC task, never
in an ISR; they must return promptly and must not call `stop()`,
`addService(_:)` or `startAdvertising()`. `notify(_:value:confirmationRequired:)`
**is** callback-safe (see locking notes above) and may be called from a
handler. Re-registering a handler replaces the previous closure; `stop()`
releases all handlers. A handler that captures the peripheral creates a retain cycle with
the peripheral's handler storage; callers must call `stop()` to release the
handlers and controller lease. Failures throw typed `EspError` (`invalidArg`
for validation, `invalidState` for busy/stopped/not-connected, `timeout` for
handshake timeouts, or the ESP-IDF error code); diagnostics use
`Logger(label: "ESPBluetooth")`. All identifiers are plain Swift value types
wrapping canonical bytes — no Foundation `UUID`/`Data` and no `Duration` in
the API. `BluetoothAdvertisement` supports legacy 31-byte payloads with the
name in the primary packet and at most one service UUID (16-bit UUIDs are
expanded to the 128-bit Base UUID) in the scan response. App ids are allocated
in `1...ESP_APP_ID_MAX` (`0x7FFF`). HID keyboard/raw `esp_hid` bindings
(`ESPHID`) and multi-service/multi-peer/NimBLE support remain future work.
The module is covered by the header probe (UUID/peer parsing/formatting and
representative calls through every public type); no separate host unit test
target exists for the embedded module. `ESPWiFi` and `ESPBluetooth`
independently initialize/deinitialize the shared NVS partition; a shared
process-wide NVS lease across modules is future work.

### 8.4 `ESPStorage` — key-value store and partitions

Layer: `CESPIDF`/NVS (`Nvs`, `EspPartition`) plus future SPIFFS/FAT headers
→ high-level `ESPStorage`. The shipped API currently provides `Nvs`,
`NvsHandle`, `EspPartition`, `EspPartitionInfo` and `EspPartitionMapping`; the
sketch below shows the intended higher-level storage direction.

User-facing snippet:

```swift
import ESPStorage

let store = try KeyValueStore(namespace: "settings")
try store.set("boot_count", value: 3)
let count: Int? = try store.get("boot_count", as: Int.self)
try store.remove("boot_count")
try store.commit()

let fs = try FileSystem.mount(.spiffs, at: "/storage")
defer { try? fs.unmount() }
try fs.write("hello", to: "/storage/hello.txt")
let text = try fs.readString("/storage/hello.txt")
```

Internal sketch:

```swift
// Low-level (ESPStorage/ESPIDF): Nvs, EspPartition, esp_vfs_* / spiffs_* C calls.
public enum StorageError: Error, Sendable {
    case notFound, invalidKey, full(underlying: EspError), corrupted(underlying: EspError)
    case unsupportedType, mountFailed(String, underlying: EspError)
}

public protocol Storable {}   // SDK-owned; conformances for Int, String, Bool, [UInt8]

public final class KeyValueStore: ~Copyable {         // owns nvs handle, closes in deinit
    public init(namespace: String) throws
    public func set<T: Storable>(_ key: String, value: T) throws
    public func get<T: Storable>(_ key: String, as type: T.Type) throws -> T?
    public func remove(_ key: String) throws
    public func commit() throws
    deinit { /* nvs_close if handle is open */ }
}

// Case names lowercase product/acronym names: SPIFFS -> .spiffs,
// littlefs -> .littlefs, FAT -> .fat.
public enum FileSystemKind: Sendable { case spiffs, littlefs, fat }

public final class FileSystem: ~Copyable {            // owns mount registration
    public static func mount(_ kind: FileSystemKind, at path: String) throws -> FileSystem
    public func write(_ text: String, to path: String) throws
    public func readString(_ path: String) throws -> String
    public func unmount() throws                        // idempotent
    deinit { /* unmount and unregister VFS if still mounted */ }
}
```

Design notes: `Storable` is a closed SDK-owned abstraction with conformances
for `Int`, `String`, `Bool` and `[UInt8]` (no `Data`), not a raw blob type;
keys and namespace lengths are validated and throw `StorageError.invalidKey`
rather than returning an ESP-IDF code. NVS init is performed once by the SDK.
`FileSystem.mount` returns a non-copyable owner that tracks the mount; call
`unmount()` explicitly (as in the snippet's `defer`) or let `deinit` unmount
it if still mounted. `unmount()` is idempotent so the `defer` and `deinit`
paths are both safe.

## 9. Size and comparison expectations

Every example is compared with its unmodified upstream C example (behavior and
binary size). High-level APIs must not silently inflate firmware:

- A high-level module must not pull unnecessary code or components. Importing
  `ESPPeripherals` for a blink example must not link Wi-Fi, Bluetooth or file
  systems.
- Keep abstractions zero-cost where possible: value types, no reflection, no unused generic specializations, and
  no formatting/logging in hot paths.
- Prefer static dispatch and concrete types; avoid protocol existentials and
  large generic hierarchies in code that reaches the binary.
- `Logger` calls are compiled out below the configured log level as
  usual for ESP-IDF; do not build log strings unconditionally in tight loops.
- Size deltas (bin/flash/IRAM/DRAM) are recorded per example and shown against
  upstream; a breach of the size budget is reported, not hidden. When an
  abstraction costs size, document the trade-off and move optional behavior
  behind separate entry points or modules.

## 10. Checklist for adding a high-level API

- [ ] Public types use plain Swift (`struct`/`enum`/`final class`/closures);
      no raw pointers, C names, `_t` types, C constants or Foundation types
      (`UUID`, `Data`, `Date`, ...); any stdlib type used is verified in the
      pinned Embedded Swift toolchain.
- [ ] API lives in its high-level module (`ESPPeripherals`, `ESPWiFi`,
      `ESPBluetooth`, `ESPStorage`, or a new high-level module) that does not
      `@_exported import CESP*`; it replaces any raw re-export of the same name
      rather than coexisting with it, and legacy raw re-export modules are not
      extended.
- [ ] Names follow Swift API Design Guidelines; no ad-hoc abbreviations;
      acronym/product casing consistent.
- [ ] Failures throw `EspError` or a domain error; no `fatalError` for
      recoverable failures; diagnostics use `Logger`.
- [ ] Callbacks are Swift closures behind internal C trampolines; execution
      context and lifetime are documented.
- [ ] C resources are released in `deinit`/`stop()`; unique owners use
      `~Copyable` where double release is possible; process-wide hardware
      (Bluetooth controller, Wi-Fi driver/netif stack) uses reference-counted
      leases acquired on init and released once in `stop()`/`deinit`.
- [ ] Public API has doc comments (parameters, errors, units, context).
- [ ] Module registered in `Package.swift` (product + target) and in
      `Templates.probePackage`/`Templates.probeSource`; `sdk/swift-esp
      check-headers` passes.
- [ ] Pure Swift core has host tests, or a compile probe covers the public API.
- [ ] Example using the API passes `Tools/check_example_purity.py` and imports
      only high-level/utility modules (not raw C targets, `ESPIDF`, or legacy
      raw re-export modules).
- [ ] Every doc snippet matches its declarations (`try`, `var`, names,
      labels, cases, return types).
- [ ] Size/comparison impact checked against upstream; no unnecessary
      components linked.
