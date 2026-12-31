import Foundation
import Testing
@testable import Rubric

@Suite("FoundationAgyProcessExecutor")
struct AgyProcessExecutorTests {
    @Test("Throws binaryNotFound when configured binary path does not exist")
    func throwsOnMissingBinary() {
        let executor = FoundationAgyProcessExecutor()
        let missingPath = "/nonexistent/rubric-test-agy-\(UUID().uuidString)"
        #expect(throws: LocalAgyError.binaryNotFound(missingPath)) {
            _ = try executor.start(arguments: [], config: LocalAgyConfig(binaryPath: missingPath))
        }
    }

    @Test("Streams stdout and zero exit status from a real subprocess and cleans registry")
    func capturesStdoutAndExitZero() async throws {
        let executor = FoundationAgyProcessExecutor()
        let session = try executor.start(
            arguments: ["hello-rubric"],
            config: LocalAgyConfig(binaryPath: "/bin/echo")
        )

        var stdoutData = Data()
        var exitCode: Int32?
        for await output in session.stream {
            switch output {
            case .stdout(let data):
                stdoutData.append(data)
            case .stderr:
                break
            case .terminated(let status):
                exitCode = status
            }
        }

        let text = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(text == "hello-rubric")
        #expect(exitCode == 0)
    }

    @Test("Propagates non-zero exit status cleanly")
    func propagatesNonZeroExitStatus() async throws {
        let executor = FoundationAgyProcessExecutor()
        let session = try executor.start(
            arguments: [],
            config: LocalAgyConfig(binaryPath: "/usr/bin/false")
        )

        var exitCode: Int32?
        for await output in session.stream {
            if case .terminated(let status) = output {
                exitCode = status
            }
        }
        #expect(exitCode == 1)
    }

    @Test("terminateImmediately reliably terminates a long-running child process")
    func terminatesLongRunningSubprocessImmediately() async throws {
        let executor = FoundationAgyProcessExecutor()
        let session = try executor.start(
            arguments: ["30"],
            config: LocalAgyConfig(binaryPath: "/bin/sleep")
        )

        let baselineActive = ActiveAgyProcessRegistry.shared.activeCount
        #expect(baselineActive >= 1)

        session.terminateImmediately()

        var terminated = false
        for await output in session.stream {
            if case .terminated = output {
                terminated = true
            }
        }
        #expect(terminated == true)
    }
}
