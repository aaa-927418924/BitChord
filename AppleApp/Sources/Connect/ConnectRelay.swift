import Foundation

/// Relay mode's connection state, shown in Settings → Connect to Computer.
enum ConnectRelayStatus: Equatable {
    case disabled
    case notConfigured
    case connecting
    case connected
    case needsSetup
    case error
}

struct ConnectRelayAddress: Equatable {
    let base: String
    let socket: URL
}

enum ConnectRelayAddressError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

enum ConnectRelayAddressParser {
    /// Mirrors shared/src/connect/protocol.ts `normalizeRelayUrl`: the stored
    /// base is https://host[:port], and the WebSocket endpoint is /connect.
    static func parse(_ raw: String) throws -> ConnectRelayAddress {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConnectRelayAddressError.message("Enter a relay server address.")
        }
        let hasScheme = trimmed.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil
        let candidate = hasScheme ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let rawHost = components.host,
              !rawHost.isEmpty else {
            throw ConnectRelayAddressError.message("That doesn’t look like a server address.")
        }
        guard components.user == nil, components.password == nil else {
            throw ConnectRelayAddressError.message("Don’t include a username or password in the address.")
        }
        guard components.query == nil, components.fragment == nil else {
            throw ConnectRelayAddressError.message("Enter the server address without a query or fragment.")
        }
        let scheme = (components.scheme ?? "https").lowercased()
        let host = rawHost.lowercased()
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "::1"
        let baseScheme: String
        let socketScheme: String
        switch scheme {
        case "https", "wss":
            baseScheme = "https"
            socketScheme = "wss"
        case "http", "ws":
            guard isLoopback else {
                throw ConnectRelayAddressError.message("Use https:// (or wss://) for the relay server.")
            }
            baseScheme = "http"
            socketScheme = "ws"
        default:
            throw ConnectRelayAddressError.message("Use an https:// (or wss://) server address.")
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        guard path.isEmpty || path == "/connect" else {
            throw ConnectRelayAddressError.message("Enter the server address without a path.")
        }
        let urlHost: String
        if host.contains(":") && !host.hasPrefix("[") {
            urlHost = "[\(host)]"
        } else {
            urlHost = host
        }
        let authority = components.port.map { "\(urlHost):\($0)" } ?? urlHost
        let base = "\(baseScheme)://\(authority)"
        guard let socket = URL(string: "\(socketScheme)://\(authority)/connect") else {
            throw ConnectRelayAddressError.message("That doesn’t look like a server address.")
        }
        return ConnectRelayAddress(base: base, socket: socket)
    }
}
