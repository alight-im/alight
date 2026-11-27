import ArgumentParser
import Foundation
import KCodeCore

/// `kcode bundle`: builds a product and assembles a `.app` — executable
/// in `Contents/MacOS`, `Info.klist` (the package's own or synthesized)
/// and the platform `Info.plist` in `Contents`, resources in
/// `Contents/Resources`.
struct AppBundle: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "bundle",
    abstract: "Build a product and assemble a .app bundle."
  )

  @OptionGroup var options: BuildOptions

  @Option(help: "The bundle's name (default: the product's).")
  var name: String?

  @Option(help: "Bundle identifier (default: Info.klist, then kcode.<name>).")
  var identifier: String?

  @Option(help: "Version string (default: Info.klist, then 1.0).")
  var version: String?

  @Option(help: "Where the .app goes (default: the package directory).")
  var output: String?

  @Option(help: "Directory copied to Contents/Resources (default: the package's Resources).")
  var resources: String?

  func run() async throws {
    let driver = SwiftPMDriver()
    let request = try await options.resolvedRequest(driver: driver)
    let app = try await Bundler(driver: driver).bundle(
      request: request,
      name: name,
      identifier: identifier,
      version: version,
      output: output.map(URL.init(fileURLWithPath:)),
      resources: resources.map(URL.init(fileURLWithPath:)))
    print("Created \(app.path)")
  }
}
