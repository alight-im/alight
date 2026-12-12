import Foundation
import Klist

/// The application-target projection of an Xcode project KCode can build
/// through SwiftPM without modifying the project checkout.
///
/// Xcode's project format is a graph of object identifiers. This reader keeps
/// that graph private and exposes only the inputs SwiftPM needs: target source
/// membership, resource membership, local package products and the Swift
/// compilation conditions that change type checking.
public struct XcodeProject: Sendable {
  /// One source or resource membership record. Xcode build files can carry
  /// platform filters (`platformFilters = (ios,)` in a modern project);
  /// copying every membership record into a synthesized package would make a
  /// native Mac application compile sources its own target excludes.
  public struct File: Sendable, Equatable {
    /// Project-root-relative file or directory path.
    public var path: String
    /// Xcode's lower-case platform filters, empty when the file is common to every platform.
    public var platformFilters: [String]

    /// Creates a file membership record.
    public init(path: String, platformFilters: [String] = []) {
      self.path = path
      self.platformFilters = platformFilters
    }

    /// Whether this record belongs to a build for `platform`.
    public func includes(on platform: Platform) -> Bool {
      guard !platformFilters.isEmpty else { return true }
      return platformFilters.contains(platform.xcodePlatformFilter)
    }
  }

  /// One native application target.
  public struct Target: Sendable, Equatable {
    /// The Xcode target name.
    public var name: String
    /// The executable product name after `PRODUCT_NAME` expansion.
    public var productName: String
    /// The Swift module/target name used in the synthesized package.
    public var moduleName: String
    /// Swift source membership, including each build file's platform filter.
    public var sourceFiles: [File]
    /// Resource membership, including each build file's platform filter.
    public var resourceFiles: [File]
    /// Project-root-relative Swift source files exactly as target membership records them.
    public var sources: [String] { sourceFiles.map(\.path) }
    /// Project-root-relative resource files and directories exactly as target membership records them.
    public var resources: [String] { resourceFiles.map(\.path) }
    /// Swift package products linked by the target.
    public var packageProducts: [String]
    /// Non-configuration compilation conditions such as `EXTENDED_ALL`.
    public var compilationConditions: [String]
    /// The target's macOS deployment target, when recorded.
    public var macOSDeploymentTarget: String?
    /// The target's iOS deployment target, when recorded.
    public var iOSDeploymentTarget: String?
    /// The target's Mac Catalyst deployment target, when recorded.
    public var macCatalystDeploymentTarget: String?
    /// Whether the target's build settings opt in to Mac Catalyst.
    public var supportsMacCatalyst: Bool
    /// Project-root-relative `Info.plist` template, when the target uses one.
    public var infoPlist: String?
    /// Bundle identifier recorded in the target's build settings.
    public var bundleIdentifier: String?
    /// Marketing version recorded in the target's build settings.
    public var version: String?
    /// Build number recorded in the target's build settings.
    public var buildNumber: String?
    /// Whether Xcode generates the application's Info.plist rather than using only a hand-written file.
    public var generatesInfoPlist: Bool
    /// Expanded `INFOPLIST_KEY_*` build settings keyed by their build-setting names.
    public var infoPlistSettings: [String: String]
    /// The app icon asset name Xcode passes to the asset compiler.
    public var appIconName: String?
    /// The global accent-color asset name Xcode passes to the asset compiler.
    public var accentColorName: String?
  }

  /// The `.xcodeproj` wrapper URL.
  public var url: URL
  /// Application targets in project order.
  public var targets: [Target]
  /// Project-root-relative StoreKit test configurations referenced by the
  /// project navigator. They are not target resources: Xcode's StoreKit
  /// harness consumes them beside the run rather than embedding them in the
  /// application bundle.
  public var storeKitConfigurations: [String]
  /// Shared scheme names plus target names. Scheme resolution is deliberately
  /// name-based; the schemes of an application project normally name their
  /// primary target, and parsing XML schemes would not add more source
  /// membership information.
  public var schemeNames: [String]

  private typealias Object = [String: Any]

