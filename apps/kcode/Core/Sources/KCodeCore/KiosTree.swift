import Foundation

/// A KiOS source tree: a `kios/` directory whose `K*` children are
/// SwiftPM packages — the frameworks `--kios-modules`, SDKs and the
/// framework aliases are made of.
///
/// Located by `kcode kios` and `kcode.klist`'s `KiOSTree` key; building it
/// produces a real `.sdk` (a `usr/lib/kios` of `.swiftmodule`s plus an
/// `SDKSettings.klist`) a build can compile against.
public struct KiosTree: Sendable {
  /// The tree's root directory.
  public var url: URL

  /// A tree at `url`, or nil when it does not look like one (a directory
  /// holding at least one `K*` directory with a `Package.swift`).
  public init?(at url: URL) {
    guard !Self.packages(in: url).isEmpty else { return nil }
    self.url = url
  }

  /// The framework packages in the tree, sorted by name.
  public var packages: [URL] { Self.packages(in: url) }

  /// The umbrella target whose dependency closure is the open-source
  /// Foundation stack. Framework packages import `Foundation` without
  /// declaring it in their manifests, so the umbrella builds this target
  /// before the full graph: otherwise a sibling framework can compile before
  /// `Foundation.swiftmodule` exists and silently bind to the platform's
  /// Foundation instead.
  static let openSourceFoundationBootstrapTarget = "KiosFoundationBootstrap"

  /// The umbrella target whose dependency closure is only the portable
  /// CoreFoundation Swift module. It must compile before KCoreGraphics and
  /// replacement Foundation because Foundation's package depends on
  /// KCoreGraphics while KCoreGraphics and Foundation both import the
  /// CoreFoundation overlay.
  static let openSourceCoreFoundationBootstrapTarget = "KiosCoreFoundationBootstrap"

  /// The CoreFoundation bootstrap build for one umbrella request, inheriting
  /// the build's platform, configuration, toolchain, build system and flags.
  static func openSourceCoreFoundationBootstrapRequest(
    for request: BuildRequest,
    packages: [String]
  ) -> BuildRequest? {
    guard packages.contains("KFoundation") else { return nil }
    var bootstrap = request
    bootstrap.product = nil
    bootstrap.target = openSourceCoreFoundationBootstrapTarget
    return bootstrap
  }

  /// The bootstrap build for one umbrella request, inheriting the build's
  /// platform, configuration, toolchain, build system and compiler flags.
  static func openSourceFoundationBootstrapRequest(
    for request: BuildRequest,
    packages: [String]
  ) -> BuildRequest? {
    guard packages.contains("KFoundation") else { return nil }
    var bootstrap = request
    bootstrap.product = nil
    bootstrap.target = openSourceFoundationBootstrapTarget
    return bootstrap
  }

  /// An Apple underscore-prefixed SwiftUI integration module. Apple ships
  /// this API as a module separate from its framework, while the KiOS
  /// framework module carries the implementation; the SDK umbrella can build
  /// a small re-export module when the framework package does not already
  /// ship one. These modules must not become `-module-alias` entries: the
  /// compiler rejects two aliases with the same underlying module, and the
  /// framework itself is already aliased.
  struct AppleSwiftUIIntegrationModule: Sendable, Equatable {
    /// The Apple module name source imports, such as `_PhotosUI_SwiftUI`.
    var module: String
    /// The KiOS product holding the implementation.
    var frameworkProduct: String
    /// The KiOS package providing `frameworkProduct`.
    var frameworkPackage: String
  }

  /// The SwiftUI integration modules Harmony's dependency graph imports.
  static let appleSwiftUIIntegrationModules: [AppleSwiftUIIntegrationModule] = [
    AppleSwiftUIIntegrationModule(
      module: "_AuthenticationServices_SwiftUI",
      frameworkProduct: "KAuthenticationServices",
      frameworkPackage: "KAuthenticationServices"),
    AppleSwiftUIIntegrationModule(
      module: "_PhotosUI_SwiftUI",
      frameworkProduct: "KPhotosUI",
      frameworkPackage: "KPhotosUI"),
  ]

  /// The integration modules missing from an umbrella graph whose included
  /// products are `productsByPackage` (keyed by package directory name). A
  /// module is generated only when its framework product is in the graph and
  /// no included package already ships a product with the integration
  /// module's name, as KAuthenticationServices presently does.
  static func missingAppleSwiftUIIntegrationModules(
    productsByPackage: [String: [String]]
  ) -> [AppleSwiftUIIntegrationModule] {
    appleSwiftUIIntegrationModules.filter { integration in
      guard productsByPackage[integration.frameworkPackage]?.contains(integration.frameworkProduct) == true
      else { return false }
      return !productsByPackage.values.contains { products in
        products.contains(integration.module)
      }
    }
  }

