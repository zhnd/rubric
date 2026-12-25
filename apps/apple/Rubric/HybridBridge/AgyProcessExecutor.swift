import Darwin
import Foundation
import OSLog

struct LocalAgyConfig: Sendable, Equatable {
    let binaryPath: String
    let model: String?
    let effort: String?
    let useNoServer: Bool

    init(
        binaryPath: String = "/opt/homebrew/bin/agy",
        model: String? = nil,
        effort: String? = nil,
        useNoServer: Bool = false
    ) {
        self.binaryPath = binaryPath
        self.model = model
        self.effort = effort
        self.useNoServer = useNoServer
    }
}

enum LocalAgyError: LocalizedError, Sendable, Equatable {
    case binaryNotFound(String)
    case launchFailed(String)
    case invalidRequest(String)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "Local agy CLI was not found or is not executable at \(path). Please configure the path in Settings."
        case .launchFailed(let message):
            return "Failed to start agy CLI: \(message)"
        case .invalidRequest(let message):
            return "Invalid A2A request: \(message)"
        case .processFailed(let message):
            return message
        }
    }
}

enum AgyProcessOutput: Sendable {
    case stdout(Data)
    case stderr(Data)
    case terminated(Int32)
}

protocol AgyProcessSession: Sendable {
    var stream: AsyncStream<AgyProcessOutput> { get }
    func cancel() async
}

protocol AgyProcessExecuting: Sendable {
    func start(arguments: [String], config: LocalAgyConfig) throws -> any AgyProcessSession
}

struct ActivePDFDocumentContext: Sendable, Equatable {
    let documentId: String
    let title: String
    let filePath: String?
    let pageCount: Int
    var currentPage: Int
    let outlineSummary: String

    var parentDirectoryPath: String? {
        guard let filePath, !filePath.isEmpty else { return nil }
        return URL(fileURLWithPath: filePath).deletingLastPathComponent().path
    }
}

final class FoundationAgyProcessSession: AgyProcessSession, @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "FoundationAgyProcessSession")

    private let process: Process
    private let stateLock = NSLock()
    private var didCancel = false
    let stream: AsyncStream<AgyProcessOutput>

    init(process: Process, stdoutPipe: Pipe, stderrPipe: Pipe) {
        self.process = process

        var capturedContinuation: AsyncStream<AgyProcessOutput>.Continuation?
        self.stream = AsyncStream<AgyProcessOutput> { continuation in
            capturedContinuation = continuation
        }

        guard let continuation = capturedContinuation else { return }

        final class CompletionTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var stdoutClosed = false
            private var stderrClosed = false
            private var terminatedStatus: Int32?
            private var finished = false
            private let continuation: AsyncStream<AgyProcessOutput>.Continuation
            private let stdoutHandle: FileHandle
            private let stderrHandle: FileHandle

            init(
                continuation: AsyncStream<AgyProcessOutput>.Continuation,
                stdoutHandle: FileHandle,
                stderrHandle: FileHandle
            ) {
                self.continuation = continuation
                self.stdoutHandle = stdoutHandle
                self.stderrHandle = stderrHandle
            }

            func markStdoutClosed() {
                lock.lock()
                stdoutClosed = true
                checkFinishLocked()
                lock.unlock()
            }

            func markStderrClosed() {
                lock.lock()
                stderrClosed = true
                checkFinishLocked()
                lock.unlock()
            }

            func markTerminated(_ status: Int32) {
                let shouldScheduleDrain: Bool = lock.withLock {
                    terminatedStatus = status
                    checkFinishLocked()
                    return !finished
                }
                // Guard against detached grandchild daemons (e.g. shared agy server) holding pipe FDs open after agy exits.
                if shouldScheduleDrain {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(200)) { [self] in
                        self.forceFinishAfterDrain()
                    }
                }
            }

            private func forceFinishAfterDrain() {
                let shouldDrain: Int32? = lock.withLock {
                    guard !finished, let status = terminatedStatus else { return nil }
                    finished = true
                    return status
                }
                guard let status = shouldDrain else { return }
                stdoutHandle.readabilityHandler = nil
                stderrHandle.readabilityHandler = nil
                continuation.yield(.terminated(status))
                continuation.finish()
            }

            private func checkFinishLocked() {
                guard !finished, stdoutClosed, stderrClosed, let status = terminatedStatus else {
                    return
                }
                finished = true
                continuation.yield(.terminated(status))
                continuation.finish()
            }
        }

        let tracker = CompletionTracker(
            continuation: continuation,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            stderrHandle: stderrPipe.fileHandleForReading
        )

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                tracker.markStdoutClosed()
            } else {
                continuation.yield(.stdout(data))
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                tracker.markStderrClosed()
            } else {
                continuation.yield(.stderr(data))
            }
        }

        process.terminationHandler = { proc in
            tracker.markTerminated(proc.terminationStatus)
        }
    }

    private func claimCancellation() -> Bool {
        stateLock.withLock {
            if didCancel { return false }
            didCancel = true
            return true
        }
    }

    func cancel() async {
        guard claimCancellation(), process.isRunning else { return }
        let pid = process.processIdentifier
        if pid > 0 {
            Self.logger.info("Sending SIGINT to agy process pid=\(pid)")
            Darwin.kill(pid, SIGINT)
        } else {
            process.interrupt()
        }

        do {
            try await Task.sleep(for: .milliseconds(1200))
        } catch {
            // Task cancellation while escalating to SIGTERM should still ensure child cleanup.
        }

        if process.isRunning {
            Self.logger.warning("Escalating to SIGTERM for agy process pid=\(pid)")
            process.terminate()
        }
    }
}

struct FoundationAgyProcessExecutor: AgyProcessExecuting {
    func start(arguments: [String], config: LocalAgyConfig) throws -> any AgyProcessSession {
        guard FileManager.default.isExecutableFile(atPath: config.binaryPath) else {
            throw LocalAgyError.binaryNotFound(config.binaryPath)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: config.binaryPath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        // Ensure GUI-launched macOS apps include Homebrew/standard paths and run from a valid directory.
        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let requiredPaths = ["/opt/homebrew/bin", "/usr/local/bin"]
        let missingPaths = requiredPaths.filter { !existingPath.split(separator: ":").contains(Substring($0)) }
        if !missingPaths.isEmpty {
            env["PATH"] = (missingPaths + [existingPath]).joined(separator: ":")
        }
        process.environment = env

        if let addDirArg = arguments.first(where: { $0.hasPrefix("--add-dir=") }) {
            let dirPath = String(addDirArg.dropFirst("--add-dir=".count))
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dirPath, isDirectory: &isDir), isDir.boolValue {
                process.currentDirectoryURL = URL(fileURLWithPath: dirPath, isDirectory: true)
            }
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let session = FoundationAgyProcessSession(
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe
        )

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw LocalAgyError.launchFailed(error.localizedDescription)
        }

        return session
    }
}
