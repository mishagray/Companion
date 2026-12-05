// TODO: Support `headersHelper` natively instead of only at import.
// Store the command in the server configuration, run it on every connect, and
// re-run it after a 401 or 403 through an `HTTPClientAuthorizer`: the MCP SDK calls
// `prepareAuthorization` before the first request and `handleChallenge` on an
// authorization failure. Until then, import runs the helper once and saves its
// output, so short-lived tokens it returns eventually expire.

import Foundation

/// Runs a server's `headersHelper` and returns the headers it prints.
protocol HeadersHelperRunning: Sendable {
    func run(_ helper: HeadersHelper) async throws -> [String: String]
}

enum HeadersHelperError: Error, LocalizedError, Equatable {
    case unsupportedPlatform
    case launchFailed(String)
    case timedOut(seconds: Int)
    case failed(status: Int32, message: String)
    case invalidOutput(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            "headersHelper can only run on macOS"
        case .launchFailed(let reason):
            "Couldn't start headersHelper: \(reason)"
        case .timedOut(let seconds):
            switch seconds {
            case ..<1: "headersHelper didn't finish within the time limit"
            case 1: "headersHelper didn't finish within 1 second"
            default: "headersHelper didn't finish within \(seconds) seconds"
            }
        case .failed(let status, let message):
            message.isEmpty
                ? "headersHelper exited with status \(status)"
                : "headersHelper exited with status \(status): \(message)"
        case .invalidOutput(let reason):
            "headersHelper didn't print a JSON object of strings: \(reason)"
        }
    }
}

/// Runs the helper with `/bin/sh -c`, following Claude Code's rules for the
/// working directory and environment. Only macOS can start processes.
struct ShellHeadersHelperRunner: HeadersHelperRunning {
    var timeout: Duration
    var baseEnvironment: [String: String]
    var homeDirectory: String

    init(
        timeout: Duration = .seconds(10),
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = URL.homeDirectory.path(percentEncoded: false)
    ) {
        self.timeout = timeout
        self.baseEnvironment = baseEnvironment
        self.homeDirectory = homeDirectory
    }

    func run(_ helper: HeadersHelper) async throws -> [String: String] {
        #if os(macOS)
            try Task.checkCancellation()
            let environment = Self.environment(
                for: helper, base: baseEnvironment, homeDirectory: homeDirectory)
            let outcome = await Self.execute(helper, environment: environment, timeout: timeout)
            switch outcome {
            case .launchFailed(let reason):
                throw HeadersHelperError.launchFailed(reason)
            case .timedOut:
                throw HeadersHelperError.timedOut(seconds: Int(timeout.components.seconds))
            case .cancelled:
                throw CancellationError()
            case .exited(let status, let output, let errorOutput):
                guard status == 0 else {
                    let message =
                        String(decoding: errorOutput, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    throw HeadersHelperError.failed(status: status, message: message)
                }
                return try Self.parseHeaders(output)
            }
        #else
            throw HeadersHelperError.unsupportedPlatform
        #endif
    }

    /// The environment the helper runs with.
    static func environment(
        for helper: HeadersHelper, base: [String: String], homeDirectory: String
    ) -> [String: String] {
        var environment = base
        if helper.removesCredentialVariables {
            for name in environment.keys where isCredentialVariable(name) {
                environment.removeValue(forKey: name)
            }
        }
        environment["PATH"] = ProcessSearchPath.value(homeDirectory: homeDirectory)
        for (name, value) in helper.environment {
            environment[name] = value
        }
        return environment
    }

    /// Whether Claude Code would drop the variable from a project or plugin helper's environment.
    static func isCredentialVariable(_ name: String) -> Bool {
        let upper = name.uppercased()
        if upper.hasPrefix("GIT_CONFIG_KEY_") { return false }
        if upper == "ANTHROPIC_CUSTOM_HEADERS" { return true }
        return ["TOKEN", "SECRET", "PASSWORD", "KEY", "AUTH"].contains { upper.contains($0) }
    }

    /// A JSON object whose values are all strings.
    static func parseHeaders(_ output: Data) throws -> [String: String] {
        guard let json = try? ImportJSON(data: output), case .object(let object) = json else {
            throw HeadersHelperError.invalidOutput("expected a JSON object")
        }
        var headers: [String: String] = [:]
        for key in object.keys.sorted() {
            guard case .string(let value)? = object[key] else {
                throw HeadersHelperError.invalidOutput("value for \"\(key)\" is not a string")
            }
            headers[key] = value
        }
        return headers
    }
}

#if os(macOS)
    extension ShellHeadersHelperRunner {
        fileprivate enum Outcome: Sendable {
            case launchFailed(String)
            case timedOut
            case cancelled
            case exited(status: Int32, output: Data, errorOutput: Data)
        }

        /// Delivers the first outcome to the waiting task and ignores later ones.
        /// Exit, timeout, cancellation and launch failure race, and only the first should win.
        private final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Outcome, Never>?
            private var outcome: Outcome?

            func finish(_ result: Outcome) {
                lock.lock()
                guard outcome == nil else {
                    lock.unlock()
                    return
                }
                outcome = result
                let waiting = continuation
                continuation = nil
                lock.unlock()
                waiting?.resume(returning: result)
            }

