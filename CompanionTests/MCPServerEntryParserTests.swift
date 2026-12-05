import Foundation
import Testing

@testable import Companion

struct MCPServerEntryParserTests {
    private let context = MCPServerEntryParser.Context(
        client: .claudeCode, origin: .user, location: "~/.claude.json")

    private func json(_ text: String) throws -> ImportJSON {
        try ImportJSON(data: Data(text.utf8))
    }

    private func parse(
        _ text: String, name: String = "server", variables: [String: String] = [:]
    ) throws -> Result<DiscoveredServer, ImportIssue> {
        var context = self.context
        context.variables = variables
        return MCPServerEntryParser.parse(name: name, entry: try json(text), context: context)
    }

    private func server(
        _ text: String, variables: [String: String] = [:]
    ) throws -> DiscoveredServer {
        try parse(text, variables: variables).get()
    }

    // MARK: - Transports

    @Test func commandWithoutTypeIsStdio() throws {
        let server = try server(
            #"{"command": "npx", "args": ["-y", "pkg"], "env": {"DEBUG": "1"}}"#)
        #expect(
            server.configuration
                == .stdio(.init(command: "npx", args: ["-y", "pkg"], env: ["DEBUG": "1"])))
        #expect(server.name == "server")
        #expect(server.client == .claudeCode)
        #expect(server.origins == [.user])
        #expect(server.bearerToken == nil)
        #expect(server.warnings.isEmpty)
    }

