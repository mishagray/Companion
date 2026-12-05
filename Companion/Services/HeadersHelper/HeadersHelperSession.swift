import Foundation

/// The latest headers from one server's `headersHelper`, for one connection attempt.
///
/// Output stays in memory: it is never saved or logged.
final class HeadersHelperSession: @unchecked Sendable {
    let helper: HeadersHelper
    private let runner: any HeadersHelperRunning
    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var headers: [String: String]?
    private var lastRefreshFinished: Date?

    /// How long after a successful refresh a 401 or 403 is treated as final.
    ///
    /// A credential that was rejected moments after the helper produced it will not
    /// be fixed by running the helper again (which may prompt the user each time),
    /// so the request fails fast. A token that expires mid-session is rejected long
    /// after the last refresh and still gets one refresh and retry.
    static let freshnessWindow: TimeInterval = 5

    init(
        helper: HeadersHelper,
        runner: any HeadersHelperRunning,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.helper = helper
        self.runner = runner
        self.now = now
    }

    /// Whether the helper succeeded within `freshnessWindow`.
    var refreshedRecently: Bool {
        lock.withLock {
            guard let lastRefreshFinished else { return false }
            return now().timeIntervalSince(lastRefreshFinished) < Self.freshnessWindow
        }
    }

    /// The headers from the last successful run, or nil before the first one.
    var cachedHeaders: [String: String]? {
        lock.withLock { headers }
    }

    /// Runs the helper and replaces the cached headers.
    /// On failure, throws and keeps the previous headers.
    func refresh() async throws {
        let fresh = try await runner.run(helper)
        lock.withLock {
            headers = fresh
            lastRefreshFinished = now()
        }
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
