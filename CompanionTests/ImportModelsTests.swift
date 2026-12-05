import Foundation
import Testing

@testable import Companion

@MainActor
struct ImportModelsTests {
    private let keys = ["ALPHA", "BRAVO", "CHARLIE", "DELTA", "ECHO", "FOXTROT"]

    /// Builds an env map by inserting keys in the given order into a fresh dictionary.
    private func env(_ order: [String]) -> [String: String] {
        var map: [String: String] = [:]
        for key in order { map[key] = key.lowercased() }
        return map
    }

    private func server(
        env: [String: String], origin: ImportOrigin, token: String? = nil
    ) -> DiscoveredServer {
        DiscoveredServer(
            name: "memory", client: .claudeCode, origins: [origin],
            configuration: .stdio(.init(command: "memory", env: env)),
            bearerToken: token, warnings: [])
    }

    @Test func idIgnoresDictionaryInsertionOrder() {
        for _ in 0..<20 {
            let a = server(env: env(keys), origin: .user)
            let b = server(env: env(keys.reversed()), origin: .desktop)
            #expect(a.id == b.id)
        }
    }

    @Test func mergeCombinesServersWithEqualEnvInDifferentOrder() {
        let merged = ImportServersModel.merge([
            server(env: env(keys), origin: .user),
            server(env: env(keys.reversed()), origin: .project(projectPath: "/work/app")),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].origins == [.user, .project(projectPath: "/work/app")])
    }

    @Test func differentBearerTokenGivesDifferentID() {
        let a = server(env: env(keys), origin: .user, token: "one")
        let b = server(env: env(keys), origin: .user, token: "two")
        #expect(a.id != b.id)
    }
}
