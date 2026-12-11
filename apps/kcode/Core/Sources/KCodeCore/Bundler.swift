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
    let bundleIdentifier = identifier ?? request.applicationBundleIdentifier
      ?? packageMetadata?.identifier ?? "kcode.\(appName)"
    let bundleVersion = version ?? request.applicationVersion
      ?? packageMetadata?.version ?? "1.0"
    let bundleBuildNumber = request.applicationBuildNumber ?? packageMetadata?.buildNumber ?? "1"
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
    let plistTemplate = request.applicationInfoPlist ?? Self.infoPlistTemplate(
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

    let resourceDestination = contents.appending(path: "Resources", directoryHint: .isDirectory)
    let resourceSource = resources ?? Self.applicationResourceDirectory(for: request)
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: resourceSource.path, isDirectory: &isDirectory),
       isDirectory.boolValue {
      try Self.copyResourceTreeContents(from: resourceSource, into: resourceDestination)
    }
    // SwiftPM resource bundles are products beside the executable. A real application bundle carries
    // them in `Contents/Resources`, where SwiftPM's generated `Bundle.module` lookup expects them.
    try Self.copySwiftPMResourceBundles(from: bin, into: resourceDestination)
    try await compileAssetCatalogs(
      in: resourceDestination, for: request,
      applicationInfoPlist: contents.appending(path: "Info.plist"))
    return app
  }

  /// Compiles every `.xcassets` tree in the assembled resources with Apple's asset compiler.
  /// Catalogs inside a SwiftPM resource bundle are compiled into that bundle's root, because
  /// `Bundle.module` looks there; catalogs outside one are compiled into the application's own
  /// `Contents/Resources`. The source catalog directories are removed after successful compilation,
  /// matching the application-layout contract instead of shipping the authoring inputs twice.
  func compileAssetCatalogs(in resources: URL, for request: BuildRequest, applicationInfoPlist: URL) async throws {
    let catalogs = try Self.assetCatalogs(in: resources)
    guard !catalogs.isEmpty else { return }
    let actool = try assetCatalogCompiler(for: request)
    var groups: [String: (output: URL, catalogs: [URL])] = [:]
    for catalog in catalogs {
      let output = Self.resourceCatalogOutputRoot(for: catalog, resourcesRoot: resources)
      groups[output.path, default: (output: output, catalogs: [])].catalogs.append(catalog)
    }

    for key in groups.keys.sorted() {
      guard let group = groups[key] else { continue }
      let staging = FileManager.default.temporaryDirectory
        .appending(path: "kcode-actool-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
      let includeApplicationAssets = group.output.standardizedFileURL == resources.standardizedFileURL
      let partialInfoPlist = includeApplicationAssets
        ? FileManager.default.temporaryDirectory.appending(path: "kcode-actool-partial-\(UUID().uuidString).plist")
        : nil
      let arguments = Self.assetCatalogArguments(
        for: request, output: staging, catalogs: group.catalogs,
        includeApplicationAssets: includeApplicationAssets, partialInfoPlist: partialInfoPlist)
      let command = Command(executable: actool.path, arguments: arguments)
      driver.console(command.display)
      let status = try await ProcessRunner.run(command) { driver.console($0) }
      guard status == 0 else {
        // The staging directory is deliberately left in place: its partial output is useful evidence
        // beside the failed actool invocation reported below.
        throw KCodeError.commandFailed(command: command.display, status: status)
      }
      for entry in try FileManager.default.contentsOfDirectory(atPath: staging.path) {
        let destination = group.output.appending(path: entry)
        if FileManager.default.fileExists(atPath: destination.path) {
          try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: staging.appending(path: entry), to: destination)
      }
      try FileManager.default.removeItem(at: staging)
      if let partialInfoPlist {
        try Self.mergeAssetCatalogPartialPlist(at: partialInfoPlist, into: applicationInfoPlist)
        try? FileManager.default.removeItem(at: partialInfoPlist)
      }
      for catalog in group.catalogs {
        try FileManager.default.removeItem(at: catalog)
      }
    }
  }

  /// The actool invocation arguments for one catalog group. The icon and
  /// accent-color names are build settings in an Xcode application target;
  /// without forwarding them the same catalog compiles without the icon and
  /// accent entries Xcode puts in the application bundle.
  static func assetCatalogArguments(
    for request: BuildRequest, output: URL, catalogs: [URL], includeApplicationAssets: Bool,
    partialInfoPlist: URL?
  ) -> [String] {
    var arguments = [
      "--output-format", "human-readable-text",
      "--notices", "--warnings", "--errors",
      "--platform", assetCatalogPlatform(for: request.destination),
    ]
    if let version = request.destination?.osVersion {
      arguments += ["--minimum-deployment-target", version]
    }
    if includeApplicationAssets {
      if let partialInfoPlist {
        arguments += ["--output-partial-info-plist", partialInfoPlist.path]
      }
      if let appIcon = request.assetCatalogAppIconName, !appIcon.isEmpty {
        arguments += ["--app-icon", appIcon]
      }
      if let accentColor = request.assetCatalogAccentColorName, !accentColor.isEmpty {
        arguments += ["--accent-color", accentColor]
      }
    }
    arguments += ["--compile", output.path]
    arguments += catalogs.map(\.path)
    return arguments
  }

  /// Merges the icon and accent-color keys actool writes for an application catalog into the bundle's Info.plist.
  static func mergeAssetCatalogPartialPlist(at partial: URL, into infoPlist: URL) throws {
    guard FileManager.default.fileExists(atPath: partial.path) else { return }
    let partialObject = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: partial), options: [], format: nil)
    guard let partialPlist = partialObject as? [String: Any], !partialPlist.isEmpty else { return }
    let infoObject = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: infoPlist), options: [], format: nil)
    guard var applicationPlist = infoObject as? [String: Any] else {
      throw KCodeError.invalidArgument("\(infoPlist.path) is not a dictionary property list")
    }
    for (key, value) in partialPlist {
      applicationPlist[key] = value
    }
    let data = try PropertyListSerialization.data(fromPropertyList: applicationPlist, format: .xml, options: 0)
    try data.write(to: infoPlist)
  }

  /// Every asset-catalog authoring directory under `resources`, in stable order.
  static func assetCatalogs(in resources: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: resources.path),
          let enumerator = FileManager.default.enumerator(at: resources, includingPropertiesForKeys: nil)
    else { return [] }
    var catalogs: [URL] = []
    for case let url as URL in enumerator {
      guard url.pathExtension == "xcassets" else { continue }
      catalogs.append(url)
      enumerator.skipDescendants()
    }
    return catalogs.sorted { $0.path < $1.path }
  }

  /// The resource directory whose `Assets.car` a catalog belongs to. A nested catalog in a SwiftPM
  /// resource bundle compiles where the bundle's resource lookup sees it rather than beside its source directory.
  static func resourceCatalogOutputRoot(for catalog: URL, resourcesRoot: URL) -> URL {
    var directory = catalog.deletingLastPathComponent().standardizedFileURL
    let root = resourcesRoot.standardizedFileURL
    while directory.path != root.path, directory.path.hasPrefix(root.path + "/") {
      if directory.pathExtension == "resources" { return directory }
      if directory.pathExtension == "bundle" {
        return directory.appending(path: "Contents/Resources", directoryHint: .isDirectory)
      }
      directory = directory.deletingLastPathComponent()
    }
    return root
  }

  /// The platform spelling `actool` expects for a KCode destination.
  static func assetCatalogPlatform(for destination: Destination?) -> String {
    switch destination?.platform {
    case .none, .macOS: "macosx"
    case .macCatalyst, .iOS: "iphoneos"
    case .iOSSimulator: "iphonesimulator"
    case .tvOS: "appletvos"
    case .tvOSSimulator: "appletvsimulator"
    case .watchOS: "watchos"
    case .watchOSSimulator: "watchsimulator"
    case .visionOS: "xros"
    case .visionOSSimulator: "xrsimulator"
    }
  }

  /// The Developer directory selected with `xcode-select`, when this host
  /// has one. An open-source Swift toolchain carries no Apple asset compiler,
  /// so the fixed `/Applications/Xcode.app` fallback must not silently use an
  /// older Xcode when the host's selected Developer installation is another
  /// one.
  static func selectedDeveloperDirectory(
    link: URL = URL(fileURLWithPath: "/var/db/xcode_select_link")
  ) -> URL? {
    guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path),
          !destination.isEmpty
    else { return nil }
    if destination.hasPrefix("/") {
      return URL(filePath: destination, directoryHint: .isDirectory).standardizedFileURL
    }
    return link.deletingLastPathComponent().appending(path: destination, directoryHint: .isDirectory).standardizedFileURL
  }

  /// Apple's asset compiler beside the Developer installation that supplied the selected toolchain.
  func assetCatalogCompiler(for request: BuildRequest) throws -> URL {
    var candidates: [URL] = []
    if let developerDirectory = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !developerDirectory.isEmpty {
      candidates.append(URL(fileURLWithPath: developerDirectory).appending(path: "usr/bin/actool"))
    }
    if let toolchain = try driver.toolchain(for: request) {
      let developer = toolchain.url.deletingLastPathComponent().deletingLastPathComponent()
      candidates.append(developer.appending(path: "usr/bin/actool"))
    }
    if let selected = Self.selectedDeveloperDirectory() {
      candidates.append(selected.appending(path: "usr/bin/actool"))
    }
    candidates.append(URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/actool"))
    for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
      return candidate
    }
    throw KCodeError.artifactMissing(
      "Apple's actool (looked in \(candidates.map(\.path).joined(separator: ", ")))")
  }

  /// The application resource tree `request` selects, falling back to the
  /// package's conventional `Resources` directory. `kcode bundle` and the
  /// bundled form of `kcode run` must agree on this default: target resources
  /// arrive in SwiftPM resource bundles, while this tree is main-bundle content.
  static func applicationResourceDirectory(for request: BuildRequest) -> URL {
    request.applicationResources
      ?? request.package.appending(path: "Resources", directoryHint: .isDirectory)
  }

  /// Copies the immediate contents of a resource tree into `resources`,
  /// replacing same-named build outputs. This is the bundle-layout copy used
  /// both for a package's conventional `Resources` directory and for Xcode
  /// application resources staged outside the synthesized SwiftPM target.
  static func copyResourceTreeContents(from source: URL, into resources: URL) throws {
    guard FileManager.default.fileExists(atPath: source.path) else { return }
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    for entry in try FileManager.default.contentsOfDirectory(atPath: source.path) {
      let destination = resources.appending(path: entry)
      if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
      }
      try FileManager.default.copyItem(at: source.appending(path: entry), to: destination)
    }
  }

  /// Copies every SwiftPM `<package>_<target>` resource bundle in `products` into `resources`.
  /// Missing products or resource directories mean the package simply had no resources to move.
  static func copySwiftPMResourceBundles(from products: URL, into resources: URL) throws {
    guard FileManager.default.fileExists(atPath: products.path) else { return }
    let bundles = try FileManager.default.contentsOfDirectory(atPath: products.path)
      .filter { $0.hasSuffix(".resources") || $0.hasSuffix(".bundle") }
      .sorted()
    guard !bundles.isEmpty else { return }
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    for name in bundles {
      let source = products.appending(path: name, directoryHint: .isDirectory)
      let destination = resources.appending(path: name, directoryHint: .isDirectory)
      if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
      }
      try FileManager.default.copyItem(at: source, to: destination)
    }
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