            func wait() async -> Outcome {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if let outcome {
                        lock.unlock()
                        continuation.resume(returning: outcome)
                    } else {
                        self.continuation = continuation
                        lock.unlock()
                    }
                }
            }
        }

        /// The helper's process group. Timeout and cancellation can arrive before or
        /// after the spawn, so the job remembers a stop request until a group exists.
        private final class Job: @unchecked Sendable {
            private let lock = NSLock()
            private var group: pid_t?
            private var stopRequested = false

            var isStopRequested: Bool { lock.withLock { stopRequested } }

            func started(group: pid_t) {
                let stopNow = lock.withLock {
                    self.group = group
                    return stopRequested
                }
                if stopNow { Self.kill(group: group) }
            }

            /// Asks the whole group to stop.
            func stop() {
                let group = lock.withLock {
                    stopRequested = true
                    return self.group
                }
                if let group { Self.kill(group: group) }
            }

            /// SIGTERM now, then SIGKILL after a grace period if anything in the group is left.
            private static func kill(group: pid_t) {
                Darwin.kill(-group, SIGTERM)
                DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(1)) {
                    if Darwin.kill(-group, 0) == 0 { Darwin.kill(-group, SIGKILL) }
                }
            }
        }

        private final class Buffer: @unchecked Sendable {
            var data = Data()
        }

        fileprivate static func execute(
            _ helper: HeadersHelper, environment: [String: String], timeout: Duration
        ) async -> Outcome {
            let gate = Gate()
            let job = Job()
            return await withTaskCancellationHandler {
                // Spawning, reading and waiting all happen on dispatch queues, never on
                // the Swift concurrency pool.
                DispatchQueue.global().async {
                    launch(helper, environment: environment, job: job, gate: gate)
                }
                // On timeout, don't wait for the readers: they finish once the group is dead.
                let timeoutTask = Task.detached {
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    job.stop()
                    gate.finish(.timedOut)
                }
                let outcome = await gate.wait()
                timeoutTask.cancel()
                return outcome
            } onCancel: {
                job.stop()
                gate.finish(.cancelled)
            }
        }

        /// Starts `/bin/sh -c` as the leader of a new process group, then reads its output
        /// and waits for it on dispatch queues. Runs on a dispatch queue.
        private static func launch(
            _ helper: HeadersHelper, environment: [String: String], job: Job, gate: Gate
        ) {
            guard !job.isStopRequested else { return }

            var outputPipe: [Int32] = [-1, -1]
            var errorPipe: [Int32] = [-1, -1]
            guard pipe(&outputPipe) == 0 else {
                gate.finish(.launchFailed(String(cString: strerror(errno))))
                return
            }
            guard pipe(&errorPipe) == 0 else {
                let reason = String(cString: strerror(errno))
                close(outputPipe[0])
                close(outputPipe[1])
                gate.finish(.launchFailed(reason))
                return
            }
            for descriptor in outputPipe + errorPipe {
                _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            }

            var fileActions: posix_spawn_file_actions_t?
            var attributes: posix_spawnattr_t?
            posix_spawn_file_actions_init(&fileActions)
            posix_spawnattr_init(&attributes)
            defer {
                posix_spawn_file_actions_destroy(&fileActions)
                posix_spawnattr_destroy(&attributes)
            }
            posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&fileActions, outputPipe[1], 1)
            posix_spawn_file_actions_adddup2(&fileActions, errorPipe[1], 2)
            posix_spawn_file_actions_addchdir_np(&fileActions, helper.workingDirectory)

            // A new group led by the shell, so one signal reaches pipeline and `$(…)` children.
            // Close every other descriptor and start with default signal handling.
            var defaultSignals = sigset_t()
            var noSignals = sigset_t()
            sigfillset(&defaultSignals)
            sigemptyset(&noSignals)
            posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
            posix_spawnattr_setsigmask(&attributes, &noSignals)
            posix_spawnattr_setpgroup(&attributes, 0)
            let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
                | POSIX_SPAWN_CLOEXEC_DEFAULT
            posix_spawnattr_setflags(&attributes, Int16(flags))

            let arguments = ["/bin/sh", "-c", helper.command]
            let variables = environment.map { "\($0.key)=\($0.value)" }
            let argv = arguments.map { strdup($0) } + [nil]
            let envp = variables.map { strdup($0) } + [nil]
            defer {
                argv.forEach { free($0) }
                envp.forEach { free($0) }
            }

            var pid: pid_t = 0
            let result = posix_spawn(&pid, "/bin/sh", &fileActions, &attributes, argv, envp)

            // Close our copies of the write ends so readers see end-of-file when the group exits.
            close(outputPipe[1])
            close(errorPipe[1])
            guard result == 0 else {
                close(outputPipe[0])
                close(errorPipe[0])
                gate.finish(.launchFailed(String(cString: strerror(result))))
                return
            }
            job.started(group: pid)

            let readers = DispatchGroup()
            let output = Buffer()
            let errorOutput = Buffer()
            drain(outputPipe[0], into: output, group: readers)
            drain(errorPipe[0], into: errorOutput, group: readers)

            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
            // The shell is gone, but a leftover child may hold the pipes until the group dies.
            // If it outlives the timeout, the timeout wins and these readers finish later.
            let waitStatus = status
            readers.notify(queue: .global()) {
                let exitStatus =
                    waitStatus & 0x7f == 0 ? (waitStatus >> 8) & 0xff : waitStatus & 0x7f
                gate.finish(
                    .exited(status: exitStatus, output: output.data, errorOutput: errorOutput.data))
            }
        }

        private static func drain(_ descriptor: Int32, into buffer: Buffer, group: DispatchGroup) {
            group.enter()
            DispatchQueue.global().async {
                var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let count = read(descriptor, &chunk, chunk.count)
                    if count > 0 {
                        buffer.data.append(contentsOf: chunk[0..<count])
                    } else if count < 0, errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                close(descriptor)
                group.leave()
            }
        }
    }
#endif
