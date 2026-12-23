/// Security mode used by a software access point hosted through
/// ``WirelessHotspot``.
///
/// Maps the ESP-IDF SoftAP authentication modes that do not require a
/// pre-shared key pair or external authentication server.
public enum WirelessHotspotSecurity: Sendable, Equatable {
    /// Open network with no authentication. Must be used with an empty
    /// password.
    case open

    /// WPA2 Personal with a pre-shared passphrase.
    case wpa2Personal

    /// WPA3 Personal (SAE) with a pre-shared passphrase.
    case wpa3Personal

    /// WPA2/WPA3 Personal transition mode.
    case wpa2OrWpa3Personal

    /// Whether this mode requires a non-empty passphrase.
    var requiresPassword: Bool {
        switch self {
        case .open: return false
        case .wpa2Personal, .wpa3Personal, .wpa2OrWpa3Personal: return true
        }
    }
}
