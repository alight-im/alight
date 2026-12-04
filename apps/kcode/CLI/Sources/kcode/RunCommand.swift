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
    // ArgumentParser's passthrough capture retains the `--` separator. It
    // is CLI syntax, not a program argument; SwiftPM adds its own separator
    // for a plain run and a bundled executable receives the arguments
    // directly.
    let forwardedArguments = programArguments.first == "--"
      ? Array(programArguments.dropFirst())
      : programArguments
    if options.dryRun {
      let manifest = try await driver.manifest(for: request.package, using: request)
      let runRequest = try driver.runRequest(for: request, manifest: manifest)
      let modules = try await driver.resolvableKiosModules(for: runRequest, manifest: manifest)
      if SwiftPMDriver.usesMacCatalystRunBundle(for: runRequest) {
        let plan = try driver.macCatalystRunPlan(
          for: runRequest, arguments: forwardedArguments, kiosModules: modules)
        print(plan.dryRunDescription)
      } else {
        print(try driver.runCommand(
          for: runRequest, arguments: forwardedArguments, kiosModules: modules).display)
      }
      return
    }
    try await driver.run(request, arguments: forwardedArguments)
  }
}