  /// Reads `project.pbxproj` inside a `.xcodeproj` wrapper.
  public init(url: URL) throws {
    self.url = url
    let projectFile = url.appending(path: "project.pbxproj")
    let data = try Data(contentsOf: projectFile)
    guard let propertyList = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let objects = propertyList["objects"] as? [String: Object]
    else {
      throw KCodeError.invalidArgument("\(projectFile.path) is not an Xcode project object graph")
    }

    var parent: [String: String] = [:]
    for (identifier, object) in objects {
      guard let type = object["isa"] as? String,
            type == "PBXGroup" || type == "PBXVariantGroup"
      else { continue }
      for child in Self.strings(object["children"]) { parent[child] = identifier }
    }

    func pathComponentsLeading(to identifier: String) -> [String] {
      var components: [String] = []
      var current = parent[identifier]
      var seen: Set<String> = []
      while let group = current, seen.insert(group).inserted, let object = objects[group] {
        if let path = object["path"] as? String, !path.isEmpty {
          components.insert(path, at: 0)
        }
        current = parent[group]
      }
      return components
    }

    func referencePaths(_ identifier: String) -> [String] {
      guard let object = objects[identifier], let type = object["isa"] as? String else { return [] }
      if type == "PBXVariantGroup" {
        return Self.strings(object["children"]).flatMap(referencePaths)
      }
      guard type == "PBXFileReference",
            let sourceTree = object["sourceTree"] as? String,
            sourceTree != "BUILT_PRODUCTS_DIR",
            let path = (object["path"] as? String) ?? (object["name"] as? String),
            !path.isEmpty
      else { return [] }
      if sourceTree == "<absolute>" || path.hasPrefix("/") { return [path] }
      let components = pathComponentsLeading(to: identifier) + [path]
      return [components.joined(separator: "/")]
    }

    func buildFiles(inPhase identifier: String) -> [String] {
      guard let phase = objects[identifier] else { return [] }
      return Self.strings(phase["files"])
    }

    func platformFilters(of object: Object) -> [String] {
      var filters = Self.strings(object["platformFilters"])
      if let singular = object["platformFilter"] as? String {
        filters.append(singular)
      }
      return Self.uniqued(filters.map { $0.lowercased() })
    }

    func files(inPhase identifier: String) -> [File] {
      buildFiles(inPhase: identifier).flatMap { buildFile -> [File] in
        guard let object = objects[buildFile], let file = object["fileRef"] as? String else { return [] }
        let filters = platformFilters(of: object)
        return referencePaths(file).map { File(path: $0, platformFilters: filters) }
      }
    }

    func uniqueFiles(_ files: [File]) -> [File] {
      var seen: Set<String> = []
      return files.filter { seen.insert($0.path).inserted }
    }

    let projectRoot = url.deletingLastPathComponent()

    func baseConfigurationSettings(of configuration: Object) throws -> [String: String] {
      guard let reference = configuration["baseConfigurationReference"] as? String else { return [:] }
      guard let relativePath = referencePaths(reference).first else { return [:] }
      let file = relativePath.hasPrefix("/")
        ? URL(fileURLWithPath: relativePath)
        : projectRoot.appending(path: relativePath)
      return try Self.xcconfigSettings(at: file, projectRoot: projectRoot)
    }

    func configurationSettings(inList listIdentifier: String?) throws -> [String: String] {
      guard let listIdentifier,
            let list = objects[listIdentifier]
      else { return [:] }
      var merged: [String: String] = [:]
      for identifier in Self.strings(list["buildConfigurations"]) {
        guard let configuration = objects[identifier] else { continue }
        var values = try baseConfigurationSettings(of: configuration)
        if let targetValues = configuration["buildSettings"] as? [String: Any] {
          for (key, value) in targetValues {
            guard !key.contains("["), let string = value as? String else { continue }
            var targetValue = string
            if let inherited = values[key] {
              targetValue = targetValue.replacingOccurrences(of: "$(inherited)", with: inherited)
              targetValue = targetValue.replacingOccurrences(of: "${inherited}", with: inherited)
            }
            values[key] = targetValue
          }
        }
        for (key, string) in values {
          if merged[key] == nil || (configuration["name"] as? String) == "Debug" {
            merged[key] = string
          }
        }
      }
      return merged
    }

    func settings(for targetObject: Object, inheriting projectSettings: [String: String]) throws -> [String: String] {
      let targetSettings = try configurationSettings(inList: targetObject["buildConfigurationList"] as? String)
      var merged = projectSettings
      for (key, string) in targetSettings {
        var targetValue = string
        if let inherited = projectSettings[key] {
          targetValue = targetValue.replacingOccurrences(of: "$(inherited)", with: inherited)
          targetValue = targetValue.replacingOccurrences(of: "${inherited}", with: inherited)
        }
        merged[key] = targetValue
      }
      return merged
    }

    // PBXProject's target list is the order Xcode presents and schemes use as
    // their project context. Object identifiers are opaque hashes, so sorting
    // them can invert sibling applications (Food Truck orders its simple target
    // ahead of Food Truck All while the identifiers sort in the opposite order).
    let projectObject = objects.values.first { $0["isa"] as? String == "PBXProject" }
    let projectTargetOrder = projectObject.flatMap { Self.strings($0["targets"]) } ?? []
    let projectSettings = try configurationSettings(inList: projectObject?["buildConfigurationList"] as? String)
    let targetIdentifiers = Self.uniqued(projectTargetOrder + objects.keys.sorted())

    var targets: [Target] = []
    for identifier in targetIdentifiers {
      guard let object = objects[identifier],
            object["isa"] as? String == "PBXNativeTarget",
            object["productType"] as? String == "com.apple.product-type.application",
            let name = object["name"] as? String
      else { continue }
      let settings = try settings(for: object, inheriting: projectSettings)
      let phases = Self.strings(object["buildPhases"])
      let sources = phases.flatMap { phase -> [File] in
        guard objects[phase]?["isa"] as? String == "PBXSourcesBuildPhase" else { return [] }
        return files(inPhase: phase)
      }
      let resources = phases.flatMap { phase -> [File] in
        guard objects[phase]?["isa"] as? String == "PBXResourcesBuildPhase" else { return [] }
        return files(inPhase: phase)
      }
      let packageProducts = Self.strings(object["packageProductDependencies"]).compactMap { dependency in
        objects[dependency]?["productName"] as? String
      }
      var buildVariables = settings
      buildVariables["TARGET_NAME"] = name
      let rawProductName = settings["PRODUCT_NAME"] ?? (object["productName"] as? String) ?? name
      buildVariables["PRODUCT_NAME"] = rawProductName
      let productName = Self.expandingBuildVariables(rawProductName, variables: buildVariables)
      let conditions = Self.expandingBuildVariables(
        settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ?? "", variables: buildVariables)
        .split(whereSeparator: \.isWhitespace).map(String.init)
        .filter { !$0.hasPrefix("$(") && $0 != "DEBUG" && $0 != "RELEASE" }
      func expanded(_ value: String?) -> String? {
        value.map { Self.expandingBuildVariables($0, variables: buildVariables) }
      }
      let infoPlistSettings = settings.reduce(into: [String: String]()) { result, pair in
        guard pair.key.hasPrefix("INFOPLIST_KEY_") else { return }
        result[pair.key] = Self.expandingBuildVariables(pair.value, variables: buildVariables)
      }
      targets.append(Target(
        name: name,
        productName: productName,
        moduleName: Self.moduleName(for: name),
        sourceFiles: uniqueFiles(sources),
        resourceFiles: uniqueFiles(resources),
        packageProducts: Self.uniqued(packageProducts),
        compilationConditions: Self.uniqued(conditions),
        macOSDeploymentTarget: settings["MACOSX_DEPLOYMENT_TARGET"],
        iOSDeploymentTarget: settings["IPHONEOS_DEPLOYMENT_TARGET"],
        macCatalystDeploymentTarget: settings["MACCATALYST_DEPLOYMENT_TARGET"],
        supportsMacCatalyst: Self.truthyBuildSetting(expanded(settings["SUPPORTS_MACCATALYST"])),
        infoPlist: expanded(settings["INFOPLIST_FILE"]),
        bundleIdentifier: expanded(settings["PRODUCT_BUNDLE_IDENTIFIER"]),
        version: expanded(settings["MARKETING_VERSION"]),
        buildNumber: expanded(settings["CURRENT_PROJECT_VERSION"]),
        generatesInfoPlist: Self.truthyBuildSetting(expanded(settings["GENERATE_INFOPLIST_FILE"])),
        infoPlistSettings: infoPlistSettings,
        appIconName: expanded(settings["ASSETCATALOG_COMPILER_APPICON_NAME"]),
        accentColorName: expanded(settings["ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME"])
      ))
    }
    self.targets = targets

    var configurations: [String] = []
    for identifier in objects.keys.sorted()
    where objects[identifier]?["isa"] as? String == "PBXFileReference" {
      configurations += referencePaths(identifier).filter {
        URL(fileURLWithPath: $0).pathExtension == "storekit"
      }
    }
    storeKitConfigurations = Self.uniqued(configurations).sorted()

    var schemes = targets.map(\.name)
    let sharedSchemes = url.appending(path: "xcshareddata/xcschemes", directoryHint: .isDirectory)
    if let names = try? FileManager.default.contentsOfDirectory(atPath: sharedSchemes.path) {
      schemes += names.filter { $0.hasSuffix(".xcscheme") }.map { String($0.dropLast(".xcscheme".count)) }
    }
    schemeNames = Self.uniqued(schemes).sorted()
  }

