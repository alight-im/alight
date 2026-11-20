import Foundation

/// Assembles a `.app` from a built executable product: the `Contents`
/// layout (`MacOS` for the executable, `Resources` for bundled files)
/// with an `Info.klist` — the package's own when it ships one, a
/// synthesized one otherwise.
public struct Bundler: Sendable {
  /// The driver that builds the product.
  public var driver: SwiftPMDriver

  /// Creates a bundler.
  public init(driver: SwiftPMDriver = SwiftPMDriver()) {
    self.driver = driver
  }

  /// Builds `request` and assembles `<name>.app` in `output` (default:
  /// the package directory), returning the bundle's URL.
  ///
  /// `name` defaults to the product; `identifier` to `kcode.<name>`;
  /// `version` to `1.0`. `resources` names a directory copied to
  /// `Contents/Resources` (the package's `Resources` by default). An
  /// existing bundle at the destination is replaced, like a build
  /// product.
  @discardableResult
  public func bundle(
    request: BuildRequest,
    name: String? = nil,
    identifier: String? = nil,
    version: String? = nil,
    output: URL? = nil,
    resources: URL? = nil
  ) async throws -> URL {
    try await driver.build(request)
    let product = try await productName(for: request)
    let bin = try await driver.binPath(for: request)
    let executable = bin.appending(path: product)
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      throw KCodeError.artifactMissing("the product `\(product)` at \(executable.path)")
    }

    let appName = name ?? product
    let app = output ?? request.package.appending(path: "\(appName).app")
    if FileManager.default.fileExists(atPath: app.path) {
      try FileManager.default.removeItem(at: app)
    }
    let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
    let macOS = contents.appending(path: "MacOS", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
      at: executable, to: macOS.appending(path: product))

    let info = contents.appending(path: "Info.klist")
    let own = request.package.appending(path: "Info.klist")
    if FileManager.default.fileExists(atPath: own.path) {
      try FileManager.default.copyItem(at: own, to: info)
    } else {
      try Data(synthesizedInfoKlist(
        name: appName,
        identifier: identifier ?? "kcode.\(appName)",
        version: version ?? "1.0",
        executable: product
      ).utf8).write(to: info)
    }

    let resourceSource = resources
      ?? request.package.appending(path: "Resources", directoryHint: .isDirectory)
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: resourceSource.path, isDirectory: &isDirectory),
       isDirectory.boolValue {
      let destination = contents.appending(path: "Resources", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      for entry in try FileManager.default.contentsOfDirectory(atPath: resourceSource.path) {
        try FileManager.default.copyItem(
          at: resourceSource.appending(path: entry),
          to: destination.appending(path: entry))
      }
    }
    return app
  }

  /// The product to bundle: `request`'s selection, or the package's only
  /// product. Throws when several products exist and none is chosen.
  func productName(for request: BuildRequest) async throws -> String {
    if let product = request.product ?? request.target { return product }
    let manifest = try await driver.manifest(for: request.package, using: request)
    if manifest.products.count == 1, let only = manifest.products.first {
      return only.name
    }
    if manifest.products.isEmpty {
      // `swift package init` declares an executable target and no products.
      let executables = manifest.targets.filter { $0.type == "executable" }
      if executables.count == 1, let only = executables.first {
        return only.name
      }
      throw KCodeError.invalidArgument(
        executables.isEmpty
          ? "\(manifest.name) declares no executable products; nothing to bundle"
          : "\(manifest.name) declares several executable targets; pick one with --product "
            + "(\(executables.map(\.name).joined(separator: ", ")))"
      )
    }
    throw KCodeError.invalidArgument(
      "\(manifest.name) declares several products; pick one with --product "
        + "(\(manifest.products.map(\.name).joined(separator: ", ")))"
    )
  }

  /// The `Info.klist` written when the package ships none.
  func synthesizedInfoKlist(
    name: String, identifier: String, version: String, executable: String
  ) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <klist version="1">
    <dict>
        <string key="BundleIdentifier">\(identifier)</string>
        <string key="DisplayName">\(name)</string>
        <string key="Version">\(version)</string>
        <number key="BuildNumber">1</number>
        <string key="Executable">\(executable)</string>
        <string key="PackageType">APPL</string>
    </dict>
    </klist>
    """
  }
}
