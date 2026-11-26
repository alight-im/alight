import Foundation

/// The root of KCode's per-package build-product directories.
///
/// SwiftPM's default is a `.build` directory inside the source package.
/// KCode instead gives every package a stable directory outside the
/// package, in the same spirit as Xcode's per-project DerivedData
/// directories, so building a read-only checkout never writes into it.
/// The root is `$KCODE_DERIVED_DATA` when set, otherwise
/// `$KCODE_HOME/DerivedData`, otherwise `~/.kcode/DerivedData`.
public struct DerivedDataStore: Sendable {
  /// The directory holding every package's derived-data directory.
  public var root: URL

  /// Creates a store. An explicit `root` wins over the environment;
  /// `KCODE_DERIVED_DATA` names the root itself, while `KCODE_HOME` names
  /// the KCode home whose `DerivedData` child is the root.
  public init(
    root: URL? = nil,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    if let root {
      self.root = root
    } else if let override = environment["KCODE_DERIVED_DATA"], !override.isEmpty {
      self.root = URL(fileURLWithPath: override)
    } else {
      let home = environment["KCODE_HOME"].map(URL.init(fileURLWithPath:))
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".kcode")
      self.root = home.appending(path: "DerivedData", directoryHint: .isDirectory)
    }
  }

  /// The derived-data directory for one package. The directory name pairs
  /// the package folder's name with a stable fingerprint of its absolute
  /// path: the name keeps the directory recognizable, and the fingerprint
  /// keeps two packages with the same folder name apart.
  public func directory(for package: URL) -> URL {
    let standardized = package.standardizedFileURL
    let packageName = standardized.lastPathComponent
    let base = packageName.isEmpty ? "Package" : packageName
    return root.appending(
      path: "\(base)-\(Self.fingerprint(standardized.path))",
      directoryHint: .isDirectory)
  }

  /// A stable 64-bit FNV-1a fingerprint. This is a path-identity key, not
  /// a security primitive; the full path is intentionally not reproduced
  /// in the directory name because it contains separators and can be
  /// longer than a filesystem component.
  static func fingerprint(_ path: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in path.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    let hex = String(hash, radix: 16)
    return String(repeating: "0", count: 16 - hex.count) + hex
  }
}