  /// Looks up an application target by its Xcode target or product name.
  public func target(named name: String) -> Target? {
    targets.first { $0.name == name || $0.productName == name || $0.moduleName == name }
  }

  /// Writes a fresh SwiftPM package representing the application targets.
  ///
  /// The checkout remains untouched. Sources and local package directories
  /// are copied byte-for-byte into KCode-controlled derived data. Xcode
  /// application resources are copied beside the synthesized package rather
  /// than declared as SwiftPM target resources: they belong to the final
  /// `.app`'s main bundle, while SwiftPM target resources would become a
  /// `Bundle.module` bundle the unchanged application source never consults.
  /// The generated manifest and project configuration are the only synthesized
  /// source artifacts.
  public func synthesizePackage(
    in store: DerivedDataStore, platform requestedPlatform: Platform? = nil, kiosTreePath: String? = nil
  ) throws -> URL {
    guard !targets.isEmpty else {
      throw KCodeError.unsupportedOption("\(url.lastPathComponent) declares no application targets KCode can build")
    }
    // KCode's default application build is its host macOS build, matching the
    // unvarianted host destination used everywhere else in the driver. Passing
    // an iOS-family destination selects that platform's membership instead.
    let platform = requestedPlatform ?? .macOS
    let packageIdentity = "\(url.standardizedFileURL.path)\u{0}\(platform.xcodePlatformFilter)"
    let packageRoot = store.root
      .appending(path: "XcodeProjects", directoryHint: .isDirectory)
      .appending(path: "\(url.deletingPathExtension().lastPathComponent)-\(DerivedDataStore.fingerprint(packageIdentity))", directoryHint: .isDirectory)
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: packageRoot.path) {
      try fileManager.removeItem(at: packageRoot)
    }
    try fileManager.createDirectory(at: packageRoot, withIntermediateDirectories: true)
    if let kiosTreePath {
      // The synthesized package lives in derived data rather than beside the
      // project, so ancestor lookup cannot rediscover the workspace's KiOS
      // tree. Pin the tree chosen at conversion time in the generated
      // package's ordinary project configuration.
      try Klist.write(["KiOSTree": kiosTreePath], to: packageRoot.appending(path: ProjectConfig.fileName))
    }

