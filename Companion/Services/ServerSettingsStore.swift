import Foundation
import MCP

/// Per-server settings that do not belong in `servers.json`.
///
/// `servers.json` follows the common MCP configuration format,
/// which has no place for roots or OAuth preferences.
/// Companion stores those settings in `UserDefaults`,
/// keyed by server name. Secrets stay in the Keychain.
///
/// The sidecar also holds the context a `headersHelper` runs in.
/// The helper command itself lives in `servers.json`.
/// Those fields are optional because the synthesized `Decodable` fails
/// on a missing key, and `ServerSettingsStore` would then fall back
/// to empty defaults and lose the user's saved roots and OAuth settings.
struct ServerSidecarSettings: Codable, Equatable, Sendable {
    var roots: [MCP.Root] = []
    var useOAuth: Bool = false
    var oauthClientID: String?
    /// The folder a `headersHelper` runs in. Nil means the user's home folder.
    var headersHelperWorkingDirectory: String?
    /// Variables added to the helper's environment, such as `CLAUDE_PLUGIN_ROOT`.
    var headersHelperEnvironment: [String: String]?
    /// Whether to remove inherited variables whose names look like credentials
    /// before running the helper. Nil means false.
    var headersHelperRemovesCredentialVariables: Bool?
}

/// The settings and credentials entered in the server form.
struct ServerConnectionSettings: Equatable, Sendable {
    var sidecar: ServerSidecarSettings
    var bearerToken: String?
    var oauthClientSecret: String?
}

protocol ServerSettingsStoring {
    func settings(forServerNamed name: String) -> ServerSidecarSettings
    func save(_ settings: ServerSidecarSettings, forServerNamed name: String)
    func removeSettings(forServerNamed name: String)
    func rename(from oldName: String, to newName: String)
}

struct ServerSettingsStore: ServerSettingsStoring, Sendable {
    private static let keyPrefix = "server-settings:"

    private var defaults: UserDefaults { .standard }

    func settings(forServerNamed name: String) -> ServerSidecarSettings {
        guard let data = defaults.data(forKey: Self.keyPrefix + name),
            let settings = try? JSONDecoder().decode(ServerSidecarSettings.self, from: data)
        else {
            return ServerSidecarSettings()
        }
        return settings
    }

    func save(_ settings: ServerSidecarSettings, forServerNamed name: String) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.keyPrefix + name)
    }

    func removeSettings(forServerNamed name: String) {
        defaults.removeObject(forKey: Self.keyPrefix + name)
    }

    func rename(from oldName: String, to newName: String) {
        guard oldName != newName,
            let data = defaults.data(forKey: Self.keyPrefix + oldName)
        else { return }
        defaults.set(data, forKey: Self.keyPrefix + newName)
        defaults.removeObject(forKey: Self.keyPrefix + oldName)
    }
}
