import Foundation

/// Runs a parsed `xcodebuild` invocation against SwiftPM: the older API
/// behind `--xcodebuild`, behind the `xcodebuild` subcommand and behind an
/// `xcodebuild` argv[0], so existing tools drive KCode unmodified.
public enum XcodebuildCompat {
  /// Runs `arguments` (xcodebuild argv minus the program name) and returns
  /// the exit status to propagate.
  public static func main(
    _ arguments: [String],
    driver: SwiftPMDriver = SwiftPMDriver(),
    stdout: Console = Console { line in print(line) }
  ) async -> Int32 {
    let console = driver.console
    do {
      var request = try XcodebuildRequest(arguments: arguments)
      if let projectURL = request.project {
        let project = try XcodeProject(url: projectURL)
        request.package = try project.synthesizePackage(
          in: driver.derivedDataStore,
          platform: request.destination?.platform,
          kiosTreePath: KiosTree.locateForApplicationProject(project.url)?.url.path)
        if let target = request.target, let application = project.target(named: target) {
          request.target = application.moduleName
        }
      }
      switch request.action {
      case .version:
        stdout("KCode \(KCodeVersion.current)")
        stdout("Compat mode: xcodebuild over SwiftPM")
        return 0
      case .list:
        let package = packageDirectory(of: request)
        let manifest = try await driver.manifest(
          for: package,
          using: try driver.configured(request.buildRequest(defaultPackage: package)))
        printList(manifest, request: request, stdout: stdout)
        return 0
      case .showBuildSettings:
        let buildRequest = try await resolved(request, driver: driver)
        for (key, value) in try driver.buildSettings(
          for: buildRequest,
          manifest: try await driver.manifest(for: buildRequest.package, using: buildRequest)) {
          stdout("    \(key) = \(value)")
        }
        return 0
      case .build:
        let buildRequest = try await resolved(request, driver: driver)
        if request.resolveDependencies {
          try await driver.resolveDependencies(for: buildRequest)
        }
        try await driver.build(buildRequest)
        return 0
      case .test:
        let buildRequest = try await resolved(request, driver: driver)
        if request.resolveDependencies {
          try await driver.resolveDependencies(for: buildRequest)
        }
        try await driver.test(
          buildRequest, filter: request.testFilter, skip: request.testSkip)
        if let resultBundle = buildRequest.resultBundle {
          try ResultBundle.write(
            at: resultBundle, for: buildRequest,
            filter: request.testFilter, scheme: request.scheme)
          stdout("Test results written to \(resultBundle.path)")
        }
        return 0
      case .clean:
        try await driver.clean(resolved(request, driver: driver))
        return 0
      }
    } catch let error as KCodeError {
      console("xcodebuild: error: \(error)")
      return 1
    } catch is CancellationError {
      console("xcodebuild: cancelled")
      return 2
    } catch {
      console("xcodebuild: error: \(error)")
      return 1
    }
  }

  /// The package directory the request builds, defaulting to the current
  /// directory.
  static func packageDirectory(of request: XcodebuildRequest) -> URL {
    request.package ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  }

  /// Fills in `request`'s package defaults, applies `kcode.klist`, and
  /// resolves `-scheme` (or the config's `Scheme`) to the product or
  /// target it names, via `dump-package`.
  static func resolved(_ request: XcodebuildRequest, driver: SwiftPMDriver) async throws -> BuildRequest {
    var build = request.buildRequest(defaultPackage: packageDirectory(of: request))
    let config = driver.projectConfig(for: build)
    try config?.apply(to: &build)
    if request.configuration == nil, let configuration = config?.configuration {
      build.configuration = try BuildConfiguration(argument: configuration)
    }
    if let scheme = request.scheme ?? config?.scheme {
      let manifest = try await driver.manifest(for: build.package, using: build)
      guard let resolution = manifest.resolve(scheme: scheme) else {
        throw KCodeError.schemeNotFound(scheme: scheme, available: manifest.schemeNames)
      }
      switch resolution {
      case .product(let name): build.product = name
      case .target(let name): build.target = name
      }
    }
    return build
  }

  /// `-list` output, shaped like xcodebuild's.
  static func printList(_ manifest: PackageManifest, request: XcodebuildRequest, stdout: Console) {
    let path = packageDirectory(of: request).path
    stdout("Information about package \"\(manifest.name)\":")
    stdout("    Schemes:")
    for name in manifest.schemeNames {
      stdout("        \(name)")
    }
    if manifest.schemeNames.isEmpty {
      stdout("        (the package at \(path) declares no products)")
    }
  }
}
