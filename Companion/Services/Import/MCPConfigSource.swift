import Foundation

/// Finds MCP servers in one AI client's configuration files.
protocol MCPConfigSource: Sendable {
    var client: ImportClient { get }

    /// Scans the client's files. Never throws:
    /// problems with a file or entry become `ImportScan.issues`.
    func discover(in environment: ImportEnvironment) -> ImportScan
}

enum MCPConfigSources {
    /// Every source the Import sheet scans, in display order.
    static let all: [any MCPConfigSource] = [ClaudeCodeSource(), ClaudeDesktopSource()]
}
