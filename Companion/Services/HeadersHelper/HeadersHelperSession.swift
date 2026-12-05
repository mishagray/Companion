import Foundation

/// The latest headers from one server's `headersHelper`, for one connection attempt.
///
/// Output stays in memory: it is never saved or logged.
final class HeadersHelperSession: @unchecked Sendable {
    let helper: HeadersHelper
    private let runner: any HeadersHelperRunning
    private let lock = NSLock()
    private var headers: [String: String]?

    init(helper: HeadersHelper, runner: any HeadersHelperRunning) {
        self.helper = helper
        self.runner = runner
    }

    /// The headers from the last successful run, or nil before the first one.
    var cachedHeaders: [String: String]? {
        lock.withLock { headers }
    }

    /// Runs the helper and replaces the cached headers.
    /// On failure, throws and keeps the previous headers.
    func refresh() async throws {
        let fresh = try await runner.run(helper)
        lock.withLock { headers = fresh }
    }

    /// A session that has already run once, or nil when the server has no helper.
    ///
    /// Errors become `ServerConnectionError.headersHelperFailed`, so a connection
    /// reports the helper's message instead of a later 401 or 400.
    static func connected(
        for server: Server,
        sidecar: ServerSidecarSettings,
        runner: any HeadersHelperRunning,
        homeDirectory: String
    ) async throws -> HeadersHelperSession? {
        guard let helper = HeadersHelper(
            server: server, sidecar: sidecar, homeDirectory: homeDirectory)
        else { return nil }
        let session = HeadersHelperSession(helper: helper, runner: runner)
        do {
            try await session.refresh()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ServerConnectionError.headersHelperFailed(error.localizedDescription)
        }
        return session
    }
}
