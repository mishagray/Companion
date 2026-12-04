# Import MCP Servers from Local AI Clients: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an "Import…" action on macOS. It scans Claude Code and Claude Desktop config files, lists the MCP servers it finds, and adds the ones the user checks.

**Architecture:** Each client has a source type that conforms to `MCPConfigSource`. A source reads files through an `ImportEnvironment`, which is a home directory plus a `FileReading` protocol, and returns an `ImportScan`. All sources share one entry parser, `MCPServerEntryParser`, which reads the common `mcpServers` entry format, fills in variables, and pulls out bearer tokens. `ImportServersModel` runs the sources off the main actor, merges and groups the results, and tracks the selection. `ServerStore.importServers(_:)` adds the selected servers through the existing `addServer` path.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, Foundation. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-04-import-mcp-servers-design.md`

## Global Constraints

- Swift 6 language mode (`SWIFT_VERSION = 6.0`) with strict concurrency. There's no default actor isolation, so mark UI models `@MainActor` explicitly.
- Deployment targets: macOS 15.4, iOS 18.4, visionOS 2.4. Importer types (models, parser, sources, `ImportServersModel`) must compile on all three. Only the UI entry points and `ImportServersSheet` are `#if os(macOS)`.
- Don't run any client's CLI. Read config files only.
- Don't fill `${VAR}` from the app's or the user's environment. Use only the variables the source passes in (`CLAUDE_PLUGIN_ROOT`, `CLAUDE_PROJECT_DIR`).
- A `discover(in:)` call never throws. A missing file gives no results and no issue.
- Tests use Swift Testing (`import Testing`, `@Test`, `#expect`) and the in-memory `FileReading`. No test reads the real home directory or Keychain.
- The Xcode project uses synchronized folders (`PBXFileSystemSynchronizedRootGroup`). New files under `Companion/` and `CompanionTests/` are added to their targets automatically, so don't edit `project.pbxproj`.
- Commit messages follow the repo's style: an imperative sentence with no prefix, such as "Add …".
- Test command used below (the same one CI runs):
  `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/<Suite>`

**Refinements to the spec, decided while planning:**
- `ImportScan.checkedLocations` is `[String]`, holding display paths such as `~/.claude.json`, instead of `[URL]`.
- Merging combines rows that share the client, **name**, configuration, and bearer token. The spec only named client and configuration. Including the name keeps two differently named entries visible.
- `ServerStore.Sheet.importServers` exists on every platform. Only the code that presents it is macOS-only, and iOS and visionOS never set it.
- Name clashes are resolved in this order: `memory`, then `memory (Claude Desktop)`, then `memory (Claude Desktop) 2`, then `memory (Claude Desktop) 3`.
- `importServers` skips a server whose configuration has already been added, including one added earlier in the same batch.

## File Structure

| File | Responsibility |
| --- | --- |
| `Companion/Services/Import/ImportJSON.swift` | A small JSON value enum for reading other clients' files |
| `Companion/Services/Import/ImportModels.swift` | `ImportClient`, `ImportOrigin`, `ImportWarning`, `ImportIssue`, `DiscoveredServer`, `ImportScan` |
| `Companion/Services/Import/ImportEnvironment.swift` | `FileReading`, `LocalFileReader`, `ImportEnvironment` (home, display paths, JSON loading) |
| `Companion/Services/Import/MCPServerEntryParser.swift` | Entry to `DiscoveredServer` mapping, `VariableExpander` |
| `Companion/Services/Import/MCPConfigSource.swift` | The `MCPConfigSource` protocol and the `MCPConfigSources.all` registry |
| `Companion/Services/Import/ClaudeCodeSource.swift` | `~/.claude.json` (user and local), project `.mcp.json`, plugins |
| `Companion/Services/Import/ClaudeDesktopSource.swift` | `claude_desktop_config.json` |
| `Companion/Models/ServerStore+Import.swift` | `isAlreadyAdded`, `importName(for:)`, `importServers`, `Server.Configuration.normalizedForImport` |
| `Companion/Views/Import/ImportServersModel.swift` | Scan, merge, group, selection |
| `Companion/Views/Import/ImportServersSheet.swift` | The macOS sheet UI |
| Modify `Companion/Models/ServerStore.swift` | The `Sheet.importServers` case and `presentImportServers()` |
| Modify `Companion/ContentView.swift` | Present the sheet; pass the Welcome import action |
| Modify `Companion/Views/SidebarView.swift` | Toolbar "Import…" button |
| Modify `Companion/Views/Onboarding/WelcomeView.swift` | "Import from AI Clients..." button |
| Modify `docs/manual-test-checklist.md` | An "Import" section |
| `CompanionTests/ImportTestSupport.swift` | `InMemoryFiles`, `ImportEnvironment.test`, `makeDiscoveredServer` |
| `CompanionTests/MCPServerEntryParserTests.swift` | Parser tests |
| `CompanionTests/ClaudeCodeSourceTests.swift` | Claude Code source tests |
| `CompanionTests/ClaudeDesktopSourceTests.swift` | Claude Desktop source tests |
| `CompanionTests/ImportServersModelTests.swift` | Merge, grouping, and selection tests |
| Modify `CompanionTests/ServerStoreTests.swift` | Import tests that use the existing private fakes |

---

### Task 1: Import framework and entry parser

**Files:**
- Create: `Companion/Services/Import/ImportJSON.swift`
- Create: `Companion/Services/Import/ImportModels.swift`
- Create: `Companion/Services/Import/ImportEnvironment.swift`
- Create: `Companion/Services/Import/MCPServerEntryParser.swift`
- Create: `Companion/Services/Import/MCPConfigSource.swift`
- Create: `CompanionTests/ImportTestSupport.swift`
- Test: `CompanionTests/MCPServerEntryParserTests.swift`

**Interfaces:**
- Consumes: `Server.Configuration` and its nested `StdioConfig(command:args:env:)`, `SSEConfig(url:headers:)` and `StreamableHTTPConfig(url:headers:)` (memberwise inits in `Companion/Models/Server.swift`), and `String.sha256Hash` (`Companion/Extensions/String+Hash.swift`).
- Produces:
  - `enum ImportJSON` with `init(data:) throws`, `subscript(key:) -> ImportJSON?`, `stringValue`, `boolValue`, `arrayValue`, `objectValue`, `scalarText`
  - `enum ImportClient: String, CaseIterable { case claudeCode, claudeDesktop }` with `displayName`
  - `enum ImportOrigin { case user, local(projectPath:), project(projectPath:), plugin(name:), desktop }` with `displayName` and `sortRank`
  - `enum ImportWarning { case unresolvedVariable(name:), unsupportedField(name:), disabledInClient }` with `message(client:)`
  - `struct ImportIssue: Error { location: String; message: String }`
  - `struct DiscoveredServer: Identifiable { name, client, origins, configuration, bearerToken, warnings; id }`
  - `struct ImportScan { servers; issues; checkedLocations: [String]; mutating func add(_:) }`
  - `protocol FileReading { func data(at: URL) throws -> Data? }`, `struct LocalFileReader`
  - `struct ImportEnvironment { homeDirectory; files; static var live; func url(_:); func displayPath(_:); func loadJSON(at:issues:) }`
  - `enum MCPServerEntryParser` with `Context`, `serverMap(in:)`, `parseServers(_:context:)`, `parse(name:entry:context:) -> Result<DiscoveredServer, ImportIssue>`
  - `protocol MCPConfigSource { var client: ImportClient { get }; func discover(in: ImportEnvironment) -> ImportScan }`
  - `enum MCPConfigSources { static let all: [any MCPConfigSource] }`
  - Test support: `InMemoryFiles`, `ImportEnvironment.testHome`, `ImportEnvironment.test(_:unreadable:)`, `makeDiscoveredServer(_:client:origin:command:)`

