import Foundation
import Testing

@testable import Companion

struct ClaudeDesktopSourceTests {
    private let configPath =
        "\(ImportEnvironment.testHome)/Library/Application Support/Claude/claude_desktop_config.json"

    private func scan(_ files: [String: String]) -> ImportScan {
        ClaudeDesktopSource().discover(in: .test(files))
    }

    @Test func readsTypicalConfig() throws {
        let scan = scan([
            configPath: #"""
            {"globalShortcut": "",
             "mcpServers": {
               "filesystem": {"command": "npx",
                              "args": ["-y", "@modelcontextprotocol/server-filesystem", "/Users/tester/Desktop"]},
               "weather": {"command": "uvx", "args": ["weather"], "env": {"API_KEY": "abc"}}
             }}
            """#
        ])
        #expect(scan.servers.map(\.name) == ["filesystem", "weather"])
        #expect(scan.servers.allSatisfy { $0.client == .claudeDesktop && $0.origins == [.desktop] })
        let weather = try #require(scan.servers.last)
        #expect(
            weather.configuration
                == .stdio(.init(command: "uvx", args: ["weather"], env: ["API_KEY": "abc"])))
        #expect(scan.issues.isEmpty)
    }

    @Test func headersHelperIsUnsupported() throws {
        let scan = scan([
            configPath: #"""
            {"mcpServers": {"h": {"type": "http", "url": "https://h.example.com/mcp",
                                  "headersHelper": "get-headers"}}}
            """#
        ])
        let server = try #require(scan.servers.first)
        #expect(server.headersHelper == nil)
        #expect(server.warnings == [.unsupportedField(name: "headersHelper")])
    }

    @Test func missingConfigGivesNothing() {
        let scan = scan([:])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues.isEmpty)
        #expect(
            scan.checkedLocations == ["~/Library/Application Support/Claude/claude_desktop_config.json"])
    }

    @Test func invalidJSONIsAnIssue() {
        let scan = scan([configPath: "{"])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues.count == 1)
    }

    @Test func configWithoutServersGivesNothing() {
        let scan = scan([configPath: #"{"globalShortcut": "Cmd+Space"}"#])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues.isEmpty)
    }

    @Test func registryListsClaudeCodeThenDesktop() {
        #expect(MCPConfigSources.all.map(\.client) == [.claudeCode, .claudeDesktop])
    }
}