    @Test func explicitStdioWithoutArgsLeavesArgsAndEnvMissing() throws {
        let server = try server(#"{"type": "stdio", "command": "uvx"}"#)
        #expect(server.configuration == .stdio(.init(command: "uvx")))
    }

    @Test func numericArgsAndEnvValuesBecomeText() throws {
        let server = try server(
            #"{"command": "server", "args": ["--port", 8080], "env": {"VERBOSE": true}}"#)
        #expect(
            server.configuration
                == .stdio(.init(command: "server", args: ["--port", "8080"], env: ["VERBOSE": "true"])))
    }

    @Test(arguments: ["http", "streamable-http", "HTTP"])
    func httpTypesAreStreamableHTTP(type: String) throws {
        let server = try server(#"{"type": "\#(type)", "url": "https://example.com/mcp"}"#)
        #expect(server.configuration == .streamableHTTP(.init(url: "https://example.com/mcp")))
    }

    @Test func sseTypeIsSSE() throws {
        let server = try server(#"{"type": "sse", "url": "https://example.com/sse"}"#)
        #expect(server.configuration == .sse(.init(url: "https://example.com/sse")))
    }

    @Test func urlWithoutTypeIsStreamableHTTP() throws {
        let server = try server(#"{"url": "https://example.com/mcp"}"#)
        #expect(server.configuration == .streamableHTTP(.init(url: "https://example.com/mcp")))
    }

    // MARK: - Variables

    @Test func variablesAreReplacedInCommandArgsAndEnv() throws {
        let server = try server(
            #"""
            {"command": "${ROOT}/bin/server",
             "args": ["--dir", "${PROJECT:-.}"],
             "env": {"DATA": "${ROOT}/data"}}
            """#,
            variables: ["ROOT": "/plugins/x"])
        #expect(
            server.configuration
                == .stdio(
                    .init(
                        command: "/plugins/x/bin/server", args: ["--dir", "."],
                        env: ["DATA": "/plugins/x/data"])))
        #expect(server.warnings.isEmpty)
    }

    @Test func variablesAreReplacedInURLAndHeaders() throws {
        let server = try server(
            #"""
            {"type": "http", "url": "https://${HOST}/mcp", "headers": {"X-Team": "${TEAM}"}}
            """#,
            variables: ["HOST": "example.com", "TEAM": "core"])
        #expect(
            server.configuration
                == .streamableHTTP(.init(url: "https://example.com/mcp", headers: ["X-Team": "core"])))
    }

    @Test func unresolvedVariableIsKeptAndFlaggedOnce() throws {
        let server = try server(
            #"{"command": "${TOOL}", "args": ["${TOOL}"], "env": {"API_KEY": "${API_KEY}"}}"#)
        #expect(
            server.configuration
                == .stdio(
                    .init(
                        command: "'${TOOL}'", args: ["'${TOOL}'"], env: ["API_KEY": "${API_KEY}"])))
        #expect(
            Set(server.warnings)
                == [.unresolvedVariable(name: "TOOL"), .unresolvedVariable(name: "API_KEY")])
        #expect(server.warnings.count == 2)
    }

    @Test func unterminatedReferenceIsKeptWithoutWarning() throws {
        let server = try server(#"{"command": "echo", "args": ["${OPEN"]}"#)
        #expect(server.configuration == .stdio(.init(command: "echo", args: ["'${OPEN'"])))
        #expect(server.warnings.isEmpty)
    }

    @Test func emptyCommandIsTreatedAsAbsentWhenInferringTransport() throws {
        let server = try server(#"{"command": "  ", "url": "https://example.com/mcp"}"#)
        #expect(server.configuration == .streamableHTTP(.init(url: "https://example.com/mcp")))
    }

    @Test func nonScalarArgsAreAnIssue() throws {
        for args in [#"["a", {"x": 1}, "b"]"#, #"["a", null]"#, #"["a", ["b"]]"#] {
            let result = try parse(#"{"command": "run", "args": \#(args)}"#)
            guard case .failure(let issue) = result else {
                Issue.record("expected an issue for args \(args)")
                continue
            }
            #expect(issue.message == "server: args must be strings")
        }
    }

    // MARK: - Shell quoting

    @Test func argsWithSpacesAreShellQuoted() throws {
        let server = try server(
            #"{"command": "npx", "args": ["mcp-remote", "--header", "Authorization: Bearer x"]}"#)
        #expect(
            server.configuration
                == .stdio(
                    .init(
                        command: "npx",
                        args: ["mcp-remote", "--header", "'Authorization: Bearer x'"])))
    }

    @Test func commandWithSpacesIsShellQuoted() throws {
        let server = try server(#"{"command": "/Applications/My Tool/bin/run"}"#)
        #expect(server.configuration == .stdio(.init(command: "'/Applications/My Tool/bin/run'")))
    }

    @Test func envValuesAreNotShellQuoted() throws {
        let server = try server(#"{"command": "run", "env": {"GREETING": "hello world"}}"#)
        #expect(server.configuration == .stdio(.init(command: "run", env: ["GREETING": "hello world"])))
    }

    // MARK: - Credentials

    @Test func bearerAuthorizationMovesToBearerToken() throws {
        let server = try server(
            #"""
            {"type": "http", "url": "https://example.com/mcp",
             "headers": {"authorization": "bearer abc123", "X-Client": "companion"}}
            """#)
        #expect(server.bearerToken == "abc123")
        #expect(
            server.configuration
                == .streamableHTTP(
                    .init(url: "https://example.com/mcp", headers: ["X-Client": "companion"])))
    }

    @Test func removingTheOnlyHeaderLeavesHeadersMissing() throws {
        let server = try server(
            #"""
            {"type": "http", "url": "https://example.com/mcp",
             "headers": {"Authorization": "Bearer abc123"}}
            """#)
        #expect(server.bearerToken == "abc123")
        #expect(server.configuration == .streamableHTTP(.init(url: "https://example.com/mcp")))
    }

    @Test func nonBearerAuthorizationStaysAHeader() throws {
        let server = try server(
            #"""
            {"type": "http", "url": "https://example.com/mcp",
             "headers": {"Authorization": "Basic dXNlcjpwYXNz"}}
            """#)
        #expect(server.bearerToken == nil)
        #expect(server.configuration.headers == ["Authorization": "Basic dXNlcjpwYXNz"])
    }

    @Test func bearerTokenWithUnresolvedVariableStaysAHeader() throws {
        let server = try server(
            #"""
            {"type": "http", "url": "https://example.com/mcp",
             "headers": {"Authorization": "Bearer ${TOKEN}"}}
            """#)
        #expect(server.bearerToken == nil)
        #expect(server.configuration.headers == ["Authorization": "Bearer ${TOKEN}"])
        #expect(server.warnings == [.unresolvedVariable(name: "TOKEN")])
    }

    // MARK: - Fields Companion can't use

    @Test func headersHelperAndOAuthAreFlagged() throws {
        let server = try server(
            #"""
            {"type": "http", "url": "https://example.com/mcp",
             "headersHelper": "/usr/local/bin/get-headers", "oauth": {"clientId": "abc"}}
            """#)
        #expect(
            server.warnings
                == [.unsupportedField(name: "headersHelper"), .unsupportedField(name: "oauth")])
    }

    // MARK: - headersHelper

    private func server(
        _ text: String, variables: [String: String] = [:],
        helper: MCPServerEntryParser.HeadersHelperPolicy
    ) throws -> DiscoveredServer {
        var context = self.context
        context.variables = variables
        context.headersHelper = helper
        return try MCPServerEntryParser.parse(name: "server", entry: try json(text), context: context)
            .get()
    }

    private let helperEntry = #"""
        {"type": "http", "url": "https://example.com/mcp",
         "headers": {"Authorization": "placeholder"},
         "headersHelper": "${ROOT}/get-headers.sh"}
        """#

    @Test func headersHelperIsRecordedWithRunPolicy() throws {
        let server = try server(
            helperEntry, variables: ["ROOT": "/plugins/x"],
            helper: .run(
                workingDirectory: "/plugins/x",
                environment: ["CLAUDE_PLUGIN_ROOT": "/plugins/x"],
                removesCredentialVariables: true))
        #expect(
            server.headersHelper
                == HeadersHelper(
                    command: "/plugins/x/get-headers.sh",
                    workingDirectory: "/plugins/x",
                    environment: [
                        "CLAUDE_PLUGIN_ROOT": "/plugins/x",
                        "CLAUDE_CODE_MCP_SERVER_NAME": "server",
                        "CLAUDE_CODE_MCP_SERVER_URL": "https://example.com/mcp",
                    ],
                    removesCredentialVariables: true))
        #expect(server.warnings == [.runsHeadersHelper])
        #expect(server.configuration.headers == ["Authorization": "placeholder"])
        #expect(server.bearerToken == nil)
    }

    @Test func headersHelperCommandExpandsOnlyClaudePlaceholders() throws {
        let server = try server(
            #"{"type": "http", "url": "https://example.com/mcp", "headersHelper": "${CLAUDE_PLUGIN_ROOT}/bin/h --home ${HOME} --x ${X:-d} --r ${CLAUDE_PLUGIN_ROOT:-/fallback} $HOME"}"#,
            variables: ["CLAUDE_PLUGIN_ROOT": "/p"],
            helper: .run(
                workingDirectory: "/p", environment: [:], removesCredentialVariables: false))
        #expect(
            server.headersHelper?.command
                == "/p/bin/h --home ${HOME} --x ${X:-d} --r /p $HOME")
        #expect(server.warnings == [.runsHeadersHelper])
    }

    @Test func headersHelperNotTrustedIsSkipped() throws {
        let server = try server(
            helperEntry, variables: ["ROOT": "/plugins/x"], helper: .notTrusted)
        #expect(server.headersHelper == nil)
        #expect(server.warnings == [.headersHelperNotTrusted])
    }

    @Test func stdioEntryIgnoresHeadersHelper() throws {
        let server = try server(
            #"{"command": "server", "headersHelper": "x"}"#,
            helper: .run(
                workingDirectory: "/w", environment: [:], removesCredentialVariables: false))
        #expect(server.headersHelper == nil)
        #expect(server.warnings.isEmpty)
    }

    @Test func blankHeadersHelperIsIgnored() throws {
        let server = try server(
            #"{"type": "http", "url": "https://example.com/mcp", "headersHelper": "  "}"#,
            helper: .run(
                workingDirectory: "/w", environment: [:], removesCredentialVariables: false))
        #expect(server.headersHelper == nil)
        #expect(server.warnings.isEmpty)
    }

    // MARK: - Applying helper headers

    private func helperServer(
        headers: [String: String]? = nil, bearerToken: String? = nil, sse: Bool = false,
        warnings: [ImportWarning] = [.runsHeadersHelper]
    ) -> DiscoveredServer {
        DiscoveredServer(
            name: "server", client: .claudeCode, origins: [.user],
            configuration: sse
                ? .sse(.init(url: "https://example.com/sse", headers: headers))
                : .streamableHTTP(.init(url: "https://example.com/mcp", headers: headers)),
            bearerToken: bearerToken, warnings: warnings,
            headersHelper: HeadersHelper(
                command: "x", workingDirectory: "/w", environment: [:],
                removesCredentialVariables: false))
    }

    @Test func helperBearerReplacesPlaceholder() {
        let result = MCPServerEntryParser.applyingHelperHeaders(
            ["Authorization": "Bearer t", "x-mcp-uri": "u"],
            to: helperServer(headers: ["Authorization": "placeholder", "x-mcp-uri": "u"]))
        #expect(result.bearerToken == "t")
        #expect(result.configuration.headers == ["x-mcp-uri": "u"])
    }

    @Test func helperHeadersOverrideCaseInsensitively() {
        let result = MCPServerEntryParser.applyingHelperHeaders(
            ["x-team": "b"], to: helperServer(headers: ["X-Team": "a"]))
        #expect(result.configuration.headers == ["x-team": "b"])
    }

    @Test func earlierBearerTokenIsKeptWithoutHelperAuthorization() {
        let result = MCPServerEntryParser.applyingHelperHeaders(
            ["X": "1"], to: helperServer(bearerToken: "old"))
        #expect(result.bearerToken == "old")
        #expect(result.configuration.headers == ["X": "1"])
    }

    @Test func nonBearerHelperAuthorizationReplacesToken() {
        let result = MCPServerEntryParser.applyingHelperHeaders(
            ["Authorization": "Basic z"], to: helperServer(bearerToken: "old"))
        #expect(result.bearerToken == nil)
        #expect(result.configuration.headers == ["Authorization": "Basic z"])
    }

    @Test func emptyHelperOutputLeavesHeadersAndToken() {
        let result = MCPServerEntryParser.applyingHelperHeaders(
            [:], to: helperServer(headers: ["A": "1"], bearerToken: "old"))
        #expect(result.bearerToken == "old")
        #expect(result.configuration.headers == ["A": "1"])
    }

    @Test func applyingHelperClearsHelperAndItsWarning() {
        let server = helperServer(
            sse: true, warnings: [.runsHeadersHelper, .unsupportedField(name: "oauth")])
        let result = MCPServerEntryParser.applyingHelperHeaders(["A": "1"], to: server)
        #expect(result.headersHelper == nil)
        #expect(result.warnings == [.unsupportedField(name: "oauth")])
        #expect(result.configuration == .sse(.init(url: "https://example.com/sse", headers: ["A": "1"])))
    }

    @Test func disabledEntryIsFlagged() throws {
        let server = try server(#"{"command": "server", "disabled": true}"#)
        #expect(server.warnings == [.disabledInClient])
    }

    @Test func fieldsThatDontAffectTheConnectionAreIgnored() throws {
        let server = try server(
            #"""
            {"command": "server", "alwaysAllow": ["read"], "timeout": 60000,
             "description": "A server", "disabled": false}
            """#)
        #expect(server.warnings.isEmpty)
    }

    // MARK: - Invalid entries

    @Test(arguments: [
        (#""just a string""#, "entry is not an object"),
        (#"{}"#, "has neither a command nor a URL"),
        (#"{"type": "websocket", "url": "wss://example.com"}"#, "unsupported transport type"),
        (#"{"type": "stdio"}"#, "stdio server has no command"),
        (#"{"type": "http"}"#, "has no URL"),
        (#"{"type": "http", "url": "not a url"}"#, "invalid URL"),
        (#"{"url": "ftp://example.com/mcp"}"#, "invalid URL"),
    ])
    func invalidEntriesBecomeIssues(entry: String, message: String) throws {
        guard case .failure(let issue) = try parse(entry) else {
            Issue.record("Expected an issue for \(entry)")
            return
        }
        #expect(issue.location == "~/.claude.json")
        #expect(issue.message.hasPrefix("server: "))
        #expect(issue.message.contains(message))
    }

    // MARK: - Server maps

    @Test func serverMapReadsWrappedAndBareDocuments() throws {
        let wrapped = try json(#"{"mcpServers": {"a": {"command": "a"}}}"#)
        let bare = try json(#"{"b": {"command": "b"}}"#)
        #expect(MCPServerEntryParser.serverMap(in: wrapped).map { Array($0.keys) } == ["a"])
        #expect(MCPServerEntryParser.serverMap(in: bare).map { Array($0.keys) } == ["b"])
    }

    @Test func parseServersSortsByNameAndCollectsIssues() throws {
        let map = try #require(
            try json(#"{"b": {"command": "b"}, "bad": {}, "a": {"command": "a"}}"#).objectValue)
        let result = MCPServerEntryParser.parseServers(map, context: context)
        #expect(result.servers.map(\.name) == ["a", "b"])
        #expect(result.issues.count == 1)
        #expect(result.issues.first?.message.hasPrefix("bad: ") == true)
    }

    // MARK: - Environment

    @Test func displayPathAbbreviatesHome() {
        let environment = ImportEnvironment.test()
        #expect(environment.displayPath(environment.url(".claude.json")) == "~/.claude.json")
        #expect(environment.displayPath(URL(filePath: "/opt/x.json")) == "/opt/x.json")
    }

    @Test func loadJSONReportsUnreadableAndInvalidFiles() {
        let environment = ImportEnvironment.test(
            ["/Users/tester/bad.json": "{not json"],
            unreadable: ["/Users/tester/locked.json"])
        var issues: [ImportIssue] = []
        #expect(environment.loadJSON(at: environment.url("missing.json"), issues: &issues) == nil)
        #expect(issues.isEmpty)
        #expect(environment.loadJSON(at: environment.url("bad.json"), issues: &issues) == nil)
        #expect(environment.loadJSON(at: environment.url("locked.json"), issues: &issues) == nil)
        #expect(issues.map(\.location) == ["~/bad.json", "~/locked.json"])
        let message = issues.first?.message ?? ""
        #expect(message.hasPrefix("Invalid JSON: "))
        #expect(message.count > "Invalid JSON: ".count)
    }
}
