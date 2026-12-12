import Foundation

/// The runtime variables a KiOS executable needs when `swift run` starts
/// it.
///
/// Resource bundles are beside the executable in SwiftPM's products
/// directory, while a host bridge is a separately built dynamic library in
/// the KiOS tree. Existing explicit variables always win: they are how a
/// caller selects a nonstandard bridge or resource location.
struct KiosRuntimeEnvironment: Sendable, Equatable {
  /// Environment variable through which KStoreKit's local storefront harness
  /// receives the `.storekit` configuration selected for a run. The spelling
  /// is a KCode/KiOS runtime contract; KCode itself remains independent of the
  /// KStoreKit module.
  static let storeKitConfigurationEnvironmentKey = "KIOS_STOREKIT_CONFIGURATION"

  /// Variables to add to the executable's inherited environment.
  var variables: [String: String]

  /// Creates the runtime environment for an executable whose products are
  /// in `products`. `kiosTree` is nil when no KiOS source tree is visible.
  /// `package` is the run package: Xcode-project synthesis places referenced
  /// StoreKit configurations in its `StoreKitConfiguration` directory.
  init(
    kiosTree: URL?, products: URL,
    destination: Destination? = nil,
    package: URL? = nil,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws {
    var variables: [String: String] = [:]
    if environment["PACKAGE_RESOURCE_BUNDLE_PATH"]?.isEmpty != false {
      variables["PACKAGE_RESOURCE_BUNDLE_PATH"] = products.path
    }
    if environment["KIOS_HOST_BRIDGE"]?.isEmpty != false,
       let kiosTree,
       let bridge = try Self.hostBridge(in: kiosTree, destination: destination) {
      variables["KIOS_HOST_BRIDGE"] = bridge.path
    }
    if let catalog = Self.coreGlyphsCatalog(destination: destination, environment: environment) {
      variables["KIOS_SYMBOL_CATALOG"] = catalog
    }
    if environment[Self.storeKitConfigurationEnvironmentKey]?.isEmpty != false,
       let package,
       let configuration = Self.storeKitConfiguration(in: package) {
      variables[Self.storeKitConfigurationEnvironmentKey] = configuration.path
    }
    self.variables = variables
  }

  /// The single StoreKit test configuration KCode carries beside a
  /// synthesized package, or nil when there is no unambiguous selection.
  /// Multiple configurations need scheme-specific selection; guessing one
  /// would silently test the wrong storefront.
  static func storeKitConfiguration(in package: URL) -> URL? {
    let root = package.appending(path: "StoreKitConfiguration", directoryHint: .isDirectory)
    guard let enumerator = FileManager.default.enumerator(
      at: root,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    ) else { return nil }
    var configurations: [URL] = []
    for case let file as URL in enumerator {
      guard file.pathExtension == "storekit",
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      else { continue }
      configurations.append(file.standardizedFileURL)
      if configurations.count == 2 { return nil }
    }
    return configurations.first
  }

  /// The iOS runtime's CoreGlyphs catalog for an iOS-family KiOS process,
  /// when the selected Developer installation or the host's mounted runtime
  /// volumes carry one. KCoreUI can use the host macOS catalog as a last
  /// resort, but iOS-family rendering belongs to the iOS catalog whenever it
  /// is installed; a native macOS run deliberately keeps the host catalog.
  static func coreGlyphsCatalog(
    destination: Destination?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> String? {
    guard destination?.platform.isIOSFamily == true else { return nil }
    guard environment["KIOS_SYMBOL_CATALOG"]?.isEmpty != false,
          environment["IPHONE_SIMULATOR_ROOT"]?.isEmpty != false
    else { return nil }
    return firstExistingCoreGlyphsCatalog(
      developerDirectory: Bundler.selectedDeveloperDirectory(),
      volumesRoot: URL(filePath: "/Library/Developer/CoreSimulator/Volumes", directoryHint: .isDirectory))
  }

  /// The first existing catalog in the deterministic runtime locations.
  /// The volume scan is one directory deep: each mounted runtime is itself a
  /// root filesystem, while some layouts keep that root in `RuntimeRoot`.
  static func firstExistingCoreGlyphsCatalog(developerDirectory: URL?, volumesRoot: URL) -> String? {
    let catalogSuffix = "System/Library/CoreServices/CoreGlyphs.bundle/Assets.car"
    var roots: [URL] = []
    if let developerDirectory {
      roots.append(developerDirectory.appending(
        path: "Platforms/iPhoneOS.platform/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS.simruntime/Contents/Resources/RuntimeRoot",
        directoryHint: .isDirectory))
    }
    roots.append(URL(filePath:
      "/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS.simruntime/Contents/Resources/RuntimeRoot",
      directoryHint: .isDirectory))
    if let volumes = try? FileManager.default.contentsOfDirectory(atPath: volumesRoot.path) {
      for volume in volumes.sorted().reversed() {
        let root = volumesRoot.appending(path: volume, directoryHint: .isDirectory)
        roots.append(root)
        roots.append(root.appending(path: "RuntimeRoot", directoryHint: .isDirectory))
      }
    }
    for root in roots {
      let catalog = root.appending(path: catalogSuffix)
      if FileManager.default.fileExists(atPath: catalog.path) { return catalog.path }
    }
    return nil
  }

  /// The newest host-bridge library in `tree`'s KiosHostBridge build
  /// products, or nil when the bridge has not been built. SwiftPM's host
  /// layout is `.build/debug`; the harness's native Xcode layout is
  /// `.build/native-xcode/<triple>/debug`. Triple directories are limited
  /// to this process's operating system and, when Swift knows it,
  /// architecture, so a tree containing several hosts' artifacts cannot
  /// hand the process a library it cannot load. An explicit destination
  /// accepts only products laid out for that destination: a flat host
  /// `.build/debug` library is not loadable in a Mac Catalyst or simulator
  /// process merely because both use dylibs.
  static func hostBridge(in tree: URL, destination: Destination? = nil) throws -> URL? {
    let scratch = tree.appending(
      path: "Tools/KiosHostBridge/.build", directoryHint: .isDirectory)
    var candidates: [URL] = []
    let destinationTriple = destination?.targetTriple
    if flatHostProductsAreCompatible(for: destination) {
      for products in [
        scratch.appending(path: "debug", directoryHint: .isDirectory),
        scratch.appending(path: "out/Products/Debug", directoryHint: .isDirectory),
      ] {
        candidates.append(libraryCandidate(in: products))
      }
    }

    if let destinationTriple {
      let versionless = versionlessTriple(destinationTriple)
      let tripleDirectories = destinationTriple == versionless ? [destinationTriple] : [destinationTriple, versionless]
      for triple in tripleDirectories {
        candidates.append(
          libraryCandidate(
            in: scratch
              .appending(path: triple, directoryHint: .isDirectory)
              .appending(path: "debug", directoryHint: .isDirectory)))
      }
    }

    // Swift Build lays Apple cross-build products out by platform variant,
    // not by triple. These are debug harness artifacts; release products are
    // discovered through the destination triple's native layout above.
    let swiftBuildProductDirectory: String?
    switch destination?.platform {
    case .macCatalyst:
      swiftBuildProductDirectory = "Debug-maccatalyst"
    case .iOS:
      swiftBuildProductDirectory = "Debug-iphoneos"
    case .iOSSimulator:
      swiftBuildProductDirectory = "Debug-iphonesimulator"
    case nil, .macOS, .tvOS, .tvOSSimulator, .watchOS, .watchOSSimulator, .visionOS, .visionOSSimulator:
      swiftBuildProductDirectory = nil
    }
    if let swiftBuildProductDirectory {
      candidates.append(
        libraryCandidate(
          in: scratch.appending(
            path: "out/Products/\(swiftBuildProductDirectory)", directoryHint: .isDirectory)))
    }

    let nativeXcode = scratch.appending(path: "native-xcode", directoryHint: .isDirectory)
    if FileManager.default.fileExists(atPath: nativeXcode.path) {
      for triple in try FileManager.default.contentsOfDirectory(atPath: nativeXcode.path).sorted() {
        guard tripleMatchesHost(triple) else { continue }
        if let destinationTriple {
          let versionless = versionlessTriple(destinationTriple)
          guard triple == destinationTriple || triple == versionless else { continue }
        } else {
          #if canImport(Darwin)
          // A host macOS run cannot load a Mac Catalyst or simulator bridge
          // merely because both triples are Apple triples for this machine.
          guard triple.contains("-apple-macosx") else { continue }
          #endif
        }
        candidates.append(
          libraryCandidate(
            in: nativeXcode
              .appending(path: triple, directoryHint: .isDirectory)
              .appending(path: "debug", directoryHint: .isDirectory)))
      }
    }

    var existing: [(url: URL, modified: Date)] = []
    for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
      let attributes = try FileManager.default.attributesOfItem(atPath: candidate.path)
      existing.append((
        url: candidate,
        modified: attributes[.modificationDate] as? Date ?? .distantPast
      ))
    }
    return existing
      .sorted { left, right in
        if left.modified == right.modified {
          return left.url.path < right.url.path
        }
        return left.modified > right.modified
      }
      .first?.url
  }

  /// Whether SwiftPM's unqualified host products can serve `destination`.
  /// They are host macOS libraries: an iOS-family destination cannot load
  /// them, and an explicitly cross-architecture macOS destination cannot
  /// load this process architecture's copy.
  static func flatHostProductsAreCompatible(for destination: Destination?) -> Bool {
    guard let destination else { return true }
    guard destination.platform == .macOS else { return false }
    guard let architecture = destination.arch else { return true }
    guard let hostArchitecture else { return false }
    return architecture == hostArchitecture
  }

  /// The products-directory spelling the harness uses for a versioned
  /// target triple: OS version numbers are removed, while architecture text
  /// such as `arm64` is significant and stays intact.
  static func versionlessTriple(_ triple: String) -> String {
    triple.replacingOccurrences(
      of: #"[0-9]+(\.[0-9]+)+"#, with: "", options: .regularExpression)
  }

  /// Whether a `native-xcode` products triple belongs to the operating
  /// system and architecture of this running process. An architecture match
  /// alone is not enough: an Apple library in an `arm64-apple-…` directory
  /// cannot load in an arm64 Linux process.
  private static func tripleMatchesHost(_ triple: String) -> Bool {
    if let architecture = hostArchitecture, !triple.hasPrefix("\(architecture)-") {
      return false
    }
    #if os(Windows)
    return triple.contains("-windows-") || triple.contains("-msvc")
    #elseif os(Android)
    return triple.contains("-android")
    #elseif os(Linux)
    return triple.contains("-linux")
    #elseif canImport(Darwin)
    return triple.contains("-apple-")
    #elseif os(WASI)
    return triple.contains("-wasi")
    #else
    return true
    #endif
  }

  /// The host-bridge library path in one products directory. A dynamic
  /// library's spelling is part of the platform's binary surface, so this
  /// chooses exactly the library this process can load rather than picking
  /// a newer artifact built for another platform.
  static func libraryCandidate(in products: URL) -> URL {
    #if os(Windows)
    return products.appending(path: "KiosHostBridge.dll")
    #elseif canImport(Darwin)
    return products.appending(path: "libKiosHostBridge.dylib")
    #else
    return products.appending(path: "libKiosHostBridge.so")
    #endif
  }

  /// The architecture of this running process, when it is one Swift's
  /// compile-time conditions know.
  private static var hostArchitecture: String? {
    #if arch(arm64)
    return "arm64"
    #elseif arch(arm64_32)
    return "arm64_32"
    #elseif arch(x86_64)
    return "x86_64"
    #elseif arch(i386)
    return "i386"
    #elseif arch(arm)
    return "arm"
    #elseif arch(powerpc64)
    return "powerpc64"
    #elseif arch(powerpc64le)
    return "powerpc64le"
    #elseif arch(s390x)
    return "s390x"
    #elseif arch(riscv64)
    return "riscv64"
    #elseif arch(wasm32)
    return "wasm32"
    #else
    return nil
    #endif
  }
}
