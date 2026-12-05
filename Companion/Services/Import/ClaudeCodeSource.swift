import Foundation

/// Finds servers that Claude Code is set up to use.
///
/// - User scope: top-level `mcpServers` in `~/.claude.json`.
/// - Local scope: `projects[path].mcpServers` in `~/.claude.json`.
/// - Project scope: `<path>/.mcp.json` for each project in `~/.claude.json`.
///   Reading a project under a protected folder such as `~/Documents`
///   can show a macOS folder-access prompt.
///   A server that the project hasn't approved gets a `notApprovedInClient` warning.
///   It is approved when `enabledMcpjsonServers` lists it, or when
///   `enableAllProjectMcpServers` is true in the project entry or `~/.claude/settings.json`,
///   and `disabledMcpjsonServers` doesn't list it.
/// - Plugins: servers bundled with plugins in
///   `~/.claude/plugins/installed_plugins.json`, unless the plugin is set to
///   `false` in `enabledPlugins` in `~/.claude/settings.json`.
struct ClaudeCodeSource: MCPConfigSource {
    var client: ImportClient { .claudeCode }

    func discover(in environment: ImportEnvironment) -> ImportScan {
        var scan = ImportScan()
        let settings = environment.loadJSON(
            at: environment.url(".claude/settings.json"), issues: &scan.issues)
        discoverConfig(in: environment, settings: settings, into: &scan)
        discoverPlugins(in: environment, settings: settings, into: &scan)
        return scan
    }

    private func discoverConfig(
        in environment: ImportEnvironment, settings: ImportJSON?, into scan: inout ImportScan
    ) {
        let configURL = environment.url(".claude.json")
        let location = environment.displayPath(configURL)
        scan.checkedLocations.append(location)

        guard let document = environment.loadJSON(at: configURL, issues: &scan.issues) else {
            return
        }

        if let map = document["mcpServers"]?.objectValue {
            scan.add(
                MCPServerEntryParser.parseServers(
                    map,
                    context: .init(
                        client: client, origin: .user, location: location,
                        headersHelper: .run(
                            workingDirectory: environment.url(".claude").path(percentEncoded: false),
                            environment: [:], removesCredentialVariables: false))))
        }

        let projects = document["projects"]?.objectValue ?? [:]
        for path in projects.keys.sorted() {
            let variables = ["CLAUDE_PROJECT_DIR": path]
            let trusted = projects[path]?["hasTrustDialogAccepted"]?.boolValue == true
            func policy(removesCredentialVariables: Bool) -> MCPServerEntryParser.HeadersHelperPolicy {
                trusted
                    ? .run(
                        workingDirectory: path, environment: [:],
                        removesCredentialVariables: removesCredentialVariables)
                    : .notTrusted
            }

            if let map = projects[path]?["mcpServers"]?.objectValue, !map.isEmpty {
                scan.add(
                    MCPServerEntryParser.parseServers(
                        map,
                        context: .init(
                            client: client, origin: .local(projectPath: path),
                            variables: variables, location: location,
                            headersHelper: policy(removesCredentialVariables: false))))
            }

            let projectFile = URL(filePath: path, directoryHint: .isDirectory)
                .appending(path: ".mcp.json")
            if let projectDocument = environment.loadJSON(at: projectFile, issues: &scan.issues),
                let map = MCPServerEntryParser.serverMap(in: projectDocument)
            {
                var parsed = MCPServerEntryParser.parseServers(
                    map,
                    context: .init(
                        client: client, origin: .project(projectPath: path),
                        variables: variables,
                        location: environment.displayPath(projectFile),
                        headersHelper: policy(removesCredentialVariables: true)))
                let entry = projects[path]
                let enabled = Self.names(entry?["enabledMcpjsonServers"])
                let disabled = Self.names(entry?["disabledMcpjsonServers"])
                let enableAll =
                    entry?["enableAllProjectMcpServers"]?.boolValue == true
                    || settings?["enableAllProjectMcpServers"]?.boolValue == true
                for index in parsed.servers.indices {
                    let name = parsed.servers[index].name
                    let approved = (enabled.contains(name) || enableAll) && !disabled.contains(name)
                    if !approved {
                        // Claude Code never connects an unapproved server, so it never runs its helper.
                        if let helperIndex = parsed.servers[index].warnings.firstIndex(
                            of: .runsHeadersHelper)
                        {
                            parsed.servers[index].warnings[helperIndex] = .headersHelperNotApproved
                        }
                        parsed.servers[index].headersHelper = nil
                        parsed.servers[index].warnings.append(.notApprovedInClient)
                    }
                }
                scan.add(parsed)
            }
        }
    }

    /// The strings in a JSON array, such as `enabledMcpjsonServers`.
    private static func names(_ value: ImportJSON?) -> Set<String> {
        Set(value?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    private func discoverPlugins(
        in environment: ImportEnvironment, settings: ImportJSON?, into scan: inout ImportScan
    ) {
        let installedURL = environment.url(".claude/plugins/installed_plugins.json")
        scan.checkedLocations.append(environment.displayPath(installedURL))

        guard let installed = environment.loadJSON(at: installedURL, issues: &scan.issues),
            let plugins = installed["plugins"]?.objectValue
        else {
            return
        }

        let enabledPlugins = settings?["enabledPlugins"]?.objectValue ?? [:]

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
                    location: "",
                    headersHelper: .run(
                        workingDirectory: installPath,
                        environment: ["CLAUDE_PLUGIN_ROOT": installPath],
                        removesCredentialVariables: true)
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
                    let target = root.appending(path: relativePath).standardizedFileURL
                    // `.mcp.json` was already read above.
                    if target == root.appending(path: ".mcp.json").standardizedFileURL { break }
                    var rootPath = root.standardizedFileURL.path(percentEncoded: false)
                    if rootPath.hasSuffix("/") { rootPath.removeLast() }
                    guard target.path(percentEncoded: false).hasPrefix(rootPath + "/") else {
                        scan.issues.append(
                            ImportIssue(
                                location: environment.displayPath(manifestURL),
                                message: "mcpServers path \"\(relativePath)\" is outside the plugin folder"
                            ))
                        break
                    }
                    addServers(
                        inFileAt: target, context: context, environment: environment,
                        scan: &scan)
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
}
