import ArgumentParser
import Foundation
import KCodeCore

/// `kcode sdk`: the SDKs KCode compiles against — the ones a toolchain
/// carries in `usr/lib/kios/SDKs`, the ones bundled with KCode, and the
/// ones installed side by side in the SDKs directory.
struct SDKs: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "sdk",
    abstract: "List, locate and install SDKs.",
    subcommands: [SDKList.self, SDKPath.self, SDKInstall.self],
    defaultSubcommand: SDKList.self
  )
}

/// `kcode sdk list`: every SDK KCode sees, toolchain-carried first.
struct SDKList: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "list",
    abstract: "List the SDKs a build can use."
  )

  @Option(help: "Toolchain whose carried SDKs to include (default: the resolved one).")
  var toolchain: String?

  @Flag(help: "Print the list as JSON.")
  var json = false

  func run() throws {
    let driver = SwiftPMDriver()
    var request = BuildRequest(package: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    request.toolchain = toolchain
    let sdks = driver.sdkStore.all(in: try driver.toolchain(for: request))
    if json {
      try JSON.write(sdks.map { [
        "name": $0.name,
        "displayName": $0.displayName,
        "version": $0.version as Any,
        "platform": $0.platformName as Any,
        "path": $0.url.path,
        "origin": $0.origin.rawValue,
      ] as [String: Any] }, to: Console { print($0) })
      return
    }
    if sdks.isEmpty {
      print("No SDKs. Builds use the toolchain's default sysroot.")
      print("SDKs directory: \(driver.sdkStore.directory.path)")
      return
    }
    for sdk in sdks {
      let version = sdk.version.map { " \($0)" } ?? ""
      print("  \(sdk.name)\(version)\t\(sdk.url.path) (\(sdk.origin.rawValue))")
    }
  }
}

/// `kcode sdk path <id>`: the directory of the named SDK, for scripts.
struct SDKPath: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "path",
    abstract: "Print where an SDK lives."
  )

  @Argument(help: "An SDK name from `kcode sdk list`.")
  var id: String

  func run() throws {
    let driver = SwiftPMDriver()
    let toolchain = try driver.toolchain()
    guard let sdk = driver.sdkStore.find(id, in: toolchain) else {
      throw KCodeError.invalidArgument("unknown SDK `\(id)`")
    }
    print(sdk.url.path)
  }
}

/// `kcode sdk install <path>`: copies an SDK into the SDKs directory.
struct SDKInstall: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "install",
    abstract: "Install an SDK into the SDKs directory."
  )

  @Argument(help: "Path to a .sdk directory.")
  var path: String

  func run() throws {
    let sdk = try SDKStore().install(from: URL(fileURLWithPath: path))
    print("Installed \(sdk.name) to \(sdk.url.path)")
  }
}
