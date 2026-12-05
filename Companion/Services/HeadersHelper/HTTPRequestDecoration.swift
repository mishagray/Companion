import Foundation
import MCP

/// How an HTTP connection chooses its authorizer and builds each request's headers.
enum HTTPRequestDecoration {
    /// The helper's authorizer when the server has a helper, otherwise OAuth's.
    /// `oauth` isn't called when there is a helper.
    static func authorizer(
        helperSession: HeadersHelperSession?,
        oauth: () -> (any HTTPClientAuthorizer)?
    ) -> (any HTTPClientAuthorizer)? {
        if let helperSession { return HeadersHelperAuthorizer(helperSession: helperSession) }
        return oauth()
    }

    /// Applies static headers, the helper's cached headers and the bearer token to `request`.
    ///
    /// The bearer token is skipped when the request already has an `Authorization`
    /// header, such as one OAuth added.
    static func modify(
        _ request: URLRequest,
        staticHeaders: [String: String],
        helperSession: HeadersHelperSession?,
        bearerToken: String?
    ) -> URLRequest {
        var modified = request
        let token =
            modified.value(forHTTPHeaderField: "Authorization") == nil ? bearerToken : nil
        let merged = HeaderMerge.requestHeaders(
            staticHeaders: staticHeaders,
            helper: helperSession?.cachedHeaders,
            bearerToken: token)
        for (field, value) in merged {
            modified.setValue(value, forHTTPHeaderField: field)
        }
        return modified
    }
}