- [ ] **Step 1: Write the test support file**

Create `CompanionTests/ImportTestSupport.swift`:

```swift
import Foundation

@testable import Companion

/// A `FileReading` that serves files from a dictionary keyed by absolute path.
struct InMemoryFiles: FileReading {
    var contents: [String: Data]
    var unreadable: Set<String>

    init(_ files: [String: String] = [:], unreadable: Set<String> = []) {
        contents = files.mapValues { Data($0.utf8) }
        self.unreadable = unreadable
    }

    func data(at url: URL) throws -> Data? {
        let path = url.path(percentEncoded: false)
        if unreadable.contains(path) {
            throw CocoaError(.fileReadNoPermission)
        }
        return contents[path]
    }
}

extension ImportEnvironment {
    static let testHome = "/Users/tester"

    static func test(
        _ files: [String: String] = [:], unreadable: Set<String> = []
    ) -> ImportEnvironment {
        ImportEnvironment(
            homeDirectory: URL(filePath: testHome, directoryHint: .isDirectory),
            files: InMemoryFiles(files, unreadable: unreadable)
        )
    }
}

/// A stdio server found by a scan, for model and store tests.
func makeDiscoveredServer(
    _ name: String,
    client: ImportClient = .claudeCode,
    origin: ImportOrigin = .user,
    command: String? = nil
) -> DiscoveredServer {
    DiscoveredServer(
        name: name,
        client: client,
        origins: [origin],
        configuration: .stdio(.init(command: command ?? name)),
        bearerToken: nil,
        warnings: []
    )
}
```

- [ ] **Step 2: Write the failing parser tests**

Create `CompanionTests/MCPServerEntryParserTests.swift`:

```swift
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
                == .stdio(.init(command: "${TOOL}", args: ["${TOOL}"], env: ["API_KEY": "${API_KEY}"])))
        #expect(
            Set(server.warnings)
                == [.unresolvedVariable(name: "TOOL"), .unresolvedVariable(name: "API_KEY")])
        #expect(server.warnings.count == 2)
    }

    @Test func unterminatedReferenceIsKeptWithoutWarning() throws {
        let server = try server(#"{"command": "echo", "args": ["${OPEN"]}"#)
        #expect(server.configuration == .stdio(.init(command: "echo", args: ["${OPEN"])))
        #expect(server.warnings.isEmpty)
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
        #expect(issues.first?.message == "Invalid JSON")
    }
}
```

- [ ] **Step 3: Run the tests to verify they fail**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/MCPServerEntryParserTests`
Expected: The build fails with errors like `cannot find type 'FileReading' in scope` and `cannot find 'MCPServerEntryParser' in scope`.

- [ ] **Step 4: Create `ImportJSON.swift`**

Create `Companion/Services/Import/ImportJSON.swift`:

```swift
import Foundation

/// A JSON value read from another client's config file.
///
/// Import doesn't decode these files with `MCP.Value`,
/// because `MCP.Value` decodes strings that look like data URLs as `.data`.
enum ImportJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ImportJSON])
    case object([String: ImportJSON])

    init(data: Data) throws {
        self = try JSONDecoder().decode(ImportJSON.self, from: data)
    }

    subscript(key: String) -> ImportJSON? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var arrayValue: [ImportJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: ImportJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Strings, numbers, and booleans as text.
    /// Some configs write `args` and `env` values as numbers or booleans.
    var scalarText: String? {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            if value.rounded() == value, abs(value) < 1e15 {
                return String(Int(value))
            }
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null, .array, .object:
            return nil
        }
    }
}

extension ImportJSON: Decodable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ImportJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: ImportJSON].self))
        }
    }
}
```

- [ ] **Step 5: Create `ImportModels.swift`**

Create `Companion/Services/Import/ImportModels.swift`:

```swift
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

    func message(client: ImportClient) -> String {
        switch self {
        case .unresolvedVariable(let name): "Needs variable: \(name)"
        case .unsupportedField(let name): "\(name) not supported"
        case .disabledInClient: "Disabled in \(client.displayName)"
        }
    }
}

/// A file or entry that couldn't be imported. Other results are unaffected.
struct ImportIssue: Error, Hashable, Sendable {
    /// The display path of the file, such as `~/.claude.json`.
    var location: String
    var message: String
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

    /// Equal for servers that `ImportServersModel.merge` combines.
    /// Hashed so tokens don't appear in the identifier.
    var id: String {
        "\(client.rawValue)|\(name)|\(configuration)|\(bearerToken ?? "")".sha256Hash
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
```

- [ ] **Step 6: Create `ImportEnvironment.swift`**

Create `Companion/Services/Import/ImportEnvironment.swift`:

```swift
import Foundation

/// Reads files for import. Tests use an in-memory implementation.
protocol FileReading: Sendable {
    /// Returns nil when no file exists at `url`.
    /// Throws when the file exists but can't be read.
    func data(at url: URL) throws -> Data?
}

struct LocalFileReader: FileReading {
    func data(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return nil
        }
        return try Data(contentsOf: url)
    }
}

/// The home directory and file access that import sources read from.
struct ImportEnvironment: Sendable {
    var homeDirectory: URL
    var files: any FileReading

    static var live: ImportEnvironment {
        ImportEnvironment(homeDirectory: .homeDirectory, files: LocalFileReader())
    }

    /// A URL relative to the home directory.
    func url(_ relativePath: String) -> URL {
        homeDirectory.appending(path: relativePath)
    }

    /// The path, with the home directory shown as `~`.
    func displayPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        var home = homeDirectory.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Reads and parses a JSON file.
    ///
    /// Returns nil without an issue when the file doesn't exist.
    /// Returns nil and appends an issue when the file can't be read
    /// or isn't valid JSON.
    func loadJSON(at url: URL, issues: inout [ImportIssue]) -> ImportJSON? {
        let data: Data
        do {
            guard let found = try files.data(at: url) else { return nil }
            data = found
        } catch {
            issues.append(
                ImportIssue(
                    location: displayPath(url),
                    message: "Couldn't read file: \(error.localizedDescription)"))
            return nil
        }
        do {
            return try ImportJSON(data: data)
        } catch {
            issues.append(ImportIssue(location: displayPath(url), message: "Invalid JSON"))
            return nil
        }
    }
}
```

- [ ] **Step 7: Create `MCPServerEntryParser.swift`**

Create `Companion/Services/Import/MCPServerEntryParser.swift`:

```swift
import Foundation

/// Converts entries in the common `mcpServers` format into discovered servers.
///
/// Claude Code, Claude Desktop, and many other clients write entries like
/// `{ "command": …, "args": …, "env": … }` or
/// `{ "type": "http", "url": …, "headers": … }`.
/// This is separate from `Server.Configuration`'s `Codable` conformance,
/// which reads Companion's own `servers.json` and rejects types such as `"http"`.
enum MCPServerEntryParser {
    struct Context: Sendable {
        var client: ImportClient
        var origin: ImportOrigin
        /// Values for `${NAME}` references, such as `CLAUDE_PLUGIN_ROOT`.
        var variables: [String: String] = [:]
        /// The display path of the file, used in issues.
        var location: String
    }

