# Native `headersHelper` Support: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** HTTP and SSE servers with a `headersHelper` command run it on every connect and again after a 401 or 403. The helper's JSON output overrides the static headers and is kept in memory only.

**Architecture:**
- The configuration stores the command, using the same key as Claude's config format. The sidecar settings store the context the helper runs in: working directory, extra environment, and whether to remove credential variables.
- For each connection attempt, `HeadersHelperSession` caches the helper's headers.
- `HeadersHelperAuthorizer`, which conforms to the SDK's `HTTPClientAuthorizer`, controls when the helper runs: before the first request when nothing is cached, and again on a 401 or 403.
- `HeaderMerge` is a pure function that the transport's request modifier calls to build the final headers.
- The existing `posix_spawn` runner is moved and reused.

**Tech stack:** Swift 6, SwiftUI, Swift Testing, MCP Swift SDK (`HTTPClientAuthorizer`, `HTTPClientTransport`).

**Spec:** `docs/superpowers/specs/2026-12-04-native-headers-helper-design.md`

**Branch:** `feature/native-headers-helper`, stacked on `import-mcp-servers`. Task numbers continue from the earlier plans (11–14).

## Global Constraints

- **Swift 6:** strict concurrency, and there is no default actor isolation.
- **Platforms:**
  - The model and runtime types compile on macOS 15.4, iOS 18.4 and visionOS 2.4.
  - Only process launching and the new form fields are macOS-only.
  - On iOS and visionOS, a server with a helper fails with `ServerConnectionError.headersHelperFailed("headersHelper can only run on macOS")`.
- **Rules from Claude Code's docs:**
  - The command runs in a shell and must print a JSON object of string key-value pairs.
  - It has a 10-second timeout.
  - It runs fresh on every connection, with no caching between connections.
  - After a 401 or 403, the helper runs again and the request is retried once.
  - Dynamic headers override static ones with the same name, compared case-insensitively.
  - `CLAUDE_CODE_MCP_SERVER_NAME` and `CLAUDE_CODE_MCP_SERVER_URL` are set.
  - When a server has a helper, OAuth isn't used.
- **When a helper runs:** whenever the command is set and isn't blank after trimming whitespace. There is no on/off toggle.
- **Never persist or log helper output.** No `servers.json`, sidecar, Keychain or `Logger`.
- **New stored fields are optional.** `servers.json` from before this change and old sidecar data must still decode.
- **Leave import alone.** It still runs helpers at add time and is simplified on the next branch.
- **Tests:** Swift Testing. No test reads the real home directory or the Keychain. Real-shell runner tests stay `#if os(macOS)`.
- **Git hygiene:** never `git add` the untracked `CLAUDE.md` or any `.DS_Store`. Commit messages are imperative sentences with no prefix. Repo-local git identity is already set; don't change it.
- **Test command:** `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/<Suite>`. Re-run it if it fails with "swift-plugin-server produced malformed response" or "test runner hung before establishing connection". Those are environmental flakes.

**Refinement to the spec:** `HeaderMerge.requestHeaders` uses the argument label `staticHeaders:`, not `static:`. The request modifier passes the bearer token only when the request has no `Authorization` header yet. That keeps the current case where OAuth wins over the bearer field.

---

### Task 11: Store the helper command and its context

**Files:**
- Modify: `Companion/Models/Server.swift`. In `SSEConfig` and `StreamableHTTPConfig`, add `var headersHelper: String?` as the **last** property. Add a `headersHelper` accessor on `Server.Configuration` next to `headers`.
- Modify: `Companion/Services/ServerSettingsStore.swift`. Add three optional fields to `ServerSidecarSettings`.
- Test: `CompanionTests/ConfigFileTests.swift`, a new `CompanionTests/ServerSidecarSettingsTests.swift`, and `CompanionTests/ServerStoreTests.swift`.

**Interfaces produced:**
- `Server.Configuration.SSEConfig.headersHelper: String?` and `StreamableHTTPConfig.headersHelper: String?`. Existing `.init(url:headers:)` call sites keep compiling.
- `Server.Configuration.headersHelper: String? { get }`, which is nil for stdio.
- `ServerSidecarSettings.headersHelperWorkingDirectory: String?`, `.headersHelperEnvironment: [String: String]?` and `.headersHelperRemovesCredentialVariables: Bool?`.