    let projectRoot = url.deletingLastPathComponent()
    var localPackages: Set<String> = []
    for product in Self.uniqued(targets.flatMap(\.packageProducts)) {
      let source = projectRoot.appending(path: product, directoryHint: .isDirectory)
      guard fileManager.fileExists(atPath: source.appending(path: "Package.swift").path) else {
        throw KCodeError.unsupportedOption(
          "Xcode package product \(product) is not a local package beside \(url.lastPathComponent); remote project package references are not supported yet"
        )
      }
      try Self.copyDirectoryContents(from: source, to: packageRoot.appending(path: product, directoryHint: .isDirectory))
      localPackages.insert(product)
    }

    // A StoreKit configuration is harness input rather than application
    // content. Copying project references into derived data lets a run select
    // the unchanged checkout's local storefront without altering either the
    // upstream project or the final bundle's resource membership.
    let storeKitConfigurationRoot = packageRoot.appending(
      path: "StoreKitConfiguration", directoryHint: .isDirectory)
    for configuration in storeKitConfigurations {
      let source = configuration.hasPrefix("/")
        ? URL(fileURLWithPath: configuration)
        : projectRoot.appending(path: configuration)
      let destinationName = configuration.hasPrefix("/")
        ? URL(fileURLWithPath: configuration).lastPathComponent
        : configuration
      try copyProjectItem(
        from: source, named: destinationName, reporting: configuration,
        to: storeKitConfigurationRoot)
    }

