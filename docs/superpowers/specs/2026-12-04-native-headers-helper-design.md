# Native `headersHelper` support

Date: 2026-12-04
Status: Approved design, not yet implemented
Branch: `feature/native-headers-helper`, stacked on `import-mcp-servers`

## Goal

Companion supports Claude Code's `headersHelper` natively. When an HTTP or SSE server has a helper command, Companion runs it:

- on every connect;
- again after a `401` or `403`, then retries the request once.

The helper's JSON output overrides the static headers. That output is held in memory only. It is never written to `servers.json`, the sidecar settings, or the Keychain.

This replaces the import-time approach, which ran the helper once and saved its output, including short-lived tokens. A third branch will simplify import to copy the helper into the server configuration (see "Follow-up").

## Behavior

The rules follow Claude Code's documentation, https://code.claude.com/docs/en/mcp, "Use dynamic headers for custom authentication":

- The command runs in a shell. It must write a JSON object of string key-value pairs to stdout. It is abandoned after 10 seconds.
- It runs fresh on each connection, including reconnects and Test Connection. Its result isn't cached between connections.
- On a `401` or `403`, the helper runs again and the request is retried once.
- Dynamic headers override static `headers` with the same name. Companion compares names case-insensitively.
- `CLAUDE_CODE_MCP_SERVER_NAME` and `CLAUDE_CODE_MCP_SERVER_URL` are set in the helper's environment.
- When a server has a helper, Companion doesn't use OAuth. Claude Code is narrower: it skips OAuth only when the helper's output includes `Authorization`. Companion disables OAuth whenever a helper is set, as a simplification.
- A `401` or `403` within 5 seconds of the last successful helper run doesn't run the helper again. The credential was just produced and rejected, and an interactive helper would prompt again for nothing. A token that expires mid-session is rejected later and still gets one refresh.

A helper runs whenever the command is set. There is no separate on/off switch. Clearing the field turns it off.

## Components

### Configuration (`Companion/Models/Server.swift`)

- `StreamableHTTPConfig` and `SSEConfig` each gain `var headersHelper: String?`.
  - Synthesized `Codable` uses `decodeIfPresent` and `encodeIfPresent` for optionals. So an older `servers.json` still loads, and the key is left out when the value is nil. The file stays in Claude's format.
- `Server.Configuration` gains a `headersHelper: String?` accessor next to `headers`. It returns nil for stdio.
- Server IDs are derived from `"\(name)|\(configuration)"` when `servers.json` is loaded, and are never saved. Adding the field changes the IDs once, which is harmless.

### Sidecar settings (`Companion/Services/ServerSettingsStore.swift`)

`ServerSidecarSettings` gains three fields:

- `headersHelperWorkingDirectory: String?`: the folder the helper runs in. Nil means the user's home folder.
- `headersHelperEnvironment: [String: String]?`: variables added to the helper's environment, such as `CLAUDE_PLUGIN_ROOT` for servers imported from a plugin.
- `headersHelperRemovesCredentialVariables: Bool?`: whether to remove inherited variables whose names look like credentials, as Claude Code does for project and plugin helpers. Nil means false.

The fields are optional because the synthesized `Decodable` fails on a missing key. `ServerSettingsStore` would then fall back to empty defaults and lose the saved roots and OAuth settings. A test decodes sidecar data saved by the old layout to guard against this.

Sidecar settings are keyed by server name. The existing rename and remove code moves or deletes the whole struct, so the new fields are carried along.

### Helper runtime (`Companion/Services/HeadersHelper/`)

- **`HeadersHelperRunner.swift`.** Move it here from `Services/Import/`. It keeps `HeadersHelperRunning`, `ShellHeadersHelperRunner` (`posix_spawn` with its own process group, a 10-second timeout, and a SIGTERM then SIGKILL sequence on timeout or cancel), `HeadersHelperError`, the environment rules, and output parsing. Delete the `TODO` at the top of the file; this work resolves it.
- **`HeadersHelper` struct.** It currently lives in `ImportModels.swift`. Move it to `HeadersHelper/HeadersHelper.swift`, because the connection code now uses it. Add a factory that builds it from a server and its sidecar settings:
  - `command` comes from the configuration.
  - `workingDirectory` is the sidecar value, or the home folder.
  - `environment` is the sidecar environment, plus `CLAUDE_CODE_MCP_SERVER_NAME` and `CLAUDE_CODE_MCP_SERVER_URL`.
  - `removesCredentialVariables` is the sidecar flag, or false.
