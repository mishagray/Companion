import Foundation

/// The latest headers from one server's `headersHelper`, for one connection attempt.
///
/// Output stays in memory: it is never saved or logged.
final class HeadersHelperSession: @unchecked Sendable {
    let helper: HeadersHelper
    private let runner: any HeadersHelperRunning
    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private var headers: [String: String]?
    private var lastRefreshFinished: TimeInterval?
    private var inFlight: Task<[String: String], any Error>?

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
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.helper = helper
        self.runner = runner
        self.now = now
    }

    /// Whether the helper succeeded within `freshnessWindow`.
    ///
    /// Uses a monotonic clock, so a wall-clock change cannot make a stale refresh look fresh.
    var refreshedRecently: Bool {
        lock.withLock {
            guard let lastRefreshFinished else { return false }
            return (0..<Self.freshnessWindow).contains(now() - lastRefreshFinished)
        }
    }

    /// The headers from the last successful run, or nil before the first one.
    var cachedHeaders: [String: String]? {
        lock.withLock { headers }
    }

    /// Runs the helper and replaces the cached headers.
    /// On failure, throws and keeps the previous headers.
    ///
    /// Only one run is active at a time: a call made while the helper is running
    /// waits for that run and gets its result.
    ///
    /// Cancellation: when any waiting caller is cancelled, the shared run is cancelled
    /// and every waiter sees the failure. This is simpler than counting waiters. The MCP SDK
    /// sends each request from an unstructured inner `Task`, so cancelling a request never
    /// reaches a refresh started by `handleChallenge`. In practice the only cancellable waiter
    /// is the connect-time refresh, which is the only waiter at that point.
    func refresh() async throws {
        let task: Task<[String: String], any Error> = lock.withLock {
            if let inFlight { return inFlight }
            let runner = runner
            let helper = helper
            let task = Task { try await runner.run(helper) }
            inFlight = task
            return task
        }
        do {
            let fresh = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            lock.withLock {
                guard inFlight == task else { return }
                headers = fresh
                lastRefreshFinished = now()
                inFlight = nil
            }
        } catch {
            lock.withLock {
                if inFlight == task { inFlight = nil }
            }
            throw error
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
        homeDirectory: String,
        directoryExists: (String) -> Bool = HeadersHelperSession.directoryExistsOnDisk
    ) async throws -> HeadersHelperSession? {
        guard let helper = HeadersHelper(
            server: server, sidecar: sidecar, homeDirectory: homeDirectory)
        else { return nil }
        guard directoryExists(helper.workingDirectory) else {
            throw ServerConnectionError.headersHelperFailed(
                "folder not found: \(helper.workingDirectory)")
        }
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

    static func directoryExistsOnDisk(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