    for target in targets {
      let targetDirectory = packageRoot.appending(path: "Sources/\(target.moduleName)", directoryHint: .isDirectory)
      for source in target.sourceFiles where source.includes(on: platform) {
        try copyProjectItem(named: source.path, from: projectRoot, to: targetDirectory)
      }
      let applicationResources = packageRoot
        .appending(path: "ApplicationResources/\(target.moduleName)", directoryHint: .isDirectory)
      for resource in target.resourceFiles where resource.includes(on: platform) {
        try copyProjectResource(
          named: resource.path,
          from: projectRoot,
          to: applicationResources
        )
      }
      if target.infoPlist != nil || target.generatesInfoPlist || !target.infoPlistSettings.isEmpty {
        var plist: [String: Any] = [:]
        if let infoPlist = target.infoPlist {
          let source = infoPlist.hasPrefix("/")
            ? URL(fileURLWithPath: infoPlist)
            : projectRoot.appending(path: infoPlist)
          guard fileManager.fileExists(atPath: source.path) else {
            throw KCodeError.invalidArgument("Xcode project Info.plist \(infoPlist) does not exist at \(source.path)")
          }
          var format = PropertyListSerialization.PropertyListFormat.xml
          let object = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: source), options: [], format: &format)
          guard let template = object as? [String: Any] else {
            throw KCodeError.invalidArgument("Xcode project Info.plist \(source.path) does not contain a plist dictionary")
          }
          plist = template
        }
        Self.mergeInfoPlistSettings(target.infoPlistSettings, into: &plist)
        if platform == .macOS,
           plist["LSMinimumSystemVersion"] == nil,
           let deployment = target.macOSDeploymentTarget,
           !deployment.isEmpty {
          // Xcode writes the target's macOS deployment version into a native Mac app's bundle.
          // Leaving KCode's later fallback at the current SDK major version would make LaunchServices
          // refuse the unchanged app on the older macOS versions the project explicitly supports.
          plist["LSMinimumSystemVersion"] = deployment
        }
        let applicationInfo = packageRoot.appending(path: "ApplicationInfo", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: applicationInfo, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: applicationInfo.appending(path: "\(target.moduleName).plist"))
      }
    }

    try manifest(localPackages: localPackages).write(
      to: packageRoot.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
    return packageRoot
  }

  private func copyProjectItem(named relativePath: String, from projectRoot: URL, to destinationRoot: URL) throws {
    let source: URL
    if relativePath.hasPrefix("/") {
      source = URL(fileURLWithPath: relativePath)
    } else {
      source = projectRoot.appending(path: relativePath)
    }
    try copyProjectItem(from: source, named: relativePath, reporting: relativePath, to: destinationRoot)
  }

  /// Copies one resource with Xcode application-bundle layout rather than
  /// the project navigator's group hierarchy. Ordinary file resources land
  /// at the bundle root; localized resources keep only their `.lproj`
  /// directory, and directory resources keep their own directory name.
  private func copyProjectResource(named relativePath: String, from projectRoot: URL, to destinationRoot: URL) throws {
    let source: URL
    let destinationName: String
    if relativePath.hasPrefix("/") {
      source = URL(fileURLWithPath: relativePath)
      let localization = source.deletingLastPathComponent().lastPathComponent
      destinationName = localization.hasSuffix(".lproj")
        ? "\(localization)/\(source.lastPathComponent)"
        : source.lastPathComponent
    } else {
      source = projectRoot.appending(path: relativePath)
      let components = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
      if components.count >= 2,
         components[components.count - 2].hasSuffix(".lproj"),
         let fileName = components.last,
         let localization = components.dropLast().last {
        destinationName = "\(localization)/\(fileName)"
      } else {
        destinationName = components.last ?? relativePath
      }
    }
    try copyProjectItem(from: source, named: destinationName, reporting: relativePath, to: destinationRoot)
  }

  private func copyProjectItem(from source: URL, named destinationName: String, reporting relativePath: String, to destinationRoot: URL) throws {
    let destination = destinationRoot.appending(path: destinationName)
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: source.path) else {
      throw KCodeError.invalidArgument("Xcode project member \(relativePath) does not exist at \(source.path)")
    }
    try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    if fileManager.fileExists(atPath: destination.path) {
      try fileManager.removeItem(at: destination)
    }
    try fileManager.copyItem(at: source, to: destination)
  }

  private func manifest(localPackages: Set<String>) -> String {
    func quoted(_ string: String) -> String {
      var result = string.replacingOccurrences(of: "\\", with: "\\\\")
      result = result.replacingOccurrences(of: "\"", with: "\\\"")
      return "\"\(result)\""
    }
    let projectName = url.deletingPathExtension().lastPathComponent
    let allMacOS = targets.compactMap(\.macOSDeploymentTarget).min()
    let allIOS = targets.compactMap(\.iOSDeploymentTarget).min()
    let allMacCatalyst = targets.compactMap(\.macCatalystDeploymentTarget).min()
    var platforms: [String] = []
    if let allMacOS { platforms.append(".macOS(\(quoted(allMacOS)))") }
    if let allIOS { platforms.append(".iOS(\(quoted(allIOS)))") }
    if let allMacCatalyst { platforms.append(".macCatalyst(\(quoted(allMacCatalyst)))") }

    var lines = [
      "// swift-tools-version: 6.4",
      "import PackageDescription",
      "",
      "// Generated by KCode from \(url.lastPathComponent). Do not edit; the Xcode project is the input.",
      "let package = Package(",
      "  name: \(quoted(projectName)),",
      "  defaultLocalization: \"en\",",
    ]
    if !platforms.isEmpty {
      lines.append("  platforms: [\(platforms.joined(separator: ", "))],")
    }
    var productNameCounts: [String: Int] = [:]
    for target in targets {
      productNameCounts[target.productName, default: 0] += 1
    }
    lines.append("  products: [")
    for target in targets {
      // Xcode allows sibling targets such as Food Truck and Food Truck All to share one
      // PRODUCT_NAME. SwiftPM product names are keys in one package, so only the unambiguous
      // case keeps PRODUCT_NAME; a collision falls back to the target name that its scheme uses.
      let productName = productNameCounts[target.productName] == 1 ? target.productName : target.name
      lines.append("    .executable(name: \(quoted(productName)), targets: [\(quoted(target.moduleName))]),")
    }
    lines.append("  ],")
    if !localPackages.isEmpty {
      lines.append("  dependencies: [")
      for package in localPackages.sorted() {
        lines.append("    .package(path: \(quoted(package))),")
      }
      lines.append("  ],")
    }
    lines.append("  targets: [")
    for target in targets {
      lines.append("    .executableTarget(")
      lines.append("      name: \(quoted(target.moduleName)),")
      if !target.packageProducts.isEmpty {
        lines.append("      dependencies: [")
        for product in target.packageProducts {
          lines.append("        .product(name: \(quoted(product)), package: \(quoted(product))),")
        }
        lines.append("      ],")
      }
      lines.append("      path: \(quoted("Sources/\(target.moduleName)")),")
      if !target.compilationConditions.isEmpty {
        let defines = target.compilationConditions.map { ".define(\(quoted($0)))" }.joined(separator: ", ")
        lines.append("      swiftSettings: [\(defines)]")
      }
      lines.append("    ),")
    }
    lines.append("  ],")
    lines.append("  swiftLanguageModes: [.v5]")
    lines.append(")")
    lines.append("")
    return lines.joined(separator: "\n")
  }

  /// Merges Xcode's typed `INFOPLIST_KEY_*` settings into one application
  /// plist. Xcode's build settings are strings, while the plist keys they
  /// generate have Boolean or array types; the two small type tables here are
  /// the keys Xcode's build system declares with those types. Unknown keys
  /// remain strings, matching the plain-key default.
  private static func mergeInfoPlistSettings(_ settings: [String: String], into plist: inout [String: Any]) {
    let booleanKeys: Set<String> = [
      "GCSupportsControllerUserInteraction",
      "GCSupportsGameMode",
      "ITSAppUsesNonExemptEncryption",
      "LSBackgroundOnly",
      "LSSupportsOpeningDocumentsInPlace",
      "LSUIElement",
      "MetalCaptureEnabled",
      "NSSupportsLiveActivities",
      "NSSupportsLiveActivitiesFrequentUpdates",
      "UIApplicationSupportsIndirectInputEvents",
      "UIRequiresFullScreen",
      "UIStatusBarHidden",
      "UISupportsDocumentBrowser",
      "WKRunsIndependentlyOfCompanionApp",
      "WKWatchOnly",
    ]
    let stringListKeys: Set<String> = [
      "UIRequiredDeviceCapabilities",
      "UISupportedInterfaceOrientations",
      "UISupportedInterfaceOrientations~ipad",
      "UISupportedInterfaceOrientations~iphone",
      "WKSupportsLiveActivityLaunchAttributeTypes",
    ]

    for (setting, rawValue) in settings {
      guard setting.hasPrefix("INFOPLIST_KEY_") else { continue }
      var key = String(setting.dropFirst("INFOPLIST_KEY_".count))
      if key.hasSuffix("_Generation") {
        guard truthyBuildSetting(rawValue) else { continue }
        let generatedKey = String(key.dropLast("_Generation".count))
        if generatedKey == "UIApplicationSceneManifest" {
          plist[generatedKey] = ["UIApplicationSupportsMultipleScenes": true]
        } else {
          plist[generatedKey] = [String: Any]()
        }
        continue
      }
      if key.hasSuffix("_iPad") {
        key = key.dropLast("_iPad".count) + "~ipad"
      } else if key.hasSuffix("_iPhone") {
        key = key.dropLast("_iPhone".count) + "~iphone"
      }
      if booleanKeys.contains(key) {
        plist[key] = truthyBuildSetting(rawValue)
      } else if stringListKeys.contains(key) {
        plist[key] = rawValue.split(whereSeparator: \.isWhitespace).map(String.init)
      } else {
        plist[key] = rawValue
      }
    }
  }

  /// Xcode's affirmative spellings in a Boolean build-setting value.
  private static func truthyBuildSetting(_ value: String?) -> Bool {
    switch value?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
    case "YES", "TRUE", "1": return true
    default: return false
    }
  }

  private static func copyDirectoryContents(from source: URL, to destination: URL) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
    for child in try fileManager.contentsOfDirectory(atPath: source.path) {
      guard child != ".build", child != ".git", child != ".swiftpm" else { continue }
      let childSource = source.appending(path: child)
      let childDestination = destination.appending(path: child)
      let attributes = try fileManager.attributesOfItem(atPath: childSource.path)
      if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
        throw KCodeError.unsupportedOption("local package member \(childSource.path) is a symbolic link")
      }
      var isDirectory: ObjCBool = false
      if fileManager.fileExists(atPath: childSource.path, isDirectory: &isDirectory), isDirectory.boolValue {
        try copyDirectoryContents(from: childSource, to: childDestination)
      } else {
        try fileManager.copyItem(at: childSource, to: childDestination)
      }
    }
  }

  private static func moduleName(for targetName: String) -> String {
    let filtered = String(targetName.filter { $0.isLetter || $0.isNumber || $0 == "_" })
    guard !filtered.isEmpty else { return "XcodeApplication" }
    if filtered.first?.isNumber == true { return "_" + filtered }
    return filtered
  }

  /// Reads one xcconfig file's unconditional variable assignments, following
  /// `#include` in file order. Conditional assignments are skipped rather than
  /// guessed: KCode's project reader merges configurations before it knows
  /// every Xcode conditioning dimension.
  private static func xcconfigSettings(
    at file: URL,
    projectRoot: URL? = nil,
    resolving: Set<URL> = []
  ) throws -> [String: String] {
    let canonicalFile = file.standardizedFileURL
    guard !resolving.contains(canonicalFile) else {
      throw KCodeError.invalidArgument("Xcode base configuration \(file.path) includes itself recursively")
    }
    var resolving = resolving
    resolving.insert(canonicalFile)

    let text: String
    do {
      text = try String(contentsOf: file, encoding: .utf8)
    } catch {
      throw KCodeError.invalidArgument("Xcode base configuration \(file.path) cannot be read: \(error)")
    }

    var logicalLines: [String] = []
    var pending = ""
    for physicalLine in text.components(separatedBy: .newlines) {
      var line = physicalLine
      if line.hasSuffix("\\") {
        line.removeLast()
        pending += line
        continue
      }
      logicalLines.append(pending + line)
      pending = ""
    }
    if !pending.isEmpty { logicalLines.append(pending) }

    var settings: [String: String] = [:]
    for logicalLine in logicalLines {
      let line = strippingXCconfigComment(from: logicalLine).trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      if line.hasPrefix("#include") {
        var includeText = line.dropFirst("#include".count).trimmingCharacters(in: .whitespaces)
        var includeIsOptional = false
        if includeText.first == "?" {
          includeIsOptional = true
          includeText = includeText.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        let includePath: String?
        if includeText.count >= 2, includeText.first == "\"", includeText.last == "\"" {
          includePath = String(includeText.dropFirst().dropLast())
        } else if includeText.count >= 2, includeText.first == "<", includeText.last == ">" {
          includePath = String(includeText.dropFirst().dropLast())
        } else {
          includePath = nil
        }
        guard let includePath else {
          throw KCodeError.invalidArgument("Xcode base configuration \(file.path) has a malformed include: \(line)")
        }
        var variables: [String: String] = [:]
        if let projectRoot {
          variables["SRCROOT"] = projectRoot.path
          variables["PROJECT_DIR"] = projectRoot.path
        }
        let expandedPath = expandingBuildVariables(includePath, variables: variables)
        let includedFile = expandedPath.hasPrefix("/")
          ? URL(fileURLWithPath: expandedPath)
          : file.deletingLastPathComponent().appending(path: expandedPath)
        guard FileManager.default.fileExists(atPath: includedFile.path) else {
          if includeIsOptional { continue }
          throw KCodeError.invalidArgument(
            "Xcode base configuration \(file.path) includes missing file \(includedFile.path)")
        }
        for (key, value) in try xcconfigSettings(
          at: includedFile, projectRoot: projectRoot, resolving: resolving) {
          settings[key] = value
        }
        continue
      }
      guard !line.hasPrefix("#") else { continue }
      guard let equals = line.firstIndex(of: "=") else { continue }
      let key = line[..<equals].trimmingCharacters(in: .whitespaces)
      guard !key.isEmpty, !key.contains("[") else { continue }
      var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
      if value.count >= 2, value.first == "\"", value.last == "\"" {
        value.removeFirst()
        value.removeLast()
      }
      settings[key] = value
    }
    return settings
  }

  /// Removes an xcconfig `//` comment while keeping the same characters inside
  /// a quoted value. The format has no escape for a quote inside that value.
  private static func strippingXCconfigComment(from line: String) -> String {
    var quoted = false
    var index = line.startIndex
    while index < line.endIndex {
      let character = line[index]
      if character == "\"" { quoted.toggle() }
      if character == "/", !quoted {
        let next = line.index(after: index)
        if next < line.endIndex, line[next] == "/" {
          return String(line[..<index])
        }
      }
      index = line.index(after: index)
    }
    return line
  }

  /// Expands Xcode's `$(VARIABLE)` and `${VARIABLE}` spellings recursively in
  /// a target build-setting value. Undefined and cyclic variables expand empty,
  /// as they do in Xcode; the caller supplies target/product names and the
  /// settings inherited from the configuration's xcconfig file.
  private static func expandingBuildVariables(
    _ value: String, variables: [String: String], resolving: Set<String> = []
  ) -> String {
    var result = ""
    var index = value.startIndex
    while index < value.endIndex {
      guard value[index] == "$" else {
        result.append(value[index])
        index = value.index(after: index)
        continue
      }
      let open = value.index(after: index)
      guard open < value.endIndex, value[open] == "(" || value[open] == "{" else {
        result.append(value[index])
        index = open
        continue
      }
      let closeCharacter: Character = value[open] == "(" ? ")" : "}"
      guard let close = value[open...].firstIndex(of: closeCharacter) else {
        result.append(contentsOf: value[index...])
        break
      }
      let variable = String(value[value.index(after: open)..<close])
      if !resolving.contains(variable), let raw = variables[variable] {
        var nested = resolving
        nested.insert(variable)
        result += expandingBuildVariables(raw, variables: variables, resolving: nested)
      }
      index = value.index(after: close)
    }
    return result
  }

  private static func strings(_ value: Any?) -> [String] {
    (value as? [Any])?.compactMap { $0 as? String } ?? []
  }

  private static func uniqued(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    return values.filter { seen.insert($0).inserted }
  }
}

extension Platform {
  /// Xcode's lower-case `platformFilter` spelling for this destination
  /// platform. Device and simulator shares one OS filter, while Catalyst is
  /// deliberately separate from iOS because Xcode uses that distinction for
  /// iOS-only source files whose APIs Catalyst does not carry.
  var xcodePlatformFilter: String {
    switch self {
    case .macOS: return "macos"
    case .macCatalyst: return "maccatalyst"
    case .iOS, .iOSSimulator: return "ios"
    case .tvOS, .tvOSSimulator: return "tvos"
    case .watchOS, .watchOSSimulator: return "watchos"
    case .visionOS, .visionOSSimulator: return "xros"
    }
  }
}
