import Foundation
import Testing

@testable import Companion

private final class FakeRunner: HeadersHelperRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<[String: String], any Error>]
    private var count = 0

    init(_ results: [Result<[String: String], any Error>]) {
        self.results = results
    }

    var runCount: Int { lock.withLock { count } }

    func run(_ helper: HeadersHelper) async throws -> [String: String] {
        let next: Result<[String: String], any Error> = lock.withLock {
            count += 1
            return results.isEmpty ? .success([:]) : results.removeFirst()
        }
        return try next.get()
    }
}

/// Blocks each run until `release()`; throws `CancellationError` if cancelled while waiting.
private final class GatedRunner: HeadersHelperRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var permits = 0
    private let result: [String: String]

    init(_ result: [String: String]) { self.result = result }

    var runCount: Int { lock.withLock { count } }

    func release() { lock.withLock { permits += 1 } }

    func waitUntilStarted() async {
        while runCount == 0 { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func run(_ helper: HeadersHelper) async throws -> [String: String] {
        lock.withLock { count += 1 }
        while true {
            try Task.checkCancellation()
            let granted: Bool = lock.withLock {
                if permits > 0 { permits -= 1; return true }
                return false
            }
            if granted { return result }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private func server(helper: String?, name: String = "S") -> Server {
    var config = Server.Configuration(http: "https://e.com/mcp")
    if case .streamableHTTP(var http) = config {
        http.headersHelper = helper
        config = .streamableHTTP(http)
    }
    return Server(name: name, configuration: config)
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 1_000
    var now: TimeInterval { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

private let home = "/Users/tester"
private let endpoint = URL(string: "https://e.com")!

struct HeadersHelperSessionTests {
    @Test func factoryReturnsNilWithoutUsableCommand() {
        #expect(
            HeadersHelper(server: server(helper: nil), sidecar: .init(), homeDirectory: home)
                == nil)
        #expect(
            HeadersHelper(server: server(helper: "   "), sidecar: .init(), homeDirectory: home)
                == nil)
        let stdio = Server(name: "S", configuration: .init(stdio: "cmd"))
        #expect(HeadersHelper(server: stdio, sidecar: .init(), homeDirectory: home) == nil)
    }

    @Test func factoryDefaults() throws {
        let helper = try #require(
            HeadersHelper(
                server: server(helper: "get-headers"), sidecar: .init(), homeDirectory: home))
        #expect(helper.command == "get-headers")
        #expect(helper.workingDirectory == home)
        #expect(
            helper.environment == [
                "CLAUDE_CODE_MCP_SERVER_NAME": "S",
                "CLAUDE_CODE_MCP_SERVER_URL": "https://e.com/mcp",
            ])
        #expect(helper.removesCredentialVariables == false)
    }

    @Test func factoryUsesSidecar() throws {
        var sidecar = ServerSidecarSettings()
        sidecar.headersHelperWorkingDirectory = "/work"
        sidecar.headersHelperEnvironment = [
            "CLAUDE_PLUGIN_ROOT": "/p", "CLAUDE_CODE_MCP_SERVER_NAME": "stale",
        ]
        sidecar.headersHelperRemovesCredentialVariables = true
        let helper = try #require(
            HeadersHelper(server: server(helper: "h"), sidecar: sidecar, homeDirectory: home))
        #expect(helper.workingDirectory == "/work")
        #expect(helper.environment["CLAUDE_PLUGIN_ROOT"] == "/p")
        #expect(helper.environment["CLAUDE_CODE_MCP_SERVER_NAME"] == "S")
        #expect(helper.removesCredentialVariables)
    }

    @Test func factoryResolvesWorkingDirectory() throws {
        func directory(_ value: String?) throws -> String {
            var sidecar = ServerSidecarSettings()
            sidecar.headersHelperWorkingDirectory = value
            return try #require(
                HeadersHelper(server: server(helper: "h"), sidecar: sidecar, homeDirectory: home)
            ).workingDirectory
        }
        #expect(try directory("work") == "/Users/tester/work")
        #expect(try directory("   ") == home)
        #expect(try directory(nil) == home)
        #expect(try directory("~/x") != "~/x")
        #expect(try directory("~/x") == "/Users/tester/x")
        #expect(try directory("~") == home)
        #expect(try directory("/abs/dir") == "/abs/dir")
    }

    @Test func connectedFailsForMissingFolder() async {
        let runner = FakeRunner([.success(["A": "1"])])
        do {
            _ = try await HeadersHelperSession.connected(
                for: server(helper: "h"), sidecar: .init(), runner: runner, homeDirectory: home,
                directoryExists: { _ in false })
            Issue.record("Expected a throw")
        } catch let error as ServerConnectionError {
            #expect(error.localizedDescription.contains("folder not found: /Users/tester"))
        } catch {
            Issue.record("Unexpected error \(error)")
        }
        #expect(runner.runCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func concurrentRefreshesShareOneRun() async throws {
        let runner = GatedRunner(["A": "1"])
        let helper = try #require(
            HeadersHelper(server: server(helper: "h"), sidecar: .init(), homeDirectory: home))
        let session = HeadersHelperSession(helper: helper, runner: runner)
        async let first: Void = session.refresh()
        async let second: Void = session.refresh()
        await runner.waitUntilStarted()
        // Give the second call time to join the run before it finishes.
        try await Task.sleep(for: .milliseconds(100))
        runner.release()
        try await first
        try await second
        #expect(runner.runCount == 1)
        #expect(session.cachedHeaders == ["A": "1"])
        // A later refresh starts a new run.
        runner.release()
        try await session.refresh()
        #expect(runner.runCount == 2)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingARefreshCancelsTheRun() async throws {
        let runner = GatedRunner(["A": "1"])
        let helper = try #require(
            HeadersHelper(server: server(helper: "h"), sidecar: .init(), homeDirectory: home))
        let session = HeadersHelperSession(helper: helper, runner: runner)
        let task = Task { try await session.refresh() }
        await runner.waitUntilStarted()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(session.cachedHeaders == nil)
    }

    private func makeSession(
        _ runner: FakeRunner, clock: Clock = Clock()
    ) throws -> HeadersHelperSession {
        let helper = try #require(
            HeadersHelper(server: server(helper: "h"), sidecar: .init(), homeDirectory: home))
        return HeadersHelperSession(helper: helper, runner: runner, now: { clock.now })
    }

    @Test func refreshCaches() async throws {
        let session = try makeSession(FakeRunner([.success(["A": "1"])]))
        #expect(session.cachedHeaders == nil)
        try await session.refresh()
        #expect(session.cachedHeaders == ["A": "1"])
    }

    @Test func failedRefreshKeepsOldCache() async throws {
        let session = try makeSession(
            FakeRunner([.success(["A": "1"]), .failure(HeadersHelperError.timedOut(seconds: 10))]))
        try await session.refresh()
        await #expect(throws: (any Error).self) { try await session.refresh() }
        #expect(session.cachedHeaders == ["A": "1"])
    }

    @Test func prepareRunsOnlyWhenCacheEmpty() async throws {
        let runner = FakeRunner([.success(["A": "1"])])
        let authorizer = HeadersHelperAuthorizer(helperSession: try makeSession(runner))
        let urlSession = URLSession(configuration: .ephemeral)
        try await authorizer.prepareAuthorization(for: endpoint, session: urlSession)
        try await authorizer.prepareAuthorization(for: endpoint, session: urlSession)
        #expect(runner.runCount == 1)
    }

    @Test func challengeHandling() async throws {
        let runner = FakeRunner([.success(["A": "1"]), .success(["A": "2"]), .success(["A": "3"])])
        let clock = Clock()
        let session = try makeSession(runner, clock: clock)
        let authorizer = HeadersHelperAuthorizer(helperSession: session)
        let urlSession = URLSession(configuration: .ephemeral)
        try await session.refresh()
        for (code, expected) in [(401, "2"), (403, "3")] {
            clock.advance(6)
            let handled = try await authorizer.handleChallenge(
                statusCode: code, headers: [:], endpoint: endpoint, operationKey: nil,
                session: urlSession)
            #expect(handled)
            #expect(session.cachedHeaders == ["A": expected])
        }
        #expect(runner.runCount == 3)
        clock.advance(6)
        let ignored = try await authorizer.handleChallenge(
            statusCode: 500, headers: [:], endpoint: endpoint, operationKey: nil,
            session: urlSession)
        #expect(!ignored)
        #expect(runner.runCount == 3)
    }

    @Test func challengeRightAfterRefreshFailsFast() async throws {
        let runner = FakeRunner([.success(["A": "1"]), .success(["A": "2"])])
        let clock = Clock()
        let session = try makeSession(runner, clock: clock)
        let authorizer = HeadersHelperAuthorizer(helperSession: session)
        let urlSession = URLSession(configuration: .ephemeral)
        try await session.refresh()
        for code in [401, 403] {
            let handled = try await authorizer.handleChallenge(
                statusCode: code, headers: [:], endpoint: endpoint, operationKey: nil,
                session: urlSession)
            #expect(!handled)
        }
        #expect(runner.runCount == 1)
        #expect(session.cachedHeaders == ["A": "1"])

        clock.advance(6)
        let handled = try await authorizer.handleChallenge(
            statusCode: 401, headers: [:], endpoint: endpoint, operationKey: nil,
            session: urlSession)
        #expect(handled)
        #expect(runner.runCount == 2)
        #expect(session.cachedHeaders == ["A": "2"])
    }

    @Test func failingRefreshOnChallengeThrows() async throws {
        let runner = FakeRunner([.failure(HeadersHelperError.invalidOutput("x"))])
        let authorizer = HeadersHelperAuthorizer(helperSession: try makeSession(runner))
        await #expect(throws: (any Error).self) {
            _ = try await authorizer.handleChallenge(
                statusCode: 401, headers: [:], endpoint: endpoint, operationKey: nil,
                session: URLSession(configuration: .ephemeral))
        }
    }

    @Test func authorizerConstants() throws {
        let authorizer = HeadersHelperAuthorizer(helperSession: try makeSession(FakeRunner([])))
        #expect(authorizer.maxAuthorizationAttempts == 2)
        #expect(authorizer.authorizationHeader(for: endpoint) == nil)
    }

    @Test func connectedReturnsNilWithoutHelper() async throws {
        let runner = FakeRunner([])
        let session = try await HeadersHelperSession.connected(
            for: server(helper: nil), sidecar: .init(), runner: runner, homeDirectory: home,
            directoryExists: { _ in true })
        #expect(session == nil)
        #expect(runner.runCount == 0)
    }

    @Test func connectedRunsHelper() async throws {
        let runner = FakeRunner([.success(["A": "1"])])
        let session = try await HeadersHelperSession.connected(
            for: server(helper: "h"), sidecar: .init(), runner: runner, homeDirectory: home,
            directoryExists: { _ in true })
        #expect(session?.cachedHeaders == ["A": "1"])
    }

    @Test func connectedWrapsFailure() async {
        let runner = FakeRunner([.failure(HeadersHelperError.failed(status: 1, message: "nope"))])
        do {
            _ = try await HeadersHelperSession.connected(
                for: server(helper: "h"), sidecar: .init(), runner: runner, homeDirectory: home,
                directoryExists: { _ in true })
            Issue.record("Expected a throw")
        } catch let error as ServerConnectionError {
            #expect(error.localizedDescription.contains("headersHelper failed"))
            #expect(error.localizedDescription.contains("nope"))
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test func connectedRethrowsCancellation() async {
        let runner = FakeRunner([.failure(CancellationError())])
        await #expect(throws: CancellationError.self) {
            _ = try await HeadersHelperSession.connected(
                for: server(helper: "h"), sidecar: .init(), runner: runner, homeDirectory: home,
                directoryExists: { _ in true })
        }
    }
}
