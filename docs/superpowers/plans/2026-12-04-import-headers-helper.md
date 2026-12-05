# Import: run `headersHelper` when adding a server (implementation plan)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the user adds an imported HTTP or SSE server that has a `headersHelper`, Companion runs the helper once, merges its JSON output over the static `headers`, and then applies the existing `Authorization: Bearer` → Keychain rule.

**Architecture:**
- The scan stays read-only. The parser records the `headersHelper` command on the `DiscoveredServer`, together with the working directory and environment Claude Code would use. Sources pick these through a `HeadersHelperPolicy` on the parser `Context`.
- When the user clicks Add, `ImportServersModel.resolveSelectedServers()` runs each selected helper through a `HeadersHelperRunning` protocol. The live implementation is `ShellHeadersHelperRunner`, which is macOS only. It then calls `MCPServerEntryParser.applyingHelperHeaders(_:to:)`.
- If a helper fails, the sheet shows an alert with Add Anyway and Cancel.
- Native support (running the helper on every connect and re-running it on a 401) is a separate follow-up PR. A `TODO` in the runner file and a line in the spec record it.

**Tech stack:** Swift 6, SwiftUI, Swift Testing, Foundation `Process`.

**Builds on:** `docs/superpowers/plans/2026-12-04-import-mcp-servers.md` (Tasks 1–7 and the final-review fix pass are committed on `feature/import-mcp-servers`). That plan's Global Constraints still apply.

## Global Constraints

- Swift 6 language mode with strict concurrency. There is no default actor isolation.
- Importer types compile on macOS, iOS, and visionOS. `Process` code is inside `#if os(macOS)`. Elsewhere the runner throws `HeadersHelperError.unsupportedPlatform`.
- The scan never runs a helper. Helpers run only for servers the user checked, after they click Add.
- Claude Code's documented `headersHelper` rules (https://code.claude.com/docs/en/mcp, "Use dynamic headers for custom authentication"):
  - The command runs in a shell. It must write a JSON object of string key-value pairs to stdout. It is given up on after **10 seconds**.
  - Dynamic headers override static `headers` with the same name. Companion compares names without regard to case, because HTTP header names are case-insensitive.
  - The helper's environment includes:
    - `CLAUDE_CODE_MCP_SERVER_NAME`: the server name
    - `CLAUDE_CODE_MCP_SERVER_URL`: the server URL
    - `CLAUDE_PLUGIN_ROOT`: the plugin root, only for plugin servers
  - The working directory depends on where the server is configured:
    - plugin → the plugin's root (`installPath`)
    - project `.mcp.json` or local scope → the project directory
    - user scope → `~/.claude`
  - For project `.mcp.json` and plugin helpers, inherited variables whose names look like credentials are removed. A name looks like a credential if it contains `TOKEN`, `SECRET`, `PASSWORD`, `KEY`, or `AUTH` in any letter case. `GIT_CONFIG_KEY_<n>` is kept, and `ANTHROPIC_CUSTOM_HEADERS` is also removed.
  - Project `.mcp.json` and local-scope helpers run only when `~/.claude.json` has `projects["<path>"].hasTrustDialogAccepted == true`. Otherwise the server uses its static headers.
- Claude Desktop doesn't document `headersHelper`. It stays flagged with `.unsupportedField(name: "headersHelper")`.
- Don't special-case any header name. The `Bearer` rule runs after the merge, as it does at parse time.
- Tests use Swift Testing. Runner tests run real `/bin/sh` commands on macOS (`#if os(macOS)`). No test reads the real home directory or the Keychain, but temp directories are fine.
- Never `git add` the untracked `CLAUDE.md` or `.DS_Store`. Commit messages are imperative sentences with no prefix.
- Test command:
  `xcodebuild -scheme Companion -workspace Companion.xcodeproj/project.xcworkspace -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation -quiet test -only-testing:CompanionTests/<Suite>`
  If it fails with "swift-plugin-server produced malformed response", re-run it. That is a known flaky macro-plugin crash, not a code error.

---

### Task 8: Record `headersHelper` on discovered servers

**Files:**
- Modify: `Companion/Services/Import/ImportModels.swift`
- Modify: `Companion/Services/Import/MCPServerEntryParser.swift`
- Modify: `Companion/Services/Import/ClaudeCodeSource.swift`
- Test: `CompanionTests/MCPServerEntryParserTests.swift`, `CompanionTests/ClaudeCodeSourceTests.swift`, `CompanionTests/ClaudeDesktopSourceTests.swift`