    /// Fields that change how a client connects but that Companion can't represent.
    private static let unsupportedFields = ["headersHelper", "oauth"]

    /// The server map in a config document.
    ///
    /// If the top level has an `mcpServers` object, that object is the map.
    /// Otherwise the whole top-level object is the map.
    static func serverMap(in document: ImportJSON) -> [String: ImportJSON]? {
        if let wrapped = document["mcpServers"]?.objectValue {
            return wrapped
        }
        return document.objectValue
    }

    /// Parses every entry in a server map, in name order.
    static func parseServers(
        _ map: [String: ImportJSON], context: Context
    ) -> (servers: [DiscoveredServer], issues: [ImportIssue]) {
        var servers: [DiscoveredServer] = []
        var issues: [ImportIssue] = []
        for name in map.keys.sorted() {
            guard let entry = map[name] else { continue }
            switch parse(name: name, entry: entry, context: context) {
            case .success(let server): servers.append(server)
            case .failure(let issue): issues.append(issue)
            }
        }
        return (servers, issues)
    }

    static func parse(
        name: String, entry: ImportJSON, context: Context
    ) -> Result<DiscoveredServer, ImportIssue> {
        func issue(_ message: String) -> Result<DiscoveredServer, ImportIssue> {
            .failure(ImportIssue(location: context.location, message: "\(name): \(message)"))
        }

        guard let object = entry.objectValue else {
            return issue("entry is not an object")
        }

        let expander = VariableExpander(variables: context.variables)
        let command = object["command"]?.stringValue.map(expander.expand)
        let url = object["url"]?.stringValue.map(expander.expand)
        let type = object["type"]?.stringValue?.lowercased()

        enum Transport { case stdio, http, sse }
        let transport: Transport
        switch type {
        case nil:
            if command != nil {
                transport = .stdio
            } else if url != nil {
                transport = .http
            } else {
                return issue("has neither a command nor a URL")
            }
        case "stdio"?:
            transport = .stdio
        case "http"?, "streamable-http"?, "streamablehttp"?:
            transport = .http
        case "sse"?:
            transport = .sse
        case let other?:
            return issue("unsupported transport type \"\(other)\"")
        }

        let configuration: Server.Configuration
        var bearerToken: String?

        switch transport {
        case .stdio:
            guard let command, !command.isEmpty else {
                return issue("stdio server has no command")
            }
            let args = object["args"]?.arrayValue?
                .compactMap(\.scalarText)
                .map(expander.expand)
            configuration = .stdio(
                .init(
                    command: command,
                    args: args?.isEmpty == false ? args : nil,
                    env: stringMap(object["env"], expander: expander)
                ))

        case .http, .sse:
            guard let url, !url.isEmpty else {
                return issue("\(type ?? "http") server has no URL")
            }
            if !url.contains("${"), !isValidHTTPURL(url) {
                return issue("invalid URL \"\(url)\"")
            }
            var headers = stringMap(object["headers"], expander: expander) ?? [:]
            if let key = headers.keys.first(where: {
                $0.caseInsensitiveCompare("Authorization") == .orderedSame
            }),
                let value = headers[key],
                let token = Self.bearerToken(fromHeaderValue: value)
            {
                bearerToken = token
                headers.removeValue(forKey: key)
            }
            let finalHeaders = headers.isEmpty ? nil : headers
            configuration =
                transport == .sse
                ? .sse(.init(url: url, headers: finalHeaders))
                : .streamableHTTP(.init(url: url, headers: finalHeaders))
        }

        var warnings = expander.unresolved.map { ImportWarning.unresolvedVariable(name: $0) }
        for field in unsupportedFields {
            if let value = object[field], value != .null {
                warnings.append(.unsupportedField(name: field))
            }
        }
        if object["disabled"]?.boolValue == true {
            warnings.append(.disabledInClient)
        }

        return .success(
            DiscoveredServer(
                name: name,
                client: context.client,
                origins: [context.origin],
                configuration: configuration,
                bearerToken: bearerToken,
                warnings: warnings
            ))
    }

    // MARK: - Helpers

    /// A string-to-string map, such as `env` or `headers`, with variables filled in.
    /// Keys are expanded in sorted order so warnings come out in a stable order.
    private static func stringMap(
        _ value: ImportJSON?, expander: VariableExpander
    ) -> [String: String]? {
        guard let object = value?.objectValue else { return nil }
        var map: [String: String] = [:]
        for key in object.keys.sorted() {
            if let text = object[key]?.scalarText {
                map[key] = expander.expand(text)
            }
        }
        return map.isEmpty ? nil : map
    }

    private static func isValidHTTPURL(_ string: String) -> Bool {
        guard let url = URL(string: string),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host() != nil
        else {
            return false
        }
        return true
    }

    /// The token in a `Bearer <token>` header value.
    /// Returns nil for other schemes and for tokens that still contain `${`.
    private static func bearerToken(fromHeaderValue value: String) -> String? {
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2,
            parts[0].caseInsensitiveCompare("Bearer") == .orderedSame
        else {
            return nil
        }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty, !token.contains("${") else { return nil }
        return token
    }
}

/// Fills in `${NAME}` and `${NAME:-default}` references
/// and records names that have no value.
final class VariableExpander {
    private let variables: [String: String]
    /// Unresolved names, in the order first seen, without duplicates.
    private(set) var unresolved: [String] = []

    init(variables: [String: String]) {
        self.variables = variables
    }

    func expand(_ text: String) -> String {
        var result = ""
        var rest = text[...]
        while let open = rest.range(of: "${") {
            result += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.firstIndex(of: "}") else {
                result += rest[open.lowerBound...]
                return result
            }
            let body = afterOpen[..<close]
            let name: Substring
            let fallback: Substring?
            if let separator = body.range(of: ":-") {
                name = body[..<separator.lowerBound]
                fallback = body[separator.upperBound...]
            } else {
                name = body
                fallback = nil
            }

            if Self.isValidName(name), let value = variables[String(name)] {
                result += value
            } else if Self.isValidName(name), let fallback {
                result += fallback
            } else {
                result += rest[open.lowerBound...close]
                if Self.isValidName(name), !unresolved.contains(String(name)) {
                    unresolved.append(String(name))
                }
            }
            rest = afterOpen[afterOpen.index(after: close)...]
        }
        result += rest
        return result
    }

    private static func isValidName(_ name: Substring) -> Bool {
        guard let first = name.first, first == "_" || (first.isASCII && first.isLetter) else {
            return false
        }
        return name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }
}
```

- [ ] **Step 8: Create `MCPConfigSource.swift`**

Create `Companion/Services/Import/MCPConfigSource.swift`:

```swift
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
    static let all: [any MCPConfigSource] = []
}
```

- [ ] **Step 9: Run the tests to verify they pass**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/MCPServerEntryParserTests`
Expected: `** TEST SUCCEEDED **`, with every `MCPServerEntryParserTests` test passing.

- [ ] **Step 10: Commit**

```bash
git add Companion/Services/Import CompanionTests/ImportTestSupport.swift CompanionTests/MCPServerEntryParserTests.swift
git commit -m "Add import framework and MCP server entry parser"
```

---

### Task 2: Claude Code user, local, and project servers

**Files:**
- Create: `Companion/Services/Import/ClaudeCodeSource.swift`
- Modify: `Companion/Services/Import/MCPConfigSource.swift` (register the source)
- Test: `CompanionTests/ClaudeCodeSourceTests.swift`

