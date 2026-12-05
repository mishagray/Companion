import Foundation

/// Converts entries in the common `mcpServers` format into discovered servers.
///
/// Claude Code, Claude Desktop, and many other clients write entries like
/// `{ "command": …, "args": …, "env": … }` or
/// `{ "type": "http", "url": …, "headers": … }`.
/// This is separate from `Server.Configuration`'s `Codable` conformance,
/// which reads Companion's own `servers.json` and rejects types such as `"http"`.
enum MCPServerEntryParser {
    /// How a source's client treats a `headersHelper` field.
    enum HeadersHelperPolicy: Sendable {
        /// The client doesn't use `headersHelper`, so flag it as unsupported.
        case unsupported
        /// The client wouldn't run this helper, for example in an untrusted folder.
        case notTrusted
        /// Run the helper in `workingDirectory`, adding `environment`.
        case run(workingDirectory: String, environment: [String: String], removesCredentialVariables: Bool)
    }

    struct Context: Sendable {
        var client: ImportClient
        var origin: ImportOrigin
        /// Values for `${NAME}` references, such as `CLAUDE_PLUGIN_ROOT`.
        var variables: [String: String] = [:]
        /// The display path of the file, used in issues.
        var location: String
        var headersHelper: HeadersHelperPolicy = .unsupported
    }

    /// Fields that change how a client connects but that Companion can't represent.
    private static let unsupportedFields = ["oauth"]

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
            // An empty command doesn't count, so `{"command": "", "url": …}` is an HTTP server.
            if command?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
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
        var helper: HeadersHelper?
        var helperWarning: ImportWarning?

        switch transport {
        case .stdio:
            guard let command, !command.isEmpty else {
                return issue("stdio server has no command")
            }
            // Companion runs stdio servers through `/bin/sh -c`, so command and args are quoted.
            let rawArgs = object["args"]?.arrayValue
            if let rawArgs, rawArgs.contains(where: { $0.scalarText == nil }) {
                return issue("args must be strings")
            }
            let args = rawArgs?
                .compactMap(\.scalarText)
                .map(expander.expand)
            configuration = .stdio(
                .init(
                    command: ShellQuoting.quote(command),
                    args: args?.isEmpty == false ? args?.map(ShellQuoting.quote) : nil,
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
            bearerToken = extractBearerToken(from: &headers)
            if let raw = object["headersHelper"]?.stringValue,
                !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                switch context.headersHelper {
                case .unsupported:
                    helperWarning = .unsupportedField(name: "headersHelper")
                case .notTrusted:
                    helperWarning = .headersHelperNotTrusted
                case .run(let directory, var environment, let removes):
                    environment["CLAUDE_CODE_MCP_SERVER_NAME"] = name
                    environment["CLAUDE_CODE_MCP_SERVER_URL"] = url
                    helper = HeadersHelper(
                        // The shell expands the rest, such as `${HOME}` and `${X:-d}`.
                        command: expander.expandKnownVariables(raw),
                        workingDirectory: directory,
                        environment: environment,
                        removesCredentialVariables: removes)
                    helperWarning = .runsHeadersHelper
                }
            }
            let finalHeaders = headers.isEmpty ? nil : headers
            configuration =
                transport == .sse
                ? .sse(.init(url: url, headers: finalHeaders))
                : .streamableHTTP(.init(url: url, headers: finalHeaders))
        }

        var warnings = expander.unresolved.map { ImportWarning.unresolvedVariable(name: $0) }
        if let helperWarning { warnings.append(helperWarning) }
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
                warnings: warnings,
                headersHelper: helper
            ))
    }

    /// Applies the headers printed by a server's `headersHelper`.
    ///
    /// Helper headers replace static headers with the same name, compared without
    /// regard to case. A bearer token found at parse time counts as an
    /// `Authorization` header. Afterwards, an `Authorization: Bearer …` header
    /// moves to `bearerToken`, as it does at parse time.
    static func applyingHelperHeaders(
        _ helperHeaders: [String: String], to server: DiscoveredServer
    ) -> DiscoveredServer {
        var result = server
        var headers = server.configuration.headers ?? [:]
        if let token = server.bearerToken {
            headers["Authorization"] = "Bearer \(token)"
        }
        for name in helperHeaders.keys.sorted() {
            for existing in headers.keys where existing.caseInsensitiveCompare(name) == .orderedSame {
                headers.removeValue(forKey: existing)
            }
            headers[name] = helperHeaders[name]
        }
        let token = extractBearerToken(from: &headers)
        let finalHeaders = headers.isEmpty ? nil : headers

        switch server.configuration {
        case .stdio:
            return server
        case .sse(var config):
            config.headers = finalHeaders
            result.configuration = .sse(config)
        case .streamableHTTP(var config):
            config.headers = finalHeaders
            result.configuration = .streamableHTTP(config)
        }
        result.bearerToken = token
        result.headersHelper = nil
        result.warnings.removeAll { $0 == .runsHeadersHelper }
        return result
    }

    // MARK: - Helpers

    /// Moves an `Authorization: Bearer …` header out of `headers` and returns its token.
    private static func extractBearerToken(from headers: inout [String: String]) -> String? {
        guard
            let key = headers.keys.first(where: {
                $0.caseInsensitiveCompare("Authorization") == .orderedSame
            }),
            let value = headers[key],
            let token = bearerToken(fromHeaderValue: value)
        else {
            return nil
        }
        headers.removeValue(forKey: key)
        return token
    }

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
        expand(text, onlyKnownVariables: false)
    }

    /// Fills in only the names that have a value. Other `${…}` text stays exactly as
    /// written, defaults included, and isn't recorded as unresolved. Use it for text a
    /// shell will expand.
    func expandKnownVariables(_ text: String) -> String {
        expand(text, onlyKnownVariables: true)
    }

    private func expand(_ text: String, onlyKnownVariables: Bool) -> String {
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
            } else if !onlyKnownVariables, Self.isValidName(name), let fallback {
                result += fallback
            } else {
                result += rest[open.lowerBound...close]
                if !onlyKnownVariables, Self.isValidName(name),
                    !unresolved.contains(String(name))
                {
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
