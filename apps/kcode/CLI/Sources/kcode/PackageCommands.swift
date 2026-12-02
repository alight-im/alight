import ArgumentParser
import Foundation
import KCodeCore

/// `kcode deps`: the package's dependency graph (`swift package
/// show-dependencies`).
struct Deps: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "deps",
    abstract: "Show the package's dependencies."
  )

  @Option(help: "Directory holding Package.swift (default: the current directory).")
  var package: String = "."

  func run() async throws {
    let request = BuildRequest(package: URL(fileURLWithPath: package))
    let driver = SwiftPMDriver()
    let status = try await ProcessRunner.run(
      try driver.packageCommand(["show-dependencies"], for: request)) { print($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: "deps", status: status)
    }
  }
}

/// `kcode resolve`: fetch and pin the package's dependencies
/// (`swift package resolve`, what `-resolvePackageDependencies` asks for
/// in compat mode).
struct Resolve: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "resolve",
    abstract: "Fetch and pin the package's dependencies."
  )

  @Option(help: "Directory holding Package.swift (default: the current directory).")
  var package: String = "."

  func run() async throws {
    let request = BuildRequest(package: URL(fileURLWithPath: package))
    try await SwiftPMDriver().resolveDependencies(for: request)
  }
}

/// `kcode update`: move the package's dependencies to their latest
/// allowed versions (`swift package update`).
struct Update: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "update",
    abstract: "Update the package's dependencies."
  )

  @Option(help: "Directory holding Package.swift (default: the current directory).")
  var package: String = "."

  func run() async throws {
    let request = BuildRequest(package: URL(fileURLWithPath: package))
    let driver = SwiftPMDriver()
    let status = try await ProcessRunner.run(
      try driver.packageCommand(["update"], for: request)) { print($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: "update", status: status)
    }
  }
}