**Interfaces produced:**
- `struct HeadersHelper: Hashable, Sendable { var command: String; var workingDirectory: String; var environment: [String: String]; var removesCredentialVariables: Bool }`
- `DiscoveredServer.headersHelper: HeadersHelper?`, defaulting to `nil` and declared as the last stored property, so existing memberwise-init call sites still compile.
- `ImportWarning.runsHeadersHelper`, with message `"Runs headersHelper when added"`.
- `ImportWarning.headersHelperNotTrusted`, with message `"headersHelper skipped: folder not trusted"`.
- `MCPServerEntryParser.HeadersHelperPolicy`:
  - `.unsupported`
  - `.notTrusted`
  - `.run(workingDirectory: String, environment: [String: String], removesCredentialVariables: Bool)`
- `MCPServerEntryParser.Context.headersHelper: HeadersHelperPolicy`, defaulting to `.unsupported`, so existing call sites, including Claude Desktop's, keep their behavior.

- [ ] **Step 1: Write failing parser tests** (add to `MCPServerEntryParserTests`)
  - `headersHelperIsRecordedWithRunPolicy`
    - Entry:
      ```json
      {"type": "http", "url": "https://example.com/mcp",
       "headers": {"Authorization": "placeholder"},
       "headersHelper": "${ROOT}/get-headers.sh"}
      ```
    - Context: `variables: ["ROOT": "/plugins/x"]`, `headersHelper: .run(workingDirectory: "/plugins/x", environment: ["CLAUDE_PLUGIN_ROOT": "/plugins/x"], removesCredentialVariables: true)`.
    - Expect `server.headersHelper == HeadersHelper(command: "/plugins/x/get-headers.sh", workingDirectory: "/plugins/x", environment: ["CLAUDE_PLUGIN_ROOT": "/plugins/x", "CLAUDE_CODE_MCP_SERVER_NAME": "server", "CLAUDE_CODE_MCP_SERVER_URL": "https://example.com/mcp"], removesCredentialVariables: true)`.
    - Expect `server.warnings == [.runsHeadersHelper]`.
    - Expect `server.configuration.headers == ["Authorization": "placeholder"]` and `server.bearerToken == nil`.
  - `headersHelperNotTrustedIsSkipped`: same entry with `.notTrusted`. Expect `headersHelper == nil` and `warnings == [.headersHelperNotTrusted]`.
  - The existing `headersHelperAndOAuthAreFlagged` test uses the default context, so it must still pass unchanged: `[.unsupportedField(name: "headersHelper"), .unsupportedField(name: "oauth")]`.
  - `stdioEntryIgnoresHeadersHelper`:
    - Entry: `{"command": "server", "headersHelper": "x"}` with a `.run(...)` policy.
    - Expect `headersHelper == nil` and `warnings.isEmpty`.
  - `blankHeadersHelperIsIgnored`: `"headersHelper": "  "` with a `.run` policy gives `headersHelper == nil` and no warning.

- [ ] **Step 2: Run** `-only-testing:CompanionTests/MCPServerEntryParserTests`. Expect a build failure: `HeadersHelper` and `HeadersHelperPolicy` don't exist yet.

- [ ] **Step 3: Implement the models.** In `ImportModels.swift`:
  - Add `HeadersHelper`, with doc comments. `command` is the shell command with `${…}` placeholders already filled in. `workingDirectory` is where Claude Code runs it. `environment` holds variables added on top of the inherited environment. `removesCredentialVariables` follows Claude Code's rule for project `.mcp.json` and plugin helpers.
  - Add `var headersHelper: HeadersHelper? = nil` as the last stored property of `DiscoveredServer`, documented as "Runs when the server is added. Nil when the entry has none or the client wouldn't run it."
  - Add the two warning cases and their messages.
  - Leave `DiscoveredServer.id` unchanged.

