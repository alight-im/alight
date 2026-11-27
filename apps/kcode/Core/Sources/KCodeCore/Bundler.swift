import Foundation
import Klist

/// Assembles a `.app` from a built executable product: the `Contents`
/// layout (`MacOS` for the executable, `Resources` for bundled files)
/// with an `Info.klist` — the package's own when it ships one, a
/// synthesized one otherwise — and the `Info.plist` Apple's application
/// bundle loader requires.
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
  /// `name` defaults to the product; `identifier` and `version` to the
  /// package's `Info.klist` values, falling back to `kcode.<name>` and
  /// `1.0`. `resources` names a directory copied to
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
    let own = request.package.appending(path: "Info.klist")
    let packageMetadata = try Self.infoKlistMetadata(in: request.package)
    let bundleIdentifier = identifier ?? packageMetadata?.identifier ?? "kcode.\(appName)"
    let bundleVersion = version ?? packageMetadata?.version ?? "1.0"
    let bundleBuildNumber = packageMetadata?.buildNumber ?? "1"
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
    if FileManager.default.fileExists(atPath: own.path) {
      try FileManager.default.copyItem(at: own, to: info)
    } else {
      try Data(synthesizedInfoKlist(
        name: appName,
        identifier: bundleIdentifier,
        version: bundleVersion,
        executable: product
      ).utf8).write(to: info)
    }

    // Apple platform bundle loading is keyed on Info.plist. KCode's own
    // metadata stays in Info.klist; this plist is the platform-interop
    // representation of the same bundle. A package's conventional plist is
    // a template: build variables in it are resolved, while bundle identity
    // and scene keys needed by the destination are filled in when absent.
    let plistTemplate = Self.infoPlistTemplate(
      in: request.package, destination: request.destination)
    let plist = try Self.infoPlistData(
      name: appName,
      identifier: bundleIdentifier,
      version: bundleVersion,
      buildNumber: bundleBuildNumber,
      executable: product,
      destination: request.destination,
      template: plistTemplate,
      identifierOverride: identifier)
    try plist.write(to: contents.appending(path: "Info.plist"))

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

  /// The bundle identity a package declares in its `Info.klist`.
  struct InfoKlistMetadata: Sendable, Equatable {
    /// `BundleIdentifier`.
    var identifier: String?
    /// `Version`.
    var version: String?
    /// `BuildNumber`.
    var buildNumber: String?
  }

  /// Parses the package's `Info.klist` when it ships one. A malformed
  /// metadata file is an error rather than copied silently into the bundle.
  static func infoKlistMetadata(in package: URL) throws -> InfoKlistMetadata? {
    let file = package.appending(path: "Info.klist")
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    let entries = try Klist.dictionary(at: file)
    let buildNumber: String?
    if let number = entries["BuildNumber"] as? NSNumber {
      buildNumber = number.stringValue
    } else {
      buildNumber = entries["BuildNumber"] as? String
    }
    return InfoKlistMetadata(
      identifier: entries["BundleIdentifier"] as? String,
      version: entries["Version"] as? String,
      buildNumber: buildNumber)
  }

  /// The conventional plist metadata of a package. SwiftPM has no bundle
  /// metadata setting, so KCode recognizes the root layout used by plain
  /// Xcode packages and the iOS layout used by iOS-family packages. The
  /// file is a template rather than copied verbatim: Xcode-style build
  /// variables inside it still belong to the bundle being assembled.
  static func infoPlistTemplate(in package: URL, destination: Destination?) -> URL? {
    var candidates = [package.appending(path: "Info.plist")]
    if destination?.platform.isIOSFamily == true {
      candidates.append(package.appending(path: "iOS/Info.plist"))
    }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// The XML property list for the bundle. `template` supplies app-specific
  /// metadata such as usage descriptions; the bundle identity is completed
  /// here, and an iOS-family destination receives the scene keys its window
  /// system reads when deciding whether the process is an application.
  static func infoPlistData(
    name: String,
    identifier: String,
    version: String,
    buildNumber: String,
    executable: String,
    destination: Destination?,
    template: URL?,
    identifierOverride: String? = nil
  ) throws -> Data {
    var dictionary: [String: Any] = [:]
    if let template {
      var text = String(decoding: try Data(contentsOf: template), as: UTF8.self)
      let buildVariables: [(String, String)] = [
        ("CURRENT_PROJECT_VERSION", buildNumber),
        ("DEVELOPMENT_LANGUAGE", "en"),
        ("EXECUTABLE_NAME", executable),
        ("MARKETING_VERSION", version),
        ("PRODUCT_BUNDLE_IDENTIFIER", identifier),
        ("PRODUCT_BUNDLE_PACKAGE_TYPE", "APPL"),
        ("PRODUCT_NAME", name),
      ]
      for (key, value) in buildVariables {
        let escaped = xmlEscaped(value)
        text = text.replacingOccurrences(of: "$(\(key))", with: escaped)
        text = text.replacingOccurrences(of: "${\(key)}", with: escaped)
      }
      var format = PropertyListSerialization.PropertyListFormat.xml
      let object = try PropertyListSerialization.propertyList(
        from: Data(text.utf8), options: [], format: &format)
      guard let plist = object as? [String: Any] else {
        throw KCodeError.invalidArgument("\(template.path) does not contain a plist dictionary")
      }
      dictionary = plist
    }

    // The executable key always names this build product; other explicit
    // hard-coded template values are preserved because they are package
    // metadata rather than build products.
    dictionary["CFBundleExecutable"] = executable
    if identifierOverride != nil || dictionary["CFBundleIdentifier"] == nil {
      dictionary["CFBundleIdentifier"] = identifier
    }
    if dictionary["CFBundleName"] == nil {
      dictionary["CFBundleName"] = name
    }
    if dictionary["CFBundlePackageType"] == nil {
      dictionary["CFBundlePackageType"] = "APPL"
    }
    if dictionary["CFBundleShortVersionString"] == nil {
      dictionary["CFBundleShortVersionString"] = version
    }
    if dictionary["CFBundleVersion"] == nil {
      dictionary["CFBundleVersion"] = buildNumber
    }
    if dictionary["CFBundleInfoDictionaryVersion"] == nil {
      dictionary["CFBundleInfoDictionaryVersion"] = "6.0"
    }

    if let destination, destination.platform.isIOSFamily {
      if dictionary["UIDeviceFamily"] == nil {
        dictionary["UIDeviceFamily"] = [2, 6]
      }
      if dictionary["UIApplicationSupportsIndirectInputEvents"] == nil {
        dictionary["UIApplicationSupportsIndirectInputEvents"] = true
      }
      var sceneManifest = dictionary["UIApplicationSceneManifest"] as? [String: Any] ?? [:]
      if sceneManifest["UIApplicationSupportsMultipleScenes"] == nil {
        sceneManifest["UIApplicationSupportsMultipleScenes"] = true
      }
      dictionary["UIApplicationSceneManifest"] = sceneManifest
      if destination.platform == .macCatalyst {
        if dictionary["CFBundleSupportedPlatforms"] == nil {
          dictionary["CFBundleSupportedPlatforms"] = ["MacOSX"]
        }
        if dictionary["LSMinimumSystemVersion"] == nil {
          dictionary["LSMinimumSystemVersion"] = destination.osVersion
        }
      }
    }

    return try PropertyListSerialization.data(
      fromPropertyList: dictionary, format: .xml, options: 0)
  }

  /// Text made safe for one XML attribute or character-data node.
  static func xmlEscaped(_ text: String) -> String {
    var escaped = ""
    escaped.reserveCapacity(text.count)
    for character in text {
      switch character {
      case "&": escaped += "&amp;"
      case "<": escaped += "&lt;"
      case ">": escaped += "&gt;"
      case "\"": escaped += "&quot;"
      case "'": escaped += "&apos;"
      default: escaped.append(character)
      }
    }
    return escaped
  }

  /// The `Info.klist` written when the package ships none.
  func synthesizedInfoKlist(
    name: String, identifier: String, version: String, executable: String
  ) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <klist version="1">
    <dict>
        <string key="BundleIdentifier">\(Self.xmlEscaped(identifier))</string>
        <string key="DisplayName">\(Self.xmlEscaped(name))</string>
        <string key="Version">\(Self.xmlEscaped(version))</string>
        <number key="BuildNumber">1</number>
        <string key="Executable">\(Self.xmlEscaped(executable))</string>
        <string key="PackageType">APPL</string>
    </dict>
    </klist>
    """
  }
}
