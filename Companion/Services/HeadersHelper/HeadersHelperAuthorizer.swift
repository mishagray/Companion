import Foundation
import MCP

/// Runs a server's `headersHelper` at the points the MCP SDK asks for credentials.
///
/// The SDK calls `prepareAuthorization` before every request and ignores its errors,
/// so it only runs the helper while nothing is cached. On a 401 or 403,
/// `handleChallenge` runs the helper again and the SDK retries the request once,
/// unless the helper succeeded within `HeadersHelperSession.freshnessWindow`: then the
/// credential was just rejected, so it returns false and the SDK reports the error.
/// Headers themselves are applied by the transport's request modifier through
/// `HeaderMerge`, so the helper's `Authorization` header wins over static headers.
final class HeadersHelperAuthorizer: HTTPClientAuthorizer {
    let helperSession: HeadersHelperSession

    init(helperSession: HeadersHelperSession) {
        self.helperSession = helperSession
    }

    /// The first attempt plus one retry.
    var maxAuthorizationAttempts: Int { 2 }

    func validateEndpointSecurity(for endpoint: URL) throws {}

    func authorizationHeader(for endpoint: URL) -> String? { nil }

    func prepareAuthorization(for endpoint: URL, session: URLSession) async throws {
        guard helperSession.cachedHeaders == nil else { return }
        try await helperSession.refresh()
    }

    func handleChallenge(
        statusCode: Int,
        headers: [String: String],
        endpoint: URL,
        operationKey: String?,
        session: URLSession
    ) async throws -> Bool {
        guard statusCode == 401 || statusCode == 403 else { return false }
        guard !helperSession.refreshedRecently else { return false }
        try await helperSession.refresh()
        return true
    }
}
