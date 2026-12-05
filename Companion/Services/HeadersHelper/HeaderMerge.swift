import Foundation

/// Builds the headers an HTTP request sends.
enum HeaderMerge {
    /// Static headers, then the helper's headers (replacing any static header
    /// with the same name, compared without regard to case), then
    /// `Authorization: Bearer <token>` only if no `Authorization` header is left.
    static func requestHeaders(
        staticHeaders: [String: String],
        helper: [String: String]?,
        bearerToken: String?
    ) -> [String: String] {
        var headers = staticHeaders
        if let helper {
            for name in helper.keys.sorted() {
                headers = headers.filter {
                    $0.key.caseInsensitiveCompare(name) != .orderedSame
                }
                headers[name] = helper[name]
            }
        }
        if let bearerToken,
            !headers.keys.contains(where: {
                $0.caseInsensitiveCompare("Authorization") == .orderedSame
            })
        {
            headers["Authorization"] = "Bearer \(bearerToken)"
        }
        return headers
    }
}