- [ ] **Step 4: Implement the parser.** In `MCPServerEntryParser.swift`:
  - Nest the policy type in `MCPServerEntryParser`:
    ```swift
    /// How a source's client treats a `headersHelper` field.
    enum HeadersHelperPolicy: Sendable {
        /// The client doesn't use `headersHelper`, so flag it as unsupported.
        case unsupported
        /// The client wouldn't run this helper, for example in an untrusted folder.
        case notTrusted
        /// Run the helper in `workingDirectory`, adding `environment`.
        case run(workingDirectory: String, environment: [String: String], removesCredentialVariables: Bool)
    }
    ```
  - Add `var headersHelper: HeadersHelperPolicy = .unsupported` to `Context`.
  - Change `unsupportedFields` to `["oauth"]`.
  - Only in the `.http, .sse` branch, after headers are parsed: if `object["headersHelper"]?.stringValue` is non-blank after trimming whitespace, switch on `context.headersHelper`:
    - `.unsupported`: add the warning `.unsupportedField(name: "headersHelper")`.
    - `.notTrusted`: add `.headersHelperNotTrusted`.
    - `.run(dir, env, removes)`:
      - Set `CLAUDE_CODE_MCP_SERVER_NAME` to `name` and `CLAUDE_CODE_MCP_SERVER_URL` to the expanded `url` in a copy of `env`.
      - Build `HeadersHelper(command: expander.expand(raw), workingDirectory: dir, environment: that copy, removesCredentialVariables: removes)`.
      - Add `.runsHeadersHelper`.
  - Record the helper warning in a local variable and append it to `warnings` after the unresolved-variable warnings and before the `oauth` loop. That keeps the existing test's order: headersHelper, then oauth.
  - Pass `headersHelper:` into the `DiscoveredServer` init.

- [ ] **Step 5: Choose policies in `ClaudeCodeSource`.**
  - **User scope:** `.run(workingDirectory: environment.url(".claude").path(percentEncoded: false), environment: [:], removesCredentialVariables: false)`.
  - For each project `path`, define `trusted = projects[path]?["hasTrustDialogAccepted"]?.boolValue == true`.
  - **Local scope** (`projects[path].mcpServers`): if trusted, `.run(workingDirectory: path, environment: [:], removesCredentialVariables: false)`. Otherwise `.notTrusted`.
  - **Project `.mcp.json`:** if trusted, `.run(workingDirectory: path, environment: [:], removesCredentialVariables: true)`. Otherwise `.notTrusted`.
  - **Plugins:** `.run(workingDirectory: installPath, environment: ["CLAUDE_PLUGIN_ROOT": installPath], removesCredentialVariables: true)`. Set it on the plugin `context` that is shared by `.mcp.json`, the inline manifest, and the manifest-path reads.
  - Leave `ClaudeDesktopSource` alone, so it uses the default `.unsupported`.

- [ ] **Step 6: Source tests.** Add these to `ClaudeCodeSourceTests`, using the existing fixture style with `home = ImportEnvironment.testHome`:
  - **User scope:** an http entry with `"headersHelper": "get-headers"`. Expect `headersHelper?.workingDirectory == "/Users/tester/.claude"`, `removesCredentialVariables == false`, and `environment["CLAUDE_CODE_MCP_SERVER_NAME"] == <name>`.
  - **Local scope:**
    - With `"hasTrustDialogAccepted": true`: expect the working directory to be the project path and `removes == false`.
    - Without it: expect `headersHelper == nil` and `.headersHelperNotTrusted` in the warnings.
  - **Project `.mcp.json`:**
    - Trusted: working directory is the project path and `removes == true`.
    - Untrusted: `.headersHelperNotTrusted`.
  - **Plugin:** `.mcp.json` with `"headersHelper": "${CLAUDE_PLUGIN_ROOT}/bin/headers"`. Expect:
    - `command == "\(pluginRoot)/bin/headers"`
    - `workingDirectory == pluginRoot`
    - `environment["CLAUDE_PLUGIN_ROOT"] == pluginRoot`
    - `removes == true`
  - **Desktop** (`ClaudeDesktopSourceTests`): an http entry with `headersHelper` gives `headersHelper == nil` and `warnings == [.unsupportedField(name: "headersHelper")]`.

- [ ] **Step 7: Run the focused suites, then the full suite, and commit.** Message: `Record headersHelper commands on discovered servers`.

---

### Task 9: Run helpers and merge their headers

**Files:**
- Create: `Companion/Services/ProcessSearchPath.swift`
- Modify: `Companion/Services/ServerConnection.swift` (stdio `PATH` block, about lines 497–516). Change only that literal.
- Create: `Companion/Services/Import/HeadersHelperRunner.swift`
- Modify: `Companion/Services/Import/MCPServerEntryParser.swift`
- Test: create `CompanionTests/HeadersHelperRunnerTests.swift`. Add merge tests to `MCPServerEntryParserTests.swift`.

