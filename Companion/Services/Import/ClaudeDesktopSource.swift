import Foundation

/// Finds servers in Claude Desktop's
/// `~/Library/Application Support/Claude/claude_desktop_config.json`.
///
/// Only the `mcpServers` key is read: the file also holds app preferences.
/// Desktop extensions (`.dxt`) aren't imported.
struct ClaudeDesktopSource: MCPConfigSource {
    var client: ImportClient { .claudeDesktop }

    func discover(in environment: ImportEnvironment) -> ImportScan {
        var scan = ImportScan()
        let url = environment.url("Library/Application Support/Claude/claude_desktop_config.json")
        let location = environment.displayPath(url)
        scan.checkedLocations.append(location)

        guard let document = environment.loadJSON(at: url, issues: &scan.issues),
            let map = document["mcpServers"]?.objectValue
        else {
            return scan
        }
        scan.add(
            MCPServerEntryParser.parseServers(
                map, context: .init(client: client, origin: .desktop, location: location)))
        return scan
    }
}
