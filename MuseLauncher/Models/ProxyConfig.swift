import Foundation

/// Per-account proxy, like Android's per-account proxy (http/https/socks5
/// + credentials). Password is NOT stored here: it lives in the Keychain
/// (see KeychainHelper), keyed by account id. This struct is Codable and
/// goes into Account, which is saved in UserDefaults.
enum ProxyScheme: String, Codable, CaseIterable {
    case http, https, socks5
    var label: String {
        switch self {
        case .http: return "HTTP"
        case .https: return "HTTPS"
        case .socks5: return "SOCKS5"
        }
    }
}

struct ProxyConfig: Codable, Equatable {
    var enabled: Bool
    var scheme: ProxyScheme
    var host: String
    var port: Int
    var username: String?

    init(enabled: Bool = false, scheme: ProxyScheme = .http, host: String = "", port: Int = 7890, username: String? = nil) {
        self.enabled = enabled
        self.scheme = scheme
        self.host = host
        self.port = port
        self.username = username
    }

    var isValid: Bool {
        enabled && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && port > 0 && port <= 65535
    }

    var displayName: String {
        "\(scheme.rawValue)://\(host):\(port)"
    }
}