**Interfaces consumed:** `HeadersHelper` and `DiscoveredServer.headersHelper`, and `ImportWarning.runsHeadersHelper` (Task 8).

**Interfaces produced:**
- `enum ProcessSearchPath { static func value(homeDirectory: String) -> String }`
- `protocol HeadersHelperRunning: Sendable { func run(_ helper: HeadersHelper) async throws -> [String: String] }`
- `enum HeadersHelperError: Error, LocalizedError, Equatable`:
  - `.unsupportedPlatform`
  - `.launchFailed(String)`
  - `.timedOut(seconds: Int)`
  - `.failed(status: Int32, message: String)`
  - `.invalidOutput(String)`
- `struct ShellHeadersHelperRunner: HeadersHelperRunning`:
  - `init(timeout: Duration = .seconds(10), baseEnvironment: [String: String] = ProcessInfo.processInfo.environment, homeDirectory: String = URL.homeDirectory.path(percentEncoded: false))`
  - `static func environment(for helper: HeadersHelper, base: [String: String], homeDirectory: String) -> [String: String]`
  - `static func isCredentialVariable(_ name: String) -> Bool`
  - `static func parseHeaders(_ output: Data) throws -> [String: String]`
- `MCPServerEntryParser.applyingHelperHeaders(_ helperHeaders: [String: String], to server: DiscoveredServer) -> DiscoveredServer`

- [ ] **Step 1: Extract the search path.**
  - Create `ProcessSearchPath.swift`:
    - Doc comment: apps started from Finder or the Dock don't inherit the login shell's `PATH`, so Companion adds the usual package-manager and toolchain locations.
    - `value(homeDirectory:)` returns exactly the list currently in `ServerConnection.swift`, in the same order, joined with `:`.
  - In `ServerConnection.swift`, replace the array literal with `ProcessSearchPath.value(homeDirectory: homePath)`. No other change.

- [ ] **Step 2: Write failing tests.**
  - `HeadersHelperRunnerTests` (the whole file is inside `#if os(macOS)`). Each test builds `HeadersHelper(command:workingDirectory:environment:removesCredentialVariables:)`, with `workingDirectory` set to a fresh temp directory that is removed afterwards.
    - **Success:** `printf '{"Authorization": "Bearer abc", "X-Team": "core"}'` returns exactly those two headers.
    - **Environment:** the command is `printf '{"name": "%s", "url": "%s", "root": "%s"}' "$CLAUDE_CODE_MCP_SERVER_NAME" "$CLAUDE_CODE_MCP_SERVER_URL" "$CLAUDE_PLUGIN_ROOT"` and `environment` sets those three variables. Expect them echoed back.
    - **Working directory:** `printf '{"dir": "%s"}' "$(pwd -P)"` equals the temp directory's `resolvingSymlinksInPath().path(percentEncoded: false)`, with any trailing `/` trimmed.
    - **Credential removal:**
      - `baseEnvironment: ["MY_TOKEN": "x", "PLAIN": "y", "PATH": "/usr/bin:/bin"]` and the command `printf '{"token": "%s", "plain": "%s"}' "${MY_TOKEN:-}" "$PLAIN"`.
      - With `removesCredentialVariables: true`: expect `["token": "", "plain": "y"]`.
      - With `false`: expect `["token": "x", "plain": "y"]`.
    - **Exit status:** `echo boom >&2; exit 3` throws `.failed(status: 3, message: "boom")`. The message is stderr with whitespace trimmed.
    - **Invalid output:** `echo not-json` throws `.invalidOutput(_)`. `printf '{"a": 1}'` throws `.invalidOutput(_)`.
    - **Timeout:**
      - A runner with `timeout: .milliseconds(300)` and the command `sleep 5` throws `.timedOut(seconds: 0)`.
      - Report whole seconds rounded down. Accept any `.timedOut`, but assert that less than 3 seconds elapsed.
    - **Missing working directory:** a working directory that doesn't exist throws `.launchFailed(_)`.
  - Static tests (no process):
    - `isCredentialVariable` is true for `MY_TOKEN`, `api_key`, `Secret`, `DB_PASSWORD`, `AUTH_HEADER` and `ANTHROPIC_CUSTOM_HEADERS`.
    - It is false for `GIT_CONFIG_KEY_0`, `PATH`, `HOME` and `LANG`.
    - `environment(for:base:homeDirectory:)`:
      - Sets `PATH` to `ProcessSearchPath.value(homeDirectory:)`.
      - Applies `helper.environment` last.
      - Drops credential names only when `removesCredentialVariables` is set.
  - Merge tests in `MCPServerEntryParserTests`:
    - **Placeholder replaced:**
      - Static headers `["Authorization": "placeholder", "x-mcp-uri": "u"]`.
      - Helper output `["Authorization": "Bearer t", "x-mcp-uri": "u"]`.
      - Expect `bearerToken == "t"` and `configuration.headers == ["x-mcp-uri": "u"]`.
    - **Case-insensitive override:** static `["X-Team": "a"]` and helper `["x-team": "b"]` give `["x-team": "b"]`.
    - **Earlier bearer token kept** when the helper has no `Authorization`: `bearerToken: "old"` and helper `["X": "1"]` give token `"old"` and headers `["X": "1"]`.
    - **Non-bearer helper Authorization replaces the token:** `bearerToken: "old"` and helper `["Authorization": "Basic z"]` give token `nil` and headers `["Authorization": "Basic z"]`.
    - **Empty helper output** leaves the headers and token unchanged.
    - **After the merge:**
      - `headersHelper == nil`.
      - `.runsHeadersHelper` is gone from `warnings`.
      - Other warnings remain.
      - An `.sse` configuration stays `.sse`.

