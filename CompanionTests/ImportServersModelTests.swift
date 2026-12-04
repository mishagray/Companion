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
