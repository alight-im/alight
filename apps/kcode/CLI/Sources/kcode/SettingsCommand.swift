import ArgumentParser
import Foundation
import KCodeCore

/// `kcode settings`: the resolved build settings — the new-API form of
/// `xcodebuild -showBuildSettings`.
struct Settings: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "settings",
    abstract: "Print the resolved build settings."
  )

  @OptionGroup var options: BuildOptions

  @Flag(help: "Print the settings as JSON.")
  var json = false

  func run() async throws {
    let driver = SwiftPMDriver()
    let request = try await options.resolvedRequest(driver: driver)
    let manifest = try await driver.manifest(for: request.package, using: request)
    let lines = try driver.buildSettings(for: request, manifest: manifest)
    if json {
      try JSON.write(
        Dictionary(lines, uniquingKeysWith: { _, last in last }),
        to: Console { print($0) })
      return
    }
    for (key, value) in lines {
      print("    \(key) = \(value)")
    }
  }
}
