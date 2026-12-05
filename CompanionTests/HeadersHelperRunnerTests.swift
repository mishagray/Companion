#if os(macOS)
    import Foundation
    import Testing

    @testable import Companion

    struct HeadersHelperRunnerTests {
        private func withTempDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "headers-helper-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            return try await body(directory)
        }

        private func helper(
            _ command: String, in directory: URL, environment: [String: String] = [:],
            removes: Bool = false
        ) -> HeadersHelper {
            HeadersHelper(
                command: command,
                workingDirectory: directory.path(percentEncoded: false),
                environment: environment,
                removesCredentialVariables: removes)
        }

        private let basePath = ["PATH": "/usr/bin:/bin"]

        @Test func returnsPrintedHeaders() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
                let headers = try await runner.run(
                    helper(
                        #"printf '{"Authorization": "Bearer abc", "X-Team": "core"}'"#, in: directory))
                #expect(headers == ["Authorization": "Bearer abc", "X-Team": "core"])
            }
        }

        @Test func passesServerEnvironment() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
                let command =
                    #"printf '{"name": "%s", "url": "%s", "root": "%s"}' "$CLAUDE_CODE_MCP_SERVER_NAME" "$CLAUDE_CODE_MCP_SERVER_URL" "$CLAUDE_PLUGIN_ROOT""#
                let headers = try await runner.run(
                    helper(
                        command, in: directory,
                        environment: [
                            "CLAUDE_CODE_MCP_SERVER_NAME": "svc",
                            "CLAUDE_CODE_MCP_SERVER_URL": "https://example.com/mcp",
                            "CLAUDE_PLUGIN_ROOT": "/plugins/x",
                        ]))
                #expect(
                    headers == ["name": "svc", "url": "https://example.com/mcp", "root": "/plugins/x"])
            }
        }

        @Test func runsInWorkingDirectory() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
                let headers = try await runner.run(
                    helper(#"printf '{"dir": "%s"}' "$(pwd -P)""#, in: directory))
                // `resolvingSymlinksInPath` drops `/private`, which `pwd -P` keeps,
                // so resolve both sides the same way.
                func resolved(_ path: String) -> String {
                    var path = URL(filePath: path).resolvingSymlinksInPath()
                        .path(percentEncoded: false)
                    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
                    return path
                }
                #expect(
                    resolved(headers["dir"] ?? "")
                        == resolved(directory.path(percentEncoded: false)))
            }
        }

        @Test func removesCredentialVariablesOnlyWhenAsked() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(
                    baseEnvironment: ["MY_TOKEN": "x", "PLAIN": "y", "PATH": "/usr/bin:/bin"])
                let command = #"printf '{"token": "%s", "plain": "%s"}' "${MY_TOKEN:-}" "$PLAIN""#
                let removed = try await runner.run(helper(command, in: directory, removes: true))
                #expect(removed == ["token": "", "plain": "y"])
                let kept = try await runner.run(helper(command, in: directory, removes: false))
                #expect(kept == ["token": "x", "plain": "y"])
            }
        }

        @Test func nonZeroExitReportsStderr() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
                await #expect(throws: HeadersHelperError.failed(status: 3, message: "boom")) {
                    try await runner.run(helper("echo boom >&2; exit 3", in: directory))
                }
            }
        }

        @Test func invalidOutputIsRejected() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
                for command in ["echo not-json", #"printf '{"a": 1}'"#] {
                    do {
                        _ = try await runner.run(helper(command, in: directory))
                        Issue.record("Expected invalidOutput for \(command)")
                    } catch let error as HeadersHelperError {
                        guard case .invalidOutput = error else {
                            Issue.record("Unexpected error \(error)")
                            continue
                        }
                    }
                }
            }
        }

        @Test func timeoutStopsTheHelper() async throws {
            try await withTempDirectory { directory in
                let runner = ShellHeadersHelperRunner(
                    timeout: .milliseconds(300), baseEnvironment: basePath)
                let start = ContinuousClock.now
                do {
                    _ = try await runner.run(helper("sleep 5", in: directory))
                    Issue.record("Expected a timeout")
                } catch let error as HeadersHelperError {
                    guard case .timedOut(let seconds) = error else {
                        Issue.record("Unexpected error \(error)")
                        return
                    }
                    #expect(seconds == 0)
                }
                #expect(ContinuousClock.now - start < .seconds(3))
            }
        }

        @Test func timeoutKillsPipelineChildren() async throws {
            try await withTempDirectory { directory in
                let pidFile = directory.appending(path: "pid").path(percentEncoded: false)
                let runner = ShellHeadersHelperRunner(
                    timeout: .milliseconds(300), baseEnvironment: basePath)
                let start = ContinuousClock.now
                do {
                    _ = try await runner.run(
                        helper(
                            "echo $$ > '\(pidFile)'; trap '' TERM; sleep 30 | cat", in: directory))
                    Issue.record("Expected a timeout")
                } catch let error as HeadersHelperError {
                    guard case .timedOut = error else {
                        Issue.record("Unexpected error \(error)")
                        return
                    }
                }
                #expect(ContinuousClock.now - start < .seconds(3))

                let text = try String(contentsOfFile: pidFile, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let pid = try #require(pid_t(text))
                // The shell is its own group leader, so its pid is the group id.
                var gone = false
                // Ignored TERM carries into the pipeline children, so only the SIGKILL
                // escalation after the grace period can end the group.
                for _ in 0..<60 {
                    if kill(-pid, 0) == -1, errno == ESRCH {
                        gone = true
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                if !gone { kill(-pid, SIGKILL) }
                #expect(gone, "processes in the helper's group were still running")
            }
        }

        @Test func cancellingRunKillsHelper() async throws {
            try await withTempDirectory { directory in
                let pidFile = directory.appending(path: "pid").path(percentEncoded: false)
                let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
                let helper = helper("echo $$ > '\(pidFile)'; sleep 30", in: directory)
                let task = Task { try await runner.run(helper) }
                var started = false
                for _ in 0..<100 {
                    if let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
                        text.hasSuffix("\n")
                    {
                        started = true
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(started, "helper never wrote its pid")
                let start = ContinuousClock.now
                task.cancel()
                do {
                    _ = try await task.value
                    Issue.record("Expected cancellation")
                } catch is CancellationError {
                } catch {
                    Issue.record("Unexpected error \(error)")
                }
                #expect(ContinuousClock.now - start < .seconds(3))

                let text = try String(contentsOfFile: pidFile, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let pid = try #require(pid_t(text))
                var gone = false
                for _ in 0..<60 {
                    if kill(-pid, 0) == -1, errno == ESRCH {
                        gone = true
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                if !gone { kill(-pid, SIGKILL) }
                #expect(gone, "processes in the helper's group were still running")
            }
        }

        @Test func missingWorkingDirectoryFailsToLaunch() async throws {
            let runner = ShellHeadersHelperRunner(baseEnvironment: basePath)
            let missing = HeadersHelper(
                command: "true",
                workingDirectory: "/nonexistent-\(UUID().uuidString)",
                environment: [:], removesCredentialVariables: false)
            do {
                _ = try await runner.run(missing)
                Issue.record("Expected launchFailed")
            } catch let error as HeadersHelperError {
                guard case .launchFailed = error else {
                    Issue.record("Unexpected error \(error)")
                    return
                }
            }
        }

        // MARK: - Pure helpers

        @Test func recognizesCredentialVariableNames() {
            for name in [
                "MY_TOKEN", "api_key", "Secret", "DB_PASSWORD", "AUTH_HEADER",
                "ANTHROPIC_CUSTOM_HEADERS",
            ] {
                #expect(ShellHeadersHelperRunner.isCredentialVariable(name), "\(name)")
            }
            for name in ["GIT_CONFIG_KEY_0", "PATH", "HOME", "LANG"] {
                #expect(!ShellHeadersHelperRunner.isCredentialVariable(name), "\(name)")
            }
        }

        @Test func environmentAppliesPathAndHelperVariables() {
            let helper = HeadersHelper(
                command: "x", workingDirectory: "/w",
                environment: ["EXTRA": "1", "PATH": "/custom"],
                removesCredentialVariables: false)
            let base = ["MY_TOKEN": "t", "PATH": "/old", "HOME": "/h"]
            let kept = ShellHeadersHelperRunner.environment(
                for: helper, base: base, homeDirectory: "/home")
            #expect(kept["MY_TOKEN"] == "t")
            #expect(kept["EXTRA"] == "1")
            #expect(kept["PATH"] == "/custom")

            var plain = helper
            plain.environment = ["EXTRA": "1"]
            #expect(
                ShellHeadersHelperRunner.environment(for: plain, base: base, homeDirectory: "/home")[
                    "PATH"] == ProcessSearchPath.value(homeDirectory: "/home"))

            var removing = helper
            removing.removesCredentialVariables = true
            let dropped = ShellHeadersHelperRunner.environment(
                for: removing, base: base, homeDirectory: "/home")
            #expect(dropped["MY_TOKEN"] == nil)
            #expect(dropped["HOME"] == "/h")
        }

        @Test func errorDescriptions() {
            #expect(
                HeadersHelperError.timedOut(seconds: 10).errorDescription
                    == "headersHelper didn't finish within 10 seconds")
            #expect(
                HeadersHelperError.timedOut(seconds: 0).errorDescription
                    == "headersHelper didn't finish within the time limit")
            #expect(
                HeadersHelperError.failed(status: 3, message: "").errorDescription
                    == "headersHelper exited with status 3")
            #expect(
                HeadersHelperError.failed(status: 3, message: "boom").errorDescription
                    == "headersHelper exited with status 3: boom")
        }
    }
#endif