**Interfaces:**
- Consumes (Task 1): `ImportEnvironment.url(_:)`, `.displayPath(_:)`, `.loadJSON(at:issues:)`, `MCPServerEntryParser.Context(client:origin:variables:location:)`, `.serverMap(in:)`, `.parseServers(_:context:)`, `ImportScan.add(_:)`; test helpers `ImportEnvironment.test(_:unreadable:)`, `ImportEnvironment.testHome`.
- Produces: `struct ClaudeCodeSource: MCPConfigSource` with `client == .claudeCode`. `MCPConfigSources.all == [ClaudeCodeSource()]`. Task 3 adds `discoverPlugins(in:into:)` to this type.

- [ ] **Step 1: Write the failing tests**

Create `CompanionTests/ClaudeCodeSourceTests.swift`:

```swift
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
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ClaudeCodeSourceTests`
Expected: The build fails with `cannot find 'ClaudeCodeSource' in scope`.

- [ ] **Step 3: Create `ClaudeCodeSource.swift`**

Create `Companion/Services/Import/ClaudeCodeSource.swift`:

```swift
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
```

- [ ] **Step 4: Register the source**

In `Companion/Services/Import/MCPConfigSource.swift`, replace:

```swift
    static let all: [any MCPConfigSource] = []
```

with:

```swift
    static let all: [any MCPConfigSource] = [ClaudeCodeSource()]
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ClaudeCodeSourceTests -only-testing:CompanionTests/MCPServerEntryParserTests`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 6: Commit**

```bash
git add Companion/Services/Import CompanionTests/ClaudeCodeSourceTests.swift
git commit -m "Import Claude Code user, local, and project MCP servers"
```

---

### Task 3: Claude Code plugin servers

**Files:**
- Modify: `Companion/Services/Import/ClaudeCodeSource.swift`
- Test: `CompanionTests/ClaudeCodeSourceTests.swift` (add tests)

**Interfaces:**
- Consumes (Tasks 1 and 2): `ClaudeCodeSource`, `ImportEnvironment.loadJSON(at:issues:)`, `MCPServerEntryParser.serverMap(in:)` and `.parseServers(_:context:)`.
- Produces: `ClaudeCodeSource.discover(in:)` now also returns `.plugin(name:)` servers, and `checkedLocations` includes `~/.claude/plugins/installed_plugins.json`.

- [ ] **Step 1: Write the failing tests**

Add these to the `ClaudeCodeSourceTests` struct in `CompanionTests/ClaudeCodeSourceTests.swift`, after `invalidEntryIsAnIssueAndOtherEntriesStillLoad`:

```swift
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

    @Test func malformedClaudeJSONStillLoadsPlugins() {
        let scan = scan([
            "\(home)/.claude.json": "{ not json",
            installedPath: installedPlugins([("apple-mail@m", pluginRoot)]),
            "\(pluginRoot)/.mcp.json": #"{"mail": {"command": "mail"}}"#,
        ])
        #expect(scan.servers.map(\.name) == ["mail"])
        #expect(scan.issues.map(\.location) == ["~/.claude.json"])
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ClaudeCodeSourceTests`
Expected: `** TEST FAILED **`. The new plugin tests that expect servers fail, for example `scan.servers.count == 1` (0 != 1). `missingInstallPathIsSkippedSilently` and the tests from Task 2 already pass.

- [ ] **Step 3: Add plugin discovery**

In `Companion/Services/Import/ClaudeCodeSource.swift`, add this bullet to the end of the type's doc comment:

```swift
/// - Plugins: servers bundled with plugins in
///   `~/.claude/plugins/installed_plugins.json`, unless the plugin is set to
///   `false` in `enabledPlugins` in `~/.claude/settings.json`.
```

Change `discover(in:)` to:

```swift
    func discover(in environment: ImportEnvironment) -> ImportScan {
        var scan = ImportScan()
        discoverConfig(in: environment, into: &scan)
        discoverPlugins(in: environment, into: &scan)
        return scan
    }
```

Add these methods to `ClaudeCodeSource`, after `discoverConfig(in:into:)`:

```swift
    private func discoverPlugins(in environment: ImportEnvironment, into scan: inout ImportScan) {
        let installedURL = environment.url(".claude/plugins/installed_plugins.json")
        scan.checkedLocations.append(environment.displayPath(installedURL))

        guard let installed = environment.loadJSON(at: installedURL, issues: &scan.issues),
            let plugins = installed["plugins"]?.objectValue
        else {
            return
        }

        let settingsURL = environment.url(".claude/settings.json")
        let enabledPlugins =
            environment.loadJSON(at: settingsURL, issues: &scan.issues)?["enabledPlugins"]?
            .objectValue ?? [:]

        for key in plugins.keys.sorted() {
            // A plugin missing from enabledPlugins counts as enabled.
            if enabledPlugins[key]?.boolValue == false { continue }
            let name = String(key.split(separator: "@", maxSplits: 1).first ?? Substring(key))

            for install in plugins[key]?.arrayValue ?? [] {
                guard let installPath = install["installPath"]?.stringValue else { continue }
                let root = URL(filePath: installPath, directoryHint: .isDirectory)
                let context = MCPServerEntryParser.Context(
                    client: client,
                    origin: .plugin(name: name),
                    variables: ["CLAUDE_PLUGIN_ROOT": installPath],
                    location: ""
                )

                addServers(
                    inFileAt: root.appending(path: ".mcp.json"),
                    context: context, environment: environment, scan: &scan)

                let manifestURL = root.appending(path: ".claude-plugin/plugin.json")
                guard let manifest = environment.loadJSON(at: manifestURL, issues: &scan.issues)
                else { continue }

                switch manifest["mcpServers"] {
                case .object(let map)?:
                    var manifestContext = context
                    manifestContext.location = environment.displayPath(manifestURL)
                    scan.add(MCPServerEntryParser.parseServers(map, context: manifestContext))
                case .string(let relativePath)?:
                    addServers(
                        inFileAt: root.appending(path: relativePath).standardizedFileURL,
                        context: context, environment: environment, scan: &scan)
                default:
                    break
                }
            }
        }
    }

    /// Adds servers from a file that is either `{ "mcpServers": { … } }` or a bare server map.
    private func addServers(
        inFileAt url: URL,
        context: MCPServerEntryParser.Context,
        environment: ImportEnvironment,
        scan: inout ImportScan
    ) {
        guard let document = environment.loadJSON(at: url, issues: &scan.issues),
            let map = MCPServerEntryParser.serverMap(in: document)
        else {
            return
        }
        var fileContext = context
        fileContext.location = environment.displayPath(url)
        scan.add(MCPServerEntryParser.parseServers(map, context: fileContext))
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ClaudeCodeSourceTests`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 5: Commit**

```bash
git add Companion/Services/Import/ClaudeCodeSource.swift CompanionTests/ClaudeCodeSourceTests.swift
git commit -m "Import MCP servers bundled with Claude Code plugins"
```

---

### Task 4: Claude Desktop servers

**Files:**
- Create: `Companion/Services/Import/ClaudeDesktopSource.swift`
- Modify: `Companion/Services/Import/MCPConfigSource.swift` (register the source)
- Test: `CompanionTests/ClaudeDesktopSourceTests.swift`