- [ ] **Step 1: Write failing tests.**
  - In `ConfigFileTests`:
    - `headersHelperRoundTrips`:
      - Encode `ConfigFile(servers: [Server(name: "Remote", configuration: .streamableHTTP(.init(url: "https://example.com/mcp", headers: ["x-mcp-uri": "u"], headersHelper: "/usr/local/bin/get-headers")))])` with the existing `JSONEncoder` setup, and decode it.
      - Expect `configuration.headersHelper == "/usr/local/bin/get-headers"`.
      - Expect the JSON text to contain `"headersHelper"`.
    - `headersHelperIsOmittedWhenNil`: an HTTP server without a helper encodes to JSON that doesn't contain `headersHelper`.
    - `decodesServersWithoutHeadersHelper`: the existing sample JSON in this file decodes, and every server's `configuration.headersHelper == nil`.
    - Also test that an SSE entry decodes `headersHelper`: `{"mcpServers": {"S": {"type": "sse", "url": "https://e.com/sse", "headersHelper": "h"}}}`.
  - In the new `ServerSidecarSettingsTests`:
    - `decodesSettingsSavedBeforeHeadersHelperFields`:
      - `JSONDecoder().decode(ServerSidecarSettings.self, from: Data(#"{"roots":[{"uri":"file:///tmp/a","name":"a"}],"useOAuth":true,"oauthClientID":"abc"}"#.utf8))`.
      - Expect `roots.count == 1`, `useOAuth == true` and `oauthClientID == "abc"`.
      - Expect all three new fields to be nil.
    - `headersHelperFieldsRoundTrip`: set all three fields to `"/work"`, `["CLAUDE_PLUGIN_ROOT": "/p"]` and `true`, then encode and decode. Expect them to be equal.
  - In `ServerStoreTests` (inside the struct, using the file-private fakes):
    - `renamingServerKeepsHeadersHelperSettings`:
      - Add a server with `settings` whose sidecar has `headersHelperWorkingDirectory: "/work"` and `headersHelperEnvironment: ["A": "1"]`.
      - Rename it through `updateServer(id:name:configuration:)` with the same configuration.
      - Expect the fake settings store to hold those fields under the new name and nothing under the old name.
    - `removingServerDeletesHeadersHelperSettings`: after `removeServer`, the fake has no entry for that name.
- [ ] **Step 2: Run** `-only-testing:CompanionTests/ConfigFileTests` and `-only-testing:CompanionTests/ServerSidecarSettingsTests`. Expect a build failure, because the new members don't exist yet.
- [ ] **Step 3: Implement.** In `Server.swift`, add these to both config structs, after `note`:
  ```swift
  /// A shell command whose JSON output supplies headers on every connect.
  /// Uses the same key as Claude Code's configuration format.
  var headersHelper: String?
  ```
  Add this to `Server.Configuration`, after `headers`:
  ```swift
  var headersHelper: String? {
      switch self {
      case .stdio: return nil
      case .sse(let config): return config.headersHelper
      case .streamableHTTP(let config): return config.headersHelper
      }
  }
  ```
  In `ServerSettingsStore.swift`, add these to `ServerSidecarSettings`:
  ```swift
  /// The folder a `headersHelper` runs in. Nil means the user's home folder.
  var headersHelperWorkingDirectory: String?
  /// Variables added to the helper's environment, such as `CLAUDE_PLUGIN_ROOT`.
  var headersHelperEnvironment: [String: String]?
  /// Whether to remove inherited variables whose names look like credentials
  /// before running the helper. Nil means false.
  var headersHelperRemovesCredentialVariables: Bool?
  ```
  Also update the struct's doc comment: the sidecar now also holds headersHelper context. The fields are optional because the synthesized `Decodable` fails on missing keys, and `ServerSettingsStore` would then fall back to empty defaults and lose saved roots.
- [ ] **Step 4: Run** those suites plus `-only-testing:CompanionTests/ServerStoreTests`, then the full suite. Expect them to pass.
- [ ] **Step 5: Commit.** Message: `Store headersHelper commands and their run context`.

