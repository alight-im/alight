import ArgumentParser
import Foundation
import KCodeCore

/// `kcode toolchain`: manages the Swift toolchains KCode owns — the ones
/// bundled with each release and the ones installed side by side in the
/// toolchains directory. The xcode-select analogue.
struct Toolchains: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "toolchain",
    abstract: "List, select and install Swift toolchains.",
    subcommands: [ToolchainList.self, ToolchainUse.self, ToolchainPath.self, ToolchainInstall.self],
    defaultSubcommand: ToolchainList.self
  )
}

/// `kcode toolchain list`: every toolchain KCode sees, bundled first.
struct ToolchainList: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "list",
    abstract: "List installed toolchains."
  )

  @Flag(help: "Print the list as JSON.")
  var json = false

  func run() throws {
    let store = ToolchainStore()
    let toolchains = store.toolchains()
    if json {
      try JSON.write(toolchains.map { [
        "name": $0.name,
        "identifier": $0.identifier,
        "path": $0.url.path,
        "origin": $0.origin.rawValue,
        "swift": $0.swift,
      ] as [String: Any] }, to: Console { print($0) })
      return
    }
    if toolchains.isEmpty {
      print("No toolchains. KCode falls back to `swift` on PATH.")
      print("Toolchains directory: \(store.directory.path)")
      return
    }
    let selected = store.selected()
    for toolchain in toolchains {
      let marker = toolchain == selected ? "*" : " "
      print("\(marker) \(toolchain.name)\t\(toolchain.identifier)\t\(toolchain.url.path) (\(toolchain.origin.rawValue))")
    }
  }
}

/// `kcode toolchain use <id>`: selects the default toolchain, like
/// `xcode-select -s`.
struct ToolchainUse: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "use",
    abstract: "Select the default toolchain."
  )

  @Argument(help: "A toolchain name or identifier from `kcode toolchain list`.")
  var id: String

  func run() throws {
    let store = ToolchainStore()
    try store.select(id)
    if let selected = store.selected() {
      print("Using \(selected.name) at \(selected.url.path)")
    }
  }
}

/// `kcode toolchain path [id]`: the directory of the named toolchain, or
/// the one a build would use.
struct ToolchainPath: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "path",
    abstract: "Print where a toolchain lives."
  )

  @Argument(help: "A toolchain name or identifier; the resolved default when omitted.")
  var id: String?

  func run() throws {
    let store = ToolchainStore()
    if let id {
      guard let toolchain = store.find(id) else {
        throw KCodeError.invalidArgument("unknown toolchain `\(id)`")
      }
      print(toolchain.url.path)
      return
    }
    let swift = try SwiftPMDriver(store: store).swiftExecutable()
    print(swift)
  }
}

/// `kcode toolchain install <path>`: copies a toolchain bundle into the
/// toolchains directory.
struct ToolchainInstall: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "install",
    abstract: "Install a toolchain into the toolchains directory."
  )

  @Argument(help: "Path to a toolchain (a .xctoolchain bundle or any directory with usr/bin/swift).")
  var path: String

  func run() throws {
    let store = ToolchainStore()
    let toolchain = try store.install(from: URL(fileURLWithPath: path))
    print("Installed \(toolchain.name) (\(toolchain.identifier)) to \(toolchain.url.path)")
  }
}
