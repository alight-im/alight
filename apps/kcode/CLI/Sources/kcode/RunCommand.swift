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

  @Option(help: "Application bundle identifier for a bundled run (default: the target, Info.klist, then kcode.<name>).")
  var identifier: String?

  @Option(help: "Application version string for a bundled run (default: the target, Info.klist, then 1.0).")
  var version: String?

  @Option(help: "Application build number for a bundled run (default: the target, Info.klist, then 1).")
  var buildNumber: String?

  @Argument(parsing: .remaining, help: "Arguments passed to the program, after --.")
  var programArguments: [String] = []

  func run() async throws {
    let driver = SwiftPMDriver()
    var request = try await options.resolvedRequest(driver: driver)
    if let identifier { request.applicationBundleIdentifier = identifier }
    if let version { request.applicationVersion = version }
    if let buildNumber { request.applicationBuildNumber = buildNumber }
    // `.remaining` keeps `--help` a command-line help request and leaves the
    // `--` separator out of the captured input; SwiftPM adds its own
    // separator for a plain run and a bundled executable receives the
    // arguments directly.
    let forwardedArguments = programArguments
    if options.dryRun {
      let manifest = try await driver.manifest(for: request.package, using: request)
      let runRequest = try driver.runRequest(for: request, manifest: manifest)
      let modules = try await driver.resolvableKiosModules(for: runRequest, manifest: manifest)
      if SwiftPMDriver.usesApplicationRunBundle(for: runRequest) {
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
