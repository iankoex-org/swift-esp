/// Security/authentication mode advertised by a Wi-Fi access point.
///
/// Maps the known ESP-IDF `wifi_auth_mode_t` values to Swift cases; unknown or
/// newer driver values are reported as ``unknown`` instead of trapping.
public enum WirelessAuthenticationMode: Sendable, Equatable {
    /// Open network (no authentication).
    case open
    /// WEP (legacy, insecure).
    case wep
    /// WPA with a pre-shared key (Personal).
    case wpaPersonal
    /// WPA2 with a pre-shared key (Personal).
    case wpa2Personal
    /// Mixed WPA/WPA2 Personal mode.
    case wpaOrWpa2Personal
    /// WPA2-Enterprise (802.1X).
    case wpa2Enterprise
    /// WPA with Enterprise (802.1X).
    case wpaEnterprise
    /// WPA3 Personal (SAE).
    case wpa3Personal
    /// Mixed WPA2/WPA3 Personal transition mode.
    case wpa2OrWpa3Personal
    /// WAPI with a pre-shared key.
    case wapiPersonal
    /// Opportunistic Wireless Encryption (Enhanced Open).
    case owe
    /// WPA3-Enterprise 192-bit security suite.
    case wpa3Enterprise192Bit
    /// Wi-Fi Easy Connect (Device Provisioning Protocol).
    case dpp
    /// WPA3-Enterprise only mode.
    case wpa3Enterprise
    /// WPA3-Enterprise transition mode.
    case wpa2OrWpa3Enterprise
    /// Authentication mode reported when the driver could not classify the AP.
    case unknown

    /// The ESP-IDF authentication-mode name, for example `WIFI_AUTH_WPA2_PSK`.
    ///
    /// Useful for diagnostics and for matching ESP-IDF's own log output.
    public var name: String {
        switch self {
        case .open: return "WIFI_AUTH_OPEN"
        case .wep: return "WIFI_AUTH_WEP"
        case .wpaPersonal: return "WIFI_AUTH_WPA_PSK"
        case .wpa2Personal: return "WIFI_AUTH_WPA2_PSK"
        case .wpaOrWpa2Personal: return "WIFI_AUTH_WPA_WPA2_PSK"
        case .wpa2Enterprise: return "WIFI_AUTH_ENTERPRISE"
        case .wpaEnterprise: return "WIFI_AUTH_WPA_ENTERPRISE"
        case .wpa3Personal: return "WIFI_AUTH_WPA3_PSK"
        case .wpa2OrWpa3Personal: return "WIFI_AUTH_WPA2_WPA3_PSK"
        case .wapiPersonal: return "WIFI_AUTH_WAPI_PSK"
        case .owe: return "WIFI_AUTH_OWE"
        case .wpa3Enterprise192Bit: return "WIFI_AUTH_WPA3_ENT_192"
        case .dpp: return "WIFI_AUTH_DPP"
        case .wpa3Enterprise: return "WIFI_AUTH_WPA3_ENTERPRISE"
        case .wpa2OrWpa3Enterprise: return "WIFI_AUTH_WPA2_WPA3_ENTERPRISE"
        case .unknown: return "WIFI_AUTH_UNKNOWN"
        }
    }
}
