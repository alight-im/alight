import Foundation

/// Runs external programs with structured concurrency: output arrives as
/// lines of the child's combined standard output and error, and waiting
/// never blocks a thread.
public enum ProcessRunner {
  /// Runs `command` to completion, passing each line of its combined
  /// standard output and error to `onLine`, and returns its exit status.
  ///
  /// With `inheritsTerminal` the program uses the caller's terminal and
  /// `onLine` is never called.
  @discardableResult
  public static func run(_ command: Command, onLine: (String) -> Void = { _ in }) async throws -> Int32 {
    let process = try makeProcess(command)
    do {
      if command.inheritsTerminal {
        try process.run()
      } else {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // The child holds its own copy; closing ours lets reading end at
        // EOF.
        try pipe.fileHandleForWriting.close()
        for try await line in pipe.fileHandleForReading.bytes.lines {
          onLine(line)
        }
      }
      while process.isRunning {
        try await Task.sleep(for: .milliseconds(25))
      }
    } catch is CancellationError {
      if process.isRunning { process.terminate() }
      throw CancellationError()
    } catch {
      if process.isRunning { process.terminate() }
      throw error
    }
    return process.terminationStatus
  }

  /// Runs `command` and returns its output lines; throws
  /// `KCodeError.commandFailed` when it exits nonzero.
  public static func output(of command: Command) async throws -> [String] {
    var lines: [String] = []
    let status = try await run(command) { lines.append($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
    return lines
  }

  static func makeProcess(_ command: Command) throws -> Process {
    let process = Process()
    if command.executable.contains("/") || command.executable.contains("\\") {
      process.executableURL = URL(fileURLWithPath: command.executable)
      process.arguments = command.arguments
    } else {
      guard let executable = ExecutableLocator.find(command.executable) else {
        throw KCodeError.programMissing(
          name: command.executable,
          hint: "Add it to PATH or set its override environment variable."
        )
      }
      process.executableURL = URL(fileURLWithPath: executable)
      process.arguments = command.arguments
    }
    if let directory = command.directory {
      process.currentDirectoryURL = directory
    }
    if !command.environment.isEmpty || !command.environmentRemovals.isEmpty {
      var environment = ProcessInfo.processInfo.environment
      for name in command.environmentRemovals {
        environment.removeValue(forKey: name)
      }
      environment.merge(command.environment) { _, new in new }
      process.environment = environment
    }
    return process
  }
}