  /// The packages whose target interface trees a built module set stages.
  /// Besides the built frameworks, open-source Foundation, its C shims and
  /// the other support packages the umbrella graph compiles live under
  /// `ThirdParty` even though they are dependencies rather than `K*`
  /// framework folders. Those support interfaces join the module set only
  /// when KFoundation built: a narrow framework set that still uses the
  /// platform Foundation must not shadow the platform's CoreFoundation
  /// module with the vendored replacement's headers.
  func clangModulePackages(built: [String]) throws -> [URL] {
    let frameworks = packages.filter { built.contains($0.lastPathComponent) }
    guard built.contains("KFoundation") else { return frameworks }
    return frameworks + (try Self.vendoredPackages(in: url))
  }

  /// Direct children of `ThirdParty` that are SwiftPM packages, sorted by
  /// name. A directory of source artifacts without a manifest is not one.
  static func vendoredPackages(in tree: URL) throws -> [URL] {
    let thirdParty = tree.appending(path: "ThirdParty", directoryHint: .isDirectory)
    guard FileManager.default.fileExists(atPath: thirdParty.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: thirdParty.path)
      .filter { !$0.hasPrefix(".") }
      .map { thirdParty.appending(path: $0, directoryHint: .isDirectory) }
      .filter {
        FileManager.default.fileExists(atPath: $0.appending(path: "Package.swift").path)
      }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// The macro module a SwiftPM compiler-tool executable implements, from
  /// its `<module>-tool` file name (`<module>-tool.exe` on Windows); nil
  /// for every other artifact.
  static func compilerToolModuleName(_ fileName: String) -> String? {
    var name = fileName
    if name.hasSuffix(".exe") {
      name.removeLast(".exe".count)
    }
    guard name.hasSuffix("-tool") else { return nil }
    name.removeLast("-tool".count)
    return name.isEmpty ? nil : name
  }

  /// The `K*` directories inside `directory` that hold a `Package.swift`.
  static func packages(in directory: URL) -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    let entries: [String]
    do {
      entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    } catch {
      Console.standard("note: could not list a possible KiOS tree at \(directory.path): \(error)")
      return []
    }
    return entries
      .filter { $0.hasPrefix("K") && !$0.hasPrefix(".") }
      .map { directory.appending(path: $0, directoryHint: .isDirectory) }
      .filter {
        FileManager.default.fileExists(atPath: $0.appending(path: "Package.swift").path)
      }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// Finds the KiOS tree for a package: `KCODE_KIOS`, then `kcode.klist`'s
  /// `KiOSTree`, then a `kios/` directory beside the package or any of
  /// its ancestors (a package at `…/tessera/apps/foo` finds
  /// `…/tessera/kios`).
  public static func locate(
    from package: URL,
    config: ProjectConfig? = nil,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> KiosTree? {
    for path in [environment["KCODE_KIOS"], config?.kiosTree] {
      guard let path, !path.isEmpty else { continue }
      return KiosTree(at: URL(fileURLWithPath: path))
    }
    var ancestor = package.standardizedFileURL
    while true {
      if let tree = KiosTree(at: ancestor.appending(path: "kios", directoryHint: .isDirectory)) {
        return tree
      }
      guard ancestor.pathComponents.count > 1 else { return nil }
      let parent = ancestor.deletingLastPathComponent().standardizedFileURL
      guard parent.pathComponents.count < ancestor.pathComponents.count else { return nil }
      ancestor = parent
    }
  }

  /// Swift compiler arguments forwarded through `-Xswiftc` in a raw SwiftPM
  /// argument list. Build-level options are deliberately not included.
  static func forwardedSwiftCompilerArguments(_ arguments: [String]) -> [String] {
    var compilerArguments: [String] = []
    var index = arguments.startIndex
    while index < arguments.endIndex {
      if arguments[index] == "-Xswiftc", arguments.index(after: index) < arguments.endIndex {
        compilerArguments.append(arguments[arguments.index(after: index)])
        index = arguments.index(index, offsetBy: 2)
      } else {
        index = arguments.index(after: index)
      }
    }
    return compilerArguments
  }

  /// SwiftPM arguments every framework-set build carries before caller-supplied flags.
  static func frameworkBuildSwiftFlags(_ callerFlags: [String]) -> [String] {
    var flags: [String] = []

    // SwiftPM's default swiftbuild planning can otherwise combine several primary files in one frontend and
    // carry `-g` into it even when caller-supplied `-Xswiftc` flags ask otherwise. The integrated driver and
    // SwiftPM's own debug-info setting are therefore build-plan inputs, not compiler-forwarded flags: they keep
    // large framework targets memory-bounded without suppressing or weakening diagnostics. A caller that
    // deliberately supplies a debug-info setting replaces the default.
    if !callerFlags.contains("--use-integrated-swift-driver") {
      flags.append("--use-integrated-swift-driver")
    }
    if !callerFlags.contains("-debug-info-format") {
      flags += ["-debug-info-format", "none"]
    }

    // KiOS framework modules are an ABI-carrying Apple-framework replacement, not package-private build products.
    // Library evolution is therefore part of the framework-set build itself rather than a caller-supplied option.
    flags += ["-Xswiftc", "-enable-library-evolution"]

    // SwiftBuild appends its own `-enable-batch-mode` and `-j` after forwarded compiler flags, so forwarding
    // `-disable-batch-mode` or `-j 1` does not survive build planning. A batch size limit of one does survive:
    // batching remains enabled in name, but every frontend receives exactly one primary file while `--jobs`
    // continues to control SwiftPM's independent operation concurrency. Explicit caller-supplied batching replaces this
    // default.
    let compilerFlags = forwardedSwiftCompilerArguments(callerFlags)
    let batchControlFlags: Set<String> = [
      "-enable-batch-mode", "-driver-batch-count", "-driver-batch-size-limit",
    ]
    if !compilerFlags.contains(where: batchControlFlags.contains) {
      flags += ["-Xswiftc", "-driver-batch-size-limit", "-Xswiftc", "1"]
    }
    return flags + callerFlags
  }

  /// Compile inputs that make the umbrella's own Foundation replacement
  /// visible to the framework-set build. The define selects the source
  /// branches that cannot use the platform Foundation or CoreFoundation;
  /// the C shim and ICU module inputs are the ones the replacement
  /// Foundation's serialized module references. `icuModuleMap` is nil only
  /// on the first bootstrap compile, before SwiftPM has generated it.
  static func openSourceFoundationCompileFlags(
    tree: URL,
    scratchDirectory: URL,
    sqliteModuleMap: URL?,
    icuModuleMap: URL?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String] {
    let icuPackage = environment["KIOS_FOUNDATION_ICU_PATH"].flatMap { path in
      path.isEmpty ? nil : URL(fileURLWithPath: path)
    } ?? scratchDirectory.appending(path: "checkouts/swift-foundation-icu", directoryHint: .isDirectory)
    let cshims = tree.appending(
      path: "ThirdParty/swift-foundation/Sources/_FoundationCShims/include/module.modulemap")
    var flags = [
      "-Xswiftc", "-DKIOS_OPEN_SOURCE_FOUNDATION",
      "-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-objc-attr-requires-foundation-module",
      "-Xcc", "-I\(icuPackage.appending(path: "icuSources/include", directoryHint: .isDirectory).path)",
    ]
    if let icuModuleMap {
      flags += ["-Xcc", "-fmodule-map-file=\(icuModuleMap.path)"]
    }
    flags += SwiftPMDriver.curlIncludeFlags(environment: environment)
    if let sqliteModuleMap {
      flags += ["-Xcc", "-fmodule-map-file=\(sqliteModuleMap.path)"]
    }
    flags += ["-Xcc", "-fmodule-map-file=\(cshims.path)"]
    return flags
  }

  /// Builds every framework package in the tree and collects its
  /// `.swiftmodule`s, libraries, aggregate object archives, C target header
  /// modules and host compiler-plugin tools into `<sdk>/usr/lib/kios`, writing an
  /// `SDKSettings.klist` at `<sdk>` when
  /// it has none — the output is an SDK `kcode sdk list` and `--sdk` can
  /// use immediately.
  ///
  /// The tree is built as ONE SwiftPM graph: a generated umbrella package
  /// (`umbrellaPackage(in:)`) depends on every framework's library
  /// products, so each module — and shared dependencies like swift-syntax —
  /// compiles once. Building each package on its own recompiled every
  /// dependency per package, which for a tree this size never finished. When
  /// the graph carries KFoundation, its bootstrap target is built first:
  /// framework packages import `Foundation` without a manifest edge, and the
  /// first pass makes the vendored module available before any sibling can
  /// bind that import to the platform SDK.
  ///
  /// `configuration`, `buildSystem`, `toolchain`, `jobs` and `extraSwiftFlags`
  /// (raw `swift build` arguments, such as `-Xswiftc -O`) apply to the
  /// whole graph. Packages named in
  /// `excluding` stay out of it: one graph resolves every dependency once,
  /// so two packages that pin a shared dependency to incompatible versions
  /// (KFoundation's swift-foundation and KwiftData's kwift-db both reach
  /// swift-collections) cannot build together.
  ///
  /// `destination` cross-builds the tree for one platform (Mac Catalyst
  /// for Harmony), using `toolchain` when one is given. A cross build's
  /// modules go to `usr/lib/kios/<triple>` so an SDK can hold every
  /// platform's modules at once; a host build keeps the flat
  /// `usr/lib/kios` layout.
  ///
  /// Returns the package names that built.
  @discardableResult
  public func build(
    into sdk: URL, using driver: SwiftPMDriver, configuration: BuildConfiguration = .debug,
    buildSystem: BuildSystem? = nil, toolchain: String? = nil,
    extraSwiftFlags: [String] = [], excluding: Set<String> = [],
    including: Set<String>? = nil,
    jobs: Int? = nil, destination: Destination? = nil
  ) async throws -> [String] {
    try requireCompletePackagesForBuild(excluding: excluding, including: including)
    let modules = Self.kiosModuleDirectory(in: sdk, for: destination)
    let umbrella = try await umbrellaPackage(
      using: driver, excluding: excluding, including: including, toolchain: toolchain)
    var request = BuildRequest(package: umbrella.directory, configuration: configuration)
    request.kiosAliasing = false
    // The umbrella is generated pipeline state, not a read-only checkout;
    // its first build has no pins file unless SwiftPM resolves it there.
    request.automaticallyResolveDependencies = true
    // Framework-set objects are SDK input, not editor workspace output;
    // match the harness and keep SwiftPM's large index store out of them.
    request.indexStoreDisabled = true
    request.destination = destination
    request.toolchain = toolchain
    request.buildSystem = buildSystem
    request.jobs = jobs
    let scratch = driver.derivedData(for: request)
    let baseSwiftFlags = Self.frameworkBuildSwiftFlags(extraSwiftFlags)
    let sqliteMap: URL? = KiosClangModules.sqliteNeedsModuleShim(for: destination)
      ? try KiosClangModules.prepareSQLiteShim(in: scratch)
      : nil
    let includesOpenSourceFoundation = umbrella.packages.contains("KFoundation")
    let productsForLayout = try await driver.binPath(for: request)
    let icuMap = KiosClangModules.foundationICUGeneratedModuleMap(
      scratchDirectory: scratch,
      productsDirectory: productsForLayout,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination)
    let bootstrapHasICUMap = FileManager.default.fileExists(atPath: icuMap.path)

    var seenPackageDirectories: Set<String> = []
    let packageDirectories = (umbrella.packages.map { url.appending(path: $0, directoryHint: .isDirectory) }
      + (includesOpenSourceFoundation ? try openSourceFoundationImplementationPackages() : []))
      .filter { seenPackageDirectories.insert($0.standardizedFileURL.path).inserted }

    func foundationFlags(includeICUMap: Bool) throws -> [String] {
      let packageModules = try KiosClangModules.packageModules(
        in: packageDirectories,
        scratchDirectory: scratch,
        productsDirectory: productsForLayout,
        buildSystem: buildSystem,
        configuration: configuration,
        destination: destination,
        excluding: ["_FoundationCShims", "_FoundationICU"])
      return Self.openSourceFoundationCompileFlags(
        tree: url,
        scratchDirectory: scratch,
        sqliteModuleMap: sqliteMap,
        icuModuleMap: includeICUMap ? icuMap : nil)
        + KiosClangModules.flags(for: packageModules)
        + baseSwiftFlags
    }

    var extraSwiftFlags = baseSwiftFlags
    if includesOpenSourceFoundation {
      extraSwiftFlags = try foundationFlags(includeICUMap: bootstrapHasICUMap)
    } else if let sqliteMap {
      extraSwiftFlags += ["-Xcc", "-fmodule-map-file=\(sqliteMap.path)"]
    }
    request.extraSwiftFlags = extraSwiftFlags
    if let coreFoundationBootstrap = Self.openSourceCoreFoundationBootstrapRequest(
      for: request, packages: umbrella.packages) {
      driver.console("Building the open-source Core Foundation before the framework set")
      try await driver.build(coreFoundationBootstrap)
    }
    if let bootstrap = Self.openSourceFoundationBootstrapRequest(for: request, packages: umbrella.packages) {
      driver.console("Building the open-source Foundation before the framework set")
      try await driver.build(bootstrap)
      // The bootstrap creates generated Clang module maps as well as the ICU
      // map on a first build. Recompute the framework-set inputs unconditionally
      // so every transitive C module the replacement Foundation exposes is an
      // explicit Clang input, not an accidental target-order dependency.
      request.extraSwiftFlags = try foundationFlags(
        includeICUMap: FileManager.default.fileExists(atPath: icuMap.path))
    }
    driver.console("Building \(umbrella.packages.count) packages as one graph")
    try await driver.build(request)
    let bin = try await driver.binPath(for: request)
    // A compile that fails before this point must not leave an empty module
    // directory behind: downstream builds would otherwise see an overlay-shaped
    // SDK that cannot satisfy any Apple-framework replacement and silently
    // compile against the platform modules instead.
    try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
    for pattern in ["Modules", "."] {
      let source = pattern == "." ? bin : bin.appending(path: pattern, directoryHint: .isDirectory)
      guard FileManager.default.fileExists(atPath: source.path) else { continue }
      let entries: [String]
      do {
        entries = try FileManager.default.contentsOfDirectory(atPath: source.path)
      } catch {
        driver.console("note: could not list KiOS build products at \(source.path): \(error)")
        continue
      }
      for entry in entries
      where entry.hasSuffix(".swiftmodule") || entry.hasSuffix(".a")
            || entry.hasSuffix(".so") || entry.hasSuffix(".dylib") {
        let destination = modules.appending(path: entry)
        if FileManager.default.fileExists(atPath: destination.path) {
          try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source.appending(path: entry), to: destination)
      }
    }
    // Macro tools are host programs even in a cross build. SwiftPM places
    // them with the host products, so collect the target products folder
    // and, for a cross build, the host products folder too. The modules a
    // downstream compile sees still come only from the target folder above.
    var toolBins = [bin]
    if destination != nil {
      var hostRequest = request
      hostRequest.destination = nil
      let hostBin = try await driver.binPath(for: hostRequest)
      if hostBin != bin {
        toolBins.append(hostBin)
      }
    }
    for toolBin in toolBins {
      // A cross build of a graph without macro tools can have no host
      // products directory at all; that is the normal empty case, while an
      // existing but unreadable directory still deserves a note.
      guard FileManager.default.fileExists(atPath: toolBin.path) else { continue }
      let entries: [String]
      do {
        entries = try FileManager.default.contentsOfDirectory(atPath: toolBin.path)
      } catch {
        driver.console("note: could not list KiOS compiler tools at \(toolBin.path): \(error)")
        continue
      }
      for entry in entries {
        guard Self.compilerToolModuleName(entry) != nil else { continue }
        let tool = toolBin.appending(path: entry)
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { continue }
        let destination = modules.appending(path: entry)
        if FileManager.default.fileExists(atPath: destination.path) {
          try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: tool, to: destination)
      }
    }
    let built = umbrella.packages
    let clangPackages = try clangModulePackages(built: built)
    try KiosClangModules.install(packages: clangPackages, into: modules)
    try KiosClangModules.installGenerated(
      packages: clangPackages,
      scratchDirectory: scratch,
      productsDirectory: bin,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination,
      into: modules)
    try KiosCrossImportOverlays.install(packages: clangPackages, into: modules)
    try KiosClangModules.installFoundationICU(
      scratchDirectory: scratch,
      productsDirectory: bin,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination,
      into: modules)
    if KiosClangModules.sqliteNeedsModuleShim(for: destination) {
      try KiosClangModules.installSQLiteShim(into: modules)
    }
    try await KiosArchives.install(
      productsDirectory: bin,
      moduleDirectory: modules,
      destination: destination,
      coreFoundationAliasList: url.appending(
        path: "ThirdParty/swift-corelibs-foundation/Sources/CoreFoundation/CFLocaleKeyAliases.txt"),
      includesOpenSourceFoundation: built.contains("KFoundation"),
      packageDependencies: umbrella.packageDependencies,
      swiftExecutable: try driver.swiftExecutable(for: request))
    let settings = sdk.appending(path: "SDKSettings.klist")
    if !FileManager.default.fileExists(atPath: settings.path) {
      let name = sdk.deletingPathExtension().lastPathComponent
      try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <klist version="1">
        <dict>
            <string key="CanonicalName">\(name.lowercased())</string>
            <string key="DisplayName">\(name)</string>
            <string key="ProductVersion">1.0</string>
            <string key="PlatformName">kios</string>
            <true key="KiosModuleOverlay"/>
        </dict>
        </klist>
        """.utf8).write(to: settings)
    }
    return built
  }

  /// The SDK directory that receives modules for `destination`: the root
  /// K-module directory for the host, or its target-triple child for a
  /// cross-build.
  static func kiosModuleDirectory(in sdk: URL, for destination: Destination?) -> URL {
    let root = sdk.appending(path: "usr/lib/kios", directoryHint: .isDirectory)
    guard let triple = destination?.targetTriple else { return root }
    return root.appending(path: triple, directoryHint: .isDirectory)
  }

  /// Writes `<tree>/.kcode/sdk-umbrella/Package.swift`: one executable-free
  /// package whose umbrella target depends on every library product of every
  /// framework package, plus the open-source-Foundation bootstrap target and
  /// any missing SwiftUI integration re-export targets. Answers its
  /// directory, the packages it covers and their direct local dependency edges.
  func umbrellaPackage(
    using driver: SwiftPMDriver,
    excluding: Set<String> = [],
    including: Set<String>? = nil,
    toolchain: String? = nil
  ) async throws
    -> (directory: URL, packages: [String], packageDependencies: [String: [String]])
  {
    let selection = try await selectedPackages(
      excluding: excluding, including: including, using: driver, toolchain: toolchain)
    let umbrellaName: String
    if let including {
      // A narrow selection needs a distinct package identity and therefore a
      // distinct derived-data directory. Otherwise swiftmodules and objects
      // left by a wider earlier graph would be copied into the narrower SDK
      // even though its umbrella did not build them.
      let identity = (
        including.sorted() + ["--excluded"] + excluding.sorted()
          + ["--covered"] + selection.covered.map(\.lastPathComponent)
      ).joined(separator: "\u{0}")
      umbrellaName = "sdk-umbrella-\(DerivedDataStore.fingerprint(identity))"
    } else {
      umbrellaName = "sdk-umbrella"
    }
    let directory = url.appending(path: ".kcode/\(umbrellaName)", directoryHint: .isDirectory)
    let sources = directory.appending(path: "Sources/KiOSSDK", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    var packageLines: [String] = []
    var productLines: [String] = []
    var productsByPackage: [String: [String]] = [:]
    var conditionsByPackage: [String: String] = [:]
    let names = selection.covered.map(\.lastPathComponent)
    for package in selection.roots {
      let libraries = try await libraryProducts(of: package, using: driver, toolchain: toolchain)
      guard !libraries.isEmpty else { continue }
      let identity = package.lastPathComponent
      packageLines.append("    .package(path: \"../../\(identity)\"),")
      // A package only for some platforms (its kcode.klist `SDKPlatforms`)
      // joins the graph only there.
      let condition = try ProjectConfig.load(for: package)?.sdkPlatforms.map { platforms in
        ", condition: .when(platforms: [\(platforms.map { ".\($0)" }.joined(separator: ", "))])"
      } ?? ""
      conditionsByPackage[identity] = condition
      for product in libraries {
        productLines.append("        .product(name: \"\(product)\", package: \"\(identity)\"\(condition)),")
      }
      productsByPackage[identity] = libraries
    }

    if names.contains("KFoundation") {
      // The bootstrap stops at the replacement Foundation modules themselves. Depending on
      // KFoundation here would also build sibling frameworks, whose unordered
      // Foundation imports defeat the bootstrap's purpose. XML and networking are part of
      // that platform surface: framework sources import FoundationXML or FoundationNetworking
      // without a SwiftPM manifest edge, so their modules must exist before the full graph starts.
      packageLines.append("    .package(path: \"../../ThirdParty/swift-corelibs-foundation\"),")
    }

    let integrationModules = Self.missingAppleSwiftUIIntegrationModules(productsByPackage: productsByPackage)
    let targetDependencyLines = productLines + integrationModules.map { "        \"\($0.module)\"," }
    var targetBlocks: [String] = []
    if names.contains("KFoundation") {
      targetBlocks.append(
        """
            .target(
              name: "\(Self.openSourceCoreFoundationBootstrapTarget)",
              dependencies: [
                .product(name: "CoreFoundation", package: "swift-corelibs-foundation")
              ],
              path: "Sources/\(Self.openSourceCoreFoundationBootstrapTarget)"
            )
        """)
      targetBlocks.append(
        """
            .target(
              name: "\(Self.openSourceFoundationBootstrapTarget)",
              dependencies: [
                .product(name: "Foundation", package: "swift-corelibs-foundation"),
                .product(name: "FoundationXML", package: "swift-corelibs-foundation"),
                .product(name: "FoundationNetworking", package: "swift-corelibs-foundation")
              ],
              path: "Sources/\(Self.openSourceFoundationBootstrapTarget)"
            )
        """)
    }
    targetBlocks.append(
      """
          .target(
            name: "KiOSSDK",
            dependencies: [
      \(targetDependencyLines.joined(separator: "\n"))
            ]
          )
      """
    )
    for integration in integrationModules {
      let condition = conditionsByPackage[integration.frameworkPackage] ?? ""
      targetBlocks.append(
        """
            .target(
              name: "\(integration.module)",
              dependencies: [
                .product(
                  name: "\(integration.frameworkProduct)", package: "\(integration.frameworkPackage)"\(condition))
              ],
              path: "Sources/\(integration.module)"
            )
        """)
    }

    var layoutPackages = selection.covered
    if names.contains("KFoundation") {
      layoutPackages.append(contentsOf: try openSourceFoundationImplementationPackages())
    }
    var seenLayoutPackages: Set<String> = []
    layoutPackages = layoutPackages.filter {
      seenLayoutPackages.insert($0.standardizedFileURL.path).inserted
    }
    let layoutFingerprint = DerivedDataStore.fingerprint(
      layoutPackages.flatMap { sourceLayoutEntries(in: $0) }.sorted().joined(separator: "\u{0}"))
    let manifest = """
      // swift-tools-version: 6.4
      // Generated by `kcode kios build`: builds the selected KiOS packages as one graph.
      // Source layout \(layoutFingerprint): invalidates cached target file lists when fetched package files appear or disappear.
      import PackageDescription

      let package = Package(
        name: "KiOSSDK",
        platforms: [.macOS("27.0"), .iOS("27.0"), .macCatalyst("27.0")],
        dependencies: [
      \(packageLines.joined(separator: "\n"))
        ],
        targets: [
      \(targetBlocks.joined(separator: ",\n"))
        ]
      )

      """
    try Data(manifest.utf8).write(to: directory.appending(path: "Package.swift"))
    try Data("// Generated: the umbrella's only source; the SDK is its dependencies.\n".utf8)
      .write(to: sources.appending(path: "KiOSSDK.swift"))
    let coreFoundationBootstrapSources = directory.appending(
      path: "Sources/\(Self.openSourceCoreFoundationBootstrapTarget)", directoryHint: .isDirectory)
    let bootstrapSources = directory.appending(
      path: "Sources/\(Self.openSourceFoundationBootstrapTarget)", directoryHint: .isDirectory)
    if names.contains("KFoundation") {
      try FileManager.default.createDirectory(at: coreFoundationBootstrapSources, withIntermediateDirectories: true)
      try Data("""
        // Generated: building this target first makes the vendored CoreFoundation
        // Swift module available before KCoreGraphics and Foundation compile.

        """.utf8).write(to: coreFoundationBootstrapSources.appending(path: "Bootstrap.swift"))
      try FileManager.default.createDirectory(at: bootstrapSources, withIntermediateDirectories: true)
      try Data("""
        // Generated: building this target first makes the vendored Foundation
        // module available before framework siblings compile their Foundation imports.

        """.utf8).write(to: bootstrapSources.appending(path: "Bootstrap.swift"))
    } else {
      if FileManager.default.fileExists(atPath: coreFoundationBootstrapSources.path) {
        try FileManager.default.removeItem(at: coreFoundationBootstrapSources)
      }
      if FileManager.default.fileExists(atPath: bootstrapSources.path) {
        try FileManager.default.removeItem(at: bootstrapSources)
      }
    }
    for integration in Self.appleSwiftUIIntegrationModules {
      let integrationSources = directory.appending(
        path: "Sources/\(integration.module)", directoryHint: .isDirectory)
      if integrationModules.contains(integration) {
        try FileManager.default.createDirectory(at: integrationSources, withIntermediateDirectories: true)
        try Data("""
          // Generated: Apple ships this SwiftUI integration as a separate module,
          // while KiOS keeps its API in the framework module re-exported here.
          @_exported import \(integration.frameworkProduct)

          """.utf8).write(to: integrationSources.appending(path: "Exports.swift"))
      } else if FileManager.default.fileExists(atPath: integrationSources.path) {
        // A framework that grows this product itself replaces the generated
        // target; remove the stale generated source so the umbrella directory
        // continues to describe exactly one implementation.
        try FileManager.default.removeItem(at: integrationSources)
      }
    }
    var packageDependencies: [String: [String]] = [:]
    for package in selection.covered {
      packageDependencies[package.lastPathComponent] = try await localKiosPackageNames(
        of: package, using: driver, toolchain: toolchain)
    }
    return (directory, names, packageDependencies)
  }

  /// The local implementation packages the open-source Foundation product
  /// carries outside the K-framework dependency closure. They are part of the
  /// bootstrap architecture rather than independent selected frameworks, so
  /// their source layout and Clang modules must join the umbrella explicitly.
  func openSourceFoundationImplementationPackages() throws -> [URL] {
    try Self.vendoredPackages(in: url) + [
      "KCoreGraphics",
      "KIOSurface",
    ].map { url.appending(path: $0, directoryHint: .isDirectory) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// The regular files below a package's `Sources` directory, relative to
  /// the package. SwiftPM reuses target file lists while an unchanged
  /// manifest is loaded incrementally, so the umbrella manifest carries a
  /// fingerprint of this layout: a file that appears in a fetching workspace
  /// joins the next build instead of leaving references to its types
  /// uncompiled.
  private func sourceLayoutEntries(in package: URL) -> [String] {
    let sources = package.appending(path: "Sources", directoryHint: .isDirectory)
    guard let enumerator = FileManager.default.enumerator(
      at: sources, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
    else { return [] }
    let prefix = package.standardizedFileURL.path + "/"
    var entries: [String] = []
    for case let file as URL in enumerator {
      guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
      let path = file.standardizedFileURL.path
      entries.append(path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path)
    }
    return entries
  }

  /// The explicit root packages and the KiOS packages they reach through
  /// local package dependencies. Only the roots become package edges in the
  /// generated umbrella: SwiftPM already compiles each root's own dependency
  /// closure, and repeating those transitive edges would misstate the
  /// packages' real graph. The covered closure is still the module set's
  /// build inventory so SDK staging includes every framework that compiled.
  func selectedPackages(
    excluding: Set<String>,
    including: Set<String>?,
    using driver: SwiftPMDriver,
    toolchain: String? = nil
  ) async throws -> (roots: [URL], covered: [URL]) {
    let roots = packages.filter { package in
      if excluding.contains(package.lastPathComponent) { return false }
      guard let including else { return true }
      return including.contains(package.lastPathComponent)
    }
    guard including != nil else { return (roots, roots) }

    var selected = Set(roots.map(\.lastPathComponent))
    var queue = roots
    var index = 0
    while index < queue.count {
      let package = queue[index]
      index += 1
      for dependency in try await localKiosPackageNames(of: package, using: driver, toolchain: toolchain)
      where selected.insert(dependency).inserted {
        if let dependencyPackage = packages.first(where: { $0.lastPathComponent == dependency }) {
          queue.append(dependencyPackage)
        }
      }
    }
    return (roots, packages.filter { selected.contains($0.lastPathComponent) })
  }

  /// The cache key and directory package-manifest facts share. A manifest
  /// read is a queued SwiftPM invocation, so dependency and product facts
  /// are always written together: asking for one warms the other.
  func manifestCache(for package: URL) throws -> (stamp: String, directory: URL) {
    let manifestFile = package.appending(path: "Package.swift")
    let attributes = try FileManager.default.attributesOfItem(atPath: manifestFile.path)
    let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let stamp = "\(attributes[.size] as? Int ?? 0) \(modified)"
    return (stamp, url.appending(path: ".kcode/manifests", directoryHint: .isDirectory))
  }

  /// Newline-delimited facts whose first line is `stamp`, or nil when the
  /// cache is absent or describes another manifest contents.
  func cachedManifestFacts(in cache: URL, stamp: String) throws -> [String]? {
    guard FileManager.default.fileExists(atPath: cache.path) else { return nil }
    let cached = try String(contentsOf: cache, encoding: .utf8)
    var lines = cached.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard lines.first == stamp else { return nil }
    lines.removeFirst()
    return lines.filter { !$0.isEmpty }
  }

  /// The KiOS packages `manifest` directly depends on. Only file-system
  /// package dependencies inside this tree count; remote support
  /// dependencies are not KiOS framework packages.
  func localKiosPackageNames(in manifest: PackageManifest, for package: URL) -> [String] {
    let packagesByPath = Dictionary(
      packages.map { ($0.standardizedFileURL.path, $0.lastPathComponent) },
      uniquingKeysWith: { first, _ in first })
    var dependencies: [String] = []
    for dependency in manifest.dependencies ?? [] {
      for reference in dependency.fileSystem ?? [] {
        let dependencyURL = URL(fileURLWithPath: reference.path, relativeTo: package).standardizedFileURL
        guard let name = packagesByPath[dependencyURL.path],
              !dependencies.contains(name)
        else { continue }
        dependencies.append(name)
      }
    }
    return dependencies
  }

  /// A manifest's library products: every product that does not include an
  /// executable or test target.
  func libraryProductNames(in manifest: PackageManifest) -> [String] {
    let executables = Set(manifest.targets.filter { $0.type == "executable" || $0.type == "test" }.map(\.name))
    return manifest.products
      .filter { !($0.targets ?? []).contains(where: executables.contains) }
      .map(\.name)
  }

  /// Writes every fact derived from one manifest read atomically per fact
  /// file. Either reader can therefore use a cold read's result without
  /// invoking SwiftPM a second time for the same unchanged manifest.
  func writeManifestCaches(
    for package: URL, manifest: PackageManifest, stamp: String, cacheDirectory: URL
  ) throws {
    try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    let dependencies = localKiosPackageNames(in: manifest, for: package)
    let libraries = libraryProductNames(in: manifest)
    try Data(([stamp] + dependencies).joined(separator: "\n").utf8)
      .write(to: cacheDirectory.appending(path: "\(package.lastPathComponent).local-dependencies"), options: .atomic)
    try Data(([stamp] + libraries).joined(separator: "\n").utf8)
      .write(to: cacheDirectory.appending(path: "\(package.lastPathComponent).products"), options: .atomic)
  }

  /// Reads a package manifest through the requested toolchain.
  func packageManifest(
    of package: URL, using driver: SwiftPMDriver, toolchain: String?
  ) async throws -> PackageManifest {
    var request = BuildRequest(package: package)
    request.toolchain = toolchain
    return try await driver.manifest(for: package, using: request)
  }

  /// The KiOS packages `package` directly depends on, read from its
  /// manifest and cached beside the product cache.
  func localKiosPackageNames(
    of package: URL, using driver: SwiftPMDriver, toolchain: String? = nil
  ) async throws -> [String] {
    let cache = try manifestCache(for: package)
    let facts = cache.directory.appending(path: "\(package.lastPathComponent).local-dependencies")
    if let cached = try cachedManifestFacts(in: facts, stamp: cache.stamp) { return cached }

    let manifest = try await packageManifest(of: package, using: driver, toolchain: toolchain)
    try writeManifestCaches(
      for: package, manifest: manifest, stamp: cache.stamp, cacheDirectory: cache.directory)
    return localKiosPackageNames(in: manifest, for: package)
  }

  /// A package's library products (no executable or test targets), read
  /// from its manifest once and then from `<tree>/.kcode/manifests/`, keyed
  /// by `Package.swift`'s size and modification time.
  func libraryProducts(
    of package: URL, using driver: SwiftPMDriver, toolchain: String? = nil
  ) async throws -> [String] {
    let cache = try manifestCache(for: package)
    let facts = cache.directory.appending(path: "\(package.lastPathComponent).products")
    if let cached = try cachedManifestFacts(in: facts, stamp: cache.stamp) { return cached }

    let manifest = try await packageManifest(of: package, using: driver, toolchain: toolchain)
    try writeManifestCaches(
      for: package, manifest: manifest, stamp: cache.stamp, cacheDirectory: cache.directory)
    return libraryProductNames(in: manifest)
  }
}
