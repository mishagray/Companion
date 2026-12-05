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

    // MARK: - Project approval

    private func projectScan(
        projectEntry: String, settings: String? = nil
    ) -> [String: [ImportWarning]] {
        var files = [
            "\(home)/.claude.json":
                #"{"projects": {"/Users/tester/dev/a": \#(projectEntry)}}"#,
            "\(home)/dev/a/.mcp.json":
                #"{"mcpServers": {"on": {"command": "on"}, "off": {"command": "off"}, "new": {"command": "new"}}}"#,
        ]
        if let settings { files["\(home)/.claude/settings.json"] = settings }
        let scan = scan(files)
        return Dictionary(uniqueKeysWithValues: scan.servers.map { ($0.name, $0.warnings) })
    }

    @Test func projectServersApprovalFollowsEnabledAndDisabledLists() {
        let warnings = projectScan(
            projectEntry: #"{"enabledMcpjsonServers": ["on"], "disabledMcpjsonServers": ["off"]}"#)
        #expect(warnings["on"] == [])
        #expect(warnings["off"] == [.notApprovedInClient])
        #expect(warnings["new"] == [.notApprovedInClient])
    }

    @Test func enableAllApprovesEverythingExceptDisabledServers() {
        let inProject = projectScan(
            projectEntry: #"{"enableAllProjectMcpServers": true, "disabledMcpjsonServers": ["off"]}"#)
        #expect(inProject["on"] == [])
        #expect(inProject["new"] == [])
        #expect(inProject["off"] == [.notApprovedInClient])

        let inSettings = projectScan(
            projectEntry: #"{}"#, settings: #"{"enableAllProjectMcpServers": true}"#)
        #expect(inSettings.values.allSatisfy { $0.isEmpty })
    }

    @Test func localAndUserServersAreNeverFlaggedNotApproved() {
        let scan = scan([
            "\(home)/.claude.json": #"""
            {"mcpServers": {"u": {"command": "u"}},
             "projects": {"/Users/tester/dev/a": {"mcpServers": {"l": {"command": "l"}}}}}
            """#
        ])
        #expect(scan.servers.count == 2)
        #expect(scan.servers.allSatisfy { !$0.warnings.contains(.notApprovedInClient) })
    }

    // MARK: - headersHelper

    private let helperServer = #"{"type": "http", "url": "https://h.example.com/mcp", "headersHelper": "get-headers"}"#

    @Test func userScopeHelperRunsInClaudeFolder() throws {
        let scan = scan([
            "\(home)/.claude.json": #"{"mcpServers": {"h": \#(helperServer)}}"#
        ])
        let helper = try #require(scan.servers.first?.headersHelper)
        #expect(helper.command == "get-headers")
        #expect(helper.workingDirectory == "/Users/tester/.claude")
        #expect(!helper.removesCredentialVariables)
        #expect(helper.environment["CLAUDE_CODE_MCP_SERVER_NAME"] == "h")
        #expect(scan.servers.first?.warnings == [.runsHeadersHelper])
    }

    @Test func localScopeHelperNeedsTrust() throws {
        let trusted = scan([
            "\(home)/.claude.json": #"""
            {"projects": {"/Users/tester/dev/a": {"hasTrustDialogAccepted": true,
              "mcpServers": {"h": \#(helperServer)}}}}
            """#
        ])
        let helper = try #require(trusted.servers.first?.headersHelper)
        #expect(helper.workingDirectory == "/Users/tester/dev/a")
        #expect(!helper.removesCredentialVariables)

        let untrusted = scan([
            "\(home)/.claude.json": #"""
            {"projects": {"/Users/tester/dev/a": {"mcpServers": {"h": \#(helperServer)}}}}
            """#
        ])
        #expect(untrusted.servers.first?.headersHelper == nil)
        #expect(untrusted.servers.first?.warnings == [.headersHelperNotTrusted])
    }

    @Test func projectMCPJSONHelperNeedsTrust() throws {
        let trusted = scan([
            "\(home)/.claude.json":
                #"{"projects": {"/Users/tester/dev/a": {"hasTrustDialogAccepted": true, "enabledMcpjsonServers": ["h"]}}}"#,
            "\(home)/dev/a/.mcp.json": #"{"mcpServers": {"h": \#(helperServer)}}"#,
        ])
        let helper = try #require(trusted.servers.first?.headersHelper)
        #expect(helper.workingDirectory == "/Users/tester/dev/a")
        #expect(helper.removesCredentialVariables)

        let untrusted = scan([
            "\(home)/.claude.json":
                #"{"projects": {"/Users/tester/dev/a": {"enabledMcpjsonServers": ["h"]}}}"#,
            "\(home)/dev/a/.mcp.json": #"{"mcpServers": {"h": \#(helperServer)}}"#,
        ])
        #expect(untrusted.servers.first?.headersHelper == nil)
        #expect(untrusted.servers.first?.warnings.contains(.headersHelperNotTrusted) == true)
    }

    @Test func unapprovedProjectServersSkipTheirHelper() throws {
        for entry in [
            #"{"hasTrustDialogAccepted": true, "enabledMcpjsonServers": ["other"]}"#,
            #"{"hasTrustDialogAccepted": true, "enabledMcpjsonServers": ["h"], "disabledMcpjsonServers": ["h"]}"#,
        ] {
            let scan = scan([
                "\(home)/.claude.json": #"{"projects": {"/Users/tester/dev/a": \#(entry)}}"#,
                "\(home)/dev/a/.mcp.json": #"{"mcpServers": {"h": \#(helperServer)}}"#,
            ])
            let server = try #require(scan.servers.first)
            #expect(server.headersHelper == nil)
            #expect(server.warnings == [.headersHelperNotApproved, .notApprovedInClient])
        }
    }

    @Test func approvedTrustedProjectServerKeepsItsHelper() throws {
        let scan = scan([
            "\(home)/.claude.json": #"""
            {"projects": {"/Users/tester/dev/a": {"hasTrustDialogAccepted": true,
              "enabledMcpjsonServers": ["h"]}}}
            """#,
            "\(home)/dev/a/.mcp.json": #"{"mcpServers": {"h": \#(helperServer)}}"#,
        ])
        let server = try #require(scan.servers.first)
        #expect(server.headersHelper != nil)
        #expect(server.warnings == [.runsHeadersHelper])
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
        #expect(scan.issues.map(\.location) == ["~/.claude.json"])
        #expect(scan.issues.first?.message.hasPrefix("Invalid JSON") == true)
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

    // MARK: - Plugins

    private var pluginRoot: String { "\(home)/.claude/plugins/cache/market/apple-mail/1.0.0" }

    private func installedPlugins(_ keysAndPaths: [(String, String)]) -> String {
        let entries = keysAndPaths.map { key, path in
            #""\#(key)": [{"scope": "user", "installPath": "\#(path)", "version": "1.0.0"}]"#
        }
        return #"{"version": 2, "plugins": {\#(entries.joined(separator: ", "))}}"#
    }

    private var installedPath: String { "\(home)/.claude/plugins/installed_plugins.json" }

    @Test func readsPluginMCPJSONAndFillsInPluginRoot() throws {
        let scan = scan([
            installedPath: installedPlugins([("apple-mail@apple-mail-mcp", pluginRoot)]),
            "\(pluginRoot)/.mcp.json": #"""
            {"mcpServers": {"apple-mail": {
               "command": "${CLAUDE_PLUGIN_ROOT}/bin/apple-mail",
               "args": ["--project", "${CLAUDE_PROJECT_DIR:-.}"]}}}
            """#,
        ])
        #expect(scan.issues.isEmpty)
        let server = try #require(scan.servers.first)
        #expect(scan.servers.count == 1)
        #expect(server.name == "apple-mail")
        #expect(server.origins == [.plugin(name: "apple-mail")])
        #expect(
            server.configuration
                == .stdio(.init(command: "\(pluginRoot)/bin/apple-mail", args: ["--project", "."])))
        #expect(server.warnings.isEmpty)
        #expect(scan.checkedLocations.contains("~/.claude/plugins/installed_plugins.json"))
    }

    @Test func pluginHelperRunsInPluginRoot() throws {
        let scan = scan([
            installedPath: installedPlugins([("p@m", pluginRoot)]),
            "\(pluginRoot)/.mcp.json": #"""
            {"h": {"type": "http", "url": "https://h.example.com/mcp",
                   "headersHelper": "${CLAUDE_PLUGIN_ROOT}/bin/headers"}}
            """#,
        ])
        let helper = try #require(scan.servers.first?.headersHelper)
        #expect(helper.command == "\(pluginRoot)/bin/headers")
        #expect(helper.workingDirectory == pluginRoot)
        #expect(helper.environment["CLAUDE_PLUGIN_ROOT"] == pluginRoot)
        #expect(helper.removesCredentialVariables)
    }

    @Test func readsBarePluginMCPJSON() {
        let scan = scan([
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.mcp.json": #"{"mail": {"type": "http", "url": "https://mail.example.com/mcp"}}"#,
        ])
        #expect(scan.servers.map(\.name) == ["mail"])
    }

    @Test func readsInlineServersFromPluginManifest() {
        let scan = scan([
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.claude-plugin/plugin.json": #"""
            {"name": "apple-mail", "mcpServers": {"mail": {"command": "${CLAUDE_PLUGIN_ROOT}/mail"}}}
            """#,
        ])
        #expect(scan.servers.map(\.configuration) == [.stdio(.init(command: "\(pluginRoot)/mail"))])
    }

    @Test func readsServersFromPathInPluginManifest() {
        let scan = scan([
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.claude-plugin/plugin.json":
                #"{"name": "apple-mail", "mcpServers": "./config/servers.json"}"#,
            "\(pluginRoot)/config/servers.json": #"{"mcpServers": {"mail": {"command": "mail"}}}"#,
        ])
        #expect(scan.servers.map(\.name) == ["mail"])
        #expect(scan.issues.isEmpty)
    }

    @Test func skipsPluginsDisabledInSettings() {
        let off = "\(home)/.claude/plugins/cache/m/off/1"
        let on = "\(home)/.claude/plugins/cache/m/on/1"
        let unlisted = "\(home)/.claude/plugins/cache/m/unlisted/1"
        let scan = scan([
            installedPath: installedPlugins([("off@m", off), ("on@m", on), ("unlisted@m", unlisted)]),
            "\(home)/.claude/settings.json": #"{"enabledPlugins": {"off@m": false, "on@m": true}}"#,
            "\(off)/.mcp.json": #"{"off-server": {"command": "off"}}"#,
            "\(on)/.mcp.json": #"{"on-server": {"command": "on"}}"#,
            "\(unlisted)/.mcp.json": #"{"unlisted-server": {"command": "unlisted"}}"#,
        ])
        #expect(scan.servers.map(\.name) == ["on-server", "unlisted-server"])
    }

    @Test func missingInstallPathIsSkippedSilently() {
        let scan = scan([installedPath: installedPlugins([("gone@m", "\(home)/nowhere")])])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues.isEmpty)
    }

    @Test func manifestPathToMCPJSONIsNotReadTwice() {
        let scan = scan([
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.mcp.json": #"{"mail": {"command": "mail"}}"#,
            "\(pluginRoot)/.claude-plugin/plugin.json":
                #"{"name": "apple-mail", "mcpServers": "./foo/../.mcp.json"}"#,
        ])
        #expect(scan.servers.count == 1)
        #expect(scan.issues.isEmpty)
    }

    @Test func manifestPathOutsideThePluginFolderIsAnIssue() {
        let scan = scan([
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.claude-plugin/plugin.json":
                #"{"name": "apple-mail", "mcpServers": "../../other/servers.json"}"#,
            "\(home)/.claude/plugins/cache/market/other/servers.json":
                #"{"mail": {"command": "mail"}}"#,
        ])
        #expect(scan.servers.isEmpty)
        #expect(scan.issues.count == 1)
        #expect(scan.issues.first?.location.hasSuffix("plugin.json") == true)
    }

    @Test func malformedClaudeJSONStillLoadsPlugins() {
        let scan = scan([
            "\(home)/.claude.json": "{ not json",
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.mcp.json": #"{"mail": {"command": "mail"}}"#,
        ])
        #expect(scan.servers.map(\.name) == ["mail"])
        #expect(scan.issues.map(\.location) == ["~/.claude.json"])
    }
}
