import CESPWiFi
import ESPCore

/// Thread-safe storage for a hotspot's client-event closure.
///
/// The ESP-IDF event handler registration retains this box and passes it as
/// the handler argument. The box never references the owning
/// ``WirelessHotspot``, so a callback that races with (or outlives) a failed
/// handler unregistration can never dereference a deallocated hotspot; after
/// ``WirelessHotspot/stop()`` the stored handler is cleared and deliveries are
/// no-ops.
final class WirelessHotspotEventBox: @unchecked Sendable {
    private let mutex = ESP.Mutex()
    private var handler: ((WirelessHotspotEvent) -> Void)?

    /// Replaces the closure invoked for client events (`nil` disables
    /// delivery).
    func setHandler(_ handler: ((WirelessHotspotEvent) -> Void)?) {
        mutex.lock()
        self.handler = handler
        mutex.unlock()
    }

    /// Delivers `event` to the current closure, if any.
    func deliver(_ event: WirelessHotspotEvent) {
        mutex.lock()
        let handler = self.handler
        mutex.unlock()
        handler?(event)
    }
}

/// C-compatible Wi-Fi event handler registered by ``WirelessHotspot`` on the
/// default event loop. Runs on the ESP-IDF default event-loop task; the call
/// decodes access-point client events and forwards them to the retained event
/// box.
func wirelessHotspotEventHandler(
    _ argument: UnsafeMutableRawPointer?,
    _ eventBase: esp_event_base_t?,
    _ eventID: Int32,
    _ eventData: UnsafeMutableRawPointer?
) {
    guard let argument else { return }
    let box = Unmanaged<WirelessHotspotEventBox>.fromOpaque(argument).takeUnretainedValue()
    if let event = decodeHotspotEvent(id: eventID, data: eventData) {
        box.deliver(event)
    }
}

private func decodeHotspotEvent(
    id: Int32,
    data: UnsafeMutableRawPointer?
) -> WirelessHotspotEvent? {
    if id == Int32(WIFI_EVENT_AP_STACONNECTED.rawValue) {
        guard let data else { return nil }
        let event = data.assumingMemoryBound(to: wifi_event_ap_staconnected_t.self).pointee
        return .clientConnected(makeClient(mac: event.mac, associationID: Int(event.aid)))
    } else if id == Int32(WIFI_EVENT_AP_STADISCONNECTED.rawValue) {
        guard let data else { return nil }
        let event = data.assumingMemoryBound(to: wifi_event_ap_stadisconnected_t.self).pointee
        return .clientDisconnected(
            makeClient(mac: event.mac, associationID: Int(event.aid)),
            reason: Int(event.reason)
        )
    }
    return nil
}

private func makeClient(
    mac: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8),
    associationID: Int
) -> WirelessClient {
    var address = ""
    withUnsafeBytes(of: mac) { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        var output: [UInt8] = []
        output.reserveCapacity(17)
        var index = 0
        for byte in bytes {
            if index > 0 {
                output.append(UInt8(ascii: ":"))
            }
            let high = byte >> 4
            let low = byte & 0x0F
            output.append(high < 10 ? UInt8(ascii: "0") + high : UInt8(ascii: "a") + high - 10)
            output.append(low < 10 ? UInt8(ascii: "0") + low : UInt8(ascii: "a") + low - 10)
            index += 1
        }
        address = String(decoding: output, as: UTF8.self)
    }
    return WirelessClient(address: address, associationID: associationID)
}
