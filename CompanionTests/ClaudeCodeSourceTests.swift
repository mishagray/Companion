import Foundation
import Testing

@testable import Companion

struct ClaudeCodeSourceTests {
    private let home = ImportEnvironment.testHome

    private func scan(
        _ files: [String: String], unreadable: Set<String> = []
    ) -> ImportScan {
        ClaudeCodeSource().discover(in: .test(files, unreadable: unreadable))
    }

    // MARK: - ~/.claude.json

    @Test func readsUserScopeServers() throws {
        let scan = scan([
            "\(home)/.claude.json": #"""
            {"numStartups": 12,
             "mcpServers": {
               "memory": {"type": "stdio", "command": "uv", "args": ["run", "memory"],
                          "env": {"VAULT": "/vault"}},
               "docs": {"type": "http", "url": "https://docs.example.com/mcp", "alwaysAllow": []}
             }}
            """#
        ])
        #expect(scan.servers.map(\.name) == ["docs", "memory"])
        #expect(scan.servers.allSatisfy { $0.origins == [.user] && $0.client == .claudeCode })
        let memory = try #require(scan.servers.first { $0.name == "memory" })
        #expect(
            memory.configuration
                == .stdio(.init(command: "uv", args: ["run", "memory"], env: ["VAULT": "/vault"])))
        #expect(scan.issues.isEmpty)
        #expect(scan.checkedLocations.contains("~/.claude.json"))
    }

    @Test func readsLocalProjectServersWithProjectDirectory() throws {
        let scan = scan([
            "\(home)/.claude.json": #"""
            {"projects": {
               "/Users/tester/dev/app": {
                 "allowedTools": [],
                 "mcpServers": {
                   "sosumi": {"type": "http", "url": "https://sosumi.ai/mcp"},
                   "local-tool": {"command": "${CLAUDE_PROJECT_DIR}/bin/tool"}
                 }},
               "/Users/tester/dev/empty": {"mcpServers": {}}
             }}
            """#
        ])
        #expect(scan.servers.map(\.name) == ["local-tool", "sosumi"])
        #expect(
            scan.servers.allSatisfy { $0.origins == [.local(projectPath: "/Users/tester/dev/app")] })
        let tool = try #require(scan.servers.first { $0.name == "local-tool" })
        #expect(tool.configuration == .stdio(.init(command: "/Users/tester/dev/app/bin/tool")))
        #expect(tool.warnings.isEmpty)
    }

    @Test func readsProjectMCPJSONFilesWrappedAndBare() throws {
        let scan = scan([
            "\(home)/.claude.json": #"""
            {"projects": {"/Users/tester/dev/a": {}, "/Users/tester/dev/b": {},
                          "/Users/tester/dev/gone": {}}}
            """#,
            "\(home)/dev/a/.mcp.json": #"{"mcpServers": {"alpha": {"command": "alpha"}}}"#,
            "\(home)/dev/b/.mcp.json":
                #"{"beta": {"command": "beta", "args": ["${CLAUDE_PROJECT_DIR:-.}"]}}"#,
        ])
        #expect(scan.issues.isEmpty)
        let alpha = try #require(scan.servers.first { $0.name == "alpha" })
        #expect(alpha.origins == [.project(projectPath: "/Users/tester/dev/a")])
        let beta = try #require(scan.servers.first { $0.name == "beta" })
        #expect(beta.origins == [.project(projectPath: "/Users/tester/dev/b")])
        #expect(beta.configuration == .stdio(.init(command: "beta", args: ["/Users/tester/dev/b"])))
    }

    @Test func missingConfigGivesNoServersAndNoIssues() {
        let scan = scan([:])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues.isEmpty)
        #expect(scan.checkedLocations.contains("~/.claude.json"))
    }

    @Test func malformedConfigIsAnIssue() {
        let scan = scan(["\(home)/.claude.json": "{ not json"])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues == [ImportIssue(location: "~/.claude.json", message: "Invalid JSON")])
    }

    @Test func unreadableProjectFileIsAnIssueAndOthersStillLoad() throws {
        let scan = scan(
            [
                "\(home)/.claude.json": #"""
                {"mcpServers": {"memory": {"command": "memory"}},
                 "projects": {"/Users/tester/Documents/app": {}}}
                """#
            ],
            unreadable: ["\(home)/Documents/app/.mcp.json"])
        #expect(scan.servers.map(\.name) == ["memory"])
        #expect(scan.issues.map(\.location) == ["~/Documents/app/.mcp.json"])
    }

    @Test func invalidEntryIsAnIssueAndOtherEntriesStillLoad() {
        let scan = scan([
            "\(home)/.claude.json":
                #"{"mcpServers": {"good": {"command": "good"}, "broken": {"type": "http"}}}"#
        ])
        #expect(scan.servers.map(\.name) == ["good"])
        #expect(scan.issues.count == 1)
        #expect(scan.issues.first?.location == "~/.claude.json")
    }
}
