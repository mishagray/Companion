import Foundation

extension Server.Configuration {
    /// The configuration with empty collections treated as missing,
    /// so `args: []` matches no `args` when looking for duplicates.
    var normalizedForImport: Server.Configuration {
        switch self {
        case .stdio(var config):
            if config.args?.isEmpty == true { config.args = nil }
            if config.env?.isEmpty == true { config.env = nil }
            return .stdio(config)
        case .sse(var config):
            if config.headers?.isEmpty == true { config.headers = nil }
            config.note = nil
            return .sse(config)
        case .streamableHTTP(var config):
            if config.headers?.isEmpty == true { config.headers = nil }
            config.note = nil
            return .streamableHTTP(config)
        }
    }
}

extension ServerStore {
    /// Whether a saved server already has this configuration. Names aren't compared.
    func isAlreadyAdded(_ configuration: Server.Configuration) -> Bool {
        let target = configuration.normalizedForImport
        return servers.contains { $0.configuration.normalizedForImport == target }
    }

    /// A free name for an imported server.
    ///
    /// Uses the source name if it's free.
    /// Otherwise uses "<name> (<client>)", then "<name> (<client>) 2", "… 3", and so on.
    func importName(for server: DiscoveredServer) -> String {
        if isNameAvailable(server.name) { return server.name }
        let base = "\(server.name) (\(server.client.displayName))"
        if isNameAvailable(base) { return base }
        var number = 2
        while !isNameAvailable("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// Saves and connects each server, as the Add Server sheet does.
    ///
    /// Skips servers whose configuration is already saved,
    /// including ones added earlier in the same call.
    /// Bearer tokens go to the Keychain.
    func importServers(_ discovered: [DiscoveredServer]) {
        for server in discovered where !isAlreadyAdded(server.configuration) {
            let settings = server.bearerToken.map {
                ServerConnectionSettings(
                    sidecar: ServerSidecarSettings(), bearerToken: $0, oauthClientSecret: nil)
            }
            addServer(
                name: importName(for: server),
                configuration: server.configuration,
                settings: settings)
        }
    }
}
