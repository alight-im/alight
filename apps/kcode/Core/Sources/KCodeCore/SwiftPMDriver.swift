import Foundation

/// The KiOS modules a build can resolve: the directories they are
/// searched in and the module names found.
public struct KiosModuleSet: Sendable {
  /// Directories added to the compiler's and linker's search paths.
  public var directories: [URL]
  /// KiOS module names available to the build.
  public var modules: Set<String>
  /// Compiler-plugin executables available to the build, keyed by the
  /// macro module they implement.
  public var macroPlugins: [String: URL]
  /// Static archives of KiOS objects the executable link needs, in link
  /// order.
  public var linkerArchives: [URL]

  /// An empty set: no directories, no modules and no support artifacts.
  public static let none = KiosModuleSet(directories: [], modules: [])

  /// Creates a set.
  public init(
    directories: [URL], modules: Set<String>,
    macroPlugins: [String: URL] = [:], linkerArchives: [URL] = []
  ) {
    self.directories = directories
    self.modules = modules
    self.macroPlugins = macroPlugins
    self.linkerArchives = linkerArchives
  }
}

/// Drives SwiftPM on KCode's behalf: turns a `BuildRequest` into
/// `swift build` / `swift test` invocations with the KiOS framework
/// aliases already injected, and reads package manifests for scheme
/// resolution and `list`.
public struct SwiftPMDriver: Sendable {
  /// The toolchains directory KCode resolves Swifts from.
  public var store: ToolchainStore
  /// The SDKs directory KCode resolves `-sdk` names from.
  public var sdkStore: SDKStore
  /// Where progress is reported.
  public var console: Console
  /// The per-package build-product directories builds use when a request
  /// does not name one explicitly.
  public var derivedDataStore: DerivedDataStore

  /// Unless a request opts in, build-like operations do not resolve
  /// dependencies implicitly: SwiftPM's automatic resolution can rewrite
  /// `Package.resolved` inside a read-only checkout. Resolving or updating is
  /// then an explicit `kcode resolve`/`update`.
  private static let resolutionPinningFlags = ["--disable-automatic-resolution"]

  /// Creates a driver. `store` and `sdkStore` default to the ambient
  /// directories (`KCODE_TOOLCHAINS`/`KCODE_HOME`/`~/.kcode/…`).
  public init(
    store: ToolchainStore? = nil,
    sdkStore: SDKStore? = nil,
    derivedDataStore: DerivedDataStore? = nil,
    console: Console = .standard
  ) {
    self.console = console
    self.store = store ?? ToolchainStore(console: console)
    self.sdkStore = sdkStore ?? SDKStore(console: console)
    self.derivedDataStore = derivedDataStore ?? DerivedDataStore()
  }

  /// The toolchain a request builds with, when the resolved `swift` lives
  /// inside one (a store toolchain, or any `<root>/usr/bin/swift` path —
  /// the directory three levels up is treated as the toolchain root).
  /// Nil when `swift` comes bare from `PATH` outside a toolchain layout.
  ///
  /// Precedence: `request.toolchain` → `KCODE_TOOLCHAIN` → `KCODE_SWIFT`
  /// → the selected toolchain → the bundled toolchain → `swift` on
  /// `PATH`. An explicitly named toolchain that cannot be found is an
  /// error; falling back to a different Swift would build against the
  /// wrong SDK.
  public func toolchain(for request: BuildRequest? = nil) throws -> Toolchain? {
    let environment = ProcessInfo.processInfo.environment
    for id in [request?.toolchain, environment["KCODE_TOOLCHAIN"]] {
      guard let id, !id.isEmpty else { continue }
      guard let toolchain = store.find(id) else {
        throw KCodeError.invalidArgument(
          "unknown toolchain `\(id)`; `kcode toolchain list` shows the installed ones"
        )
      }
      return toolchain
    }
    if let swift = environment["KCODE_SWIFT"], !swift.isEmpty {
      return Toolchain.containing(swiftExecutable: swift, store: store)
    }
    if let toolchain = store.selected() ?? store.bundled() {
      return toolchain
    }
    return Toolchain.containing(swiftExecutable: "swift", store: store)
  }

  /// The `swift` executable a request builds with — `toolchain(for:)`'s
  /// `usr/bin/swift`, or `swift` when no toolchain applies.
  public func swiftExecutable(for request: BuildRequest? = nil) throws -> String {
    try toolchain(for: request)?.swift
      ?? ProcessInfo.processInfo.environment["KCODE_SWIFT"]
      ?? "swift"
  }

  /// The SDK a request compiles against. `request.sdk` or `KCODE_SDK` is
  /// a canonical name matched against the resolved toolchain's SDKs first,
  /// then installed, then bundled; or a path to an `.sdk` directory. When
  /// neither names one and KiOS aliasing is on, the visible KiOS module
  /// overlay named `kios` applies automatically: it is the SDK
  /// `kcode kios build` writes into the SDKs directory by default. Without
  /// that overlay the build uses the toolchain's default sysroot. An
  /// explicitly named SDK that cannot be found is an error.
  public func sdk(for request: BuildRequest) throws -> SDK? {
    try sdk(for: request, environment: ProcessInfo.processInfo.environment)
  }

  /// `sdk(for:)`, with the environment explicit so resolution can be
  /// exercised without changing process-wide state.
  func sdk(for request: BuildRequest, environment: [String: String]) throws -> SDK? {
    let toolchain = try toolchain(for: request)
    if let id = request.sdk ?? environment["KCODE_SDK"].flatMap({ $0.isEmpty ? nil : $0 }) {
      guard let sdk = sdkStore.find(id, in: toolchain) else {
        throw KCodeError.invalidArgument(
          "unknown SDK `\(id)`; `kcode sdk list` shows the installed ones"
        )
      }
      return sdk
    }
    guard request.kiosAliasing else { return nil }
    return sdkStore.all(in: toolchain).first { sdk in
      sdk.name.caseInsensitiveCompare("kios") == .orderedSame && sdk.isModuleOverlay
    }
  }

  /// The build-products directory `request` uses: its explicit
  /// `derivedData`, or its package's stable directory under the driver's
  /// store. Keeping this decision in one place makes build, test, run,
  /// products queries and clean agree.
  public func derivedData(for request: BuildRequest) -> URL {
    request.derivedData ?? derivedDataStore.directory(for: request.package)
  }

  /// The `kcode.klist` of `request`'s package, or nil when absent.
  /// A config that exists but does not parse is noted on the console and
  /// treated as absent.
  public func projectConfig(for request: BuildRequest) -> ProjectConfig? {
    do {
      return try ProjectConfig.load(for: request.package)
    } catch {
      console("note: could not read \(request.package.path)/\(ProjectConfig.fileName): \(error)")
      return nil
    }
  }

  /// `request` with the package's `kcode.klist` applied: fields the
  /// command line left unset take the config's values.
  public func configured(_ request: BuildRequest) throws -> BuildRequest {
    var request = request
    try projectConfig(for: request)?.apply(to: &request)
    return request
  }

  /// Checks that `package` names a directory holding a `Package.swift`;
  /// throws `KCodeError.notAPackage` or `.pathMissing` otherwise.
  public static func requirePackage(at package: URL) throws {
    guard FileManager.default.fileExists(atPath: package.path) else {
      throw KCodeError.pathMissing(package.path)
    }
    guard FileManager.default.fileExists(atPath: package.appending(path: "Package.swift").path) else {
      throw KCodeError.notAPackage(package.path)
    }
  }

  /// Directories a build can resolve KiOS modules from, in order:
  /// `request.kiosModules` (an explicit `--kios-modules`), the resolved
  /// SDK's `usr/lib/kios`, and the resolved toolchain's `usr/lib/kios` —
  /// the directory a KCode toolchain ships its K modules in, mirroring
  /// `usr/lib/swift`.
  public func kiosModuleDirectories(for request: BuildRequest) throws -> [URL] {
    var directories: [URL] = []
    if let directory = request.kiosModules {
      directories.append(directory)
    }
    if let sdk = try sdk(for: request),
       let modules = Self.moduleDirectory(sdk.kiosModules, for: request.destination) {
      directories.append(modules)
    }
    if let toolchain = try toolchain(for: request) {
      let kios = toolchain.usr.appending(path: "lib/kios", directoryHint: .isDirectory)
      if let modules = Self.moduleDirectory(kios, for: request.destination) {
        directories.append(modules)
      }
    }
    var usable: [URL] = []
    for directory in directories {
      do {
        if try Self.containsSwiftModule(in: directory) {
          usable.append(directory)
        } else {
          console(
            "note: KiOS module directory \(directory.path) contains no .swiftmodule entries; "
              + "ignoring the incomplete module set")
        }
      } catch {
        console("note: could not list KiOS modules at \(directory.path): \(error)")
      }
    }
    return usable
  }

  /// Whether `directory` contains at least one Swift module interface.
  static func containsSwiftModule(in directory: URL) throws -> Bool {
    try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .contains { $0.hasSuffix(".swiftmodule") }
  }

  /// The module directory inside `base` a build for `destination`
  /// resolves. A host build uses `base`; a cross-build uses only
  /// `base/<triple>`, and only when that folder exists. The flat folder's
  /// host modules cannot satisfy a cross compile, so a missing destination
  /// set means the SDK or toolchain contributes no modules rather than
  /// substituting modules built for another target.
  static func moduleDirectory(_ base: URL, for destination: Destination?) -> URL? {
    guard let destination,
          let triple = destination.targetTriple
    else {
      return FileManager.default.fileExists(atPath: base.path) ? base : nil
    }
    let perPlatform = base.appending(path: triple, directoryHint: .isDirectory)
    return FileManager.default.fileExists(atPath: perPlatform.path) ? perPlatform : nil
  }