---

### Task 12: Helper runtime (session, authorizer, header merge)

**Files:**
- Move with `git mv`: `Companion/Services/Import/HeadersHelperRunner.swift` → `Companion/Services/HeadersHelper/HeadersHelperRunner.swift`. Delete the `// TODO: Support headersHelper natively…` comment block at the top. Make no other changes to the file.
- Create: `Companion/Services/HeadersHelper/HeadersHelper.swift`. Move the `HeadersHelper` struct here from `Companion/Services/Import/ImportModels.swift`, keeping its doc comments, and delete it from `ImportModels.swift`. Add the failable initializer below.
- Create: `Companion/Services/HeadersHelper/HeaderMerge.swift`.
- Create: `Companion/Services/HeadersHelper/HeadersHelperSession.swift`.
- Create: `Companion/Services/HeadersHelper/HeadersHelperAuthorizer.swift`.
- Modify: `Companion/Services/ServerConnection.swift`. Only add the `headersHelperFailed(String)` case and its description to `ServerConnectionError`.
- Test: create `CompanionTests/HeadersHelperSessionTests.swift` and `CompanionTests/HeaderMergeTests.swift`.

**Interfaces consumed:** `ServerSidecarSettings`' headersHelper fields and `Server.Configuration.headersHelper` (Task 11). `HeadersHelperRunning`, `ShellHeadersHelperRunner` and `HeadersHelperError` (existing, now moved).

**Interfaces produced:**
- `HeadersHelper.init?(server: Server, sidecar: ServerSidecarSettings, homeDirectory: String)`. The memberwise init stays available.
- `enum HeaderMerge { static func requestHeaders(staticHeaders: [String: String], helper: [String: String]?, bearerToken: String?) -> [String: String] }`
- `final class HeadersHelperSession: @unchecked Sendable`:
  - `let helper: HeadersHelper`
  - `init(helper: HeadersHelper, runner: any HeadersHelperRunning)`
  - `var cachedHeaders: [String: String]? { get }`
  - `func refresh() async throws`
  - `static func connected(for server: Server, sidecar: ServerSidecarSettings, runner: any HeadersHelperRunning, homeDirectory: String) async throws -> HeadersHelperSession?`
- `final class HeadersHelperAuthorizer: HTTPClientAuthorizer`, with `init(helperSession: HeadersHelperSession)`.
- `ServerConnectionError.headersHelperFailed(String)`, whose description is `"headersHelper failed: <message>"`.

