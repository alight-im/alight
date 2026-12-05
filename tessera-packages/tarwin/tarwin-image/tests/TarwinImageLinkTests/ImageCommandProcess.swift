import Foundation

struct CLIProcessResult: Equatable {
  var exitStatus: Int32
  var stdout: String
  var stderr: String
}

struct CLIProcessFailure: Error, Equatable {
  var detail: String
}

/// Locate a command-line product in the build directory holding the test
/// products. The resource bundle is the reliable anchor because macOS test
/// runners need not be the bundle containing these tests; SwiftPM nests macOS
/// bundles below that directory and uses the directory directly on Linux and
/// Windows, so a fixed number of ascents would be host-layout-dependent.
func cliExecutableURL(_ tool: String) throws -> URL {
  #if os(Windows)
    let fileName = tool + ".exe"
  #else
    let fileName = tool
  #endif
  var starts: [URL] = [Bundle.module.bundleURL]
  if let resourceDirectory = Bundle.module.resourceURL {
    starts.append(resourceDirectory)
  }
  if let testProcess = CommandLine.arguments.first {
    starts.append(URL(fileURLWithPath: testProcess))
  }
  if let bundleExecutable = Bundle.main.executableURL {
    starts.append(bundleExecutable)
  }
  starts.append(Bundle.main.bundleURL)
  for start in starts {
    var directory = start.deletingLastPathComponent()
    for _ in 0..<16 {
      let candidate = directory.appendingPathComponent(fileName)
      if FileManager.default.fileExists(atPath: candidate.path) {
        return candidate
      }
      let parent = directory.deletingLastPathComponent()
      if parent == directory { break }
      directory = parent
    }
  }
  throw CLIProcessFailure(detail: "\(fileName) is not beside the test build products")
}

/// Run one image command exactly as release automation runs it. These tools'
/// reports are much smaller than a pipe buffer, so reading after process exit
/// cannot deadlock; the timeout still terminates a regression that never
/// exits rather than hanging the suite.
func runImageToolProcess(
  _ tool: String, arguments: [String]
) throws -> CLIProcessResult {
  let process = Process()
  process.executableURL = try cliExecutableURL(tool)
  process.arguments = arguments
  let stdoutPipe = Pipe()
  let stderrPipe = Pipe()
  process.standardOutput = stdoutPipe
  process.standardError = stderrPipe
  try process.run()
  let deadline = Date(timeIntervalSinceNow: 20)
  while process.isRunning {
    if Date() >= deadline {
      process.terminate()
      process.waitUntilExit()
      throw CLIProcessFailure(detail: "\(tool) timed out")
    }
    Thread.sleep(forTimeInterval: 0.005)
  }
  process.waitUntilExit()
  let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
  let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
  return CLIProcessResult(
    exitStatus: process.terminationStatus,
    stdout: String(decoding: stdoutData, as: UTF8.self),
    stderr: String(decoding: stderrData, as: UTF8.self))
}

func runImageToolSuccessfully(
  _ tool: String, arguments: [String]
) throws -> CLIProcessResult {
  let result = try runImageToolProcess(tool, arguments: arguments)
  guard result.exitStatus == 0 else {
    throw CLIProcessFailure(
      detail: "\(tool) exited \(result.exitStatus): \(result.stderr)\(result.stdout)")
  }
  return result
}

func readCLIFile(_ path: String) throws -> [UInt8] {
  [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
}
