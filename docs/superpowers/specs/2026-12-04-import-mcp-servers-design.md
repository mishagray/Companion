# Import MCP servers from local AI clients

Date: 2026-12-04
Status: Approved design, not yet implemented

## Goal

Let a user import MCP servers that are already set up in AI clients on their Mac,
so they don't have to retype commands, URLs, headers, and environment variables.
An "Import…" button scans the common config locations,
lists the servers it finds, and adds the ones the user picks.

The first PR covers Claude Code and Claude Desktop.
Later PRs add Gemini CLI, OpenAI Codex, and other clients,
one client per PR.

## Platform scope

Companion is one multiplatform target (macOS, iOS/iPadOS, visionOS).
Import works on macOS only:
on iOS and visionOS an app can't read other apps' config files.

- The importer types (models, parser, sources) compile on every platform.
  Their tests don't depend on the platform, and CI runs them on macOS.
- Only the entry points are wrapped in `#if os(macOS)`:
  the toolbar button, the Welcome button, and the sheet case.

The macOS target has App Sandbox off and Hardened Runtime on,
so Companion can read files in the user's home directory without new entitlements.
If the app ever moves into the sandbox (for the Mac App Store, for example),
import would need user-selected file access, such as an open panel.

## Decision: read config files, don't run the `claude` CLI

We considered using `claude mcp list` and `claude mcp get <name>`
instead of reading files. We rejected it because:

- `claude mcp list` health-checks every configured server.
  It launches every stdio server and calls every HTTP endpoint,
  which makes a scan slow and has side effects.
- The CLI prints text meant for people, not a stable interface for programs,
  so its output could change in any release.
- From a GUI app, the binary is hard to find and fragile.
  GUI apps don't inherit the shell `PATH`.
  The `claude` on some machines is a wrapper that runs `sandbox-exec`
  and writes warnings to stdout.
  In a test during the design session, `claude mcp --help` failed with exit code 71.
- The `mcpServers` JSON shape is shared across clients
  and matches Companion's own `servers.json`,
  so reading the files is the more durable choice.

## Components

All new code goes in `Companion/Services/Import/`.

### `DiscoveredServer`

A server found by a scan.

- `name: String`: the key in the source config.
- `client: ImportClient`: `.claudeCode` or `.claudeDesktop`.
  Later PRs add more cases.
- `origins: [ImportOrigin]`: where the server was found.
  One server can come from more than one place (see "Merging").
  - `.user`: user scope (`~/.claude.json` `mcpServers`)
  - `.local(projectPath: String)`: `~/.claude.json` `projects[path].mcpServers`
  - `.project(projectPath: String)`: `<projectPath>/.mcp.json`
  - `.plugin(name: String)`: a Claude Code plugin
  - `.desktop`: Claude Desktop
