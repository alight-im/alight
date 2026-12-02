import Foundation

/// Runs an `xcode-select` invocation: print or change the toolchain KCode
/// builds with. `-p`/`--print-path` answers where the resolved toolchain
/// lives (the developer-directory equivalent), `-s`/`--switch` selects
/// one, `--reset` clears the selection.
public enum XcodeSelectCompat {
  /// Runs `arguments` (xcode-select argv minus the program name) and
  /// returns the exit status to propagate.
  public static func main(
    _ arguments: [String],
    driver: SwiftPMDriver = SwiftPMDriver(),
    stdout: Console = Console { line in print(line) }
  ) async -> Int32 {
    let console = driver.console
    let store = driver.store
    do {
      guard let first = arguments.first else {
        console("xcode-select: usage: xcode-select [-p|--print-path] [-s|--switch <path>] [--reset] [-v|--version]")
        return 2
      }
      switch first {
      case "-p", "--print-path":
        guard let toolchain = try driver.toolchain() else {
          throw KCodeError.programMissing(
            name: "toolchain",
            hint: "none is selected, bundled or installed; `kcode toolchain list` shows them"
          )
        }
        stdout(toolchain.url.path)
        return 0
      case "-s", "--switch":
        guard arguments.count > 1 else {
          throw KCodeError.invalidArgument("xcode-select: --switch needs a toolchain path or name")
        }
        try store.select(arguments[1])
        return 0
      case "--reset":
        try FileManager.default.removeItem(
          at: store.directory.appending(path: ToolchainStore.selectionFile))
        return 0
      case "-v", "--version":
        stdout("xcode-select version KCode \(KCodeVersion.current).")
        return 0
      case "--install":
        console("xcode-select: KCode installs toolchains with `kcode toolchain install <path>`")
        return 1
      case "-h", "--help":
        stdout("usage: xcode-select [-p|--print-path] [-s|--switch <path>] [--reset] [-v|--version]")
        return 0
      default:
        throw KCodeError.invalidArgument("xcode-select: unknown option `\(first)`")
      }
    } catch let error as KCodeError {
      console("xcode-select: error: \(error)")
      return 1
    } catch {
      console("xcode-select: error: \(error)")
      return 1
    }
  }
}
