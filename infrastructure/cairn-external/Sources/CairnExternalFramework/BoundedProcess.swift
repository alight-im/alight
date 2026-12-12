//! System processes the mount lifecycle runs, with a hard upper bound on
//! the caller's wait.
//!
//! A `mount` or `umount` can itself enter the kernel wait the file system
//! is supposed to avoid. Killing such a process does not necessarily make
//! it exit: the signal stays pending while the kernel operation does. The
//! caller therefore never waits for process death as its only timeout —
//! after the bound the child is killed, after a short grace the caller
//! hears an error whether the child ever reaps or not.

import Dispatch
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// What a bounded subprocess produced.
struct BoundedProcessResult: Sendable {
  var status: Int32
  var stdout: Data
  var stderr: Data
}

/// One side of a subprocess's output: a temporary file, never a pipe whose
/// capacity can deadlock the child before anyone reads the other end.
private func temporaryOutputFile(_ name: String) throws -> (url: URL, handle: FileHandle) {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-process-\(UUID().uuidString)-\(name)")
  guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
    throw ClientError("create \(url.path(percentEncoded: false))")
  }
  do {
    return (url, try FileHandle(forWritingTo: url))
  } catch {
    try? FileManager.default.removeItem(at: url)
    throw ClientError("open \(url.path(percentEncoded: false))", underlying: error)
  }
}

private func outputContents(_ file: URL) -> Data {
  (try? Data(contentsOf: file)) ?? Data()
}

/// The useful failure a subprocess left: its error output, or at least its
/// status when a signal or a quiet failure left none.
func boundedProcessFailure(_ result: BoundedProcessResult) -> ClientError {
  let stderr = String(decoding: result.stderr, as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  return ClientError(stderr.isEmpty ? "exited with status \(result.status)" : stderr)
}

/// Whether the child is known reaped. The killer checks this before
/// signalling: a reused process id can belong to unrelated work, so a
/// timeout whose child already exited must not act on the id alone.
private final class ProcessExitState: @unchecked Sendable {
  private let lock = NSLock()
  private var exited = false

  func markExited() {
    lock.lock()
    exited = true
    lock.unlock()
  }

  var hasExited: Bool {
    lock.lock()
    defer { lock.unlock() }
    return exited
  }
}

/// Runs `executable` and returns its exit status and output. At `limit`
/// the process is killed; if it still has not exited after
/// `terminationGrace`, the caller gets `ETIMEDOUT` rather than waiting on
/// an unkillable child forever.
///
/// The output files are unlinked when this returns. On Unix a child that
/// survives the timeout keeps its own descriptors to them, so it cannot
/// fill a pipe or spam the daemon's real output while it remains stuck.
func runBoundedProcess(
  _ executable: String, _ arguments: [String],
  limit: Duration = .seconds(30), terminationGrace: Duration = .seconds(5)
) async throws -> BoundedProcessResult {
  let command = "\(executable) \(arguments.joined(separator: " "))"
  let stdoutFile = try temporaryOutputFile("stdout")
  let stderrFile: (url: URL, handle: FileHandle)
  do {
    stderrFile = try temporaryOutputFile("stderr")
  } catch {
    try? stdoutFile.handle.close()
    try? FileManager.default.removeItem(at: stdoutFile.url)
    throw error
  }
  defer {
    try? FileManager.default.removeItem(at: stdoutFile.url)
    try? FileManager.default.removeItem(at: stderrFile.url)
  }

  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  process.standardOutput = stdoutFile.handle
  process.standardError = stderrFile.handle
  let (exits, exited) = AsyncStream.makeStream(of: Int32.self)
  let exitState = ProcessExitState()
  process.terminationHandler = { finished in
    exitState.markExited()
    exited.yield(finished.terminationStatus)
    exited.finish()
  }
  do {
    try process.run()
  } catch {
    try? stdoutFile.handle.close()
    try? stderrFile.handle.close()
    throw ClientError("run \(command)", underlying: error)
  }
  // The child inherited its own copies in `run`; the parent's copies must
  // not keep them open or make the output look unfinished.
  try? stdoutFile.handle.close()
  try? stderrFile.handle.close()

  let killer = DispatchWorkItem {
    guard !exitState.hasExited, process.isRunning else { return }
    #if os(Windows)
      process.terminate()
    #else
      kill(process.processIdentifier, SIGKILL)
    #endif
  }
  DispatchQueue.global(qos: .userInitiated).asyncAfter(
    deadline: dispatchDeadline(after: limit), execute: killer)
  defer { killer.cancel() }

  let timeout = FileSystemFailure(
    ETIMEDOUT, "\(command) did not exit after being killed at its time bound")
  let status: Int32
  do {
    status = try await withinBoundedWait(limit + terminationGrace, timeout: timeout) {
      for await exitStatus in exits {
        return exitStatus
      }
      throw ClientError("\(command) ended without an exit status")
    }
  } catch let failure as FileSystemFailure where failure.code == ETIMEDOUT {
    throw ClientError(failure.message)
  }

  return BoundedProcessResult(
    status: status,
    stdout: outputContents(stdoutFile.url),
    stderr: outputContents(stderrFile.url))
}
