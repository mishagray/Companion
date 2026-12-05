import Foundation
import MCP
import Testing

@testable import Companion

private struct NoRunner: HeadersHelperRunning {
    let result: [String: String]
    func run(_ helper: HeadersHelper) async throws -> [String: String] { result }
}

private final class StubAuthorizer: HTTPClientAuthorizer {
    var maxAuthorizationAttempts: Int { 1 }
    func validateEndpointSecurity(for endpoint: URL) throws {}
    func authorizationHeader(for endpoint: URL) -> String? { nil }
    func prepareAuthorization(for endpoint: URL, session: URLSession) async throws {}
    func handleChallenge(
        statusCode: Int, headers: [String: String], endpoint: URL, operationKey: String?,
        session: URLSession
    ) async throws -> Bool { false }
}

private func helperSession(cache: [String: String]?) async throws -> HeadersHelperSession {
    let helper = HeadersHelper(
        command: "h", workingDirectory: "/tmp", environment: [:], removesCredentialVariables: false)
    let session = HeadersHelperSession(helper: helper, runner: NoRunner(result: cache ?? [:]))
    if cache != nil { try await session.refresh() }
    return session
}

private let url = URL(string: "https://example.com/mcp")!

struct HTTPRequestDecorationTests {
    @Test func helperSessionWinsOverOAuthWithoutCallingIt() async throws {
        let session = try await helperSession(cache: ["A": "1"])
        var called = false
        let authorizer = HTTPRequestDecoration.authorizer(
            helperSession: session,
            oauth: {
                called = true
                return StubAuthorizer()
            })
        #expect(authorizer is HeadersHelperAuthorizer)
        #expect(!called)
    }

    @Test func oauthIsUsedWithoutHelper() {
        let oauth = StubAuthorizer()
        let authorizer = HTTPRequestDecoration.authorizer(helperSession: nil, oauth: { oauth })
        #expect(authorizer as AnyObject === oauth)
        #expect(HTTPRequestDecoration.authorizer(helperSession: nil, oauth: { nil }) == nil)
    }

    @Test func existingAuthorizationBeatsBearerToken() {
        var request = URLRequest(url: url)
        request.setValue("Bearer oauth", forHTTPHeaderField: "Authorization")
        let modified = HTTPRequestDecoration.modify(
            request, staticHeaders: [:], helperSession: nil, bearerToken: "tok")
        #expect(modified.value(forHTTPHeaderField: "Authorization") == "Bearer oauth")
    }

    @Test func helperHeadersOverrideStaticHeaders() async throws {
        let session = try await helperSession(
            cache: ["Authorization": "Bearer h", "x": "1"])
        let modified = HTTPRequestDecoration.modify(
            URLRequest(url: url), staticHeaders: ["Authorization": "placeholder"],
            helperSession: session, bearerToken: nil)
        #expect(modified.value(forHTTPHeaderField: "Authorization") == "Bearer h")
        #expect(modified.value(forHTTPHeaderField: "x") == "1")
    }

    @Test func bearerTokenAddedWhenNothingElseSetsAuthorization() {
        let modified = HTTPRequestDecoration.modify(
            URLRequest(url: url), staticHeaders: ["y": "2"], helperSession: nil,
            bearerToken: "tok")
        #expect(modified.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(modified.value(forHTTPHeaderField: "y") == "2")
    }
}