- `configuration: Server.Configuration`
- `bearerToken: String?`: taken from an `Authorization: Bearer …` header.
- `warnings: [ImportWarning]`
  - `.unresolvedVariable(name: String)`: a `${VAR}` that was left as written
  - `.unsupportedField(name: String)`: for example `headersHelper` or `oauth`
  - `.disabledInClient`: the entry has `"disabled": true`
  - `.notApprovedInClient`: a project `.mcp.json` server that isn't in the project's
    `enabledMcpjsonServers` (and `enableAllProjectMcpServers` isn't true),
    or that is in `disabledMcpjsonServers`

Warnings never block an import.
They show up as badges so the user knows the server may need edits.

### `ImportEnvironment` and `FileReading`

```swift
protocol FileReading: Sendable {
    /// Returns nil when the file does not exist.
    /// Throws when it exists but cannot be read.
    func data(at url: URL) throws -> Data?
}

struct ImportEnvironment: Sendable {
    var homeDirectory: URL
    var files: any FileReading
}
```

The live `FileReading` uses `FileManager` and `Data(contentsOf:)`.
Tests use an in-memory `[path: Data]` dictionary.
No test reads the real home directory.

### `MCPConfigSource`

```swift
protocol MCPConfigSource: Sendable {
    var client: ImportClient { get }
    func discover(in environment: ImportEnvironment) -> ImportScan
}

struct ImportScan: Sendable {
    var servers: [DiscoveredServer]
    var issues: [ImportIssue]          // non-fatal, for each file or entry
    var checkedLocations: [URL]        // shown when nothing is found
}
```

`discover` never throws.
`MCPConfigSources.all` is a static list
(`[ClaudeCodeSource(), ClaudeDesktopSource()]`).
Each later client PR adds one line to it.

### `MCPServerEntryParser`

Turns one standard JSON entry (`{ "command": …, "args": …, "env": …, "type": …, "url": …, "headers": … }`)
into a `DiscoveredServer` or an `ImportIssue`.

- **Transport.** No `type` and a `command` → stdio.
  `"stdio"` → stdio.
  `"http"` or `"streamable-http"` → streamable HTTP.
  `"sse"` → SSE.
  No `type` and only a `url` → streamable HTTP.
  Any other `type`, or an entry with neither `command` nor `url`,
  is an issue for that entry.
- **Variables.** The caller passes in a dictionary of values.
  The parser replaces `${NAME}` and `${NAME:-default}` everywhere it appears:
  in `command`, in `args`, in `env` values, in `url`, and in `headers` values.
  A `${NAME:-default}` that isn't in the dictionary uses its default.
  A `${NAME}` that isn't in the dictionary stays as written
  and adds `.unresolvedVariable(NAME)`.
  The parser never fills values from the app's own environment.
- **Credentials.** If `headers` has an `Authorization` header (any case)
  whose value is `Bearer <token>`,
  the token moves to `bearerToken` and the header is removed.
  Other headers and all `env` values are copied as they are.
- **Unsupported fields.** `headersHelper` and `oauth`
  add `.unsupportedField`.
  `"disabled": true` adds `.disabledInClient`.
  Fields that don't change how Companion connects
  (`alwaysAllow`, `description`, `timeout`) are ignored.

This mapping is separate from `Server.Configuration`'s `Codable` conformance,
which only accepts `"sse"` and `"streamable-http"`
and would throw on Claude's `"http"`.

### `ClaudeCodeSource`

1. `~/.claude.json`
   - Top-level `mcpServers` → origin `.user`.
   - For each key in `projects`, that project's `mcpServers` → `.local(path)`.
     Variables: `CLAUDE_PROJECT_DIR` = the project path.
2. `<path>/.mcp.json` for each project key in `~/.claude.json` → `.project(path)`.
   Accepts both `{ "mcpServers": { … } }` and a bare `{ name: entry }` object.
   If the top level has an `mcpServers` key whose value is an object, that object is the server list.
   Otherwise the whole top-level object is the server list.
   Plugin `.mcp.json` files follow the same rule.
   Reading paths under `~/Documents`, `~/Desktop`, `~/Downloads`, or iCloud Drive
   can show a macOS folder-access prompt.
   We accept that.
   If the user denies access, the read fails and becomes an issue.
   Variables: `CLAUDE_PROJECT_DIR` = the project path.
3. Plugins
   - Read `~/.claude/plugins/installed_plugins.json`
     (`{ "version": 2, "plugins": { "<name>@<marketplace>": [ { "scope", "installPath", … } ] } }`).
   - Skip a plugin whose key is `false` in `enabledPlugins`
     in `~/.claude/settings.json`.
     A plugin missing from `enabledPlugins` counts as enabled.
   - For each install, read `<installPath>/.mcp.json`
     (with or without the `mcpServers` wrapper).
     Also read `mcpServers` from `<installPath>/.claude-plugin/plugin.json`,
     which can be an inline object or a string path relative to `installPath`.
   - Variables: `CLAUDE_PLUGIN_ROOT` = `installPath`.
     `CLAUDE_PROJECT_DIR` isn't set, so `${CLAUDE_PROJECT_DIR:-.}` uses its default.
   - Origin `.plugin(name)`, where `name` is the part of the key before `@`.
   - An install path that no longer exists is skipped silently.

### `ClaudeDesktopSource`

Reads `~/Library/Application Support/Claude/claude_desktop_config.json`
`mcpServers` → origin `.desktop`.
Claude Desktop extensions (`.dxt`) are out of scope.

### `ServerStore.importServers(_:)`

```swift
func importServers(_ servers: [DiscoveredServer])
```

For each server, in order:

- Pick a unique name.
  Use the source name if it's free.
  If not, try `"<name> (<client display name>)"`,
  then add ` 2`, ` 3`, and so on.
  Use `isNameAvailable`.
- Call the existing `addServer(name:configuration:settings:)`.
  When there's a `bearerToken`, pass it in `ServerConnectionSettings`,
  so it goes to the Keychain the same way as in the Add Server sheet.
- Each server is saved and connects right away, as `addServer` does today.
  The sidebar ends up selecting the last server added.

`ServerStore` also exposes
`isAlreadyAdded(_ configuration: Server.Configuration) -> Bool`.
It's true when an existing server has an equal `configuration`.
The match is on configuration, not name.
An overload takes a `DiscoveredServer`.
For a server with a `headersHelper` it matches on transport and URL alone,
ignoring headers and note, because importing replaces its headers with the helper's output.

### `headersHelper`

The scan never runs a helper.
The parser records the command on `DiscoveredServer.headersHelper`,
with the working directory and environment Claude Code would use.
When the user clicks Add, `ImportServersModel.resolveSelectedServers()`
runs the helper of each checked server that has one,
through `HeadersHelperRunning` (`ShellHeadersHelperRunner`, macOS only),
and passes the output to `MCPServerEntryParser.applyingHelperHeaders(_:to:)`.

- The command runs with `/bin/sh -c` and must print a JSON object of strings.
  It is given up on after 10 seconds.
  The runner starts the shell as the leader of its own process group with `posix_spawn`
  and reads and waits on dispatch queues, never on the Swift concurrency pool.
  On timeout or cancel it sends SIGTERM to the group and SIGKILL after one second,
  so pipeline and `$(…)` children can't outlive the helper.
- Only Claude's placeholders (`${CLAUDE_PLUGIN_ROOT}` and `${CLAUDE_PROJECT_DIR}`,
  with or without `:-default`) are substituted in the command.
  Every other `${…}` and `$…` is left for the shell, and the command adds no
  "Needs variable" warnings.
