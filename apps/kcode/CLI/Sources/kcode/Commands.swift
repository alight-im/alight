import ArgumentParser
import Foundation
import KCodeCore

/// `kcode build`: compiles a SwiftPM package, aliasing Apple frameworks to
/// KiOS unless `--no-kios` is given.
struct Build: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Build a SwiftPM package (default action)."
  )

  @OptionGroup var options: BuildOptions

  func run() async throws {
    let driver = SwiftPMDriver()
    let request = try await options.resolvedRequest(driver: driver)
    if options.dryRun {
      let modules = try await driver.resolvableKiosModules(for: request)
      print(try driver.buildCommand(for: request, kiosModules: modules).display)
      return
    }
    try await driver.build(request)
  }
}

/// `kcode test`: runs a package's tests through SwiftPM.
struct Test: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Run a package's tests."
  )

  @OptionGroup var options: BuildOptions

  @Option(help: "Run only tests matching this regular expression.")
  var filter: String?

  @Option(help: "Skip tests matching this regular expression.")
  var skip: String?

  @Flag(help: "Collect code coverage.")
  var coverage = false

  @Option(help: "Write a result bundle here after the run.")
  var resultBundle: String?

  func run() async throws {
    let driver = SwiftPMDriver()
    var request = try await options.resolvedRequest(driver: driver)
    request.codeCoverage = coverage
    request.resultBundle = resultBundle.map(URL.init(fileURLWithPath:))
    if options.dryRun {
      let modules = try await driver.resolvableKiosModules(for: request)
      if request.destination?.platform == .iOSSimulator {
        print(try driver.testBuildCommand(for: request, kiosModules: modules).display)
        print("# then boot the matching iOS simulator and spawn the XCTest/Swift Testing harnesses there")
      } else {
        print(try driver.testCommand(
          for: request, filter: filter, skip: skip, kiosModules: modules).display)
      }
      return
    }
    try await driver.test(request, filter: filter, skip: skip)
    if let bundle = request.resultBundle {
      try ResultBundle.write(at: bundle, for: request, filter: filter, scheme: options.scheme)
      print("Test results written to \(bundle.path)")
    }
  }
}

/// `kcode clean`: removes a package's build products.
struct Clean: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Remove a package's build products."
  )

  @Option(help: "Directory holding Package.swift (default: the current directory).")
  var package: String = "."

  @Option(help: "Build-products directory to clean (default: the package's per-package derived-data directory).")
  var derivedData: String?

  func run() async throws {
    let driver = SwiftPMDriver()
    var request = BuildRequest(package: URL(fileURLWithPath: package))
    request.derivedData = derivedData.map(URL.init(fileURLWithPath:))
    request.kiosAliasing = false
    try await driver.clean(request)
  }
}

/// `kcode list`: the package's products and targets — its schemes, in
/// xcodebuild terms.
struct List: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "List a package's products and targets."
  )

  @Option(help: "Directory holding Package.swift (default: the current directory).")
  var package: String = "."

  @Flag(help: "Print the list as JSON.")
  var json = false

  func run() async throws {
    let manifest = try await SwiftPMDriver().manifest(for: URL(fileURLWithPath: package))
    if json {
      try JSON.write([
        "name": manifest.name,
        "products": manifest.products.map(\.name),
        "targets": manifest.targets.map { ["name": $0.name, "type": $0.type ?? ""] as [String: Any] },
      ], to: Console { print($0) })
      return
    }
    print("Package \(manifest.name):")
    print("  Products:")
    for product in manifest.products {
      print("    \(product.name)")
    }
    print("  Targets:")
    for target in manifest.targets {
      print("    \(target.name)\(target.type.map { " (\($0))" } ?? "")")
    }
  }
}

/// `kcode xcodebuild …`: the xcodebuild API explicitly. Equivalent to
/// `--xcodebuild` or an `xcodebuild` argv[0]; every argument after the
/// subcommand name is parsed as xcodebuild syntax.
struct Xcodebuild: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Run in xcodebuild-compatibility mode.",
    discussion: """
      Accepts xcodebuild arguments: actions (build, test, clean), \
      -scheme/-target, -configuration, -destination, -sdk, \
      -derivedDataPath, -list, -showBuildSettings, -version, and \
      SETTING=value pairs. `-project`/`-workspace` build the package that \
      contains them.
      """
  )

  @Argument(parsing: .captureForPassthrough, help: "Arguments as xcodebuild would take them.")
  var arguments: [String] = []

  func run() async throws {
    let status = await XcodebuildCompat.main(arguments)
    if status != 0 {
      throw ExitCode(status)
    }
  }
}