- [ ] **Step 1: Write failing tests.**
  - `HeaderMergeTests`:
    - **Static headers only:** `requestHeaders(staticHeaders: ["X": "1"], helper: nil, bearerToken: nil)` returns `["X": "1"]`.
    - **Helper overrides static, case-insensitively:** static `["Authorization": "placeholder", "X-Team": "a"]` with helper `["authorization": "Bearer t", "x-team": "b", "x-mcp-uri": "u"]` returns `["authorization": "Bearer t", "x-team": "b", "x-mcp-uri": "u"]`.
    - **Bearer added only when no Authorization:**
      - static `[:]` with bearer `"tok"` returns `["Authorization": "Bearer tok"]`.
      - static `["authorization": "Basic z"]` with bearer `"tok"` returns `["authorization": "Basic z"]`.
    - **Helper Authorization beats bearer:** helper `["Authorization": "Bearer h"]` with bearer `"tok"` returns `["Authorization": "Bearer h"]`.
    - **Empty helper:** helper `[:]` behaves like `nil`.
  - `HeadersHelperSessionTests`. Use a fake runner: a `final class FakeRunner: HeadersHelperRunning, @unchecked Sendable` with a lock, a queue of results (`[Result<[String: String], any Error>]`) returned in order, and a `runCount`.
    - **Factory returns nil without a usable command:**
      - `HeadersHelper(server: Server(name: "S", configuration: .init(http: "https://e.com/mcp")), sidecar: .init(), homeDirectory: "/Users/tester")` is nil.
      - A helper of `"   "` is nil too.
      - A stdio server is nil.
    - **Factory defaults:**
      - Helper `"get-headers"` with an empty sidecar gives `command == "get-headers"`, `workingDirectory == "/Users/tester"`, `environment == ["CLAUDE_CODE_MCP_SERVER_NAME": "S", "CLAUDE_CODE_MCP_SERVER_URL": "https://e.com/mcp"]` and `removesCredentialVariables == false`.
    - **Factory uses the sidecar:**
      - `headersHelperWorkingDirectory: "/work"`, `headersHelperEnvironment: ["CLAUDE_PLUGIN_ROOT": "/p", "CLAUDE_CODE_MCP_SERVER_NAME": "stale"]` and `headersHelperRemovesCredentialVariables: true`.
      - Expect `workingDirectory == "/work"`, `environment["CLAUDE_PLUGIN_ROOT"] == "/p"`, `environment["CLAUDE_CODE_MCP_SERVER_NAME"] == "S"` (the server's own name wins) and `removes == true`.
    - **Refresh caches:** `cachedHeaders == nil` before the run. After `refresh()` with the result `["A": "1"]`, `cachedHeaders == ["A": "1"]`.
    - **Failed refresh keeps the old cache:** the first result is `["A": "1"]` and the second is a failure. The second `refresh()` throws, and `cachedHeaders` is still `["A": "1"]`.
    - **Prepare runs only when the cache is empty:**
      - `HeadersHelperAuthorizer(helperSession:)`, `prepareAuthorization(for: URL(string: "https://e.com")!, session: URLSession(configuration: .ephemeral))` called twice gives `runCount == 1`.
    - **Challenge handling:**
      - `handleChallenge(statusCode: 401, …)` and `403` each return true and run the helper again.
      - `500` returns false without running.
      - A failing refresh on 401 throws.
    - **Authorizer constants:** `maxAuthorizationAttempts == 2` and `authorizationHeader(for:) == nil`.
    - **`connected(for:…)`:**
      - It returns nil for a server without a helper, and the runner never runs.
      - It returns a session whose `cachedHeaders` equals the fake's result.
      - When the fake throws `HeadersHelperError.failed(status: 1, message: "nope")`, it throws a `ServerConnectionError` whose `localizedDescription` contains `"headersHelper failed"` and `"nope"`.
      - A `CancellationError` from the runner is rethrown as `CancellationError`.
- [ ] **Step 2: Run** `-only-testing:CompanionTests/HeaderMergeTests` and `-only-testing:CompanionTests/HeadersHelperSessionTests`. Expect a build failure.
- [ ] **Step 3: Implement.**
  - `HeadersHelper.swift` (`import Foundation`). The struct moves here from `ImportModels.swift`; update its doc comment to "A `headersHelper` command and the context it runs in". Add:
    ```swift
    extension HeadersHelper {
        /// The helper for a saved or draft server, or nil when it has none.
        ///
        /// The working directory defaults to `homeDirectory`; a leading `~` is expanded.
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
                .map { ($0 as NSString).expandingTildeInPath }
            self.init(
                command: command,
                workingDirectory: directory ?? homeDirectory,
                environment: environment,
                removesCredentialVariables: sidecar.headersHelperRemovesCredentialVariables ?? false
            )
        }
    }
    ```
  - `HeaderMerge.swift`:
    ```swift
    import Foundation

    /// Builds the headers an HTTP request sends.
    enum HeaderMerge {
        /// Static headers, then the helper's headers (replacing any static header
        /// with the same name, compared without regard to case), then
        /// `Authorization: Bearer <token>` only if no `Authorization` header is left.
        static func requestHeaders(
            staticHeaders: [String: String],
            helper: [String: String]?,
            bearerToken: String?
        ) -> [String: String] {
            var headers = staticHeaders
            if let helper {
                for name in helper.keys.sorted() {
                    headers = headers.filter {
                        $0.key.caseInsensitiveCompare(name) != .orderedSame
                    }
                    headers[name] = helper[name]
                }
            }
            if let bearerToken,
                !headers.keys.contains(where: {
                    $0.caseInsensitiveCompare("Authorization") == .orderedSame
                })
            {
                headers["Authorization"] = "Bearer \(bearerToken)"
            }
            return headers
        }
    }
    ```
  - `HeadersHelperSession.swift`:
    ```swift
    import Foundation

    /// The latest headers from one server's `headersHelper`, for one connection attempt.
    ///
    /// Output stays in memory: it is never saved or logged.
    final class HeadersHelperSession: @unchecked Sendable {
        let helper: HeadersHelper
        private let runner: any HeadersHelperRunning
        private let lock = NSLock()
        private var headers: [String: String]?

        init(helper: HeadersHelper, runner: any HeadersHelperRunning) {
            self.helper = helper
            self.runner = runner
        }

        /// The headers from the last successful run, or nil before the first one.
        var cachedHeaders: [String: String]? {
            lock.withLock { headers }
        }

        /// Runs the helper and replaces the cached headers.
        /// On failure, throws and keeps the previous headers.
        func refresh() async throws {
            let fresh = try await runner.run(helper)
            lock.withLock { headers = fresh }
        }

        /// A session that has already run once, or nil when the server has no helper.
        ///
        /// Errors become `ServerConnectionError.headersHelperFailed`, so a connection
        /// reports the helper's message instead of a later 401 or 400.
        static func connected(
            for server: Server,
            sidecar: ServerSidecarSettings,
            runner: any HeadersHelperRunning,
            homeDirectory: String
        ) async throws -> HeadersHelperSession? {
            guard let helper = HeadersHelper(
                server: server, sidecar: sidecar, homeDirectory: homeDirectory)
            else { return nil }
            let session = HeadersHelperSession(helper: helper, runner: runner)
            do {
                try await session.refresh()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ServerConnectionError.headersHelperFailed(error.localizedDescription)
            }
            return session
        }
    }
    ```
  - `HeadersHelperAuthorizer.swift`:
    ```swift
    import Foundation
    import MCP

    /// Runs a server's `headersHelper` at the points the MCP SDK asks for credentials.
    ///
    /// The SDK calls `prepareAuthorization` before every request and ignores its errors,
    /// so it only runs the helper while nothing is cached. On a 401 or 403,
    /// `handleChallenge` runs the helper again and the SDK retries the request once.
    /// Headers themselves are applied by the transport's request modifier through
    /// `HeaderMerge`, so the helper's `Authorization` header wins over static headers.
    final class HeadersHelperAuthorizer: HTTPClientAuthorizer {
        let helperSession: HeadersHelperSession

        init(helperSession: HeadersHelperSession) {
            self.helperSession = helperSession
        }

        /// The first attempt plus one retry.
        var maxAuthorizationAttempts: Int { 2 }

        func validateEndpointSecurity(for endpoint: URL) throws {}

        func authorizationHeader(for endpoint: URL) -> String? { nil }

        func prepareAuthorization(for endpoint: URL, session: URLSession) async throws {
            guard helperSession.cachedHeaders == nil else { return }
            try await helperSession.refresh()
        }

        func handleChallenge(
            statusCode: Int,
            headers: [String: String],
            endpoint: URL,
            operationKey: String?,
            session: URLSession
        ) async throws -> Bool {
            guard statusCode == 401 || statusCode == 403 else { return false }
            try await helperSession.refresh()
            return true
        }
    }
    ```
    If `HTTPClientAuthorizer`'s requirements differ in this SDK version, check `Sources/MCP/Base/Authorization/OAuthAuthorizer.swift` in the resolved `swift-sdk` checkout and match it. Record any difference in your report.
  - `ServerConnectionError`: add `case headersHelperFailed(String)` and, in `errorDescription`, `case .headersHelperFailed(let message): return "headersHelper failed: \(message)"`.
- [ ] **Step 4: Run** both new suites, `-only-testing:CompanionTests/HeadersHelperRunnerTests` (to confirm the move), then the full suite. Build the iOS Simulator once. Expect everything to pass and build.
- [ ] **Step 5: Commit.** Message: `Add headersHelper session, authorizer, and header merge`.

---

### Task 13: Run helpers when connecting

**Files:**
- Modify: `Companion/Services/ServerConnection.swift`. This covers the `MCPServerConnections` init (around lines 120–133) and the HTTP case of `performConnection` (around lines 545–575).
- Modify: `docs/manual-test-checklist.md`, the connection items only. UI items come in Task 14.

**Interfaces consumed:** `HeadersHelperSession.connected(for:sidecar:runner:homeDirectory:)`, `HeadersHelperAuthorizer(helperSession:)` and `HeaderMerge.requestHeaders(staticHeaders:helper:bearerToken:)` from Task 12. `ShellHeadersHelperRunner` and `HeadersHelperRunning`.

**Interfaces produced:** `MCPServerConnections.init(featureHandler:keychain:settingsStore:headersHelperRunner: any HeadersHelperRunning = ShellHeadersHelperRunner())`.

- [ ] **Step 1: Add the runner dependency.** Add `private let headersHelperRunner: any HeadersHelperRunning` and the defaulted init parameter shown above. Existing call sites (`ServerStore` creates `MCPServerConnections(featureHandler:)`) keep compiling.
- [ ] **Step 2: Wire up the HTTP case.** After `let settings = draft ?? savedConnectionSettings(forServerNamed: server.name)`:
  ```swift
  let helperSession = try await HeadersHelperSession.connected(
      for: server,
      sidecar: settings.sidecar,
      runner: headersHelperRunner,
      homeDirectory: URL.homeDirectory.path(percentEncoded: false)
  )
  let authorizer: (any HTTPClientAuthorizer)? =
      helperSession.map { HeadersHelperAuthorizer(helperSession: $0) }
      ?? oauthAuthorizer(settings: settings, tokenStorage: tokenStorage)
  ```
  This replaces the current `let authorizer = oauthAuthorizer(...)`. Keep the existing `tokenStorage` line above it. Replace the `requestModifier` body with:
  ```swift
  requestModifier: { request in
      var modified = request
      let bearerToken =
          modified.value(forHTTPHeaderField: "Authorization") == nil
          ? settings.bearerToken : nil
      let merged = HeaderMerge.requestHeaders(
          staticHeaders: headers,
          helper: helperSession?.cachedHeaders,
          bearerToken: bearerToken)
      for (field, value) in merged {
          modified.setValue(value, forHTTPHeaderField: field)
      }
      return modified
  }
  ```
  Behavior without a helper is unchanged: static headers are set, and the bearer token is added only when there is no `Authorization` header (the OAuth authorizer may already have set one). Don't log `merged` or the helper's output. On iOS and visionOS, the runner throws `.unsupportedPlatform`. `connected(for:)` turns that into `headersHelperFailed("headersHelper can only run on macOS")` without any extra code. Confirm that `HeadersHelperError.unsupportedPlatform`'s description is exactly `"headersHelper can only run on macOS"`.
- [ ] **Step 3: Checklist.** Add these lines to the "Roots, headers, and authentication" section of `docs/manual-test-checklist.md`:
  ```markdown
  - [ ] Add an HTTP server with a headers helper that prints its headers,
    for example the Slack MCP plugin's helper.
    Confirm that it connects and that nothing from the helper's output
    appears in Edit Server or in `servers.json`.
  - [ ] Change the helper so it fails (for example `exit 1`) and reconnect.
    Confirm that the server shows "headersHelper failed: …".
  - [ ] Use a server whose token expires, or a helper that returns a new token each run.
    After a 401, confirm that the call succeeds on the retry with the fresh token.
  ```
- [ ] **Step 4: Verify.** Run the full suite, build the iOS Simulator and visionOS Simulator, and build macOS. There are no new unit tests, because the transport path needs a live server; the pieces were tested in Task 12. Don't launch the app and don't edit the real `servers.json`. The user will test end to end.
- [ ] **Step 5: Commit.** Message: `Run headersHelper on connect and after authorization failures`.

---

### Task 14: Edit the helper in Add and Edit Server

**Files:**
- Modify: `Companion/Views/Server/ServerFormComponents.swift`. Add `HeadersHelperFields`, and give `HTTPAuthFields` an `oauthUnavailableReason` parameter.
- Modify: `Companion/Views/Server/AddServerSheet.swift` and `Companion/Views/Server/EditServerSheet.swift`, macOS layout only (the `#if os(macOS)` branches around lines 64–154 in Add and 105–192 in Edit). Also modify `currentConfiguration()` and `connectionSettings` in both files.
- Modify: `docs/manual-test-checklist.md`.

**Interfaces consumed:** `StreamableHTTPConfig.headersHelper` and the sidecar fields (Task 11).

**Interfaces produced:**
- `struct HeadersHelperFields: View { @Binding var command: String; @Binding var workingDirectory: String; var isDisabled: Bool = false }`
- `HTTPAuthFields(…, oauthUnavailableReason: String? = nil)`

- [ ] **Step 1: Components.**
  - In `HTTPAuthFields`, add `var oauthUnavailableReason: String? = nil`.
    - When it's non-nil, apply `.disabled(true)` to the OAuth toggle and show it below the toggle as `.font(.caption)` with `.foregroundStyle(.secondary)`.
    - The bearer token field stays enabled.
  - Add `HeadersHelperFields` after `HTTPAuthFields`:
    ```swift
    // MARK: - Headers helper fields

    struct HeadersHelperFields: View {
        @Binding var command: String
        @Binding var workingDirectory: String
        var isDisabled: Bool = false

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("Headers Helper")
                    .font(.headline)
                TextField("Command (optional)", text: $command)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .disableAutocorrection(true)
                TextField("Run in (optional)", text: $workingDirectory, prompt: Text("~"))
                    .textFieldStyle(.roundedBorder)
                    .disableAutocorrection(true)
                Text(
                    "Runs on every connect and again after a 401 or 403. "
                        + "Its JSON output overrides the headers above."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .disabled(isDisabled)
        }
    }
    ```
- [ ] **Step 2: Add Server sheet (macOS).**
  - Add `@State private var headersHelper = ""` and `@State private var headersHelperWorkingDirectory = ""`.
  - In the macOS HTTP branch, place `HeadersHelperFields(command: $headersHelper, workingDirectory: $headersHelperWorkingDirectory, isDisabled: testModel.isTesting)` between the Headers editor and `HTTPAuthFields`.
  - Pass `oauthUnavailableReason: headersHelper.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "OAuth isn't used when a headers helper is set."` to `HTTPAuthFields`.
  - Add `.onChange(of: headersHelper) { testModel.reset() }`, following the existing pattern.
  - In `currentConfiguration()`, have the macOS `.http` case build `.streamableHTTP(.init(url: trimmedUrl, headers: KeyValueRow.dictionary(from: headerRows), headersHelper: headersHelper.trimmingCharacters(in: .whitespacesAndNewlines).nonempty))`. Leave the non-macOS branch unchanged.
  - In `connectionSettings`, set `headersHelperWorkingDirectory: headersHelperWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).nonempty` on the sidecar.
- [ ] **Step 3: Edit Server sheet.**
  - Add the same two `@State` values, initialized in `init` from `config.headersHelper ?? ""` and `sidecar.headersHelperWorkingDirectory ?? ""`.
  - Add `@State private var savedSidecar: ServerSidecarSettings`, initialized to the loaded `sidecar`.
  - `connectionSettings` must start from `savedSidecar` and overwrite `roots`, `useOAuth`, `oauthClientID` and `headersHelperWorkingDirectory`. That preserves `headersHelperEnvironment` and `headersHelperRemovesCredentialVariables`, which the form doesn't edit.
  - Place `HeadersHelperFields` and pass `oauthUnavailableReason` exactly as in the Add sheet.
  - In `currentConfiguration()`:
    - The macOS `.http` case passes `headersHelper:` from the field.
    - The **non-macOS** branch passes `headersHelper: server.configuration.headersHelper`, so the hidden value is kept on save.
- [ ] **Step 4: Checklist.** Add these lines to the same section of `docs/manual-test-checklist.md`:
  ```markdown
  - [ ] In Add Server, enter a headers helper and confirm that the OAuth toggle is disabled
    with "OAuth isn't used when a headers helper is set."
    Use Test Connection and confirm that it runs the helper.
  ```
- [ ] **Step 5: Verify.** Run the full suite, then build iOS Simulator, visionOS Simulator and macOS with no new warnings in the changed files. Don't launch the app. The user will check the UI.
- [ ] **Step 6: Commit.** Message: `Edit headersHelper commands in the server sheets`.