- [ ] **Step 3: Run the tests.** Expect a build failure because the new types don't exist yet.

- [ ] **Step 4: Implement `HeadersHelperRunner.swift`.**
  - Put this at the top of the file, verbatim:
    ```swift
    // TODO: Support `headersHelper` natively instead of only at import.
    // Store the command in the server configuration, run it on every connect, and
    // re-run it after a 401 or 403 through an `HTTPClientAuthorizer`: the MCP SDK calls
    // `prepareAuthorization` before the first request and `handleChallenge` on an
    // authorization failure. Until then, import runs the helper once and saves its
    // output, so short-lived tokens it returns eventually expire.
    ```
  - `errorDescription` texts:
    - unsupportedPlatform: "headersHelper can only run on macOS"
    - launchFailed: "Couldn't start headersHelper: <reason>"
    - timedOut: "headersHelper didn't finish within 10 seconds". Use the configured timeout's whole seconds; when that is below 1, say "within the time limit".
    - failed: "headersHelper exited with status <n>: <message>", or without the `: <message>` when the message is empty.
    - invalidOutput: "headersHelper didn't print a JSON object of strings: <reason>"
  - `run(_:)`:
    - On macOS, build the environment, execute the helper, and parse stdout.
    - Elsewhere, `throw HeadersHelperError.unsupportedPlatform`.
  - Execution (macOS):
    - `Process` with `/bin/sh` and arguments `["-c", helper.command]`.
    - `currentDirectoryURL` is the working directory. A missing directory makes `run()` throw, which maps to `.launchFailed`.
    - `standardInput = FileHandle.nullDevice`. Separate `Pipe`s for stdout and stderr.
    - Start reading both pipes in detached tasks **before** `run()`, so a full pipe can't block the child.
    - Wait for `terminationHandler` through a continuation.
    - Start a timeout task that calls `terminate()` if the process is still running when the timeout passes, and records the timeout in a small lock-protected flag. Cancel that task when the process exits.
    - On timeout, throw `.timedOut` **without waiting for the pipe readers**: a grandchild may still hold the pipe open.
    - A non-zero status gives `.failed(status:message:)`, with stderr decoded as UTF-8 and whitespace trimmed.
    - Swift 6 may reject capturing `Process` or `Pipe` in `@Sendable` closures. If it does, use the smallest workaround (`nonisolated(unsafe)` locals or an `@unchecked Sendable` box) and say which in your report.
  - `parseHeaders`:
    - `ImportJSON(data:)` must decode and be `.object`. Otherwise throw `.invalidOutput("expected a JSON object")`.
    - Every value must be `.string`. Otherwise throw `.invalidOutput("value for \"<key>\" is not a string")`.
  - `environment(for:base:homeDirectory:)`:
    - Start from `base`.
    - If `removesCredentialVariables`, drop keys where `isCredentialVariable` is true.
    - Set `PATH` to `ProcessSearchPath.value(homeDirectory:)`.
    - Then apply `helper.environment`.
  - `isCredentialVariable`:
    - `GIT_CONFIG_KEY_` prefix → false.
    - Otherwise true if the uppercased name contains any of `TOKEN`, `SECRET`, `PASSWORD`, `KEY` or `AUTH`, or equals `ANTHROPIC_CUSTOM_HEADERS`.