**Interfaces:**
- Consumes (Task 1): `ImportEnvironment`, `MCPServerEntryParser.parseServers(_:context:)`.
- Produces: `struct ClaudeDesktopSource: MCPConfigSource` with `client == .claudeDesktop`. `MCPConfigSources.all` lists `[ClaudeCodeSource(), ClaudeDesktopSource()]`.

- [ ] **Step 1: Write the failing tests**

Create `CompanionTests/ClaudeDesktopSourceTests.swift`:

```swift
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
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ClaudeDesktopSourceTests`
Expected: The build fails with `cannot find 'ClaudeDesktopSource' in scope`.

- [ ] **Step 3: Create `ClaudeDesktopSource.swift`**

Create `Companion/Services/Import/ClaudeDesktopSource.swift`:

```swift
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
```

- [ ] **Step 4: Register the source**

In `Companion/Services/Import/MCPConfigSource.swift`, replace:

```swift
    static let all: [any MCPConfigSource] = [ClaudeCodeSource()]
```

with:

```swift
    static let all: [any MCPConfigSource] = [ClaudeCodeSource(), ClaudeDesktopSource()]
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ClaudeDesktopSourceTests`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 6: Commit**

```bash
git add Companion/Services/Import CompanionTests/ClaudeDesktopSourceTests.swift
git commit -m "Import MCP servers from Claude Desktop"
```

---

### Task 5: Add imported servers to the store

**Files:**
- Create: `Companion/Models/ServerStore+Import.swift`
- Test: `CompanionTests/ServerStoreTests.swift` (add tests to the existing `ServerStoreTests` struct; the in-memory fakes there are `private` to that file)

**Interfaces:**
- Consumes: `ServerStore.servers`, `isNameAvailable(_:excluding:)`, `addServer(name:configuration:settings:)` (in `Companion/Models/ServerStore.swift`), `ServerConnectionSettings(sidecar:bearerToken:oauthClientSecret:)`, `ServerSidecarSettings()`, `KeychainStore.bearerTokenAccount(serverName:)`, `DiscoveredServer` (Task 1), and the test helper `makeDiscoveredServer` (Task 1).
- Produces:
  - `extension Server.Configuration { var normalizedForImport: Server.Configuration }`
  - `extension ServerStore { func isAlreadyAdded(_ configuration: Server.Configuration) -> Bool; func importName(for server: DiscoveredServer) -> String; func importServers(_ discovered: [DiscoveredServer]) }`

- [ ] **Step 1: Write the failing tests**

In `CompanionTests/ServerStoreTests.swift`, add these tests at the end of the `ServerStoreTests` struct, before its closing brace:

```swift
    // MARK: - Import

    @Test func importServersAddsEachServerAndConnects() async throws {
        let connection = FakeServerConnection()
        let store = makeStore(connection: connection)
        store.importServers([makeDiscoveredServer("alpha"), makeDiscoveredServer("beta")])

        #expect(store.servers.map(\.name) == ["alpha", "beta"])
        #expect(store.selection?.serverId == store.servers.last?.id)
        try await eventuallyAsync("both servers connect") {
            await connection.connectCalls.count == 2
        }
    }

    @Test func importServersSuffixesTakenNames() {
        let saved = ConfigFile(servers: [
            Server(name: "memory", configuration: .init(stdio: "old"))
        ])
        let store = makeStore(configStore: InMemoryConfigStore(stored: saved))
        store.importServers([
            makeDiscoveredServer("memory", client: .claudeDesktop, command: "a"),
            makeDiscoveredServer("memory", client: .claudeDesktop, command: "b"),
            makeDiscoveredServer("memory", client: .claudeDesktop, command: "c"),
        ])
        #expect(
            store.servers.map(\.name) == [
                "memory", "memory (Claude Desktop)", "memory (Claude Desktop) 2",
                "memory (Claude Desktop) 3",
            ])
    }

    @Test func importServersStoresBearerTokenInKeychain() {
        let secrets = InMemoryServerSecrets()
        let store = makeStore(secrets: secrets)
        let server = DiscoveredServer(
            name: "remote", client: .claudeCode, origins: [.user],
            configuration: .init(http: "https://example.com/mcp"),
            bearerToken: "abc123", warnings: [])
        store.importServers([server])
        #expect(secrets.values[KeychainStore.bearerTokenAccount(serverName: "remote")] == "abc123")
    }

    @Test func importServersSkipsConfigurationsAlreadyAdded() {
        let store = makeStore()
        store.addServer(name: "existing", configuration: .init(stdio: "memory"))
        store.importServers([
            makeDiscoveredServer("memory", command: "memory"),
            makeDiscoveredServer("new", command: "new"),
            makeDiscoveredServer("new-again", client: .claudeDesktop, command: "new"),
        ])
        #expect(store.servers.map(\.name) == ["existing", "new"])
    }

    @Test func isAlreadyAddedMatchesConfigurationNotName() {
        let store = makeStore()
        // `init(stdio:)` stores `args: []`; an import has `args: nil`.
        store.addServer(name: "Saved", configuration: .init(stdio: "npx"))
        #expect(store.isAlreadyAdded(.stdio(.init(command: "npx"))))
        #expect(!store.isAlreadyAdded(.stdio(.init(command: "uvx"))))
        #expect(!store.isAlreadyAdded(.init(http: "https://example.com/mcp")))
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ServerStoreTests`
Expected: The build fails with `value of type 'ServerStore' has no member 'importServers'`.

- [ ] **Step 3: Create `ServerStore+Import.swift`**

Create `Companion/Models/ServerStore+Import.swift`:

```swift
import Foundation

extension Server.Configuration {
    /// The configuration with empty collections treated as missing,
    /// so `args: []` matches no `args` when looking for duplicates.
    var normalizedForImport: Server.Configuration {
        switch self {
        case .stdio(var config):
            if config.args?.isEmpty == true { config.args = nil }
            if config.env?.isEmpty == true { config.env = nil }
            return .stdio(config)
        case .sse(var config):
            if config.headers?.isEmpty == true { config.headers = nil }
            config.note = nil
            return .sse(config)
        case .streamableHTTP(var config):
            if config.headers?.isEmpty == true { config.headers = nil }
            config.note = nil
            return .streamableHTTP(config)
        }
    }
}

extension ServerStore {
    /// Whether a saved server already has this configuration. Names aren't compared.
    func isAlreadyAdded(_ configuration: Server.Configuration) -> Bool {
        let target = configuration.normalizedForImport
        return servers.contains { $0.configuration.normalizedForImport == target }
    }

    /// A free name for an imported server.
    ///
    /// Uses the source name if it's free.
    /// Otherwise uses "<name> (<client>)", then "<name> (<client>) 2", "… 3", and so on.
    func importName(for server: DiscoveredServer) -> String {
        if isNameAvailable(server.name) { return server.name }
        let base = "\(server.name) (\(server.client.displayName))"
        if isNameAvailable(base) { return base }
        var number = 2
        while !isNameAvailable("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// Saves and connects each server, as the Add Server sheet does.
    ///
    /// Skips servers whose configuration is already saved,
    /// including ones added earlier in the same call.
    /// Bearer tokens go to the Keychain.
    func importServers(_ discovered: [DiscoveredServer]) {
        for server in discovered where !isAlreadyAdded(server.configuration) {
            let settings = server.bearerToken.map {
                ServerConnectionSettings(
                    sidecar: ServerSidecarSettings(), bearerToken: $0, oauthClientSecret: nil)
            }
            addServer(
                name: importName(for: server),
                configuration: server.configuration,
                settings: settings)
        }
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ServerStoreTests`
Expected: `** TEST SUCCEEDED **`, with the existing `ServerStoreTests` still passing.

