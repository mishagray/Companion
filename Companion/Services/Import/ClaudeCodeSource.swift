import Foundation

/// Finds servers that Claude Code is set up to use.
///
/// - User scope: top-level `mcpServers` in `~/.claude.json`.
/// - Local scope: `projects[path].mcpServers` in `~/.claude.json`.
/// - Project scope: `<path>/.mcp.json` for each project in `~/.claude.json`.
///   Reading a project under a protected folder such as `~/Documents`
///   can show a macOS folder-access prompt.
struct ClaudeCodeSource: MCPConfigSource {
    var client: ImportClient { .claudeCode }

    func discover(in environment: ImportEnvironment) -> ImportScan {
        var scan = ImportScan()
        discoverConfig(in: environment, into: &scan)
        return scan
    }

    private func discoverConfig(in environment: ImportEnvironment, into scan: inout ImportScan) {
        let configURL = environment.url(".claude.json")
        let location = environment.displayPath(configURL)
        scan.checkedLocations.append(location)

        guard let document = environment.loadJSON(at: configURL, issues: &scan.issues) else {
            return
        }

        if let map = document["mcpServers"]?.objectValue {
            scan.add(
                MCPServerEntryParser.parseServers(
                    map, context: .init(client: client, origin: .user, location: location)))
        }

        let projects = document["projects"]?.objectValue ?? [:]
        for path in projects.keys.sorted() {
            let variables = ["CLAUDE_PROJECT_DIR": path]

            if let map = projects[path]?["mcpServers"]?.objectValue, !map.isEmpty {
                scan.add(
                    MCPServerEntryParser.parseServers(
                        map,
                        context: .init(
                            client: client, origin: .local(projectPath: path),
                            variables: variables, location: location)))
            }

            let projectFile = URL(filePath: path, directoryHint: .isDirectory)
                .appending(path: ".mcp.json")
            if let projectDocument = environment.loadJSON(at: projectFile, issues: &scan.issues),
                let map = MCPServerEntryParser.serverMap(in: projectDocument)
            {
                scan.add(
                    MCPServerEntryParser.parseServers(
                        map,
                        context: .init(
                            client: client, origin: .project(projectPath: path),
                            variables: variables,
                            location: environment.displayPath(projectFile))))
            }
        }
    }
}