- [ ] **Step 5: Implement the merge.** In `MCPServerEntryParser`:
  - Replace the inline bearer extraction in the http/sse branch with a shared `private static func extractBearerToken(from headers: inout [String: String]) -> String?`. It finds the `Authorization` key without regard to case and uses the existing `bearerToken(fromHeaderValue:)`. Parse behavior stays the same.
  - Add:
    ```swift
    /// Applies the headers printed by a server's `headersHelper`.
    ///
    /// Helper headers replace static headers with the same name, compared without
    /// regard to case. A bearer token found at parse time counts as an
    /// `Authorization` header. Afterwards, an `Authorization: Bearer …` header
    /// moves to `bearerToken`, as it does at parse time.
    static func applyingHelperHeaders(
        _ helperHeaders: [String: String], to server: DiscoveredServer
    ) -> DiscoveredServer
    ```
  - Behavior:
    - Stdio configurations are returned unchanged.
    - Otherwise build `headers` from `configuration.headers ?? [:]`, plus `"Authorization": "Bearer <token>"` if `bearerToken` is set.
    - For each helper header, iterating keys in sorted order for determinism, remove any existing key that matches case-insensitively, then set it.
    - Run `extractBearerToken`. Set `bearerToken` to the result, which may be nil.
    - Write the headers back into the same transport case, using nil when empty.
    - Set `headersHelper = nil` and remove `.runsHeadersHelper` from `warnings`.

- [ ] **Step 6: Run the focused suites, then the full suite.** Build the iOS Simulator once to confirm the `#if os(macOS)` guard. Commit with the message `Run headersHelper commands and merge their headers over static ones`.

---

### Task 10: Run helpers when adding servers from the Import sheet

**Files:**
- Modify: `Companion/Models/ServerStore+Import.swift`
- Modify: `Companion/Views/Import/ImportServersModel.swift`
- Modify: `Companion/Views/Import/ImportServersSheet.swift`
- Modify: `docs/superpowers/specs/2026-12-04-import-mcp-servers-design.md`, `docs/manual-test-checklist.md`
- Test: `CompanionTests/ImportServersModelTests.swift`, `CompanionTests/ServerStoreTests.swift`

**Interfaces consumed:** `HeadersHelperRunning`, `ShellHeadersHelperRunner`, `MCPServerEntryParser.applyingHelperHeaders(_:to:)` (Task 9); `DiscoveredServer.headersHelper` (Task 8).

**Interfaces produced:**
- `Server.Configuration.withoutHeaders: Server.Configuration`: headers nil, note nil, stdio unchanged.
- `ServerStore.isAlreadyAdded(_ server: DiscoveredServer) -> Bool`. The existing `isAlreadyAdded(_ configuration:)` stays.
- `ImportServersModel.scan(isAlreadyAdded: (DiscoveredServer) -> Bool) async`. The closure now takes the server.
- `ImportServersModel.HelperFailure: Identifiable, Hashable { let serverName: String; let message: String }`
- `ImportServersModel.isResolving: Bool` (private(set))
- `ImportServersModel.init(sources:environment:helperRunner: any HeadersHelperRunning = ShellHeadersHelperRunner())`
- `ImportServersModel.resolveSelectedServers() async -> (servers: [DiscoveredServer], failures: [HelperFailure])`

