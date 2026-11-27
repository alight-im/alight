import ArgumentParser
import Foundation
import KCodeCore

/// `kcode run`: builds the package's executable and runs it — `swift run`
/// with the same SDK, destination and KiOS-alias plumbing as `kcode
/// build`. Arguments after `--` go to the program.
struct Run: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Build and run a package's executable."
  )

  @OptionGroup var options: BuildOptions

  @Argument(parsing: .captureForPassthrough, help: "Arguments passed to the program, after --.")
  var programArguments: [String] = []

  func run() async throws {
    let driver = SwiftPMDriver()
    let request = try await options.resolvedRequest(driver: driver)
    if options.dryRun {
      let manifest = try await driver.manifest(for: request.package, using: request)
      let runRequest = try driver.runRequest(for: request, manifest: manifest)
      let modules = try await driver.resolvableKiosModules(for: runRequest, manifest: manifest)
      if SwiftPMDriver.usesMacCatalystRunBundle(for: runRequest) {
        let plan = try driver.macCatalystRunPlan(
          for: runRequest, arguments: programArguments, kiosModules: modules)
        print(plan.buildCommand.display + " && " + plan.runCommand.display)
      } else {
        print(try driver.runCommand(
          for: runRequest, arguments: programArguments, kiosModules: modules).display)
      }
      return
    }
    try await driver.run(request, arguments: programArguments)
  }
}