- [ ] **Step 5: Commit**

```bash
git add Companion/Models/ServerStore+Import.swift CompanionTests/ServerStoreTests.swift
git commit -m "Add imported servers to the store with unique names and Keychain tokens"
```

---

### Task 6: Import sheet model

**Files:**
- Create: `Companion/Views/Import/ImportServersModel.swift`
- Test: `CompanionTests/ImportServersModelTests.swift`

**Interfaces:**
- Consumes: `MCPConfigSource`, `MCPConfigSources.all`, `ImportEnvironment.live`, `ImportScan`, `DiscoveredServer` (`id`, `origins`, `warnings`), `ImportOrigin.sortRank` and `.displayName`, `ImportClient.allCases` (Task 1); the test helpers `makeDiscoveredServer` and `ImportEnvironment.test()`.
- Produces: `@MainActor @Observable final class ImportServersModel` with:
  - `struct Row: Identifiable, Hashable { let server: DiscoveredServer; let isAlreadyAdded: Bool; var id: String }`
  - `struct SourceGroup: Identifiable { let client; let origin; var rows: [Row]; var id; var title: String }`
  - `private(set) var groups: [SourceGroup]`, `issues: [ImportIssue]`, `checkedLocations: [String]`, `isScanning: Bool`, `hasScanned: Bool`
  - `var selectedIDs: Set<String>`, `var rows: [Row]`, `var selectableRows: [Row]`, `var selectedServers: [DiscoveredServer]`
  - `init(sources: [any MCPConfigSource] = MCPConfigSources.all, environment: ImportEnvironment = .live)`
  - `func scan(isAlreadyAdded: (Server.Configuration) -> Bool) async`
  - `func toggle(_ row: Row)`, `func selectAll()`
  - `static func merge(_ servers: [DiscoveredServer]) -> [DiscoveredServer]`

- [ ] **Step 1: Write the failing tests**

Create `CompanionTests/ImportServersModelTests.swift`:

```swift
import Foundation
import Testing

@testable import Companion

private struct StubSource: MCPConfigSource {
    let client: ImportClient
    let result: ImportScan

    func discover(in environment: ImportEnvironment) -> ImportScan { result }
}

@MainActor
struct ImportServersModelTests {
    private func model(_ sources: [any MCPConfigSource]) -> ImportServersModel {
        ImportServersModel(sources: sources, environment: .test())
    }

    @Test func mergeCombinesOriginsForTheSameServer() {
        let merged = ImportServersModel.merge([
            makeDiscoveredServer("mail", origin: .plugin(name: "apple-mail")),
            makeDiscoveredServer("mail", origin: .plugin(name: "apple-mail")),
            makeDiscoveredServer("memory", origin: .user),
            makeDiscoveredServer("memory", origin: .project(projectPath: "/work/app")),
        ])
        #expect(merged.map(\.name) == ["mail", "memory"])
        #expect(merged[0].origins == [.plugin(name: "apple-mail")])
        #expect(merged[1].origins == [.user, .project(projectPath: "/work/app")])
    }

    @Test func mergeKeepsDifferentClientsNamesAndConfigurationsApart() {
        let merged = ImportServersModel.merge([
            makeDiscoveredServer("memory", client: .claudeCode),
            makeDiscoveredServer("memory", client: .claudeDesktop),
            makeDiscoveredServer("mem", client: .claudeCode, command: "memory"),
            makeDiscoveredServer("memory", client: .claudeCode, command: "other"),
        ])
        #expect(merged.count == 4)
    }

    @Test func scanGroupsByClientThenOrigin() async {
        var code = ImportScan()
        code.servers = [
            makeDiscoveredServer("x-server", origin: .plugin(name: "x")),
            makeDiscoveredServer("b", origin: .project(projectPath: "/work/app")),
            makeDiscoveredServer("a", origin: .user),
            makeDiscoveredServer("a2", origin: .user),
        ]
        var desktop = ImportScan()
        desktop.servers = [makeDiscoveredServer("weather", client: .claudeDesktop, origin: .desktop)]

        let model = model([
            StubSource(client: .claudeDesktop, result: desktop),
            StubSource(client: .claudeCode, result: code),
        ])
        await model.scan(isAlreadyAdded: { _ in false })

        #expect(
            model.groups.map(\.title) == [
                "Claude Code › User", "Claude Code › Project: /work/app",
                "Claude Code › Plugin: x", "Claude Desktop",
            ])
        #expect(model.groups[0].rows.map(\.server.name) == ["a", "a2"])
        #expect(model.hasScanned)
        #expect(!model.isScanning)
    }

    @Test func scanCollectsIssuesAndCheckedLocations() async {
        var scan = ImportScan()
        scan.issues = [ImportIssue(location: "~/.claude.json", message: "Invalid JSON")]
        scan.checkedLocations = ["~/.claude.json"]
        let model = model([StubSource(client: .claudeCode, result: scan)])
        await model.scan(isAlreadyAdded: { _ in false })

        #expect(model.rows.isEmpty)
        #expect(model.issues.map(\.message) == ["Invalid JSON"])
        #expect(model.checkedLocations == ["~/.claude.json"])
    }

    @Test func alreadyAddedRowsCantBeSelected() async throws {
        var scan = ImportScan()
        scan.servers = [
            makeDiscoveredServer("dup", command: "dup"),
            makeDiscoveredServer("fresh", command: "fresh"),
        ]
        let model = model([StubSource(client: .claudeCode, result: scan)])
        await model.scan(isAlreadyAdded: { $0 == .stdio(.init(command: "dup")) })

        let dup = try #require(model.rows.first { $0.server.name == "dup" })
        #expect(dup.isAlreadyAdded)
        model.toggle(dup)
        #expect(model.selectedIDs.isEmpty)

        model.selectAll()
        #expect(model.selectedServers.map(\.name) == ["fresh"])
    }

    @Test func toggleSelectsAndDeselects() async throws {
        var scan = ImportScan()
        scan.servers = [makeDiscoveredServer("one")]
        let model = model([StubSource(client: .claudeCode, result: scan)])
        await model.scan(isAlreadyAdded: { _ in false })

        let row = try #require(model.rows.first)
        model.toggle(row)
        #expect(model.selectedServers.map(\.name) == ["one"])
        model.toggle(row)
        #expect(model.selectedServers.isEmpty)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ImportServersModelTests`
Expected: The build fails with `cannot find 'ImportServersModel' in scope`.

- [ ] **Step 3: Create `ImportServersModel.swift`**

Create `Companion/Views/Import/ImportServersModel.swift`:

