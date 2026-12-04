import ArgumentParser
import Foundation
import KCodeCore

/// Entry point. KCode speaks the new `kcode` API plus the compatibility
/// APIs of the tools it replaces: `xcodebuild`, `xcrun` and
/// `xcode-select` each take over when the program runs under that name
/// (a shim or renamed binary on PATH — how tools get KCode unmodified)
/// or when the matching first argument (`--xcodebuild`, `--xcrun`,
/// `--xcode-select`) is passed.
@main
enum Main {
  static func main() async {
    var arguments = Array(ProcessInfo.processInfo.arguments.dropFirst())
    if SwiftCompilerProxy.isActive() {
      let status = SwiftCompilerProxy.main(arguments)
      Foundation.exit(status)
    }
    let invokedAs = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]).lastPathComponent
    let compat: [(name: String, flag: String)] = [
      ("xcodebuild", "--xcodebuild"),
      ("xcrun", "--xcrun"),
      ("xcode-select", "--xcode-select"),
    ]
    for mode in compat where invokedAs == mode.name || arguments.first == mode.flag {
      if arguments.first == mode.flag {
        arguments.removeFirst()
      }
      let status: Int32
      switch mode.name {
      case "xcodebuild": status = await XcodebuildCompat.main(arguments)
      case "xcrun": status = await XcrunCompat.main(arguments)
      default: status = await XcodeSelectCompat.main(arguments)
      }
      Foundation.exit(status)
    }
    await KCode.main()
  }
}
