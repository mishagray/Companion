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

    @Test func mergedOriginsAreSortedSoDiscoveryOrderDoesNotMatter() {
        let project = ImportOrigin.project(projectPath: "/work/app")
        let forward = ImportServersModel.merge([
            makeDiscoveredServer("memory", origin: .plugin(name: "p")),
            makeDiscoveredServer("memory", origin: project),
            makeDiscoveredServer("memory", origin: .user),
        ])
        let backward = ImportServersModel.merge([
            makeDiscoveredServer("memory", origin: .user),
            makeDiscoveredServer("memory", origin: project),
            makeDiscoveredServer("memory", origin: .plugin(name: "p")),
        ])
        #expect(forward[0].origins == [.user, project, .plugin(name: "p")])
        #expect(backward[0].origins == forward[0].origins)
    }

    @Test func scanRemovesDuplicateIssuesKeepingFirstSeenOrder() async {
        let first = ImportIssue(location: "~/.claude/settings.json", message: "Invalid JSON: x")
        let second = ImportIssue(location: "~/.claude.json", message: "Invalid JSON: y")
        var one = ImportScan()
        one.issues = [first, second]
        var two = ImportScan()
        two.issues = [first]
        let model = model([
            StubSource(client: .claudeCode, result: one),
            StubSource(client: .claudeDesktop, result: two),
        ])
        await model.scan(isAlreadyAdded: { _ in false })
        #expect(model.issues == [first, second])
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
        await model.scan(isAlreadyAdded: { $0.configuration == .stdio(.init(command: "dup")) })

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

    private func helperServer(_ name: String, helper: String?) -> DiscoveredServer {
        var server = DiscoveredServer(
            name: name,
            client: .claudeCode,
            origins: [.user],
            configuration: .streamableHTTP(
                .init(url: "https://example.com/\(name)", headers: ["x-static": "s"])),
            bearerToken: nil,
            warnings: [])
        server.headersHelper = helper.map {
            HeadersHelper(
                command: $0, workingDirectory: "/tmp", environment: [:],
                removesCredentialVariables: false)
        }
        return server
    }

    private func resolutionModel(
        runner: any HeadersHelperRunning, servers: [DiscoveredServer]
    ) async -> ImportServersModel {
        var scan = ImportScan()
        scan.servers = servers
        let model = ImportServersModel(
            sources: [StubSource(client: .claudeCode, result: scan)],
            environment: .test(), helperRunner: runner)
        await model.scan(isAlreadyAdded: { _ in false })
        return model
    }

    @Test func resolveRunsHelpersOnlyForSelectedServersWithHelpers() async throws {
        let runner = FakeHeadersHelperRunner(results: ["a": .success(["Authorization": "Bearer t"])])
        let model = await resolutionModel(
            runner: runner,
            servers: [
                helperServer("A", helper: "a"),
                helperServer("B", helper: nil),
                helperServer("C", helper: "c"),
            ])
        for row in model.rows where row.server.name != "C" { model.toggle(row) }

        let result = await model.resolveSelectedServers()

        #expect(runner.ranCommands == ["a"])
        #expect(result.servers.map(\.name) == ["A", "B"])
        #expect(result.servers[0].bearerToken == "t")
        #expect(result.servers[0].headersHelper == nil)
        #expect(result.servers[1] == helperServer("B", helper: nil))
        #expect(result.failures.isEmpty)
    }

    @Test func resolveKeepsStaticHeadersWhenHelperFails() async throws {
        let runner = FakeHeadersHelperRunner(
            results: ["a": .failure(HeadersHelperError.failed(status: 1, message: "nope"))])
        let server = helperServer("A", helper: "a")
        let model = await resolutionModel(runner: runner, servers: [server])
        model.selectAll()

        let result = await model.resolveSelectedServers()

        #expect(result.failures.count == 1)
        #expect(result.failures[0].serverName == "A")
        #expect(result.failures[0].message.contains("nope"))
        #expect(result.servers == [server])
        #expect(result.servers[0].configuration.headers == ["x-static": "s"])
    }

    @Test func cancellingResolutionStopsLaunchingHelpers() async {
        let runner = GatedHeadersHelperRunner()
        let model = await resolutionModel(
            runner: runner,
            servers: [helperServer("A", helper: "a"), helperServer("B", helper: "b")])
        model.selectAll()

        let resolution = Task { await model.resolveSelectedServers() }
        await runner.waitUntilStarted()
        resolution.cancel()
        runner.release()
        _ = await resolution.value

        #expect(runner.ranCommands == ["a"])
        #expect(!model.isResolving)
    }

    @Test func mergeKeepsHelperWarningsConsistentWithTheKeptServer() {
        var withHelper = helperServer("h", helper: "get")
        withHelper.warnings = [.runsHeadersHelper]
        var skipped = helperServer("h", helper: nil)
        skipped.warnings = [.headersHelperNotTrusted]
        func helperWarnings(_ server: DiscoveredServer) -> [ImportWarning] {
            server.warnings.filter {
                [.runsHeadersHelper, .headersHelperNotTrusted, .headersHelperNotApproved]
                    .contains($0)
            }
        }

        let helperFirst = ImportServersModel.merge([withHelper, skipped])
        #expect(helperFirst.count == 1)
        #expect(helperWarnings(helperFirst[0]) == [.runsHeadersHelper])

        let skippedFirst = ImportServersModel.merge([skipped, withHelper])
        #expect(skippedFirst.count == 1)
        #expect(helperWarnings(skippedFirst[0]) == [.headersHelperNotTrusted])
    }

    @Test func resolveSetsAndClearsIsResolving() async {
        let runner = GatedHeadersHelperRunner()
        let model = await resolutionModel(
            runner: runner, servers: [helperServer("A", helper: "a")])
        model.selectAll()
        #expect(!model.isResolving)

        let resolution = Task { await model.resolveSelectedServers() }
        await runner.waitUntilStarted()
        #expect(model.isResolving)

        runner.release()
        _ = await resolution.value
        #expect(!model.isResolving)
    }
}

/// Suspends inside `run` until the test calls `release()`.
private final class GatedHeadersHelperRunner: HeadersHelperRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    var ranCommands: [String] { lock.withLock { commands } }
    private let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation

    init() {
        (started, startedContinuation) = AsyncStream.makeStream()
        (gate, gateContinuation) = AsyncStream.makeStream()
    }

    func waitUntilStarted() async {
        for await _ in started { return }
    }

    func release() { gateContinuation.yield() }

    func run(_ helper: HeadersHelper) async throws -> [String: String] {
        lock.withLock { commands.append(helper.command) }
        startedContinuation.yield()
        for await _ in gate { break }
        return [:]
    }
}

/// Returns canned results per command and records the commands it ran.
private final class FakeHeadersHelperRunner: HeadersHelperRunning, @unchecked Sendable {
    private let lock = NSLock()
    private let results: [String: Result<[String: String], Error>]
    private var commands: [String] = []

    init(results: [String: Result<[String: String], Error>]) {
        self.results = results
    }

    var ranCommands: [String] { lock.withLock { commands } }

    func run(_ helper: HeadersHelper) async throws -> [String: String] {
        lock.withLock { commands.append(helper.command) }
        return try (results[helper.command] ?? .success([:])).get()
    }
}
