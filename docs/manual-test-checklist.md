# Manual test checklist

Run through this list on macOS before a release.
It covers the flows that unit tests cannot reach.
Record the macOS and Xcode versions with the results.

## Setup

- [ ] Build and run the `Companion` scheme.
- [ ] Confirm that the welcome screen appears when no servers are saved.

## Add and connect

- [ ] Click "Add Example Server".
  The "Everything" server appears in the sidebar and connects.
- [ ] Confirm that the server shows its name, version, protocol version,
  and capabilities on the server detail screen.
- [ ] Confirm that prompts, resources, and tools appear in the sidebar
  with correct counts.

## Tools, prompts, and resources

- [ ] Open a tool, fill in its arguments, and call it.
  Confirm that the result appears.
- [ ] Open a second tool and confirm that the first tool's input
  does not carry over.
  Return to the first tool and confirm that its input is still there.
- [ ] Open a prompt, fill in its arguments, and submit it.
  Confirm that the prompt messages appear.
- [ ] Open a resource and read it.
  Confirm that its content appears.
- [ ] Open a resource template, fill in its parameters, and submit it.
  Confirm that the resolved URI and content appear.

## Edit and remove

- [ ] Edit the server and change its name.
  Confirm that the sidebar shows the new name.
- [ ] Use "Test Connection" in the edit sheet with the current values.
  Confirm that it succeeds.
  Change the command to an invalid value and test again.
  Confirm that it fails with an error message.
- [ ] Add a second server.
  Disconnect one server and confirm that the other stays connected.
- [ ] Remove one server.
  Confirm that it disappears and the other server is unaffected.

## Relaunch

- [ ] Quit and relaunch the app.
  Confirm that the remaining server is restored from `servers.json`
  in Application Support.
- [ ] Connect again and confirm that tools load.

## Protocol features

- [ ] On the server detail screen, click "Ping".
  Confirm that it reports the server as reachable.
- [ ] Call the `trigger-long-running-operation` tool.
  Confirm that progress appears while it runs.
  Call it again and click "Cancel".
  Confirm that the call stops.
- [ ] Call the `get-structured-content` tool for New York.
  Confirm that a Structured Content section appears
  and that the tool detail shows an Output Schema section.
- [ ] In the Server Log section, change the logging level.
  Call `toggle-simulated-logging`.
  Confirm that log messages appear, then toggle logging off.
- [ ] Call `trigger-sampling-request`.
  Confirm that a Sampling Request sheet appears.
  Generate a response, send it,
  and confirm that the tool result contains the generated text.
- [ ] Call `trigger-elicitation-request`.
  Confirm that a form appears, submit it,
  and confirm that the tool result reports your input.
- [ ] In Settings, confirm that the sampling provider and model
  match what you expect.
  If you use an API key, confirm that sampling still works
  after you quit and relaunch the app.

## Roots, headers, and authentication

- [ ] Edit the server and add a root folder.
  Call `get-roots-list`.
  Confirm that the result contains the folder you added.
- [ ] Add an environment variable in the edit sheet.
  Reconnect and call `get-env`.
  Confirm that the variable appears.
- [ ] Add a second server over HTTP
  (`npx @modelcontextprotocol/server-everything streamableHttp`,
  URL `http://127.0.0.1:3001/mcp`).
  Add a custom header and confirm that the server still connects.
- [ ] Subscribe to a resource that supports subscriptions.
  Call `toggle-subscriber-updates`.
  Confirm that the resource shows an update notice.
- [ ] Add an HTTP server with a headers helper that prints its headers,
  for example the Slack MCP plugin's helper.
  Confirm that it connects and that nothing from the helper's output
  appears in Edit Server or in `servers.json`.
- [ ] Change the helper so it fails (for example `exit 1`) and reconnect.
  Confirm that the server shows "headersHelper failed: …".
- [ ] Use a server whose token expires, or a helper that returns a new token each run.
  After a 401, confirm that the call succeeds on the retry with the fresh token.
- [ ] In Add Server, enter a headers helper and confirm that the OAuth toggle is disabled
  with "OAuth isn't used when a headers helper is set."
  Use Test Connection and confirm that it runs the helper.
- [ ] Set Run in to a folder and confirm the helper runs there, for example with a helper
  that prints `pwd`. A missing folder shows "folder not found".
- [ ] In the iOS Simulator, with a `servers.json` that has a server with `headersHelper`,
  open Edit Server and save without changes.
  Confirm `headersHelper` is still in the simulator's `servers.json`.
- [ ] With a helper whose credential the server rejects,
  confirm the helper runs only once before the error.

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
- [ ] Confirm that a server from a project `.mcp.json` that Claude Code hasn't approved
  shows a "Not approved in Claude Code" badge, and that it can still be checked.
- [ ] Import a stdio server whose argument contains a space,
  such as `--header "Authorization: Bearer x"`.
  Confirm that it connects.
- [ ] Check two servers and click "Add 2 Servers".
  Confirm that both appear in the sidebar and connect.
- [ ] Click the toolbar Import button again.
  Confirm that the servers you added show "Already added" and can't be checked.
- [ ] Add a server named like one you're importing, then import it.
  Confirm that the imported copy gets a name such as "memory (Claude Desktop)".
- [ ] Import an HTTP server whose config has an `Authorization: Bearer` header.
  Open Edit Server and confirm that the token is in the bearer token field,
  not in the headers.
- [ ] Import a plugin server that uses `headersHelper`, such as the Slack MCP plugin.
  Confirm the "Runs headersHelper when added" badge
  and the `headersHelper: <command>` line under the server's URL.
  After adding, confirm that Edit Server shows the token in the bearer token field,
  that Headers no longer lists `Authorization`, and that the server connects.
- [ ] Make a helper fail, for example by temporarily renaming the command it calls.
  Confirm the alert, then confirm Add Anyway adds the server with its static headers.
- [ ] Confirm that a project `.mcp.json` server with a helper, in a folder that
  Claude Code hasn't trusted, shows "headersHelper skipped: folder not trusted".
- [ ] Confirm that a project `.mcp.json` server that Claude Code hasn't approved
  shows "headersHelper skipped: not approved in Claude Code" and doesn't run its helper.
- [ ] Check an import with a slow helper, such as `sleep 5; echo '{}'`, and click Cancel
  during "Running headers helpers…". Confirm that nothing is added.
- [ ] After a helper's token expires, open Edit Server, paste a new token,
  and confirm that the server connects again.

## Other platforms

- [ ] Build for iOS Simulator and visionOS Simulator.
- [ ] On iOS, add a remote (HTTP) server and connect to it.