- Helper headers override static headers with the same name, compared without regard to case.
  The `Authorization: Bearer` rule then runs on the merged headers,
  so the token goes to the Keychain and the helper isn't saved.
- The environment adds `CLAUDE_CODE_MCP_SERVER_NAME`, `CLAUDE_CODE_MCP_SERVER_URL`,
  and, for plugin servers, `CLAUDE_PLUGIN_ROOT`.
- The working directory is the plugin root for plugin servers,
  the project directory for project and local servers,
  and `~/.claude` for user servers.
- Project `.mcp.json` and local-scope helpers run only when `~/.claude.json` has
  `hasTrustDialogAccepted == true` for the project.
  Otherwise the server keeps its static headers and shows
  "headersHelper skipped: folder not trusted".
- A project `.mcp.json` server that Claude Code hasn't approved skips its helper too,
  because Claude Code never connects it.
  It shows "headersHelper skipped: not approved in Claude Code"
  next to "Not approved in Claude Code".
- For project `.mcp.json` and plugin helpers, inherited variables that look like
  credentials (`TOKEN`, `SECRET`, `PASSWORD`, `KEY`, `AUTH`; `GIT_CONFIG_KEY_<n>` is kept)
  and `ANTHROPIC_CUSTOM_HEADERS` are removed.
- While helpers run, the sheet shows a spinner.
  If any fail, an alert lists each "<server>: <message>" with Add Anyway and Cancel.
  Add Anyway adds all checked servers, the failed ones with their static headers.
  Cancel leaves the sheet open.
- Tokens a helper returns are saved once and they expire.
  To refresh one, open Edit Server and paste a new token,
  or remove the server and import it again.
  While the server exists, it shows "Already added".
- Helper headers other than `Authorization: Bearer`, such as `x-mcp-uri` or an API key,
  are saved in plain text in `servers.json`, the same as static headers.
- The row shows the helper command (`headersHelper: …`) before anything runs.
- Claude Desktop doesn't document `headersHelper`, so it stays flagged as an unsupported field.

## UI and data flow

**Entry points** (macOS only):

- An "Import…" button next to **+** in the sidebar toolbar.
- An "Import from AI Clients…" button in `WelcomeView`, below "Add Example Server".
- Both set `store.sheet = .importServers`, a new `ServerStore.Sheet` case
  that `ContentView` presents like the existing sheets.

**`ImportServersModel`** (`@MainActor @Observable`):

- When the sheet appears, it runs each source in `MCPConfigSources.all`,
  one after another, in a detached task.
  The main actor never does file I/O,
  and any folder-access prompts appear one at a time.
- It holds the results, the issues, the checked locations, the selection,
  and a scanning flag.

**Merging.** Servers from the same client with an equal `configuration`
become one row, and their `origins` are combined.
Servers from different clients stay separate rows.

**`ImportServersSheet`:**

- A spinner shows while the scan runs.
- Results are grouped by client, then by origin.
  For example, "Claude Code › User", "Claude Code › Project: ~/dev/my-app",
  "Claude Code › Plugin: apple-mail", "Claude Desktop".
- Each row shows:
  - a checkbox
  - the name
  - the configuration's `displayValue` as secondary text
  - warning badges, such as "Needs variable: API_KEY",
    "Disabled in Claude Code", or "headersHelper not supported".
- A row whose configuration is already in Companion shows "Already added"
  and can't be checked.
