import CESPIDF

/// A MAC address belonging to an ESP32 chip interface.
///
/// ESP32-C6 MAC addresses are 6 bytes for network interfaces and the base
/// address, 8 bytes for the IEEE 802.15.4 EUI-64 address, and 2 bytes for the
/// IEEE 802.15.4 address extender stored in eFuse.
public struct MacAddress: Equatable, Sendable {
    /// The address bytes in display order (most significant byte first).
    public let bytes: [UInt8]

    /// Creates an address from its bytes.
    ///
    /// - Parameter bytes: 2 bytes (`extended`), 6 bytes (network interfaces,
    ///   base or eFuse factory/custom addresses) or 8 bytes (`ieee802154`).
    /// - Returns: `nil` when `bytes` has any other length.
    public init?(bytes: [UInt8]) {
        guard bytes.count == 2 || bytes.count == 6 || bytes.count == 8 else {
            return nil
        }
        self.bytes = bytes
    }

    /// The address formatted as lowercase colon-separated hexadecimal bytes,
    /// for example `"aa:bb:cc:dd:ee:ff"`.
    public var hexString: String {
        let digits = Array("0123456789abcdef".utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count * 3)
        for (index, byte) in bytes.enumerated() {
            if index > 0 {
                output.append(UInt8(ascii: ":"))
            }
            output.append(digits[Int(byte >> 4)])
            output.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}

/// The MAC address source or network interface understood by ESP-IDF's MAC
/// address APIs.
public enum MacAddressKind: Sendable {
    /// The base MAC address used to derive the other interface addresses.
    case base
    /// The factory MAC burned into eFuse block 0 by Espressif.
    case factory
    /// The customer MAC stored in eFuse block 3 (`MAC_CUSTOM`).
    case custom
    /// The Wi-Fi station interface MAC.
    case wifiStation
    /// The Wi-Fi software access point interface MAC.
    case wifiSoftAP
    /// The Bluetooth interface MAC.
    case bluetooth
    /// The Ethernet interface MAC.
    case ethernet
    /// The IEEE 802.15.4 EUI-64 address (8 bytes).
    case ieee802154
    /// The 2-byte IEEE 802.15.4 address extender (`MAC_EXT`).
    case extended

    var rawType: esp_mac_type_t {
        switch self {
        case .base: return ESP_MAC_BASE
        case .factory: return ESP_MAC_EFUSE_FACTORY
        case .custom: return ESP_MAC_EFUSE_CUSTOM
        case .wifiStation: return ESP_MAC_WIFI_STA
        case .wifiSoftAP: return ESP_MAC_WIFI_SOFTAP
        case .bluetooth: return ESP_MAC_BT
        case .ethernet: return ESP_MAC_ETH
        case .ieee802154: return ESP_MAC_IEEE802154
        case .extended: return ESP_MAC_EFUSE_EXT
        }
    }

    var addressLength: Int {
        switch self {
        case .extended: return 2
        case .ieee802154: return 8
        default: return 6
        }
    }

    var isSettable: Bool {
        switch self {
        case .base, .wifiStation, .wifiSoftAP, .bluetooth, .ethernet, .ieee802154:
            return true
        case .factory, .custom, .extended:
            return false
        }
    }
}

extension ESP {
    /// Reads a MAC address for an interface or eFuse address source.
    ///
    /// - Parameter kind: Which address to read.
    /// - Returns: The address (2, 6 or 8 bytes depending on `kind`).
    /// - Throws: `EspError` when ESP-IDF cannot provide the address (for
    ///   example an unburned custom eFuse address or a missing PHY).
    public static func macAddress(_ kind: MacAddressKind) throws(EspError) -> MacAddress {
        var buffer = [UInt8](repeating: 0, count: kind.addressLength)
        var result: esp_err_t = EspError.ok.code
        buffer.withUnsafeMutableBufferPointer { pointer in
            result = esp_read_mac(pointer.baseAddress, kind.rawType)
        }
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
        guard let address = MacAddress(bytes: buffer) else {
            throw EspError.invalidArg
        }
        return address
    }

    /// Overrides the MAC address used for an interface or for the base
    /// address.
    ///
    /// Setting `.base` affects interfaces derived afterwards; setting an
    /// interface kind (`.ethernet`, `.wifiStation`, ...) overrides only that
    /// interface and does not change the base address. Factory, custom and
    /// extended eFuse addresses cannot be set with this API.
    ///
    /// - Parameters:
    ///   - address: The new address; its length must match `kind` (6 bytes,
    ///     or 8 for `.ieee802154`).
    ///   - kind: The interface or `.base` address to override.
    /// - Throws: `EspError.invalidArg` for an unsettable kind or a length
    ///   mismatch; otherwise an `EspError` from ESP-IDF.
    public static func setMacAddress(
        _ address: MacAddress,
        as kind: MacAddressKind
    ) throws(EspError) {
        guard kind.isSettable, address.bytes.count == kind.addressLength else {
            throw EspError.invalidArg
        }
        var result: esp_err_t = EspError.ok.code
        address.bytes.withUnsafeBufferPointer { pointer in
            result = esp_iface_mac_addr_set(pointer.baseAddress, kind.rawType)
        }
        guard result == EspError.ok.code else {
            throw EspError(code: result)
        }
    }
}