- **`HeadersHelperSession`.** A `final class` marked `@unchecked Sendable`, with its state behind a lock. A new instance is created for each connection attempt and is never shared.
  - `init(helper: HeadersHelper, runner: any HeadersHelperRunning, now:)`. The clock is injectable for tests.
  - `func refresh() async throws`: runs the helper and replaces the cached headers. If it fails, it throws and leaves the previous cache in place. Concurrent calls share one run: a call made while the helper is running waits for it and gets its result. If any waiting caller is cancelled, the shared run is cancelled.
  - `var refreshedRecently: Bool`: true when the last successful run finished within `freshnessWindow` (5 seconds).
  - `var cachedHeaders: [String: String]? { get }`: synchronous, and nil before the first successful run.
- **`HeadersHelperAuthorizer: HTTPClientAuthorizer`**, wrapping a session:
  - `prepareAuthorization(for:session:)` runs `refresh()` only when `cachedHeaders` is nil. The SDK calls this before every POST and ignores its errors, so it must be cheap once the cache is filled.
  - `authorizationHeader(for:)` returns nil. Headers are applied in the request modifier; see below.
  - `handleChallenge(statusCode:…)` for `401` or `403`: returns false without running the helper if `refreshedRecently`, otherwise runs `refresh()` and returns true. For any other status it returns false. If refresh throws, the SDK reports "Authorization flow failed: <message>".
  - `maxAuthorizationAttempts` is `2`. The SDK retries while `attempts < max`, so this gives one retry.
  - `validateEndpointSecurity(for:)` does nothing.
- **`HeaderMerge`.** A pure function that the request modifier calls:
  - `static func requestHeaders(static: [String: String], helper: [String: String]?, bearerToken: String?) -> [String: String]`.
  - It starts with the static headers.
  - It then applies each helper header, removing any existing header whose name matches case-insensitively.
  - It then adds `Authorization: Bearer <token>` only if no `Authorization` header is left, compared case-insensitively.

- **`HTTPRequestDecoration`.** Holds the connection's two decisions so tests can reach them: `authorizer(helperSession:oauth:)` picks the helper's authorizer over OAuth (without calling the OAuth closure), and `modify(_:staticHeaders:helperSession:bearerToken:)` is the request modifier. `ServerConnection` calls both.

### Connection (`Companion/Services/ServerConnection.swift`, HTTP case)

When `server.configuration.headersHelper` is non-empty:

1. Build the `HeadersHelper` from the configuration and the sidecar. For a Test Connection, use the draft settings from the form.
2. Create a `HeadersHelperSession` and call `try await session.refresh()` before creating the transport. A failure throws `ServerConnectionError.headersHelperFailed(String)`, with the helper's error message, so the server shows a clear error instead of a later `401` or `400`.
3. Pass `HeadersHelperAuthorizer(session:)` as the transport's `authorizer` instead of the OAuth authorizer.
4. The request modifier sets every header from `HeaderMerge.requestHeaders(static: headers, helper: session.cachedHeaders, bearerToken: settings.bearerToken)`.

On iOS and visionOS, a server with a helper throws `ServerConnectionError.headersHelperFailed("headersHelper can only run on macOS")`.

Servers without a helper behave exactly as before. Their request modifier keeps its current logic, which `HeaderMerge` with a nil helper reproduces.

Never log the helper's output.

### UI (`AddServerSheet`, `EditServerSheet`, `ServerFormComponents`; macOS only)

In the HTTP section, below Headers:

- A **Headers helper** field: monospaced text for the shell command. Its caption reads: "Runs on every connect and again after a 401 or 403. Its JSON output overrides the headers above."
- A **Run in** field: an optional folder path, with placeholder `~`. The value is saved to `headersHelperWorkingDirectory`.
- While a helper is set, the OAuth toggle is disabled, with the caption "OAuth isn't used when a headers helper is set."
- The Edit sheet loads both values from the configuration and the sidecar, and saves them back. Both sheets include `headersHelper` when they build the configuration.
- The sheets keep `headersHelperEnvironment` and `headersHelperRemovesCredentialVariables` as they are. These two fields aren't editable.
- On iOS and visionOS the fields are hidden. An existing `headersHelper` value is kept when the server is saved.

