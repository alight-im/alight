import Foundation

/// Everything needed to compile a SwiftPM package: the "build settings" of
/// a KCode request. Both the new `kcode` CLI and the xcodebuild-compatible
/// interface resolve to this type before the driver runs.
public struct BuildRequest: Sendable {
  /// The directory holding `Package.swift`.
  public var package: URL
  /// Debug or Release.
  public var configuration: BuildConfiguration
  /// The SwiftPM build engine. By default, prebuilt KiOS modules use the
  /// native engine and other builds use SwiftPM's default.
  public var buildSystem: BuildSystem?
  /// The platform to build for; nil means the host.
  public var destination: Destination?
  /// The SDK to compile against: a canonical name from `kcode sdk list`
  /// or a path to a `.sdk` directory. Nil uses the toolchain's default
  /// sysroot.
  public var sdk: String?
  /// An installed Swift SDK identifier or target triple, forwarded to SwiftPM.
  public var swiftSDK: String?
  /// A product to build (`swift build --product`).
  public var product: String?
  /// A target to build (`swift build --target`).
  public var target: String?
  /// Whether the Apple→KiOS framework aliases are injected. On by default;
  /// `--no-kios` or `KCODE_NO_KIOS=1` turns it off.
  public var kiosAliasing: Bool
  /// A directory of already-built KiOS modules (`.swiftmodule` files and
  /// libraries) added to the search paths, for packages that do not declare
  /// the K products as dependencies.
  public var kiosModules: URL?
  /// Extra `-Xswiftc` arguments passed through verbatim.
  public var extraSwiftFlags: [String]
  /// The maximum number of concurrent SwiftPM build jobs; nil uses
  /// SwiftPM's default.
  public var jobs: Int?
  /// `-derivedDataPath`, kept for compatibility; SwiftPM's `--scratch-path`
  /// receives it.
  public var derivedData: URL?
  /// Whether SwiftPM may resolve missing dependencies implicitly during a
  /// build-like command. False keeps `Package.resolved` read-only; resolving
  /// is then the explicit `kcode resolve`/`update` step. Generated,
  /// pipeline-owned packages can opt in when they have no meaningful pins
  /// file to protect.
  public var automaticallyResolveDependencies: Bool
  /// Whether SwiftPM writes its index store. Pipeline-owned framework-set
  /// builds disable it: their products are intermediate SDK input rather than
  /// a workspace an editor indexes, and the store is a large artifact on
  /// shared hosts.
  public var indexStoreDisabled: Bool
  /// Maximum number of source files for which a native SDK compile keeps a
  /// fine-grained incremental dependency graph resident during module emission.
  var incrementalSourceLimit: Int?
  /// The toolchain to build with: a name or identifier in the toolchains
  /// directory, a path to a toolchain bundle, `default`/`latest`, or nil
  /// for the ambient resolution (`KCODE_TOOLCHAIN` → `KCODE_SWIFT` →
  /// selected → bundled → `PATH`).
  public var toolchain: String?
  /// Extra Apple→KiOS alias pairs on top of `FrameworkAliases.all`
  /// (`Aliases` in `kcode.klist`). Emitted when the K module is resolvable
  /// like any table entry.
  public var customAliases: [String: String]
  /// Whether `swift test` collects code coverage
  /// (`-enableCodeCoverage`).
  public var codeCoverage: Bool
  /// Where a test result bundle is written after a test run
  /// (`-resultBundlePath`); nil means none.
  public var resultBundle: URL?
  /// Build settings captured in compatibility mode (`SETTING=value`). KCode
  /// records them for `-showBuildSettings` but does not act on them.
  public var settings: [String: String]
  /// Whether `kcode run` starts the executable from an application bundle.
  /// Xcode application targets need their resources and bundle identity even
  /// when the platform does not impose Catalyst's scene-service requirement.
  public var runAsApplication: Bool
  /// The application's `Info.plist` template, when the input project carries
  /// one. Build variables in it are resolved when the run bundle is assembled.
  public var applicationInfoPlist: URL?
  /// Resources belonging directly to the input application's main bundle,
  /// already arranged in bundle layout by the project reader. SwiftPM package
  /// resources are separate; copying these into a target would change the
  /// bundle unchanged source code looks up.
  public var applicationResources: URL?
  /// The bundle identifier recorded by an input application project.
  public var applicationBundleIdentifier: String?
  /// The marketing version recorded by an input application project.
  public var applicationVersion: String?
  /// The build number recorded by an input application project.
  public var applicationBuildNumber: String?
  /// The app icon asset name recorded by an input application project.
  public var assetCatalogAppIconName: String?
  /// The global accent-color asset name recorded by an input application project.
  public var assetCatalogAccentColorName: String?

  /// Creates a request to build `package`, a directory containing
  /// `Package.swift`.
  public init(package: URL, configuration: BuildConfiguration = .debug) {
    self.package = package
    self.configuration = configuration
    buildSystem = nil
    destination = nil
    sdk = nil
    swiftSDK = nil
    product = nil
    target = nil
    kiosAliasing = ProcessInfo.processInfo.environment["KCODE_NO_KIOS"] != "1"
    kiosModules = nil
    extraSwiftFlags = []
    jobs = nil
    derivedData = nil
    automaticallyResolveDependencies = false
    indexStoreDisabled = false
    toolchain = nil
    customAliases = [:]
    codeCoverage = false
    resultBundle = nil
    settings = [:]
    runAsApplication = false
    applicationInfoPlist = nil
    applicationResources = nil
    applicationBundleIdentifier = nil
    applicationVersion = nil
    applicationBuildNumber = nil
    assetCatalogAppIconName = nil
    assetCatalogAccentColorName = nil
  }
}