- Nothing starts checked.
- The footer has "Select All", "Cancel", and "Add N Servers".
- With no results, the sheet shows "No MCP Servers Found"
  and lists `checkedLocations`.
- `issues` appear in a collapsible "Issues" section
  and never block other results.
- "Add N Servers" calls `store.importServers(selected)` and closes the sheet.

## Error handling

| Situation | Result |
| --- | --- |
| Config file doesn't exist | No results, no issue |
| File exists but can't be read (permission, prompt denied) | Issue naming the path |
| Invalid JSON | Issue for that file; other files still parse |
| Invalid entry (no `command` or `url`, unknown `type`, URL that won't parse) | Issue for that entry; other entries in the file still import |
| Plugin install path is gone | Skipped silently |

## Testing

All tests use Swift Testing and the in-memory `FileReading`.
Fixtures are modeled on real Claude Code and Claude Desktop config shapes.

- `MCPServerEntryParserTests`
  - Transport mapping for each `type` value, missing `type`, and an entry with only a `url`
  - `${VAR}` and `${VAR:-default}` replaced in `command`, `args`, `env`, `url`, and `headers`
  - A variable that isn't in the dictionary is flagged
  - `Authorization: Bearer` moves to `bearerToken`, in any case
  - Other headers are kept
  - `headersHelper` and `oauth` add warnings
  - `disabled` adds a warning
  - Invalid entries return issues
- `ClaudeCodeSourceTests`
  - User-scope `mcpServers`
  - `projects[path].mcpServers`
  - `<path>/.mcp.json`, with and without the wrapper
  - Plugin `.mcp.json` with and without the wrapper
  - `plugin.json` with inline `mcpServers` and with a string path
  - `${CLAUDE_PLUGIN_ROOT}` is replaced
  - `${CLAUDE_PROJECT_DIR:-.}` uses its default
  - A plugin set to `false` in `enabledPlugins` is skipped
  - A plugin missing from `enabledPlugins` is included
  - A missing `~/.claude.json` gives empty results and no issue
  - A malformed `~/.claude.json` gives an issue, and plugins still load
- `ClaudeDesktopSourceTests`
  - A typical config
  - A missing file
  - Invalid JSON
- `ServerStoreTests` (existing fakes)
  - `importServers` adds suffixes when names clash
  - A bearer token reaches the fake Keychain
  - `isAlreadyAdded` matches on configuration
- `ImportServersModel` tests
  - Merging an equal configuration from two origins gives one row
  - Already-added rows can't be selected
- `docs/manual-test-checklist.md` gets an "Import" section.
  It covers the real scan, a folder-access prompt, adding several servers,
  and a name clash.

## Delivery plan

**PR 1: Claude Code and Claude Desktop**, one commit per step:

1. Framework and parser:
   `DiscoveredServer`, `ImportEnvironment`, `FileReading`, `MCPConfigSource`,
   and `MCPServerEntryParser`, with tests
2. `ClaudeCodeSource` for user and local scope plus project `.mcp.json` files, with tests
3. Claude Code plugin servers, with tests
4. `ClaudeDesktopSource`, with tests
5. `ServerStore.importServers` and `isAlreadyAdded`,
   then `ImportServersModel`, `ImportServersSheet`, the entry points,
   and the checklist update

**Follow-up: native `headersHelper` support.**
Store it in the server config, run on every connect, and re-run on 401/403 via
`HTTPClientAuthorizer` (see the TODO in `HeadersHelperRunner.swift`).

**PR 2: Gemini CLI.**
Reads `~/.gemini/settings.json` and `<project>/.gemini/settings.json`.
Maps `httpUrl` → streamable HTTP and `url` → SSE.

**PR 3: OpenAI Codex.**
Reads `~/.codex/config.toml`, which is TOML.
That PR has to pick between a new SwiftPM dependency for TOML
and a minimal parser for the `[mcp_servers.*]` tables only.

**Later:** Cursor, VS Code, Windsurf, and other clients listed at
<https://postwire.io/mcp/clients/>, each with one source and one test file.

## Out of scope

- Running any client's CLI
- Two-way sync, or watching config files for changes
- Claude Desktop extensions (`.dxt`)
- Filling in `${VAR}` from the user's shell environment
- Running `headersHelper` at connect time or on a 401 (import runs it once, when the server is added)
- Import on iOS and visionOS
- Working directories: stdio servers run in Companion's working directory,
  not the project folder, so relative paths in project or local servers may fail
- Secrets in non-bearer headers and in `env` are stored in plain text in `servers.json`,
  like any manually added server
