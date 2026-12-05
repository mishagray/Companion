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
    private(set) var isResolving = false
    var selectedIDs: Set<String> = []

    private let sources: [any MCPConfigSource]
    private let environment: ImportEnvironment
    private let helperRunner: any HeadersHelperRunning

    /// A `headersHelper` that failed when the user added servers.
    struct HelperFailure: Identifiable, Hashable {
        let serverName: String
        let message: String

        var id: String { "\(serverName)|\(message)" }
    }

    init(
        sources: [any MCPConfigSource] = MCPConfigSources.all,
        environment: ImportEnvironment = .live,
        helperRunner: any HeadersHelperRunning = ShellHeadersHelperRunner()
    ) {
        self.sources = sources
        self.environment = environment
        self.helperRunner = helperRunner
    }

    var rows: [Row] { groups.flatMap(\.rows) }

    var selectableRows: [Row] { rows.filter { !$0.isAlreadyAdded } }

    /// The checked servers, in list order.
    var selectedServers: [DiscoveredServer] {
        rows.filter { selectedIDs.contains($0.id) }.map(\.server)
    }

    /// Scans every source. File I/O runs in a detached task.
    func scan(isAlreadyAdded: (DiscoveredServer) -> Bool) async {
        isScanning = true
        let sources = self.sources
        let environment = self.environment
        let scans = await Task.detached {
            sources.map { $0.discover(in: environment) }
        }.value

        groups = Self.groups(
            for: Self.merge(scans.flatMap(\.servers)), isAlreadyAdded: isAlreadyAdded)
        var seenIssues: Set<ImportIssue> = []
        issues = scans.flatMap(\.issues).filter { seenIssues.insert($0).inserted }
        checkedLocations = scans.flatMap(\.checkedLocations)
        selectedIDs = []
        isScanning = false
        hasScanned = true
    }

    /// Runs the `headersHelper` of each checked server that has one
    /// and merges its output into the server, keeping list order.
    /// A server whose helper fails is returned unchanged, with a failure recorded.
    func resolveSelectedServers() async -> (
        servers: [DiscoveredServer], failures: [HelperFailure]
    ) {
        isResolving = true
        defer { isResolving = false }
        var servers: [DiscoveredServer] = []
        var failures: [HelperFailure] = []
        for server in selectedServers {
            if Task.isCancelled { break }
            guard let helper = server.headersHelper else {
                servers.append(server)
                continue
            }
            do {
                let headers = try await helperRunner.run(helper)
                servers.append(MCPServerEntryParser.applyingHelperHeaders(headers, to: server))
            } catch {
                servers.append(server)
                failures.append(
                    HelperFailure(
                        serverName: server.name, message: error.localizedDescription))
            }
        }
        return (servers, failures)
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
    /// keeping every origin and warning once. Origins are sorted by group order and name,
    /// so the group a server lands in doesn't depend on discovery order.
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
        for index in merged.indices {
            // Warnings were unioned, so make the helper ones match the server we kept.
            let hasHelper = merged[index].headersHelper != nil
            merged[index].warnings.removeAll {
                switch $0 {
                case .runsHeadersHelper: !hasHelper
                case .headersHelperNotTrusted, .headersHelperNotApproved: hasHelper
                default: false
                }
            }
            merged[index].origins.sort {
                ($0.sortRank, $0.displayName) < ($1.sortRank, $1.displayName)
            }
        }
        return merged
    }

    /// Sorts servers by client, then origin, then name,
    /// and groups them by client and first origin.
    private static func groups(
        for servers: [DiscoveredServer],
        isAlreadyAdded: (DiscoveredServer) -> Bool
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
            let row = Row(server: server, isAlreadyAdded: isAlreadyAdded(server))
            if let last = groups.last, last.client == server.client, last.origin == origin {
                groups[groups.count - 1].rows.append(row)
            } else {
                groups.append(SourceGroup(client: server.client, origin: origin, rows: [row]))
            }
        }
        return groups
    }
}