## Error handling

| Situation | Result |
| --- | --- |
| The helper fails during connect (non-zero exit, timeout, invalid output, launch failure) | The server's status is `error` with "headersHelper failed: <message>" |
| The helper fails during a refresh after a `401` | The request fails with the SDK's "Authorization flow failed: <message>" |
| A `401` still arrives after the refresh | The request fails with the SDK's authentication error, and nothing is retried again |
| A `401` or `403` within 5 seconds of the last refresh | The request fails with the SDK's authentication error right away, without running the helper again |
| The "Run in" folder doesn't exist | The server's status is `error` with "headersHelper failed: folder not found: <path>". The helper isn't run |
| A `401` on the GET event stream (SDK limitation) | It doesn't trigger a refresh. The SDK retries the stream with backoff, and the next POST that gets a `401` refreshes the helper |
| A server with a helper on iOS or visionOS | `headersHelperFailed("headersHelper can only run on macOS")` |
| The connection is cancelled or disconnected while the helper runs | The runner kills the helper's process group, as it already does |

## Testing

All tests use Swift Testing.

- **Configuration:**
  - `Codable` round-trips with and without `headersHelper`.
  - An older `servers.json` that doesn't have the key still decodes.
  - Encoding omits the key when it's nil.
- **Sidecar:**
  - Sidecar data in the old layout, without the new keys, decodes with its roots and OAuth settings intact.
  - The new fields round-trip.
  - `ServerStore` rename and remove carry the new fields.
- **`HeadersHelper` factory:** the working directory default, the merged environment, and the strip flag.
- **`HeaderMerge`:**
  - Static headers only.
  - A helper header overrides a static one, compared case-insensitively.
  - The bearer token is added only when there is no `Authorization` header.
  - The helper's `Authorization` header beats the bearer token.
  - A nil helper reproduces today's behavior.
- **`HeadersHelperSession` and `HeadersHelperAuthorizer`**, with a fake runner:
  - `prepareAuthorization` runs the helper once and doesn't run it again once headers are cached.
  - `handleChallenge` re-runs on `401` and `403` and returns true.
  - Any other status returns false without running.
  - A failing refresh throws and keeps the earlier cache.
  - `maxAuthorizationAttempts == 2`.
- **Connection:** an HTTP server with a helper connects only when `refresh()` succeeds, and a failing helper produces `headersHelperFailed`. Use the existing connection test seams. If none fit, factor the helper setup into a small function that can be tested on its own.
- The existing real-shell runner tests move along with the runner file.
- **`docs/manual-test-checklist.md`:**
  - Add a server with a helper by hand and confirm it connects.
  - Break the helper and confirm the server shows its error.
  - Confirm the OAuth toggle is disabled while a helper is set.
  - Let a token expire, or use a helper that returns a fresh token, and confirm a `401` triggers a refresh.

## Out of scope

- **Import changes.** Those belong to the third branch.
- **A "Run now" button.** It would store tokens.
- **Caching helper output between connections.** Claude Code doesn't do this either.
- **Editing the helper environment or the credential-stripping flag in the UI.** Only import sets these.
- **Running helpers on iOS and visionOS.**

## Follow-up: OAuth plus a helper that adds gateway headers

Companion disables OAuth whenever a helper is set. Claude Code only skips OAuth when the helper's output includes `Authorization`. Supporting OAuth together with a helper that only adds gateway headers is left for later.

## Follow-up: simplify import (third branch)

- Import copies `headersHelper` into the configuration.
- It fills in the sidecar's working directory, environment (`CLAUDE_PLUGIN_ROOT`), and credential-stripping flag from the `HeadersHelper` the scan builds.
- It removes `resolveSelectedServers`, the "Couldn't Run headersHelper" alert and Add Anyway, `applyingHelperHeaders`, and the `.runsHeadersHelper` "when added" wording. The badge becomes "Runs headersHelper on connect".
- Entries that Claude Code wouldn't run are imported without the command and keep their skip badge. That covers untrusted folders and unapproved project servers.
- `isAlreadyAdded` for helper servers can then compare the full configuration again, because the imported configuration now matches the source.
