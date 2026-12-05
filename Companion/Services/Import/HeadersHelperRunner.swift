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
            case exited(status: Int32, output: Data, errorOutput: Data)
        }

        /// `Process` isn't `Sendable`. The box lets the timeout task and the
        /// termination handler share it; `terminate()` is safe to call from any thread.
        private final class ProcessBox: @unchecked Sendable {
            let process = Process()
        }

        /// Delivers the first outcome to the waiting task and ignores later ones.
        /// The timeout path and the exit path race, and only the first should win.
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

        fileprivate static func execute(
            _ helper: HeadersHelper, environment: [String: String], timeout: Duration
        ) async -> Outcome {
            let box = ProcessBox()
            let process = box.process
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", helper.command]
            process.currentDirectoryURL = URL(
                filePath: helper.workingDirectory, directoryHint: .isDirectory)
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = errorPipe

            // Read before launching so a full pipe can't block the child.
            let outputHandle = outputPipe.fileHandleForReading
            let errorHandle = errorPipe.fileHandleForReading
            let outputTask = Task.detached { (try? outputHandle.readToEnd()) ?? Data() }
            let errorTask = Task.detached { (try? errorHandle.readToEnd()) ?? Data() }

            let gate = Gate()
            process.terminationHandler = { _ in
                let status = box.process.terminationStatus
                Task.detached {
                    gate.finish(
                        .exited(
                            status: status, output: await outputTask.value,
                            errorOutput: await errorTask.value))
                }
            }

            do {
                try process.run()
            } catch {
                try? outputPipe.fileHandleForWriting.close()
                try? errorPipe.fileHandleForWriting.close()
                return .launchFailed(error.localizedDescription)
            }
            // Close our copies of the write ends so readers see end-of-file when the child exits.
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()

            // On timeout, don't wait for the readers: a grandchild may still hold the pipes open.
            let timeoutTask = Task.detached {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                if box.process.isRunning { box.process.terminate() }
                gate.finish(.timedOut)
            }
            let outcome = await gate.wait()
            timeoutTask.cancel()
            return outcome
        }
    }
#endif
