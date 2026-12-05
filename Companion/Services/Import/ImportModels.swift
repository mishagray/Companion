import Foundation

/// An AI client whose MCP configuration Companion can import.
/// Cases are listed in the order the import list shows them.
enum ImportClient: String, CaseIterable, Hashable, Sendable {
    case claudeCode
    case claudeDesktop

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        }
    }
}

/// Where in a client's configuration a server was found.
enum ImportOrigin: Hashable, Sendable {
    /// User scope, such as top-level `mcpServers` in `~/.claude.json`.
    case user
    /// A project entry in `~/.claude.json` (`projects[path].mcpServers`).
    case local(projectPath: String)
    /// A `.mcp.json` file in a project folder.
    case project(projectPath: String)
    /// A server bundled with an installed plugin.
    case plugin(name: String)
    /// Claude Desktop's config file.
    case desktop

    var displayName: String {
        switch self {
        case .user: "User"
        case .local(let path): "Local: \(Self.abbreviate(path))"
        case .project(let path): "Project: \(Self.abbreviate(path))"
        case .plugin(let name): "Plugin: \(name)"
        case .desktop: "Desktop"
        }
    }

    /// Orders sections in the import list.
    var sortRank: Int {
        switch self {
        case .user: 0
        case .local: 1
        case .project: 2
        case .plugin: 3
        case .desktop: 4
        }
    }

    private static func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

/// Something about a discovered server the user may need to fix after importing.
/// Warnings never block an import.
enum ImportWarning: Hashable, Sendable {
    case unresolvedVariable(name: String)
    case unsupportedField(name: String)
    case disabledInClient
    /// A project `.mcp.json` server that Claude Code hasn't approved.
    case notApprovedInClient
    /// The server has a `headersHelper` that runs when the server is added.
    case runsHeadersHelper
    /// The server has a `headersHelper`, but the client wouldn't run it
    /// because the folder isn't trusted.
    case headersHelperNotTrusted
    /// The server has a `headersHelper`, but the client never connects the
    /// server, so it never runs the helper.
    case headersHelperNotApproved

    func message(client: ImportClient) -> String {
        switch self {
        case .unresolvedVariable(let name): "Needs variable: \(name)"
        case .unsupportedField(let name): "\(name) not supported"
        case .disabledInClient: "Disabled in \(client.displayName)"
        case .notApprovedInClient: "Not approved in \(client.displayName)"
        case .runsHeadersHelper: "Runs headersHelper when added"
        case .headersHelperNotTrusted: "headersHelper skipped: folder not trusted"
        case .headersHelperNotApproved:
            "headersHelper skipped: not approved in \(client.displayName)"
        }
    }
}

/// A file or entry that couldn't be imported. Other results are unaffected.
struct ImportIssue: Error, Hashable, Sendable {
    /// The display path of the file, such as `~/.claude.json`.
    var location: String
    var message: String
}

/// A shell command that prints extra HTTP headers as JSON.
struct HeadersHelper: Hashable, Sendable {
    /// The shell command, with `${…}` placeholders already filled in.
    var command: String
    /// The directory the client runs the command in.
    var workingDirectory: String
    /// Variables added on top of the inherited environment.
    var environment: [String: String]
    /// Whether to drop inherited variables that look like credentials.
    /// Claude Code does this for project `.mcp.json` and plugin helpers.
    var removesCredentialVariables: Bool
}

/// A server found in another client's configuration.
struct DiscoveredServer: Identifiable, Hashable, Sendable {
    var name: String
    var client: ImportClient
    /// Every place the server was found. Never empty.
    var origins: [ImportOrigin]
    var configuration: Server.Configuration
    /// A token taken from an `Authorization: Bearer …` header.
    var bearerToken: String?
    var warnings: [ImportWarning]
    /// Runs when the server is added. Nil when the entry has none or the client wouldn't run it.
    var headersHelper: HeadersHelper? = nil

    /// Equal for servers that `ImportServersModel.merge` combines.
    /// The configuration is encoded with sorted keys so that equal `env` and
    /// header dictionaries give the same identifier whatever their iteration order.
    /// Hashed so tokens don't appear in the identifier.
    var id: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let canonical =
            (try? encoder.encode(configuration)).flatMap { String(data: $0, encoding: .utf8) }
            ?? "\(configuration)"
        return "\(client.rawValue)|\(name)|\(canonical)|\(bearerToken ?? "")".sha256Hash
    }
}

/// The result of scanning one client's configuration.
struct ImportScan: Sendable {
    var servers: [DiscoveredServer] = []
    var issues: [ImportIssue] = []
    /// Display paths of the main files the source looked for.
    var checkedLocations: [String] = []

    mutating func add(_ parsed: (servers: [DiscoveredServer], issues: [ImportIssue])) {
        servers += parsed.servers
        issues += parsed.issues
    }
}
