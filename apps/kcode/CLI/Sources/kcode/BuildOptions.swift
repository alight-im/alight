import ArgumentParser
import Foundation
import KCodeCore

/// Options the build verbs share. Parsed as strings where a bad value
/// should become a `KCodeError` rather than an ArgumentParser usage error.
struct BuildOptions: ParsableArguments {
  @Option(help: "Directory holding Package.swift (default: the current directory).")
  var package: String = "."

  @Option(help: "Xcode project whose application targets KCode synthesizes into a SwiftPM package outside the checkout.")
  var project: String?

  @Option(help: "Scheme to build: a product or target name, resolved against the manifest.")
  var scheme: String?

  @Option(help: "Product to build (swift build --product).")
  var product: String?

  @Option(help: "Target to build (swift build --target).")
  var target: String?

  @Option(name: .shortAndLong, help: "Debug or Release (default: Debug, or kcode.klist's Configuration).")
  var configuration: String?

  @Option(help: "SwiftPM build system: native, swiftbuild or xcode. Prebuilt KiOS modules default to native.")
  var buildSystem: String?

  @Option(help: "Where to build for, e.g. 'platform=iOS Simulator,name=iPhone 17'. Default: the host.")
  var destination: String?

  @Option(help: "SDK to compile against: a name from `kcode sdk list` or a path to a .sdk directory.")
  var sdk: String?

  @Option(help: "Installed Swift SDK target triple or artifact identifier (SwiftPM --swift-sdk).")
  var swiftSDK: String?

  @Flag(inversion: .prefixedNo, help: "Resolve Apple framework imports to KiOS (SwiftUI → KwiftUI, …). On by default.")
  var kios: Bool = true

  @Option(help: "Directory of prebuilt KiOS modules added to the search paths, for packages that do not depend on the K products.")
  var kiosModules: String?

  @Option(name: .customLong("Xswiftc"), parsing: .unconditionalSingleValue, help: "Pass one argument to the Swift compiler. Repeat for each argument.")
  var extraSwiftFlags: [String] = []

  @Flag(help: "Disable SwiftPM's index store for this build.")
  var disableIndexStore = false

  @Option(help: "Maximum number of concurrent build jobs (SwiftPM's --jobs).")
  var jobs: String?

  @Option(help: "Where build products go (SwiftPM's --scratch-path).")
  var derivedData: String?

  @Option(help: "Toolchain to build with: a name/identifier from the toolchains directory, a path, or 'default'/'latest'.")
  var toolchain: String?

  @Flag(help: "Print the swift command instead of running it.")
  var dryRun = false

  /// The `BuildRequest` these options describe, before `kcode.klist` and
  /// scheme resolution (`resolvedRequest`).
  func request() throws -> BuildRequest {
    var request = BuildRequest(
      package: URL(fileURLWithPath: package),
      configuration: try BuildConfiguration(argument: configuration ?? "Debug")
    )
    request.product = product
    request.target = target
    request.buildSystem = try buildSystem.map(BuildSystem.init(argument:))
    request.destination = try destination.map(Destination.init(specifier:))
    request.sdk = sdk
    request.swiftSDK = swiftSDK
    request.kiosAliasing = kios
    request.kiosModules = kiosModules.map(URL.init(fileURLWithPath:))
    request.extraSwiftFlags = extraSwiftFlags.flatMap { ["-Xswiftc", $0] }
    request.indexStoreDisabled = disableIndexStore
    if let jobs {
      guard let count = Int(jobs), count > 0 else {
        throw KCodeError.invalidArgument("--jobs must be a positive integer, not `\(jobs)`")
      }
      request.jobs = count
    }
    request.derivedData = derivedData.map(URL.init(fileURLWithPath:))
    request.toolchain = toolchain
    return request
  }

  /// `request()` with the package's `kcode.klist` applied and `--scheme`
  /// (or the config's `Scheme`) resolved through the package manifest.
  /// Command-line options beat the config's.
  func resolvedRequest(driver: SwiftPMDriver) async throws -> BuildRequest {
    var request = try request()
    var xcodeProject: XcodeProject?
    if let project {
      guard package == "." else {
        throw KCodeError.invalidArgument("pass either --package or --project, not both")
      }
      let applicationProject = try XcodeProject(url: URL(fileURLWithPath: project))
      xcodeProject = applicationProject
      let kiosTree = KiosTree.locateForApplicationProject(applicationProject.url)
      request.package = try applicationProject.synthesizePackage(
        in: driver.derivedDataStore, platform: request.destination?.platform, kiosTreePath: kiosTree?.url.path)
      request.runAsApplication = true
      if let target = request.target, let application = applicationProject.target(named: target) {
        request.target = application.moduleName
      }
    }
    let config = driver.projectConfig(for: request)
    try config?.apply(to: &request)
    if configuration == nil, let configured = config?.configuration {
      request.configuration = try BuildConfiguration(argument: configured)
    }
    if let scheme = scheme ?? config?.scheme {
      let manifest = try await driver.manifest(for: request.package, using: request)
      guard let resolution = manifest.resolve(scheme: scheme) else {
        throw KCodeError.schemeNotFound(scheme: scheme, available: manifest.schemeNames)
      }
      switch resolution {
      case .product(let name): request.product = name
      case .target(let name): request.target = name
      }
    }
    if let xcodeProject {
      let selection = request.target ?? request.product ??
        (xcodeProject.targets.count == 1 ? xcodeProject.targets.first?.name : nil)
      if let selection, let application = xcodeProject.target(named: selection) {
        if request.destination?.platform == .macCatalyst && !application.supportsMacCatalyst {
          throw KCodeError.invalidArgument(
            "Xcode target \(application.name) does not support Mac Catalyst"
          )
        }
        let info = request.package.appending(path: "ApplicationInfo/\(application.moduleName).plist")
        if FileManager.default.fileExists(atPath: info.path) {
          request.applicationInfoPlist = info
        }
        let resources = request.package.appending(path: "ApplicationResources/\(application.moduleName)", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: resources.path) {
          request.applicationResources = resources
        }
        request.applicationBundleIdentifier = application.bundleIdentifier
        request.applicationVersion = application.version
        request.applicationBuildNumber = application.buildNumber
        request.assetCatalogAppIconName = application.appIconName
        request.assetCatalogAccentColorName = application.accentColorName
      }
    }
    return request
  }
}
