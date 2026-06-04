import Darwin
import Foundation

struct TerminalCommandResult {
    let exitCode: Int32
    let timedOut: Bool
    let stdout: String
    let stderr: String
    let stdoutTruncated: Bool
    let stderrTruncated: Bool
}

final class TerminalCommandService: @unchecked Sendable {
    private let maxOutputBytes = 64 * 1024
    private let processLock = NSLock()
    private var runningProcesses: [Process] = []

    func run(command: String, workingDirectory: String, timeoutSeconds: Double) async throws -> TerminalCommandResult {
        let maxOutputBytes = maxOutputBytes
        let timeoutSeconds = max(1, timeoutSeconds)

        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        let result = try self.runBlocking(
                            command: command,
                            workingDirectory: workingDirectory,
                            timeoutSeconds: timeoutSeconds,
                            maxOutputBytes: maxOutputBytes
                        )
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.cancelAll()
        }

        try Task.checkCancellation()
        return result
    }

    func cancelAll() {
        let processes = withLockedProcesses { $0 }
        for process in processes where process.isRunning {
            process.terminate()
            usleep(100_000)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    private func runBlocking(
        command: String,
        workingDirectory: String,
        timeoutSeconds: Double,
        maxOutputBytes: Int
    ) throws -> TerminalCommandResult {
        let fileManager = FileManager.default
        let tempDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("LocalScreenAgentTerminal-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: tempDirectory)
        }

        let stdoutURL = tempDirectory.appendingPathComponent("stdout.txt")
        let stderrURL = tempDirectory.appendingPathComponent("stderr.txt")
        fileManager.createFile(atPath: stdoutURL.path, contents: nil)
        fileManager.createFile(atPath: stderrURL.path, contents: nil)

        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        do {
            try process.run()
        } catch {
            throw AgentError.toolExecution("Failed to start terminal command: \(error.localizedDescription)")
        }
        register(process)
        defer {
            unregister(process)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var timedOut = false
        while process.isRunning {
            if Date() >= deadline {
                timedOut = true
                process.terminate()

                let killDeadline = Date().addingTimeInterval(1)
                while process.isRunning && Date() < killDeadline {
                    usleep(50_000)
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
                break
            }
            usleep(50_000)
        }

        process.waitUntilExit()
        try? stdoutHandle.close()
        try? stderrHandle.close()

        let stdout = try Self.readText(at: stdoutURL, maxBytes: maxOutputBytes)
        let stderr = try Self.readText(at: stderrURL, maxBytes: maxOutputBytes)

        return TerminalCommandResult(
            exitCode: process.terminationStatus,
            timedOut: timedOut,
            stdout: stdout.text,
            stderr: stderr.text,
            stdoutTruncated: stdout.truncated,
            stderrTruncated: stderr.truncated
        )
    }

    private func register(_ process: Process) {
        processLock.lock()
        runningProcesses.append(process)
        processLock.unlock()
    }

    private func unregister(_ process: Process) {
        processLock.lock()
        runningProcesses.removeAll { $0 === process }
        processLock.unlock()
    }

    private func withLockedProcesses<T>(_ body: ([Process]) -> T) -> T {
        processLock.lock()
        let processes = runningProcesses
        processLock.unlock()
        return body(processes)
    }

    private static func readText(at url: URL, maxBytes: Int) throws -> (text: String, truncated: Bool) {
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        let fileSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            try? handle.close()
        }

        let data = try handle.read(upToCount: maxBytes) ?? Data()
        return (
            text: String(decoding: data, as: UTF8.self),
            truncated: fileSize > maxBytes
        )
    }
}