  /// The `*.swiftmodule` module names in `directories`; unreadable
  /// directories are noted on the console, not fatal.
  public func modules(in directories: [URL]) -> Set<String> {
    var modules: Set<String> = []
    for directory in directories {
      do {
        for entry in try FileManager.default.contentsOfDirectory(atPath: directory.path)
        where entry.hasSuffix(".swiftmodule") {
          modules.insert(String(entry.dropLast(".swiftmodule".count)))
        }
      } catch {
        console("note: could not list KiOS modules at \(directory.path): \(error)")
      }
    }
    return modules
  }

  /// What a build can see of KiOS: where the modules live and which they
  /// are — the modules in the selected product/target's dependency
  /// closure (or the whole package when nothing is selected), plus
  /// `*.swiftmodule` entries in `kiosModuleDirectories(for:)`. Only
  /// those are safe to alias — see
  /// `FrameworkAliases.swiftPMFlags(availableModules:)`.
  public func resolvableKiosModules(for request: BuildRequest) async throws -> KiosModuleSet {
    try await resolvableKiosModules(
      for: request,
      manifest: try await manifest(for: request.package, using: request))
  }

  /// `resolvableKiosModules(for:)` with the package's manifest already
  /// loaded. Run uses this so executable selection and alias resolution do
  /// not pay for a second `swift package dump-package` process.
  public func resolvableKiosModules(
    for request: BuildRequest,
    manifest: PackageManifest
  ) async throws -> KiosModuleSet {
    let directories = try kiosModuleDirectories(for: request)
    let modules = manifest.dependencyClosure(
      product: request.product, target: request.target)
      .union(modules(in: directories))
    return KiosModuleSet(
      directories: directories,
      modules: modules,
      macroPlugins: macroPlugins(in: directories),
      linkerArchives: linkerArchives(in: directories)
    )
  }

