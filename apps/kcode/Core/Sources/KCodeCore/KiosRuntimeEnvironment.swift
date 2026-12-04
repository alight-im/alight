import Foundation

/// The runtime variables a KiOS executable needs when `swift run` starts
/// it.
///
/// Resource bundles are beside the executable in SwiftPM's products
/// directory, while a host bridge is a separately built dynamic library in
/// the KiOS tree. Existing explicit variables always win: they are how a
/// caller selects a nonstandard bridge or resource location.
struct KiosRuntimeEnvironment: Sendable, Equatable {
  /// Variables to add to the executable's inherited environment.
  var variables: [String: String]

  /// Creates the runtime environment for an executable whose products are
  /// in `products`. `kiosTree` is nil when no KiOS source tree is visible.
  init(
    kiosTree: URL?, products: URL,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws {
    var variables: [String: String] = [:]
    if environment["PACKAGE_RESOURCE_BUNDLE_PATH"]?.isEmpty != false {
      variables["PACKAGE_RESOURCE_BUNDLE_PATH"] = products.path
    }
    if environment["KIOS_HOST_BRIDGE"]?.isEmpty != false,
       let kiosTree,
       let bridge = try Self.hostBridge(in: kiosTree) {
      variables["KIOS_HOST_BRIDGE"] = bridge.path
    }
    self.variables = variables
  }

  /// The newest host-bridge library in `tree`'s KiosHostBridge build
  /// products, or nil when the bridge has not been built. SwiftPM's host
  /// layout is `.build/debug`; the harness's native Xcode layout is
  /// `.build/native-xcode/<triple>/debug`. Triple directories are limited
  /// to this process's operating system and, when Swift knows it,
  /// architecture, so a tree containing several hosts' artifacts cannot
  /// hand the process a library it cannot load.
  static func hostBridge(in tree: URL) throws -> URL? {
    let scratch = tree.appending(
      path: "Tools/KiosHostBridge/.build", directoryHint: .isDirectory)
    var candidates: [URL] = []
    for products in [
      scratch.appending(path: "debug", directoryHint: .isDirectory),
      scratch.appending(path: "out/Products/Debug", directoryHint: .isDirectory),
    ] {
      candidates.append(libraryCandidate(in: products))
    }

    let nativeXcode = scratch.appending(path: "native-xcode", directoryHint: .isDirectory)
    if FileManager.default.fileExists(atPath: nativeXcode.path) {
      for triple in try FileManager.default.contentsOfDirectory(atPath: nativeXcode.path).sorted() {
        guard tripleMatchesHost(triple) else { continue }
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
  private static func libraryCandidate(in products: URL) -> URL {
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
