import Foundation

/// Runs an `xcrun` invocation: find or run developer tools, resolving
/// them inside KCode's toolchains before `PATH` — the other half of the
/// drop-in story, for tools that probe `xcrun swift`, `xcrun --find`,
/// and `xcrun --sdk` before calling `xcodebuild`.
public enum XcrunCompat {
  /// Runs `arguments` (xcrun argv minus the program name) and returns the
  /// exit status to propagate.
  public static func main(
    _ arguments: [String],
    driver: SwiftPMDriver = SwiftPMDriver(),
    stdout: Console = Console { line in print(line) }
  ) async -> Int32 {
    let console = driver.console
    do {
      let parsed = try parse(arguments)
      switch parsed.mode {
      case .version:
        stdout("xcrun version 70 (KCode \(KCodeVersion.current)).")
        return 0
      case .find:
        guard let tool = parsed.tool else {
          throw KCodeError.invalidArgument("xcrun: --find needs a tool name")
        }
        stdout(try find(tool, parsed: parsed, driver: driver))
        return 0
      case .run:
        guard let tool = parsed.tool else {
          throw KCodeError.invalidArgument(
            "xcrun: no tool given (usage: xcrun [-n] [-f] [--sdk <s>] [--toolchain <t>] <tool> [args])"
          )
        }
        let command = Command(
          executable: try find(tool, parsed: parsed, driver: driver),
          arguments: parsed.toolArguments, inheritsTerminal: !parsed.dryRun)
        if parsed.dryRun {
          stdout(command.display)
          return 0
        }
        return try await ProcessRunner.run(command)
      }
    } catch let error as KCodeError {
      console("xcrun: error: \(error)")
      return 1
    } catch {
      console("xcrun: error: \(error)")
      return 1
    }
  }

  /// The parsed shape of an `xcrun` invocation.
  struct Parsed {
    /// What the invocation asks for.
    enum Mode { case run, find, version }
    /// Run, `--find` or `--version`.
    var mode: Mode = .run
    /// `-n`/`--dry-run`: print the command instead of running it.
    var dryRun = false
    /// `--sdk`: recorded (SDKs carry modules, not tools).
    var sdk: String?
    /// `--toolchain`: which toolchain resolves the tool.
    var toolchain: String?
    /// The tool to find or run.
    var tool: String?
    /// Arguments passed to the tool.
    var toolArguments: [String] = []
  }

  /// Parses `xcrun`'s arguments.
  static func parse(_ arguments: [String]) throws -> Parsed {
    var parsed = Parsed()
    var index = arguments.startIndex
    while index < arguments.endIndex {
      let argument = arguments[index]
      switch argument {
      case "-f", "--find": parsed.mode = .find
      case "-n", "--dry-run": parsed.dryRun = true
      case "-l", "--log": break
      case "-v", "--version": parsed.mode = .version
      case "-h", "--help": parsed.mode = .version
      case "--sdk", "-sdk", "--toolchain", "-toolchain":
        index += 1
        guard index < arguments.endIndex else {
          throw KCodeError.invalidArgument("xcrun: `\(argument)` needs a value")
        }
        if argument.contains("sdk") {
          parsed.sdk = arguments[index]
        } else {
          parsed.toolchain = arguments[index]
        }
      case "-r": break
      case let unknown where unknown.hasPrefix("-"):
        throw KCodeError.unsupportedOption("xcrun \(unknown)")
      default:
        parsed.tool = argument
        parsed.toolArguments = Array(arguments[(index + 1)...])
        return parsed
      }
      index += 1
    }
    return parsed
  }

  /// The path `xcrun` would run `tool` from: inside the resolved
  /// toolchain's `usr/bin` first, then `PATH`.
  static func find(_ tool: String, parsed: Parsed, driver: SwiftPMDriver) throws -> String {
    var request = BuildRequest(package: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    request.toolchain = parsed.toolchain
    if let toolchain = try driver.toolchain(for: request) {
      let inside = toolchain.usr.appending(path: "bin/\(tool)").path
      if FileManager.default.isExecutableFile(atPath: inside) {
        return inside
      }
    }
    guard let found = ExecutableLocator.find(tool) else {
      throw KCodeError.programMissing(
        name: tool,
        hint: "it is not in the resolved toolchain's usr/bin or on PATH"
      )
    }
    return found
  }
}