```swift
import Foundation

/// State for the Import Servers sheet.
///
/// Runs every config source off the main actor,
/// merges and groups the results, and tracks which rows the user checked.
@MainActor
@Observable
final class ImportServersModel {
    struct Row: Identifiable, Hashable {
        let server: DiscoveredServer
        let isAlreadyAdded: Bool

        var id: String { server.id }
    }

    /// Rows that share a client and first origin, shown as one list section.
    struct SourceGroup: Identifiable {
        let client: ImportClient
        let origin: ImportOrigin
        var rows: [Row]

        var id: String { "\(client.rawValue)|\(origin)" }

        var title: String {
            origin == .desktop
                ? client.displayName
                : "\(client.displayName) › \(origin.displayName)"
        }
    }

    private(set) var groups: [SourceGroup] = []
    private(set) var issues: [ImportIssue] = []
    private(set) var checkedLocations: [String] = []
    private(set) var isScanning = false
    private(set) var hasScanned = false
    var selectedIDs: Set<String> = []

    private let sources: [any MCPConfigSource]
    private let environment: ImportEnvironment

    init(
        sources: [any MCPConfigSource] = MCPConfigSources.all,
        environment: ImportEnvironment = .live
    ) {
        self.sources = sources
        self.environment = environment
    }

    var rows: [Row] { groups.flatMap(\.rows) }

    var selectableRows: [Row] { rows.filter { !$0.isAlreadyAdded } }

    /// The checked servers, in list order.
    var selectedServers: [DiscoveredServer] {
        rows.filter { selectedIDs.contains($0.id) }.map(\.server)
    }

    /// Scans every source. File I/O runs in a detached task.
    func scan(isAlreadyAdded: (Server.Configuration) -> Bool) async {
        isScanning = true
        let sources = self.sources
        let environment = self.environment
        let scans = await Task.detached {
            sources.map { $0.discover(in: environment) }
        }.value

        groups = Self.groups(
            for: Self.merge(scans.flatMap(\.servers)), isAlreadyAdded: isAlreadyAdded)
        issues = scans.flatMap(\.issues)
        checkedLocations = scans.flatMap(\.checkedLocations)
        selectedIDs = []
        isScanning = false
        hasScanned = true
    }

    func toggle(_ row: Row) {
        guard !row.isAlreadyAdded else { return }
        if selectedIDs.contains(row.id) {
            selectedIDs.remove(row.id)
        } else {
            selectedIDs.insert(row.id)
        }
    }

    func selectAll() {
        selectedIDs = Set(selectableRows.map(\.id))
    }

    /// Combines servers with the same `id` (client, name, configuration, and token),
    /// keeping every origin and warning once, in the order first seen.
    static func merge(_ servers: [DiscoveredServer]) -> [DiscoveredServer] {
        var merged: [DiscoveredServer] = []
        var indexByID: [String: Int] = [:]
        for server in servers {
            if let index = indexByID[server.id] {
                for origin in server.origins where !merged[index].origins.contains(origin) {
                    merged[index].origins.append(origin)
                }
                for warning in server.warnings where !merged[index].warnings.contains(warning) {
                    merged[index].warnings.append(warning)
                }
            } else {
                indexByID[server.id] = merged.count
                merged.append(server)
            }
        }
        return merged
    }

    /// Sorts servers by client, then origin, then name,
    /// and groups them by client and first origin.
    private static func groups(
        for servers: [DiscoveredServer],
        isAlreadyAdded: (Server.Configuration) -> Bool
    ) -> [SourceGroup] {
        func key(_ server: DiscoveredServer) -> (Int, Int, String, String) {
            let origin = server.origins.first ?? .user
            return (
                ImportClient.allCases.firstIndex(of: server.client) ?? 0,
                origin.sortRank, origin.displayName, server.name
            )
        }

        var groups: [SourceGroup] = []
        for server in servers.sorted(by: { key($0) < key($1) }) {
            let origin = server.origins.first ?? .user
            let row = Row(server: server, isAlreadyAdded: isAlreadyAdded(server.configuration))
            if let last = groups.last, last.client == server.client, last.origin == origin {
                groups[groups.count - 1].rows.append(row)
            } else {
                groups.append(SourceGroup(client: server.client, origin: origin, rows: [row]))
            }
        }
        return groups
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/ImportServersModelTests`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 5: Commit**

```bash
git add Companion/Views/Import/ImportServersModel.swift CompanionTests/ImportServersModelTests.swift
git commit -m "Add import sheet model that merges, groups, and selects discovered servers"
```

---

### Task 7: Import sheet and entry points

**Files:**
- Create: `Companion/Views/Import/ImportServersSheet.swift`
- Modify: `Companion/Models/ServerStore.swift:19-31` (the `Sheet` enum) and `:91-98` (the Presentation section)
- Modify: `Companion/ContentView.swift:11-17` (WelcomeView call) and `:53-74` (sheet switch)
- Modify: `Companion/Views/SidebarView.swift:47-51` (toolbar)
- Modify: `Companion/Views/Onboarding/WelcomeView.swift`
- Modify: `docs/manual-test-checklist.md`

**Interfaces:**
- Consumes: `ImportServersModel` (Task 6); `ServerStore.isAlreadyAdded(_:)` and `.importServers(_:)` (Task 5); `ImportWarning.message(client:)` and `ImportOrigin.displayName` (Task 1); the existing `ServerFormHeader(icon:title:subtitle:)` and `ServerFormButtons(cancelAction:saveAction:saveTitle:isValid:)` in `Companion/Views/Server/ServerFormComponents.swift`.
- Produces: `ServerStore.Sheet.importServers`, `ServerStore.presentImportServers()`, `ImportServersSheet(onImport:onCancel:)` (macOS only), and `WelcomeView.onImportServers`.

This task is UI wiring. The behavior underneath it is tested in Tasks 1–6, so this task is checked by building all three platforms and doing a manual run.

- [ ] **Step 1: Add the sheet case and presenter to `ServerStore`**

In `Companion/Models/ServerStore.swift`, replace the `Sheet` enum:

```swift
    enum Sheet: Identifiable {
        case addServer
        case editServer(Server)

        var id: String {
            switch self {
            case .addServer:
                return "addServer"
            case .editServer(let server):
                return "editServer-\(server.id)"
            }
        }
    }
```

with:

```swift
    enum Sheet: Identifiable {
        case addServer
        case editServer(Server)
        /// Import from other AI clients. Only presented on macOS.
        case importServers

        var id: String {
            switch self {
            case .addServer:
                return "addServer"
            case .editServer(let server):
                return "editServer-\(server.id)"
            case .importServers:
                return "importServers"
            }
        }
    }
```

In the same file, after `presentEditServer(_:)`, add:

```swift
    func presentImportServers() {
        sheet = .importServers
    }
```

- [ ] **Step 2: Create the sheet**

Create `Companion/Views/Import/ImportServersSheet.swift`:

