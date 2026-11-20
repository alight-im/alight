import ArgumentParser
import Foundation
import KCodeCore

/// `kcode new <name>`: scaffolds a package — `swift package init` for
/// `executable` and `library`; `app` adds the `Info.klist` a
/// `kcode bundle` needs.
struct New: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "new",
    abstract: "Create a new package (executable, library or app)."
  )

  @Argument(help: "The package's name (and directory, without --dir).")
  var name: String

  @Option(help: "executable, library or app (default: executable).")
  var type: String = "executable"

  @Option(help: "Where to create it (default: ./<name>).")
  var dir: String?

  func run() async throws {
    let kind = try packageType(type)
    let directory = URL(fileURLWithPath: dir ?? name)
    let driver = SwiftPMDriver()
    let request = BuildRequest(package: directory)
    // `init` runs inside the target directory; --package-path names the
    // manifest, not the destination.
    let command = Command(
      executable: try driver.swiftExecutable(for: request),
      arguments: ["package", "init", "--type", kind, "--name", name],
      directory: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let status = try await ProcessRunner.run(command) { print($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
    if type == "app" {
      try writeAppFiles(in: directory, name: name)
    }
    print("Created \(type) package \(name) at \(directory.path)")
  }

  /// `swift package init`'s `--type` spelling for our `--type`.
  func packageType(_ type: String) throws -> String {
    switch type {
    case "executable", "library": return type
    case "app": return "executable"
    default:
      throw KCodeError.invalidArgument(
        "unknown package type `\(type)`; expected executable, library or app"
      )
    }
  }

  /// The files `app` adds on top of an executable package: `Info.klist`
  /// for `kcode bundle` and a `Resources` directory.
  func writeAppFiles(in directory: URL, name: String) throws {
    let info = """
      <?xml version="1.0" encoding="UTF-8"?>
      <klist version="1">
      <dict>
          <string key="BundleIdentifier">app.\(name)</string>
          <string key="DisplayName">\(name)</string>
          <string key="Version">1.0</string>
          <number key="BuildNumber">1</number>
          <string key="Executable">\(name)</string>
          <string key="PackageType">APPL</string>
      </dict>
      </klist>
      """
    try Data(info.utf8).write(to: directory.appending(path: "Info.klist"))
    try FileManager.default.createDirectory(
      at: directory.appending(path: "Resources", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
  }
}
