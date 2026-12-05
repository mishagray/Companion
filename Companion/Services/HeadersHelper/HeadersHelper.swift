import Foundation

/// A `headersHelper` command and the context it runs in.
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

extension HeadersHelper {
    /// The helper for a saved or draft server, or nil when it has none.
    ///
    /// The working directory defaults to `homeDirectory`. A leading `~` is expanded to it
    /// and a relative path is resolved against it, not the app's current directory.
    /// The environment is the sidecar's variables plus
    /// `CLAUDE_CODE_MCP_SERVER_NAME` and `CLAUDE_CODE_MCP_SERVER_URL`,
    /// which always describe this server.
    init?(server: Server, sidecar: ServerSidecarSettings, homeDirectory: String) {
        guard
            let command = server.configuration.headersHelper?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !command.isEmpty
        else { return nil }
        var environment = sidecar.headersHelperEnvironment ?? [:]
        environment["CLAUDE_CODE_MCP_SERVER_NAME"] = server.name
        environment["CLAUDE_CODE_MCP_SERVER_URL"] = server.configuration.url ?? ""
        let directory = sidecar.headersHelperWorkingDirectory?
            .trimmingCharacters(in: .whitespacesAndNewlines).nonempty
            .map { Self.resolve($0, homeDirectory: homeDirectory) }
        self.init(
            command: command,
            workingDirectory: directory ?? homeDirectory,
            environment: environment,
            removesCredentialVariables: sidecar.headersHelperRemovesCredentialVariables ?? false
        )
    }

    private static func resolve(_ path: String, homeDirectory: String) -> String {
        if path == "~" { return homeDirectory }
        if path.hasPrefix("~/") {
            return (homeDirectory as NSString).appendingPathComponent(String(path.dropFirst(2)))
        }
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return expanded }
        return (homeDirectory as NSString).appendingPathComponent(expanded)
    }
}