```swift
#if os(macOS)
    import SwiftUI

    /// Lists MCP servers found in other AI clients' configs
    /// and adds the ones the user checks.
    struct ImportServersSheet: View {
        let onImport: ([DiscoveredServer]) -> Void
        let onCancel: () -> Void

        @Environment(ServerStore.self) private var store
        @State private var model = ImportServersModel()
        @State private var showsIssues = false

        var body: some View {
            VStack(spacing: 0) {
                ServerFormHeader(
                    icon: "mcp.fill",
                    title: "Import Servers",
                    subtitle: "Add MCP servers that are already set up in AI clients on this Mac"
                )

                Divider()

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                ServerFormButtons(
                    cancelAction: onCancel,
                    saveAction: { onImport(model.selectedServers) },
                    saveTitle: addTitle,
                    isValid: !model.selectedIDs.isEmpty
                )
            }
            .frame(width: 600, height: 560)
            .background(.background)
            .task {
                await model.scan(isAlreadyAdded: { store.isAlreadyAdded($0) })
            }
        }

        private var addTitle: String {
            let count = model.selectedIDs.count
            return count == 1 ? "Add 1 Server" : "Add \(count) Servers"
        }

        @ViewBuilder
        private var content: some View {
            if !model.hasScanned || model.isScanning {
                ProgressView("Scanning for MCP servers…")
            } else {
                VStack(spacing: 0) {
                    if !model.groups.isEmpty {
                        HStack {
                            Text(summary)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Select All") { model.selectAll() }
                                .disabled(model.selectableRows.isEmpty)
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }

                    List {
                        if model.groups.isEmpty {
                            Section {
                                ContentUnavailableView(
                                    "No MCP Servers Found",
                                    systemImage: "magnifyingglass",
                                    description: Text("Companion looked in these locations.")
                                )
                            }
                            Section("Checked Locations") {
                                ForEach(model.checkedLocations, id: \.self) { location in
                                    Text(location)
                                        .font(.callout.monospaced())
                                        .textSelection(.enabled)
                                }
                            }
                        }

                        ForEach(model.groups) { group in
                            Section(group.title) {
                                ForEach(group.rows) { row in
                                    ImportServerRow(
                                        row: row,
                                        isSelected: model.selectedIDs.contains(row.id),
                                        toggle: { model.toggle(row) }
                                    )
                                }
                            }
                        }

                        if !model.issues.isEmpty {
                            Section {
                                DisclosureGroup(
                                    "Issues (\(model.issues.count))", isExpanded: $showsIssues
                                ) {
                                    ForEach(model.issues, id: \.self) { issue in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(issue.location)
                                                .font(.caption.monospaced())
                                            Text(issue.message)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        private var summary: String {
            let count = model.rows.count
            return count == 1 ? "Found 1 server" : "Found \(count) servers"
        }
    }

    private struct ImportServerRow: View {
        let row: ImportServersModel.Row
        let isSelected: Bool
        let toggle: () -> Void

        var body: some View {
            Toggle(
                isOn: Binding(
                    get: { isSelected || row.isAlreadyAdded },
                    set: { _ in toggle() }
                )
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(row.server.name)
                            .font(.headline)
                        if row.isAlreadyAdded {
                            badge("Already added", color: .secondary)
                        }
                        ForEach(row.server.warnings, id: \.self) { warning in
                            badge(warning.message(client: row.server.client), color: .orange)
                        }
                    }
                    Text(row.server.configuration.displayValue)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.server.origins.count > 1 {
                        Text(
                            "Also in: "
                                + row.server.origins.dropFirst().map(\.displayName)
                                .joined(separator: ", ")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .disabled(row.isAlreadyAdded)
        }

        private func badge(_ text: String, color: Color) -> some View {
            Text(text)
                .font(.caption)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.15), in: Capsule())
                .foregroundStyle(color)
        }
    }
#endif
```

- [ ] **Step 3: Present the sheet from `ContentView`**

In `Companion/ContentView.swift`, replace:

```swift
                WelcomeView(
                    onAddServer: { store.presentAddServer() },
                    onAddExampleServer: { store.addExampleServer() }
                )
```

with:

```swift
                WelcomeView(
                    onAddServer: { store.presentAddServer() },
                    onAddExampleServer: { store.addExampleServer() },
                    onImportServers: { store.presentImportServers() }
                )
```

In the same file, inside `.sheet(item: $store.sheet) { sheet in switch sheet {`, after the `case .editServer(let server):` block (which ends with the closing `)` of `EditServerSheet(…)`), add:

```swift
            case .importServers:
                #if os(macOS)
                    ImportServersSheet(
                        onImport: { servers in
                            store.importServers(servers)
                            store.sheet = nil
                        },
                        onCancel: { store.sheet = nil }
                    )
                #else
                    EmptyView()
                #endif
```

- [ ] **Step 4: Add the toolbar button**

In `Companion/Views/SidebarView.swift`, replace:

```swift
            ToolbarItem(placement: .primaryAction) {
                Button(action: { store.presentAddServer() }) {
                    Label("Add Server", systemImage: "plus")
                }
            }
```

with:

```swift
            ToolbarItem(placement: .primaryAction) {
                Button(action: { store.presentAddServer() }) {
                    Label("Add Server", systemImage: "plus")
                }
            }
            #if os(macOS)
                ToolbarItem(placement: .primaryAction) {
                    Button(action: { store.presentImportServers() }) {
                        Label("Import…", systemImage: "square.and.arrow.down")
                    }
                    .help("Import servers from AI clients on this Mac")
                }
            #endif
```

- [ ] **Step 5: Add the Welcome button**

In `Companion/Views/Onboarding/WelcomeView.swift`, replace:

```swift
    let onAddServer: () -> Void
    let onAddExampleServer: () -> Void
```

with:

```swift
    let onAddServer: () -> Void
    let onAddExampleServer: () -> Void
    /// Shown on macOS only.
    var onImportServers: (() -> Void)? = nil
```

In the same file, replace:

```swift
                Button(action: onAddExampleServer) {
                    Label("Add Example Server", systemImage: "star.circle")
                        .font(.headline)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
```

with:

```swift
                Button(action: onAddExampleServer) {
                    Label("Add Example Server", systemImage: "star.circle")
                        .font(.headline)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                #if os(macOS)
                    if let onImportServers {
                        Button(action: onImportServers) {
                            Label("Import from AI Clients...", systemImage: "square.and.arrow.down")
                                .font(.headline)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                #endif
            }
```

- [ ] **Step 6: Add the manual checklist section**

In `docs/manual-test-checklist.md`, insert this section directly before `## Other platforms`:

```markdown
## Import

- [ ] On the welcome screen (no saved servers),
  click "Import from AI Clients...".
  Confirm that the sheet scans and lists servers from Claude Code and Claude Desktop,
  grouped by client and origin (User, Local, Project, Plugin).
- [ ] If a project lives under `~/Documents`, `~/Desktop`, or `~/Downloads`,
  confirm that macOS asks for folder access.
  Deny it, and confirm that the scan still finishes and the folder appears under "Issues".
- [ ] Confirm that a server whose config uses an undefined `${VAR}`
  shows a "Needs variable" badge.
- [ ] Check two servers and click "Add 2 Servers".
  Confirm that both appear in the sidebar and connect.
- [ ] Click the toolbar Import button again.
  Confirm that the servers you added show "Already added" and can't be checked.
- [ ] Add a server named like one you're importing, then import it.
  Confirm that the imported copy gets a name such as "memory (Claude Desktop)".
- [ ] Import an HTTP server whose config has an `Authorization: Bearer` header.
  Open Edit Server and confirm that the token is in the bearer token field,
  not in the headers.

```

- [ ] **Step 7: Build all three platforms**

Run:

```bash
for dest in 'platform=macOS' 'generic/platform=iOS Simulator' 'generic/platform=visionOS Simulator'; do
  xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace \
    -destination "$dest" CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet build || break
done
```

Expected: All three builds succeed with no errors. On iOS and visionOS there are no import buttons, and `ImportServersSheet` isn't compiled.

- [ ] **Step 8: Run all unit tests**

Run: `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 9: Run the app and walk through the new checklist section**

Build and run the `Companion` scheme on macOS. Go through the "Import" section added in Step 6 against your real `~/.claude.json`, plugins, and Claude Desktop config. Note anything that doesn't match.

- [ ] **Step 10: Commit**

```bash
git add Companion/Views/Import/ImportServersSheet.swift Companion/Models/ServerStore.swift Companion/ContentView.swift Companion/Views/SidebarView.swift Companion/Views/Onboarding/WelcomeView.swift docs/manual-test-checklist.md
git commit -m "Add Import sheet for MCP servers from Claude Code and Claude Desktop"
```