- [ ] **Step 1: Write failing tests.**
  - `ServerStoreTests`:
    - `isAlreadyAddedIgnoresHeadersForHelperServers`:
      - Saved server: `.streamableHTTP(.init(url: "https://example.com/mcp", headers: ["x-mcp-uri": "u"]))`.
      - A discovered server with that URL, headers `["Authorization": "placeholder", "x-mcp-uri": "u"]`, and a non-nil `headersHelper` → true.
      - The same discovered server with `headersHelper: nil` → false.
      - A different URL with a helper → false.
  - `ImportServersModelTests`. Add a `FakeHeadersHelperRunner` actor or `@unchecked Sendable` class that returns canned results per command and records the commands it ran.
    - `resolveRunsHelpersOnlyForSelectedServersWithHelpers`:
      - Three servers: A has helper "a", B has no helper, C has helper "c".
      - Select A and B only. The fake returns `["Authorization": "Bearer t"]` for "a".
      - Expect the runner to have run exactly `["a"]`.
      - Expect the result servers to be A (with bearerToken "t" and `headersHelper == nil`) and B (unchanged), in list order.
      - Expect no failures.
    - `resolveKeepsStaticHeadersWhenHelperFails`:
      - The fake throws `HeadersHelperError.failed(status: 1, message: "nope")`.
      - Expect one `HelperFailure` with that server's name and a message containing "nope".
      - The returned server keeps its static headers.
    - `resolveSetsAndClearsIsResolving`: after `await`, `isResolving == false`.
    - Update the existing `scan(isAlreadyAdded:)` closures for the new parameter type, e.g. `{ $0.configuration == .stdio(.init(command: "dup")) }`.

- [ ] **Step 2: Run the suites.** Expect a build failure.

- [ ] **Step 3: Implement the store side.**
  - In `ServerStore+Import.swift`, add `withoutHeaders` next to `normalizedForImport`.
  - Add `isAlreadyAdded(_ server: DiscoveredServer)`, documented as: "A server with a `headersHelper` is matched on transport and URL alone, because importing it replaces its headers with the helper's output."
    - No helper → `isAlreadyAdded(server.configuration)`.
    - Otherwise compare `normalizedForImport.withoutHeaders` on both sides.
  - Leave `importServers(_:)` as it is. It receives already-resolved servers.

- [ ] **Step 4: Implement the model.**
  - Change `scan` and the private `groups` helper to take `(DiscoveredServer) -> Bool`.
  - Add the `helperRunner` init parameter, `isResolving`, `HelperFailure` and `resolveSelectedServers()`:
    - Set `isResolving` while running.
    - Walk `selectedServers` in order.
    - A server with a helper runs it through `helperRunner`:
      - On success, append `applyingHelperHeaders(headers, to: server)`.
      - On failure, append the server unchanged and record `HelperFailure(serverName: server.name, message: error.localizedDescription)`.
    - A server without a helper is appended as it is.

- [ ] **Step 5: Implement the sheet.** In `ImportServersSheet`:
  - `.task` calls `model.scan(isAlreadyAdded: { store.isAlreadyAdded($0) })`, which now resolves to the `DiscoveredServer` overload.
  - `saveAction` starts a `Task` that awaits `model.resolveSelectedServers()`:
    - With no failures, call `onImport(result.servers)`.
    - Otherwise store the result and present `.alert("Couldn't Run headersHelper", isPresented:)` with buttons **Add Anyway** (`onImport(storedServers)`) and **Cancel** (`role: .cancel`, which keeps the sheet open).
    - The alert message lists `"<server>: <message>"` lines, followed by a blank line and "Add Anyway keeps the static headers from the config file."
  - `isValid` is `!model.selectedIDs.isEmpty && !model.isResolving`.
  - While `model.isResolving`, overlay or replace the list with `ProgressView("Running headers helpers…")`.

- [ ] **Step 6: Docs.**
  - In the spec:
    - Replace "Running `headersHelper` scripts" under "Out of scope".
    - Add a "headersHelper" subsection under Components describing this behavior: run at add time, override rules, environment, working directory, trust, credential removal, and the Add Anyway flow.
    - Add a follow-up line under "Delivery plan": "Native `headersHelper` support: store it in the server config, run on every connect, re-run on 401/403 via `HTTPClientAuthorizer` (see the TODO in `HeadersHelperRunner.swift`)."
  - In the checklist's Import section, add:
    - Import a plugin server that uses `headersHelper`, such as the Slack MCP plugin. Confirm the "Runs headersHelper when added" badge. After adding, confirm that Edit Server shows the token in the bearer token field and that Headers no longer lists `Authorization`, and that the server connects.
    - Make a helper fail, for example by temporarily renaming the command it calls. Confirm the alert, then confirm Add Anyway adds the server with its static headers.
    - A project `.mcp.json` server with a helper in a folder that Claude Code hasn't trusted shows "headersHelper skipped: folder not trusted".

- [ ] **Step 7: Run the full suite and build the iOS Simulator and visionOS Simulator.** Commit with the message `Run headersHelper commands when adding imported servers`.