  /// Compiler-plugin executables in `directories`, keyed by macro module
  /// name. SwiftPM writes a macro target's host tool as `<module>-tool`
  /// beside the products; `kcode kios build` copies it beside the modules
  /// so a downstream compile can load the macro implementation.
  public func macroPlugins(in directories: [URL]) -> [String: URL] {
    var plugins: [String: URL] = [:]
    for directory in directories {
      do {
        for entry in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
          guard let module = KiosTree.compilerToolModuleName(entry) else { continue }
          let executable = directory.appending(path: entry)
          guard FileManager.default.isExecutableFile(atPath: executable.path) else { continue }
          plugins[module] = executable
        }
      } catch {
        console("note: could not list KiOS compiler plugins at \(directory.path): \(error)")
      }
    }
    return plugins
  }

  /// The portable-image bootstrap objects and aggregate KiOS archives in `directories`, in link
  /// order. The constructor object is a direct input first and the weak fallback object follows it
  /// before the archives, so entry-point references are already satisfied and do not extract
  /// framework archive members. The framework-set archive follows, and Foundation comes last so
  /// framework references resolve against it.
  public func linkerArchives(in directories: [URL]) -> [URL] {
    var archives: [URL] = []
    var seenPaths = Set<String>()
    for directory in directories {
      for name in [
        KiosPortableImageBootstrap.objectName,
        KiosPortableImageBootstrap.fallbackObjectName,
        "libKiosFrameworkSet.a",
        "libKiosOpenSourceFoundation.a",
        KiosArchives.prebuiltFoundationICUArchiveName,
      ] {
        let archive = directory.appending(path: name)
        if FileManager.default.fileExists(atPath: archive.path), seenPaths.insert(archive.path).inserted {
          archives.append(archive)
        }
      }
    }
    return archives
  }

  /// Compiler flags for a module set that carries the open-source
  /// Foundation. `KIOS_OPEN_SOURCE_FOUNDATION` selects the matching source
  /// branches, while the networking and XML modules are imported into every
  /// file because Apple's Foundation includes that API in one module.
  static func openSourceFoundationFlags(modules: KiosModuleSet, destination: Destination?) -> [String] {
    guard modules.modules.contains("Foundation") else { return [] }
    var flags = [
      "-Xswiftc", "-DKIOS_OPEN_SOURCE_FOUNDATION",
      "-Xcc", "-DKIOS_OPEN_SOURCE_FOUNDATION",
      // The replacement NSObject is Swift-rooted rather than inherited from the Objective-C
      // runtime's NSObject. Swift's usual Foundation requirement would reject every @objc
      // class rooted there; the replacement object model is the Foundation being compiled.
      "-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-objc-attr-requires-foundation-module",
    ]
    // When SwiftPM builds Foundation from source, dependencies below Foundation cannot
    // import its networking or XML products. KFoundation re-exports them to its clients.
    guard !modules.directories.isEmpty else { return flags }
    var implicitModules = ["FoundationNetworking", "FoundationXML"].filter { modules.modules.contains($0) }
    // A host build is an Apple one when KCode itself runs on an Apple
    // platform; Linux, Windows, Android and web hosts do not have a Darwin
    // module to import. An explicit triple decides for itself, so a macOS
    // destination without an architecture still follows the host while a
    // non-Apple target never receives the import. Apple's Foundation
    // carries Darwin's POSIX and math surface in the same module, so those
    // targets see it just as they do there.
    #if canImport(Darwin)
    let hostIsApple = true
    #else
    let hostIsApple = false
    #endif
    let targetIsApple = destination?.targetTriple?.contains("-apple-") ?? hostIsApple
    if targetIsApple {
      implicitModules.append("Darwin")
    }
    for module in implicitModules {
      flags += [
        "-Xswiftc", "-Xfrontend", "-Xswiftc", "-import-module",
        "-Xswiftc", "-Xfrontend", "-Xswiftc", module,
      ]
    }
    return flags
  }

  /// Clang flags that make the curl headers named by `CURL_INCLUDE_PATH`
  /// visible while the open-source Foundation itself compiles. Apple
  /// platforms besides macOS do not ship curl in their SDKs; the path is
  /// environment-provided precisely because its location is machine-local.
  static func curlIncludeFlags(environment: [String: String]) -> [String] {
    guard let path = environment["CURL_INCLUDE_PATH"], !path.isEmpty else { return [] }
    return ["-Xcc", "-I\(path)"]
  }

  /// Linker search flags for the curl library named by
  /// `CURL_LIBRARY_PATH`. The separated Unix `-L` spelling is the same one
  /// the KiOS module directories use; Windows's linker uses its own
  /// `/LIBPATH:` spelling.
  static func curlLibrarySearchFlags(environment: [String: String]) -> [String] {
    guard let path = environment["CURL_LIBRARY_PATH"], !path.isEmpty else { return [] }
    #if os(Windows)
    return ["-Xlinker", "/LIBPATH:\(path)"]
    #else
    return ["-Xlinker", "-L", "-Xlinker", path]
    #endif
  }

  /// Linker flags for the system libraries the open-source Foundation
  /// objects need. A downstream executable consumes those objects through
  /// the aggregate archive rather than through SwiftPM's package graph, so
  /// the linker settings declared by the vendored Foundation packages have
  /// to be restated here. The object archives come first; these libraries
  /// follow them in link order.
  static func openSourceFoundationLinkFlags(
    modules: Set<String>, destination: Destination?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String] {
    guard modules.contains("Foundation") else { return [] }
    let curlLibrarySearch = curlLibrarySearchFlags(environment: environment)
    #if canImport(Darwin)
    let hostIsApple = true
    #else
    let hostIsApple = false
    #endif
    let targetIsApple = destination?.targetTriple?.contains("-apple-") ?? hostIsApple
    if targetIsApple {
      return curlLibrarySearch + [
        "-Xlinker", "-lcurl",
        "-Xlinker", "-lxml2",
        // ICU is C++; a Mac Catalyst link does not bring in the C++ runtime by itself.
        "-Xlinker", "-lc++",
        "-Xlinker", "-dead_strip_dylibs",
      ]
    }

    #if os(Linux)
    return curlLibrarySearch + [
      "-Xlinker", "-lcurl",
      "-Xlinker", "-lxml2",
      "-Xlinker", "-lstdc++",
    ]
    #elseif os(Windows)
    // Windows linker inputs name their import/static libraries directly;
    // there is no -l spelling for the MSVC linker.
    return curlLibrarySearch + [
      "-Xlinker", "libcurl.lib",
      "-Xlinker", "zlibstatic.lib",
      "-Xlinker", "brotlicommon.lib",
      "-Xlinker", "brotlidec.lib",
      "-Xlinker", "libxml2s.lib",
    ]
    #elseif os(Android)
    return curlLibrarySearch + [
      "-Xlinker", "-lcurl",
      "-Xlinker", "-lxml2",
      "-Xlinker", "-llog",
      "-Xlinker", "-lc++",
    ]
    #elseif os(WASI)
    return [
      "-Xlinker", "-lwasi-emulated-getpid",
      "-Xlinker", "-lwasi-emulated-signal",
      "-Xlinker", "-lwasi-emulated-mman",
    ]
    #else
    return curlLibrarySearch + [
      "-Xlinker", "-lcurl",
      "-Xlinker", "-lxml2",
    ]
    #endif
  }

  /// `-load-plugin-executable` flags for macro plugins, in module-name
  /// order so the command is reproducible.
  static func macroPluginFlags(_ plugins: [String: URL]) -> [String] {
    plugins.sorted { $0.key < $1.key }.flatMap { module, executable in
      ["-Xswiftc", "-load-plugin-executable", "-Xswiftc", "\(executable.path)#\(module)"]
    }
  }

  /// Adds the compiler proxy to a SwiftPM command when the build needs
  /// compiler-argument mediation. Native-engine destination builds need the
  /// proxy for their target-triple rewrite even without KiOS modules; any
  /// build carrying a KiOS module set needs it for host/target separation in
  /// a cross build and for the per-module dependency behavior in every build.
  func commandWithCompilerProxy(
    _ command: Command,
    for request: BuildRequest,
    kiosModules: KiosModuleSet
  ) throws -> Command {
    let targetTriple = request.destination?.targetTriple
    let carriesTargetModules = request.kiosAliasing && !kiosModules.directories.isEmpty
    guard carriesTargetModules || request.incrementalSourceLimit != nil || (targetTriple != nil && request.buildSystem == .native)
    else { return command }

    let swift = try swiftExecutable(for: request)
    let realCompiler = try SwiftCompilerProxy.swiftCompiler(forSwift: swift)
    // SwiftPM's native engine derives the compiler driver's mode from the basename in
    // `SWIFT_EXEC`. The proxy still has to be this KCode executable, so give SwiftPM a
    // generated `swiftc` filesystem link back to it; the proxy activates from its marker
    // environment, not from its display name. Swift Build accepts the same shape, keeping
    // one proxy layout across engines.
    let proxyExecutable = SwiftCompilerProxy.proxyExecutablePath()
    let proxyDirectory = derivedData(for: request).appending(path: "CompilerProxy", directoryHint: .isDirectory)
    let proxyName = realCompiler.hasSuffix(".exe") ? "swiftc.exe" : "swiftc"
    let compilerNamedProxy = proxyDirectory.appending(path: proxyName).path
    func removeCompilerNamedProxy() throws {
      // `fileExists` follows the link and therefore misses a broken proxy left by an earlier
      // KCode installation. Asking for its destination detects the symlink entry itself.
      guard FileManager.default.fileExists(atPath: compilerNamedProxy)
              || (try? FileManager.default.destinationOfSymbolicLink(atPath: compilerNamedProxy)) != nil
      else { return }
      try FileManager.default.removeItem(atPath: compilerNamedProxy)
    }
    do {
      try FileManager.default.createDirectory(at: proxyDirectory, withIntermediateDirectories: true)
      try removeCompilerNamedProxy()
      try FileManager.default.createSymbolicLink(
        atPath: compilerNamedProxy, withDestinationPath: proxyExecutable)
    } catch {
      // Some Windows filesystems or privileges deny symlinks. A copy is equivalent for the
      // lifetime of one build invocation and still carries the required `swiftc` basename.
      try removeCompilerNamedProxy()
      try FileManager.default.copyItem(atPath: proxyExecutable, toPath: compilerNamedProxy)
    }
    let effectiveProxy = FileManager.default.isExecutableFile(atPath: compilerNamedProxy)
      ? compilerNamedProxy
      : proxyExecutable
    var command = command
    command.environment.merge(
      SwiftCompilerProxy.environment(
        targetTriple: targetTriple ?? "",
        moduleDirectories: kiosModules.directories,
        realCompiler: realCompiler,
        proxyExecutable: effectiveProxy),
      uniquingKeysWith: { _, new in new })
    if let limit = request.incrementalSourceLimit {
      command.environment[SwiftCompilerProxy.incrementalLimitVariable] = String(limit)
    }
    return command
  }

  /// Swift rejects imports of an implementation name after aliasing it. Only clients
  /// use Apple module names. Framework sources and their own tests use explicit imports.
  func frameworkAliasFlags(for request: BuildRequest, modules: KiosModuleSet) -> [String] {
    let package = request.package.standardizedFileURL
    if package.lastPathComponent.hasPrefix("K") {
      let parent = package.deletingLastPathComponent().standardizedFileURL
      let configured = ProcessInfo.processInfo.environment["KCODE_KIOS"] ?? projectConfig(for: request)?.kiosTree
      if let configured, !configured.isEmpty {
        if parent.path == URL(fileURLWithPath: configured).standardizedFileURL.path { return [] }
      } else if parent.lastPathComponent == "kios" {
        return []
      }
    }
    return FrameworkAliases.swiftPMFlags(
      availableModules: modules.modules,
      extra: request.customAliases,
      platform: request.destination?.platform)
  }

  /// KiOS compile and link support flags shared by build, test and run.
  static func kiosSupportFlags(
    kiosModules: KiosModuleSet, destination: Destination?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String] {
    // `KIOS` is the source-level compilation condition for code running on the replacement
    // platform stack. It is separate from the open-source-Foundation condition because a target
    // can compile against KiOS frameworks whether or not this particular module set carries the
    // Foundation replacement. When no replacement module is visible the compile is still using
    // the platform frameworks — for example a destination whose overlay has not been built yet —
    // so defining the replacement-platform condition there would select the wrong source branches.
    let frameworkModules = Set(FrameworkAliases.all.map(\.kiosModule))
    let replacementModules = frameworkModules.union(["Foundation", "FoundationNetworking", "FoundationXML"])
    var flags = kiosModules.modules.isDisjoint(with: replacementModules) ? [] : ["-Xswiftc", "-DKIOS"]
    if !frameworkModules.isDisjoint(with: kiosModules.modules) {
      // Cross-import overlays apply on the host and cross destinations alike.
      flags += ["-Xswiftc", "-Xfrontend", "-Xswiftc", "-enable-cross-import-overlays"]
      // Prebuilt frameworks already carry their ABI. Applying resilience
      // to the client's entire graph breaks non-resilient dependencies.
      if kiosModules.directories.isEmpty {
        flags += ["-Xswiftc", "-enable-library-evolution"]
      }
    }
    flags += macroPluginFlags(kiosModules.macroPlugins)
    flags += openSourceFoundationFlags(modules: kiosModules, destination: destination)
    for archive in kiosModules.linkerArchives {
      flags += ["-Xlinker", archive.path]
    }
    flags += openSourceFoundationLinkFlags(
      modules: kiosModules.modules, destination: destination, environment: environment)
    return flags
  }

  // Swift Build's integrated driver bypasses SWIFT_EXEC. A module-set
  // build needs the proxy for per-target deployment and tool isolation.
  private static func selectingBuildSystem(_ request: BuildRequest, directories: [URL]) -> BuildRequest {
    var request = request
    if request.kiosAliasing, !directories.isEmpty, request.buildSystem == nil {
      request.buildSystem = .native
    }
    return request
  }

  /// SwiftPM's job-count flags for a request. A non-positive count is
  /// rejected here rather than passed through as a build setting SwiftPM
  /// may interpret differently between versions.
  static func jobCountFlags(_ jobs: Int?) throws -> [String] {
    guard let jobs else { return [] }
    guard jobs > 0 else {
      throw KCodeError.invalidArgument("the build job count must be positive, not \(jobs)")
    }
    return ["--jobs", String(jobs)]
  }

  /// The `swift build` command for `request`, before execution.
  /// `kiosModules` is the set from `resolvableKiosModules(for:)`; pass
  /// `.none` to emit no aliases.
  ///
  /// `-module-alias` flags come first so `extraSwiftFlags` can add or
  /// override compiler settings after them.
  public func buildCommand(
    for request: BuildRequest,
    kiosModules: KiosModuleSet = .none
  ) throws -> Command {
    let request = Self.selectingBuildSystem(request, directories: kiosModules.directories)
    var arguments = ["build", "--package-path", request.package.path,
                     "-c", request.configuration.swiftPMValue]
    if let buildSystem = request.buildSystem {
      arguments += ["--build-system", buildSystem.rawValue]
    }
    arguments += try Self.jobCountFlags(request.jobs)
    if let product = request.product {
      arguments += ["--product", product]
    } else if let target = request.target {
      arguments += ["--target", target]
    }
    arguments += ["--scratch-path", derivedData(for: request).path]
    if request.indexStoreDisabled {
      arguments.append("--disable-index-store")
    }
    if !request.automaticallyResolveDependencies {
      arguments += Self.resolutionPinningFlags
    }
    if let sdk = try sdk(for: request) {
      arguments += Self.sdkFlags(sdk)
    }
    if let swiftSDK = request.swiftSDK { arguments += ["--swift-sdk", swiftSDK] }
    if let destination = request.destination {
      arguments += destination.swiftPMFlags
      arguments += destination.iOSFamilySwiftPMFlags
      if request.buildSystem == .native {
        arguments += destination.nativeBuildSystemSwiftPMFlags
      }
    }
    if request.kiosAliasing {
      arguments += frameworkAliasFlags(for: request, modules: kiosModules)
      for directory in kiosModules.directories {
        arguments += ["-Xswiftc", "-I", "-Xswiftc", directory.path,
                      "-Xlinker", "-L", "-Xlinker", directory.path]
      }
      arguments += try KiosClangModules.flags(for: kiosModules.directories)
      arguments += Self.kiosSupportFlags(kiosModules: kiosModules, destination: request.destination)
    }
    arguments += request.extraSwiftFlags
    return try commandWithCompilerProxy(
      Command(executable: try swiftExecutable(for: request), arguments: arguments),
      for: request, kiosModules: kiosModules)
  }

  /// The flags an SDK adds when it is a sysroot: `-sdk` for swiftc and
  /// `-isysroot` for Clang modules it pulls in. A K-module overlay is not
  /// a sysroot: its `usr/lib/kios` already joins the module search paths
  /// through `kiosModuleDirectories(for:)`, and the compile keeps the
  /// toolchain's platform SDK.
  static func sdkFlags(_ sdk: SDK) -> [String] {
    guard !sdk.isModuleOverlay else { return [] }
    return ["-Xswiftc", "-sdk", "-Xswiftc", sdk.url.path,
            "-Xcc", "-isysroot", "-Xcc", sdk.url.path]
  }

  /// The `swift build --build-tests` command used when a destination cannot
  /// host `swift test` directly. Product and target selection are deliberately
  /// removed: a test run covers the package's test products, not only the app
  /// target a scheme happens to build. Every other compile setting is exactly
  /// the build command's setting.
  public func testBuildCommand(
    for request: BuildRequest,
    kiosModules: KiosModuleSet = .none
  ) throws -> Command {
    var buildRequest = request
    buildRequest.product = nil
    buildRequest.target = nil
    var command = try buildCommand(for: buildRequest, kiosModules: kiosModules)
    guard command.arguments.first == "build" else {
      throw KCodeError.invalidArgument("the build command did not start with `swift build`")
    }
    command.arguments.insert("--build-tests", at: 1)
    if request.codeCoverage {
      command.arguments.insert("--enable-code-coverage", at: 2)
    }
    return command
  }

  /// The `swift test` command for `request`; `filter` narrows to matching
  /// tests and `skip` excludes matching ones (`swift test --filter` /
  /// `--skip`). `kiosModules` is the set from
  /// `resolvableKiosModules(for:)`.
  public func testCommand(
    for request: BuildRequest,
    filter: String? = nil,
    skip: String? = nil,
    kiosModules: KiosModuleSet = .none
  ) throws -> Command {
    let request = Self.selectingBuildSystem(request, directories: kiosModules.directories)
    var arguments = ["test", "--package-path", request.package.path,
                     "-c", request.configuration.swiftPMValue]
    if let buildSystem = request.buildSystem {
      arguments += ["--build-system", buildSystem.rawValue]
    }
    arguments += try Self.jobCountFlags(request.jobs)
    if let filter {
      arguments += ["--filter", filter]
    }
    if let skip {
      arguments += ["--skip", skip]
    }
    if request.codeCoverage {
      arguments += ["--enable-code-coverage"]
    }
    arguments += ["--scratch-path", derivedData(for: request).path]
    if request.indexStoreDisabled {
      arguments.append("--disable-index-store")
    }
    if !request.automaticallyResolveDependencies {
      arguments += Self.resolutionPinningFlags
    }
    if let sdk = try sdk(for: request) {
      arguments += Self.sdkFlags(sdk)
    }
    if let swiftSDK = request.swiftSDK { arguments += ["--swift-sdk", swiftSDK] }
    if let destination = request.destination {
      arguments += destination.swiftPMFlags
      arguments += destination.iOSFamilySwiftPMFlags
      if request.buildSystem == .native {
        arguments += destination.nativeBuildSystemSwiftPMFlags
      }
    }
    if request.kiosAliasing {
      arguments += frameworkAliasFlags(for: request, modules: kiosModules)
      for directory in kiosModules.directories {
        arguments += ["-Xswiftc", "-I", "-Xswiftc", directory.path,
                      "-Xlinker", "-L", "-Xlinker", directory.path]
      }
      arguments += try KiosClangModules.flags(for: kiosModules.directories)
      arguments += Self.kiosSupportFlags(kiosModules: kiosModules, destination: request.destination)
    }
    arguments += request.extraSwiftFlags
    return try commandWithCompilerProxy(
      Command(executable: try swiftExecutable(for: request), arguments: arguments),
      for: request, kiosModules: kiosModules)
  }

  /// The request `swift run` should receive for `request`, resolved
  /// against `manifest`.
  ///
  /// SwiftPM runs executable targets, while a package can keep an app
  /// entry point in a library target for a bundling tool. When the request
  /// names such a target (or a library product made of one), this chooses
  /// the package executable whose own target dependency graph reaches it or
  /// shares its application target. Harmony is the motivating shape: its
  /// iOS entry target and its macOS executable both depend on the same
  /// application target, while the tunnel helper does not.
  public func runRequest(
    for request: BuildRequest,
    manifest: PackageManifest
  ) throws -> BuildRequest {
    let executableTargets = manifest.targets.filter { $0.type == "executable" }
    guard !executableTargets.isEmpty else {
      throw KCodeError.invalidArgument(
        "`kcode run` needs an executable target; \(manifest.name) declares none"
      )
    }

    var selected = request
    var roots: [String]
    if let product = request.product {
      if executableTargets.contains(where: { $0.name == product }) {
        return request
      }
      if let entry = manifest.products.first(where: { $0.name == product }) {
        let targets = entry.targets ?? []
        if targets.contains(where: { target in
          executableTargets.contains(where: { $0.name == target })
        }) {
          return request
        }
        roots = targets
      } else {
        roots = [product]
      }
    } else if let target = request.target {
      if executableTargets.contains(where: { $0.name == target }) {
        return request
      }
      roots = [target]
    } else {
      guard executableTargets.count == 1,
            let executable = executableTargets.first
      else {
        let names = executableTargets.map(\.name).sorted().joined(separator: ", ")
        throw KCodeError.invalidArgument(
          "`kcode run` cannot choose among the package's executables (\(names)); pass --scheme, --product or --target"
        )
      }
      selected.target = executable.name
      return selected
    }

    let rootDepths = manifest.targetDependencyDepths(targets: roots)
    let nearest: [(target: PackageManifest.Target, depth: Int)] = executableTargets.compactMap { executable in
      let closure = manifest.targetDependencyClosure(target: executable.name)
      let depth = closure.compactMap { rootDepths[$0] }.min()
      guard let depth else { return nil }
      return (target: executable, depth: depth)
    }
    let closestDepth = nearest.map(\.depth).min()
    let candidates = nearest.filter { $0.depth == closestDepth }.map(\.target)
    guard candidates.count == 1, let executable = candidates.first else {
      let names = candidates.map(\.name).sorted().joined(separator: ", ")
      if candidates.isEmpty {
        throw KCodeError.invalidArgument(
          "`kcode run` found no executable target reaching \(roots.joined(separator: ", "))"
        )
      }
      throw KCodeError.invalidArgument(
        "`kcode run` cannot choose among the executables reaching \(roots.joined(separator: ", ")) (\(names)); pass the executable with --scheme, --product or --target"
      )
    }
    selected.product = nil
    selected.target = executable.name
    return selected
  }

  /// The request `swift run` should receive for `request`, with the
  /// package's manifest loaded through this driver's toolchain and scratch
  /// settings.
  public func runRequest(for request: BuildRequest) async throws -> BuildRequest {
    try runRequest(
      for: request,
      manifest: try await manifest(for: request.package, using: request))
  }

  /// The `swift run` command for `request`: a build's flags (minus
  /// `--product`/`--target`, which `run` takes as a positional executable
  /// after every SwiftPM option), followed directly by the program's own
  /// arguments. SwiftPM forwards everything after the executable name; an
  /// explicit separator would itself reach the program.
  /// Pass the result of `runRequest(for:)` so library app-entry targets
  /// resolve to their executable before this command is formed.
  public func runCommand(
    for request: BuildRequest,
    arguments programArguments: [String] = [],
    kiosModules: KiosModuleSet = .none
  ) throws -> Command {
    let request = Self.selectingBuildSystem(request, directories: kiosModules.directories)
    var arguments = ["run", "--package-path", request.package.path,
                     "-c", request.configuration.swiftPMValue]
    if let buildSystem = request.buildSystem {
      arguments += ["--build-system", buildSystem.rawValue]
    }
    arguments += try Self.jobCountFlags(request.jobs)
    arguments += ["--scratch-path", derivedData(for: request).path]
    if request.indexStoreDisabled {
      arguments.append("--disable-index-store")
    }
    if !request.automaticallyResolveDependencies {
      arguments += Self.resolutionPinningFlags
    }
    if let sdk = try sdk(for: request) {
      arguments += Self.sdkFlags(sdk)
    }
    if let swiftSDK = request.swiftSDK { arguments += ["--swift-sdk", swiftSDK] }
    if let destination = request.destination {
      arguments += destination.swiftPMFlags
      arguments += destination.iOSFamilySwiftPMFlags
      if request.buildSystem == .native {
        arguments += destination.nativeBuildSystemSwiftPMFlags
      }
    }
    if request.kiosAliasing {
      arguments += frameworkAliasFlags(for: request, modules: kiosModules)
      for directory in kiosModules.directories {
        arguments += ["-Xswiftc", "-I", "-Xswiftc", directory.path,
                      "-Xlinker", "-L", "-Xlinker", directory.path]
      }
      arguments += try KiosClangModules.flags(for: kiosModules.directories)
      arguments += Self.kiosSupportFlags(kiosModules: kiosModules, destination: request.destination)
    }
    arguments += request.extraSwiftFlags
    // `swift run`'s positional executable begins the program invocation:
    // arguments after it are handed to the program, not parsed as SwiftPM
    // build options. It therefore comes after every build flag. Unlike in
    // kcode's own command line, no separator is added here: SwiftPM passes
    // a literal `--` through as the program's first argument.
    if let executable = request.product ?? request.target {
      arguments.append(executable)
    }
    arguments += programArguments
    // The program gets the terminal: stdin works and output is not
    // captured.
    return try commandWithCompilerProxy(
      Command(
        executable: try swiftExecutable(for: request),
        arguments: arguments, inheritsTerminal: true),
      for: request, kiosModules: kiosModules)
  }

  /// Whether running `request` needs the application-bundle arrangement.
  /// UIKit serves scenes only to a Catalyst process launched from a bundle
  /// path, so `swift run`'s bare products-directory executable is never
  /// sufficient there. Xcode application targets also run this way on the
  /// native Mac destination: their asset catalogs, localizations and bundle
  /// identity live in the assembled `.app` rather than beside SwiftPM's bare
  /// executable.
  public static func usesApplicationRunBundle(for request: BuildRequest) -> Bool {
    if request.destination?.platform == .macCatalyst { return true }
    guard request.runAsApplication else { return false }
    return request.destination == nil || request.destination?.platform == .macOS
  }

  /// The executable a Mac Catalyst run builds and copies into its bundle.
  /// `request` must already be the result of `runRequest(for:manifest:)`,
  /// so a library app-entry target has been mapped to its executable here.
  func macCatalystExecutableName(for request: BuildRequest) throws -> String {
    guard let selected = request.product ?? request.target else {
      throw KCodeError.invalidArgument("the resolved Mac Catalyst run request names no executable")
    }
    guard !selected.isEmpty, !selected.contains("/"), !selected.contains("\\"),
          selected != ".", selected != ".."
    else {
      throw KCodeError.invalidArgument("malformed executable name `\(selected)`")
    }
    return selected
  }

  /// The exact build-and-run invocation for a Mac Catalyst executable. The
  /// build uses the same destination, module aliases and linker surface as a
  /// plain run; the run command is the copied executable inside the
  /// temporary `.app` KCode assembles after the build. Pass the result of
  /// `runRequest(for:manifest:)` as `request`.
  public func macCatalystRunPlan(
    for request: BuildRequest,
    arguments programArguments: [String] = [],
    kiosModules: KiosModuleSet = .none
  ) throws -> MacCatalystRunPlan {
    let executableName = try macCatalystExecutableName(for: request)
    let buildCommand = try buildCommand(for: request, kiosModules: kiosModules)
    let bundleDescription = MacCatalystRunBundle(
      executableName: executableName, destination: request.destination)
    let applications = derivedData(for: request)
      .appending(path: "Applications", directoryHint: .isDirectory)
    let bundle = bundleDescription.bundleURL(in: applications)
    let runCommand = Command(
      executable: bundleDescription.executableURL(in: bundle).path,
      arguments: programArguments,
      inheritsTerminal: true)
    return MacCatalystRunPlan(
      buildCommand: buildCommand,
      runCommand: runCommand,
      executableName: executableName,
      bundle: bundle)
  }

  /// Adds KiOS resource and host-bridge variables to an executable command.
  /// This is shared by plain `swift run` and the direct bundled executable
  /// used for Mac Catalyst.
  func addKiosRuntimeEnvironment(
    to command: inout Command,
    for request: BuildRequest,
    products: URL
  ) async throws {
    guard let tree = kiosTree(for: request) else { return }
    let environment = ProcessInfo.processInfo.environment
    var runtime = try KiosRuntimeEnvironment(
      kiosTree: tree.url, products: products, destination: request.destination,
      package: request.package, environment: environment).variables
    if runtime["KIOS_HOST_BRIDGE"] == nil,
       environment["KIOS_HOST_BRIDGE"]?.isEmpty != false,
       let bridge = try await hostBridge(for: request, in: tree) {
      runtime["KIOS_HOST_BRIDGE"] = bridge.path
    }
    for (name, value) in runtime {
      command.environment[name] = value
    }
  }

  /// A `swift package <verb>` command for `request`'s package — the
  /// dependency-management passthroughs (`resolve`, `update`,
  /// `show-dependencies`, `init`). SwiftPM parses package and scratch paths
  /// as global options before it enters the subcommand parser.
  public func packageCommand(
    _ arguments: [String], for request: BuildRequest
  ) throws -> Command {
    Command(
      executable: try swiftExecutable(for: request),
      arguments: ["package", "--package-path", request.package.path,
                  "--scratch-path", derivedData(for: request).path] + arguments
    )
  }

  /// The directory `swift build` puts products in (`--show-bin-path`).
  /// A cross build's products live under its triple, so the destination's
  /// flags are part of the question.
  public func binPath(for request: BuildRequest) async throws -> URL {
    let request = try Self.selectingBuildSystem(
      request, directories: request.kiosAliasing ? kiosModuleDirectories(for: request) : [])
    var arguments = [
      "build", "--show-bin-path", "-c", request.configuration.swiftPMValue,
      "--package-path", request.package.path,
    ]
    if let buildSystem = request.buildSystem {
      arguments += ["--build-system", buildSystem.rawValue]
    }
    arguments += ["--scratch-path", derivedData(for: request).path]
    if request.indexStoreDisabled {
      arguments.append("--disable-index-store")
    }
    if !request.automaticallyResolveDependencies {
      arguments += Self.resolutionPinningFlags
    }
    if let swiftSDK = request.swiftSDK { arguments += ["--swift-sdk", swiftSDK] }
    if let destination = request.destination {
      arguments += destination.swiftPMFlags
      arguments += destination.iOSFamilySwiftPMFlags
      if request.buildSystem == .native {
        arguments += destination.nativeBuildSystemSwiftPMFlags
      }
    }
    let lines = try await ProcessRunner.output(
      of: Command(
        executable: try swiftExecutable(for: request),
        arguments: arguments))
    guard let last = lines.last?.trimmingCharacters(in: .whitespaces), !last.isEmpty else {
      throw KCodeError.invalidArgument("swift gave no binary path for \(request.package.path)")
    }
    return Self.correctedProductsPath(URL(fileURLWithPath: last), for: request)
  }

  /// The products directory meant by SwiftPM's `--show-bin-path` answer.
  /// Swift Build writes Mac Catalyst products in `<Configuration>-maccatalyst`
  /// but the query answers the unvarianted `<Configuration>` even before that
  /// directory exists. Restricting the correction to Swift Build's
  /// `Products/<Configuration>` shape leaves the native engine's
  /// `<triple>/<configuration>` answer untouched.
  static func correctedProductsPath(_ reported: URL, for request: BuildRequest) -> URL {
    guard let triple = request.destination?.targetTriple,
          triple.hasSuffix("-macabi"),
          reported.lastPathComponent == request.configuration.rawValue,
          reported.deletingLastPathComponent().lastPathComponent == "Products"
    else { return reported }
    return reported.deletingLastPathComponent()
      .appending(path: reported.lastPathComponent + "-maccatalyst", directoryHint: .isDirectory)
  }

  /// The host triple spelling SwiftPM's native build system uses in its
  /// products layout. Swift target triples spell the Linux arm64 architecture
  /// `aarch64` even though the compiler's architecture condition is `arm64`.
  /// Nil components mean this port has no established host-triple spelling;
  /// callers then retain only the historical bare-configuration fallback.
  static var nativeHostProductsTriple: String? {
    let architecture: String?
    #if arch(arm64)
    #if os(Linux) || os(Android)
    architecture = "aarch64"
    #else
    architecture = "arm64"
    #endif
    #elseif arch(x86_64)
    architecture = "x86_64"
    #else
    architecture = nil
    #endif
    guard let architecture else { return nil }

    #if os(macOS)
    return "\(architecture)-apple-macosx"
    #elseif os(Linux)
    return "\(architecture)-unknown-linux-gnu"
    #elseif os(Windows)
    return "\(architecture)-unknown-windows-msvc"
    #elseif os(Android)
    return "\(architecture)-linux-android"
    #else
    return nil
    #endif
  }

  /// The products directories SwiftPM's established layouts give `request`,
  /// derived from the build scratch directory rather than another SwiftPM
  /// query. Swift Build is SwiftPM 6.4's default engine and uses capitalized
  /// `out/Products/<Configuration>` folders, with platform variant suffixes
  /// for the iOS-family layouts KCode has already validated. The native
  /// engine uses lowercase `<triple>/<configuration>` for cross builds and
  /// for current host builds; the bare `<configuration>` spelling remains as
  /// a compatibility candidate for artifacts produced by older toolchains.
  /// Because native products triples are spelled both with and without their
  /// OS version in existing build trees, both spellings are candidates.
  /// Other layouts return no directory: guessing one could remove an
  /// unrelated artifact.
  func inferredProductsDirectories(for request: BuildRequest) -> [URL] {
    let scratch = derivedData(for: request)
    switch request.buildSystem ?? .swiftbuild {
    case .swiftbuild:
      let products = scratch.appending(path: "out/Products", directoryHint: .isDirectory)
      let configuration = request.configuration.rawValue
      guard let destination = request.destination else {
        return [products.appending(path: configuration, directoryHint: .isDirectory)]
      }
      switch destination.platform {
      case .macOS:
        return [products.appending(path: configuration, directoryHint: .isDirectory)]
      case .macCatalyst:
        return [products.appending(path: configuration + "-maccatalyst", directoryHint: .isDirectory)]
      case .iOS:
        return [products.appending(path: configuration + "-iphoneos", directoryHint: .isDirectory)]
      case .iOSSimulator:
        return [products.appending(path: configuration + "-iphonesimulator", directoryHint: .isDirectory)]
      case .tvOS, .tvOSSimulator, .watchOS, .watchOSSimulator, .visionOS, .visionOSSimulator:
        return []
      }
    case .native:
      let configuration = request.configuration.swiftPMValue
      if let triple = request.destination?.targetTriple {
        let versionless = KiosRuntimeEnvironment.versionlessTriple(triple)
        // SwiftPM 6.4's native cross-build layout strips the OS version. Keep the full-triple
        // spelling as a compatibility candidate for artifacts produced by older toolchains.
        let triples = triple == versionless ? [triple] : [versionless, triple]
        return triples.map { triple in
          scratch.appending(path: triple, directoryHint: .isDirectory)
            .appending(path: configuration, directoryHint: .isDirectory)
        }
      }
      var hostCandidates: [URL] = []
      if let hostTriple = Self.nativeHostProductsTriple {
        hostCandidates.append(
          scratch.appending(path: hostTriple, directoryHint: .isDirectory)
            .appending(path: configuration, directoryHint: .isDirectory))
      }
      hostCandidates.append(scratch.appending(path: configuration, directoryHint: .isDirectory))
      return hostCandidates
    case .xcode:
      return []
    }
  }

  /// The executable image names `request` can link. An explicit library
  /// target links no executable. Executable products and whole-package
  /// builds include both their target names and the product spelling:
  /// SwiftPM can link an executable either as its target or under the
  /// executable product's name, while absent candidates are benign to the
  /// invalidation pass.
  func executableNames(for request: BuildRequest, manifest: PackageManifest) -> [String] {
    let executableTargets = manifest.targets.filter { $0.type == "executable" }
    if let target = request.target {
      guard executableTargets.contains(where: { $0.name == target }) else { return [] }
      var names: Set<String> = [target]
      for product in manifest.products where product.targets?.contains(target) == true {
        names.insert(product.name)
      }
      return names.sorted()
    }

    var names: Set<String> = []
    func addProduct(named product: String) {
      guard let entry = manifest.products.first(where: { $0.name == product })
      else { return }
      let productTargets = Set(entry.targets ?? [])
      let executables = executableTargets.filter { productTargets.contains($0.name) }
      guard !executables.isEmpty else { return }
      names.insert(product)
      for target in executables {
        names.insert(target.name)
      }
    }

    if let product = request.product {
      addProduct(named: product)
    } else {
      for target in executableTargets {
        names.insert(target.name)
      }
      for product in manifest.products {
        addProduct(named: product.name)
      }
    }
    return names.sorted()
  }

  /// Removes executable images whose untracked KiOS archive inputs are newer
  /// before a plain build. The products locations are inferred only for the
  /// layouts in `inferredProductsDirectories(for:)`; when the layout is not
  /// established, the build keeps SwiftPM's ordinary behavior rather than
  /// deleting at a guessed path.
  func invalidateKiosLinkedExecutables(
    for request: BuildRequest,
    manifest: PackageManifest,
    linkerArchives: [URL]
  ) throws {
    guard request.kiosAliasing, !linkerArchives.isEmpty else { return }
    let productsDirectories = inferredProductsDirectories(for: request)
    guard !productsDirectories.isEmpty else { return }
    for executableName in executableNames(for: request, manifest: manifest) {
      for products in productsDirectories {
        try KiosLinkedExecutableInvalidation.removeStaleExecutable(
          named: executableName,
          in: products,
          linkerArchives: linkerArchives,
          report: { console($0) })
      }
    }
  }

  /// `swift package resolve` for the package.
  public func resolveDependencies(for request: BuildRequest) async throws {
    let command = try packageCommand(["resolve"], for: request)
    console(command.display)
    let status = try await ProcessRunner.run(command) { console($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
  }

  /// SwiftPM normally materializes checkouts during compilation. A source build
  /// of Foundation needs the pinned ICU data before the compiler starts, so
  /// resolve the graph first when the checkout is missing or the pins changed.
  func preparingFoundation(
    _ request: BuildRequest, modules: KiosModuleSet
  ) async throws -> BuildRequest {
    guard request.kiosAliasing, modules.directories.isEmpty, modules.modules.contains("Foundation"),
          ProcessInfo.processInfo.environment["KIOS_FOUNDATION_ICU_PATH"] == nil else { return request }
    let scratch = derivedData(for: request)
    let source = ICUData.sourceDirectory(in: scratch).appending(path: "icu_packaged_data.cpp")
    let pins = request.package.appending(path: "Package.resolved")
    func modified(_ url: URL) throws -> Date {
      guard FileManager.default.fileExists(atPath: url.path) else { return .distantPast }
      return try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
    }
    let checkoutDate = try modified(source)
    if try checkoutDate == .distantPast || modified(pins) > checkoutDate {
      let flags = request.automaticallyResolveDependencies ? [] : Self.resolutionPinningFlags
      let command = try packageCommand(flags + ["show-dependencies", "--format", "flatlist"], for: request)
      let status = try await ProcessRunner.run(command) { console($0) }
      guard status == 0 else {
        throw KCodeError.commandFailed(command: command.display, status: status)
      }
    }
    var prepared = request
    prepared.extraSwiftFlags += try ICUData.compilerFlags(scratch: scratch)
    return prepared
  }

  /// The KiOS source tree `request` runs against, when aliasing is on.
  /// Finding it before asking SwiftPM for a products path keeps a plain
  /// package outside a KiOS tree from paying for an extra `swift` process.
  func kiosTree(for request: BuildRequest) -> KiosTree? {
    guard request.kiosAliasing else { return nil }
    return KiosTree.locate(from: request.package, config: projectConfig(for: request))
  }

  /// The environment a KiOS executable needs at run time: its products
  /// directory for resource bundles and, when the tree has one built, the
  /// host bridge's dynamic library. Ambient explicit settings win.
  func kiosRuntimeEnvironment(for request: BuildRequest, products: URL) throws -> [String: String] {
    guard let tree = kiosTree(for: request) else { return [:] }
    return try KiosRuntimeEnvironment(
      kiosTree: tree.url, products: products, destination: request.destination,
      package: request.package).variables
  }

  /// Whether the running process can use the host bridge implemented by
  /// `Tools/KiosHostBridge`. That bridge presently wraps Apple's windowing
  /// and GPU surface; non-Apple runs have no bridge to build yet and keep
  /// their existing headless behavior rather than failing on Apple-only
  /// windowing sources. Its present implementations are the macOS,
  /// Mac Catalyst and iOS-simulator windowing surfaces.
  static func hostBridgeIsAvailable(for destination: Destination?) -> Bool {
    #if canImport(Darwin)
    guard let platform = destination?.platform else { return true }
    switch platform {
    case .macOS, .macCatalyst, .iOSSimulator:
      return true
    case .iOS, .tvOS, .tvOSSimulator, .watchOS, .watchOSSimulator, .visionOS, .visionOSSimulator:
      return false
    }
    #else
    return false
    #endif
  }

  /// The request that builds the host bridge for the same triple as the
  /// executable it will serve. The bridge deliberately does not use KiOS
  /// module aliases or the KiOS module-overlay SDK: it is the boundary that
  /// binds the host platform's own window system and GPU. Nil when the tree
  /// has no host-bridge package.
  static func hostBridgeRequest(for request: BuildRequest, in tree: KiosTree) -> BuildRequest? {
    let package = tree.url.appending(path: "Tools/KiosHostBridge", directoryHint: .isDirectory)
    guard FileManager.default.fileExists(atPath: package.appending(path: "Package.swift").path)
    else { return nil }
    var bridge = BuildRequest(package: package, configuration: request.configuration)
    bridge.product = "KiosHostBridge"
    bridge.destination = request.destination
    bridge.buildSystem = request.buildSystem
    bridge.toolchain = request.toolchain
    if let derivedData = request.derivedData {
      bridge.derivedData = derivedData.appending(path: "KiosHostBridge", directoryHint: .isDirectory)
    }
    // The bridge's dependencies are local to the KiOS tree; like every
    // source-package build, it may not rewrite a pins file implicitly.
    bridge.automaticallyResolveDependencies = false
    bridge.kiosAliasing = false
    return bridge
  }

  /// The host bridge library for `request`, building it when neither the
  /// legacy tree products nor KCode's derived-data products already contain
  /// it. Nil when this target has no host-bridge implementation or the tree
  /// does not carry its package.
  func hostBridge(for request: BuildRequest, in tree: KiosTree) async throws -> URL? {
    if let existing = try KiosRuntimeEnvironment.hostBridge(in: tree.url, destination: request.destination) {
      return existing
    }
    guard Self.hostBridgeIsAvailable(for: request.destination),
          let bridgeRequest = Self.hostBridgeRequest(for: request, in: tree)
    else { return nil }
    let existingProducts = try await binPath(for: bridgeRequest)
    let existing = KiosRuntimeEnvironment.libraryCandidate(in: existingProducts)
    if FileManager.default.fileExists(atPath: existing.path) {
      return existing
    }
    console("Building KiosHostBridge")
    try await build(bridgeRequest)
    // Products queries for a Catalyst build can only be corrected once the
    // build system's layout is known, so ask again rather than assuming the
    // pre-build answer.
    let products = try await binPath(for: bridgeRequest)
    let library = KiosRuntimeEnvironment.libraryCandidate(in: products)
    guard FileManager.default.fileExists(atPath: library.path) else {
      throw KCodeError.artifactMissing(library.path)
    }
    return library
  }

  /// The application identity a run bundle uses. Explicit request metadata
  /// (normally an Xcode target's build settings) wins; a plain SwiftPM
  /// package's conventional `Info.klist` is next, exactly as in `kcode bundle`.
  static func applicationBundleMetadata(
    for request: BuildRequest
  ) throws -> (identifier: String?, version: String?, buildNumber: String?) {
    let packageMetadata = try Bundler.infoKlistMetadata(in: request.package)
    return (
      identifier: request.applicationBundleIdentifier ?? packageMetadata?.identifier,
      version: request.applicationVersion ?? packageMetadata?.version,
      buildNumber: request.applicationBuildNumber ?? packageMetadata?.buildNumber
    )
  }

  /// Builds and runs the package's executable, streaming output to
  /// `console`. The program inherits the terminal. Application runs build
  /// first and start the copied executable from an application bundle: UIKit's
  /// scene service requires it on Catalyst, and Xcode application targets need
  /// the bundle's resource arrangement on the native Mac destination too.
  public func run(_ request: BuildRequest, arguments programArguments: [String] = []) async throws {
    try Self.requirePackage(at: request.package)
    let manifest = try await manifest(for: request.package, using: request)
    let selected = try runRequest(for: request, manifest: manifest)
    let kiosModules = try await resolvableKiosModules(for: selected, manifest: manifest)
    let runRequest = try await preparingFoundation(selected, modules: kiosModules)
    var productsBeforeBuild: URL?
    if !kiosModules.linkerArchives.isEmpty {
      productsBeforeBuild = try await binPath(for: runRequest)
    }

    if Self.usesApplicationRunBundle(for: runRequest) {
      let plan = try macCatalystRunPlan(
        for: runRequest, arguments: programArguments, kiosModules: kiosModules)
      if let productsBeforeBuild {
        try KiosLinkedExecutableInvalidation.removeStaleExecutable(
          named: plan.executableName,
          in: productsBeforeBuild,
          linkerArchives: kiosModules.linkerArchives,
          report: { console($0) })
      }
      console(plan.buildCommand.display)
      let buildStatus = try await ProcessRunner.run(plan.buildCommand) { console($0) }
      guard buildStatus == 0 else {
        throw KCodeError.commandFailed(command: plan.buildCommand.display, status: buildStatus)
      }

      let products: URL
      if let productsBeforeBuild {
        products = productsBeforeBuild
      } else {
        products = try await binPath(for: runRequest)
      }
      let builtExecutable = products.appending(path: plan.executableName)
      guard FileManager.default.isExecutableFile(atPath: builtExecutable.path) else {
        throw KCodeError.artifactMissing("the executable `\(plan.executableName)` at \(builtExecutable.path)")
      }
      let applicationMetadata = try Self.applicationBundleMetadata(for: runRequest)
      let bundleDescription = MacCatalystRunBundle(
        executableName: plan.executableName,
        destination: runRequest.destination,
        infoPlistTemplate: runRequest.applicationInfoPlist ??
          Bundler.infoPlistTemplate(in: runRequest.package, destination: runRequest.destination),
        bundleIdentifier: applicationMetadata.identifier,
        version: applicationMetadata.version,
        buildNumber: applicationMetadata.buildNumber)
      let applications = derivedData(for: runRequest)
        .appending(path: "Applications", directoryHint: .isDirectory)
      let installedBundle = try bundleDescription.install(executable: builtExecutable, in: applications)
      let bundleResources = installedBundle.appending(path: "Contents/Resources", directoryHint: .isDirectory)
      try Bundler.copyResourceTreeContents(
        from: Bundler.applicationResourceDirectory(for: runRequest), into: bundleResources)
      try Bundler.copySwiftPMResourceBundles(from: products, into: bundleResources)
      try await Bundler(driver: self).compileAssetCatalogs(
        in: bundleResources, for: runRequest,
        applicationInfoPlist: installedBundle.appending(path: "Contents/Info.plist"))

      var command = plan.runCommand
      try await addKiosRuntimeEnvironment(to: &command, for: runRequest, products: products)
      if ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_PATH"]?.isEmpty != false {
        command.environment["PACKAGE_RESOURCE_BUNDLE_PATH"] = bundleResources.path
      }
      console(command.invocation)
      let status = try await ProcessRunner.run(command)
      guard status == 0 else {
        throw KCodeError.commandFailed(command: command.invocation, status: status)
      }
      return
    }

    if let productsBeforeBuild,
       let executableName = runRequest.product ?? runRequest.target {
      try KiosLinkedExecutableInvalidation.removeStaleExecutable(
        named: executableName,
        in: productsBeforeBuild,
        linkerArchives: kiosModules.linkerArchives,
        report: { console($0) })
    }
    var command = try runCommand(
      for: runRequest, arguments: programArguments,
      kiosModules: kiosModules)
    if kiosTree(for: runRequest) != nil {
      let products: URL
      if let productsBeforeBuild {
        products = productsBeforeBuild
      } else {
        products = try await binPath(for: runRequest)
      }
      try await addKiosRuntimeEnvironment(to: &command, for: runRequest, products: products)
    }
    console(command.display)
    let status = try await ProcessRunner.run(command)
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
  }

  /// The settings `-showBuildSettings` and `kcode settings` print:
  /// `KEY = value` pairs in xcodebuild's shape.
  public func buildSettings(
    for request: BuildRequest, manifest: PackageManifest
  ) throws -> [(String, String)] {
    var lines: [(String, String)] = [
      ("ACTION", "build"),
      ("BUILD_DIR", derivedData(for: request).path),
      ("CONFIGURATION", request.configuration.rawValue),
      ("KIOS_ALIASING", request.kiosAliasing ? "YES" : "NO"),
      ("PACKAGE_NAME", manifest.name),
      ("PACKAGE_PATH", request.package.path),
      ("PRODUCT_NAME", request.product ?? request.target ?? manifest.name),
      ("SRCROOT", request.package.path),
      ("SWIFT_EXEC", try swiftExecutable(for: request)),
      ("SWIFT_VERSION", "6.4"),
      ("TOOLCHAIN", "kcode"),
    ]
    let sysroot = try sdk(for: request).flatMap { $0.isModuleOverlay ? nil : $0 }
    if let sysroot {
      lines.append(("SDKROOT", sysroot.url.path))
      lines.append(("SDK_NAME", sysroot.name))
      if let version = sysroot.version {
        lines.append(("SDK_VERSION", version))
      }
      if let platform = sysroot.platformName {
        lines.append(("PLATFORM_NAME", platform))
      }
    }
    if let destination = request.destination {
      if sysroot?.platformName == nil {
        lines.append(("PLATFORM_NAME", destination.platform.rawValue))
      }
      if sysroot?.version == nil {
        lines.append(("SDK_VERSION", destination.osVersion))
      }
      lines.append(("TARGET_TRIPLE", destination.targetTriple ?? "host"))
    }
    for (key, value) in request.settings.sorted(by: { $0.key < $1.key }) {
      lines.append((key, value))
    }
    return lines
  }

  /// The `swift package clean` command for `request`.
  public func cleanCommand(for request: BuildRequest) throws -> Command {
    Command(
      executable: try swiftExecutable(for: request),
      arguments: [
        "package", "--package-path", request.package.path,
        "--scratch-path", derivedData(for: request).path,
        "clean",
      ]
    )
  }

  /// Builds `request`, streaming the compiler's output to `console`.
  /// Throws `KCodeError.commandFailed` on a nonzero exit. A build with KiOS
  /// aliasing off has no module closure or archive-invalidation question to
  /// answer, so it does not pay for a package-manifest query before invoking
  /// SwiftPM.
  public func build(_ request: BuildRequest) async throws {
    let command = try await preparedBuildCommand(for: request)
    console(command.display)
    let status = try await ProcessRunner.run(command) { console($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
  }

  func preparedBuildCommand(for request: BuildRequest) async throws -> Command {
    try Self.requirePackage(at: request.package)
    let kiosModules: KiosModuleSet
    if request.kiosAliasing {
      let manifest = try await manifest(for: request.package, using: request)
      kiosModules = try await resolvableKiosModules(for: request, manifest: manifest)
      try invalidateKiosLinkedExecutables(
        for: Self.selectingBuildSystem(request, directories: kiosModules.directories),
        manifest: manifest, linkerArchives: kiosModules.linkerArchives)
    } else {
      kiosModules = .none
    }
    let prepared = try await preparingFoundation(request, modules: kiosModules)
    return try buildCommand(for: prepared, kiosModules: kiosModules)
  }

  /// Products directories to inspect after a test build, with SwiftPM's own
  /// answer first and the established Swift Build/native layouts following as
  /// fallbacks. The query can lag Swift Build's platform-variant layout, but
  /// it remains authoritative when it is correct.
  func productsDirectoryCandidates(for request: BuildRequest) async throws -> [URL] {
    var candidates = [try await binPath(for: request)]
    for inferred in inferredProductsDirectories(for: request)
    where !candidates.contains(where: { $0.path == inferred.path }) {
      candidates.append(inferred)
    }
    return candidates
  }

  /// The `.xctest` products a completed test build left in `directories`.
  /// Products for another platform or architecture are not executable in the
  /// selected simulator; skipping them matters because SwiftPM's products
  /// query can lag Swift Build's platform-variant directory layout while a
  /// stale host build still occupies the unvarianted one.
  func simulatorTestBundles(
    in directories: [URL],
    for destination: Destination
  ) throws -> [SimulatorTestBundle] {
    guard let triple = destination.targetTriple,
          let architecture = triple.split(separator: "-").first
    else {
      throw KCodeError.invalidArgument("the iOS Simulator destination has no target triple")
    }
    var incompatible: [URL] = []
    for directory in directories where FileManager.default.fileExists(atPath: directory.path) {
      var directoryBundles: [SimulatorTestBundle] = []
      let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
      for entry in entries where entry.hasSuffix(".xctest") {
        let bundle = try SimulatorTestBundle(
          bundle: directory.appending(path: entry, directoryHint: .isDirectory))
        let image = try MachOImage.read(at: bundle.binary)
        // PLATFORM_IOSSIMULATOR in mach-o/loader.h. An exact architecture
        // match keeps a universal host products directory from supplying a
        // stale sibling of the destination build.
        if image.platform == 7, image.architecture == String(architecture) {
          directoryBundles.append(bundle)
        } else {
          incompatible.append(bundle.binary)
        }
      }
      // One build's test products share one products directory. Returning
      // the first compatible set prevents a stale fallback layout from
      // adding a second copy of the same tests to the run.
      if !directoryBundles.isEmpty {
        return directoryBundles
      }
    }
    if let first = incompatible.first {
      throw KCodeError.invalidArgument(
        "the test product at \(first.path) is not an iOS Simulator \(architecture) binary")
    }
    throw KCodeError.artifactMissing(
      "a built .xctest product in \(directories.map(\.path).joined(separator: ", "))")
  }

  /// Builds the small launcher Swift Testing needs in the simulator. SwiftPM
  /// ships its launcher only as a macOS host binary, and iOS test bundles are
  /// loadable bundles without a generated executable entry point. The launcher
  /// therefore dlopens the destination bundle and enters Swift Testing's own
  /// SwiftPM entry point after the image is loaded.
  func simulatorTestHelper(for request: BuildRequest, platform: URL) async throws -> URL {
    let root = derivedData(for: request)
      .appending(path: "KCodeSimulatorTestHelper", directoryHint: .isDirectory)
    let package = try SimulatorTestHelperPackage.write(in: root)
    var helper = BuildRequest(package: package, configuration: request.configuration)
    helper.product = "KCodeSimulatorTestHelper"
    helper.destination = request.destination
    helper.buildSystem = request.buildSystem
    helper.jobs = request.jobs
    helper.toolchain = request.toolchain
    helper.derivedData = root.appending(path: "Products", directoryHint: .isDirectory)
    helper.indexStoreDisabled = request.indexStoreDisabled
    helper.automaticallyResolveDependencies = false
    helper.kiosAliasing = false
    let frameworks = platform.appending(path: "Developer/Library/Frameworks", directoryHint: .isDirectory).path
    helper.extraSwiftFlags = [
      "-Xswiftc", "-F", "-Xswiftc", frameworks,
      "-Xlinker", "-F", "-Xlinker", frameworks,
    ]
    try await build(helper)

    for products in try await productsDirectoryCandidates(for: helper) {
      let executable = products.appending(path: "KCodeSimulatorTestHelper")
      if FileManager.default.isExecutableFile(atPath: executable.path) {
        let image = try MachOImage.read(at: executable)
        let architecture = request.destination?.targetTriple?.split(separator: "-").first.map(String.init)
        guard image.platform == 7, image.architecture == architecture else {
          throw KCodeError.invalidArgument(
            "the KCodeSimulatorTestHelper at \(executable.path) does not match the iOS Simulator destination")
        }
        return executable
      }
    }
    throw KCodeError.artifactMissing("the KCodeSimulatorTestHelper executable")
  }

  /// Prefixes environment entries in the shape CoreSimulator passes to a
  /// spawned process.
  static func simctlChildEnvironment(_ environment: [String: String]) -> [String: String] {
    Dictionary(uniqueKeysWithValues: environment.map { ("SIMCTL_CHILD_\($0.key)", $0.value) })
  }

  /// The environment a test process receives inside the simulator. XCTest,
  /// Swift Testing and their support libraries are in the host platform
  /// directory rather than the runtime root, so dyld needs the same search
  /// paths Xcode's test daemon arranges. KiOS's resource and host-bridge
  /// variables are translated through `SIMCTL_CHILD_` because simctl — not
  /// the spawned test binary — consumes the launcher environment.
  func simulatorChildEnvironment(
    for request: BuildRequest,
    products: URL,
    platform: URL
  ) async throws -> [String: String] {
    var probe = Command(executable: "true")
    try await addKiosRuntimeEnvironment(to: &probe, for: request, products: products)

    let ambient = ProcessInfo.processInfo.environment
    var variables: [String: String] = [:]
    for name in [
      "KIOS_HOST_BRIDGE",
      "PACKAGE_RESOURCE_BUNDLE_PATH",
      "SWIFT_TESTING_XCTEST_INTEROP_MODE",
      "LLVM_PROFILE_FILE",
    ] {
      if let value = ambient[name], !value.isEmpty {
        variables[name] = value
      }
    }
    for (name, value) in probe.environment where variables[name] == nil {
      variables[name] = value
    }

    func prependSearchPath(_ name: String, directories: [URL]) {
      var paths = directories.map(\.path)
      if let existing = variables[name], !existing.isEmpty {
        paths += existing.split(separator: ":").map(String.init)
      }
      var unique: [String] = []
      for path in paths where !unique.contains(path) {
        unique.append(path)
      }
      variables[name] = unique.joined(separator: ":")
    }
    prependSearchPath("DYLD_FRAMEWORK_PATH", directories: [
      platform.appending(path: "Developer/Library/Frameworks", directoryHint: .isDirectory),
      platform.appending(path: "Developer/Library/PrivateFrameworks", directoryHint: .isDirectory),
    ])
    prependSearchPath("DYLD_LIBRARY_PATH", directories: [
      platform.appending(path: "Developer/usr/lib", directoryHint: .isDirectory),
      products,
    ])
    if variables["SWIFT_TESTING_XCTEST_INTEROP_MODE"] == nil {
      variables["SWIFT_TESTING_XCTEST_INTEROP_MODE"] = "complete"
    }
    if variables["NO_COLOR"] == nil {
      variables["NO_COLOR"] = "1"
    }
    return variables
  }

  /// Builds the package's test products for an iOS Simulator destination,
  /// boots the destination device, and runs each test bundle there. SwiftPM's
  /// host `swift test` cannot execute a cross-built iOS binary: compilation
  /// therefore uses `swift build --build-tests`, while execution follows
  /// SwiftPM's own two harnesses — the runtime's XCTest runner for XCTest and
  /// a destination-built helper for Swift Testing.
  func testOnSimulator(
    _ request: BuildRequest,
    filter: String?,
    skip: String?
  ) async throws {
    if request.codeCoverage {
      throw KCodeError.invalidArgument(
        "code coverage is not supported for iOS Simulator tests yet")
    }
    if request.destination?.generic == true {
      throw KCodeError.invalidArgument("a generic iOS Simulator destination has no device tests can run on")
    }
    let kiosModules = try await resolvableKiosModules(for: request)
    let prepared = try await preparingFoundation(request, modules: kiosModules)
    let buildCommand = try testBuildCommand(for: prepared, kiosModules: kiosModules)
    console(buildCommand.display)
    let buildStatus = try await ProcessRunner.run(buildCommand) { console($0) }
    guard buildStatus == 0 else {
      throw KCodeError.commandFailed(command: buildCommand.display, status: buildStatus)
    }

    let productsDirectories = try await productsDirectoryCandidates(for: request)
    guard let destination = request.destination else {
      throw KCodeError.invalidArgument("simulator tests need an explicit destination")
    }
    guard !destination.generic else {
      throw KCodeError.invalidArgument("a generic iOS Simulator destination has no device tests can run on")
    }
    let bundles = try simulatorTestBundles(in: productsDirectories, for: destination)
    // Resource bundles and package frameworks belong beside the compatible
    // test product, which is not necessarily the first products candidate:
    // an unvarianted host directory can still exist from an earlier build.
    let products = bundles[0].bundle.deletingLastPathComponent()

    let control = SimulatorControl()
    let device = try await control.selection(for: destination)
    console("Using iOS simulator \(device.name) (\(device.udid))")
    try await control.boot(device)
    let platform = try await control.iPhoneSimulatorPlatformPath()
    let helper = try await simulatorTestHelper(for: request, platform: platform)
    let childEnvironment = try await simulatorChildEnvironment(
      for: request, products: products, platform: platform)
    let xctest = device.runtimeRoot.appending(path: "Developer/usr/bin/xctest")
    guard FileManager.default.isExecutableFile(atPath: xctest.path) else {
      throw KCodeError.artifactMissing("the simulator XCTest runner at \(xctest.path)")
    }

    var failures: [(command: String, status: Int32)] = []
    for bundle in bundles {
      if filter == nil, skip == nil {
        var xctestEnvironment = childEnvironment
        // XCTest must not also invoke Swift Testing at the end of its run;
        // the destination-built Swift Testing launcher below owns those tests.
        xctestEnvironment["SWIFT_TESTING_ENABLED"] = "0"
        let xctestCommand = control.spawnCommand(
          device: device,
          executable: xctest,
          arguments: [bundle.bundle.path],
          childEnvironment: Self.simctlChildEnvironment(xctestEnvironment)
        )
        console(xctestCommand.display)
        let status = try await ProcessRunner.run(xctestCommand) { console($0) }
        if status != 0 {
          failures.append((command: xctestCommand.display, status: status))
        }
      } else {
        console(
          "note: XCTest test enumeration is unavailable in the simulator for a filtered run; "
            + "Swift Testing filters still apply at runtime")
      }

      var arguments = ["--test-bundle-path", bundle.binary.path]
      if let filter {
        arguments += ["--filter", filter]
      }
      if let skip {
        arguments += ["--skip", skip]
      }
      arguments += [bundle.binary.path, "--testing-library", "swift-testing"]
      let testCommand = control.spawnCommand(
        device: device,
        executable: helper,
        arguments: arguments,
        childEnvironment: Self.simctlChildEnvironment(childEnvironment)
      )
      console(testCommand.display)
      let status = try await ProcessRunner.run(testCommand) { console($0) }
      // Swift Testing uses EX_UNAVAILABLE (69 on Darwin) when no tests match.
      // SwiftPM reports that as "no matching tests" rather than a test failure;
      // an XCTest-only product reaches the same state because Swift Testing is
      // enabled by default even when the product declares no Swift Testing tests.
      if status != 0, status != 69 {
        failures.append((command: testCommand.display, status: status))
      }
    }
    if let failure = failures.first {
      throw KCodeError.commandFailed(command: failure.command, status: failure.status)
    }
  }

  /// Runs the package's tests, optionally narrowed by `filter` and
  /// excluding tests matching `skip`.
  public func test(_ request: BuildRequest, filter: String? = nil, skip: String? = nil) async throws {
    try Self.requirePackage(at: request.package)
    if request.destination?.platform == .iOSSimulator {
      try await testOnSimulator(request, filter: filter, skip: skip)
      return
    }
    let modules = try await resolvableKiosModules(for: request)
    let prepared = try await preparingFoundation(request, modules: modules)
    let command = try testCommand(
      for: prepared, filter: filter, skip: skip, kiosModules: modules)
    console(command.display)
    let status = try await ProcessRunner.run(command) { console($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
  }

  /// Removes the package's build products.
  public func clean(_ request: BuildRequest) async throws {
    try Self.requirePackage(at: request.package)
    let command = try cleanCommand(for: request)
    console(command.display)
    let status = try await ProcessRunner.run(command) { console($0) }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
  }

  /// The package's declared products and targets, from
  /// `swift package dump-package`. `request` carries the toolchain that
  /// should answer; the ambient resolution applies when it is nil.
  public func manifest(for package: URL, using request: BuildRequest? = nil) async throws -> PackageManifest {
    try Self.requirePackage(at: package)
    let scratch = request?.derivedData ?? derivedDataStore.directory(for: package)
    let command = Command(
      executable: try swiftExecutable(for: request),
      arguments: [
        "package", "dump-package", "--package-path", package.path,
        "--scratch-path", scratch.path,
      ]
    )
    let lines = try await ProcessRunner.output(of: command)
    let data = Data(lines.joined(separator: "\n").utf8)
    do {
      return try JSONDecoder().decode(PackageManifest.self, from: data)
    } catch {
      throw KCodeError.invalidArgument(
        "could not read the manifest of \(package.path): \(error)"
      )
    }
  }
}
