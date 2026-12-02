import Foundation
import Klist

/// A Swift toolchain KCode owns, laid out like an `.xctoolchain` bundle:
/// `<name>.xctoolchain/usr/bin/swift`. Xcode ships one per release; KCode
/// does the same — one bundled per release, any number installed side by
/// side in the toolchains directory.
public struct Toolchain: Sendable, Equatable {
  /// Where the toolchain came from.
  public enum Origin: String, Sendable {
    /// Shipped inside the KCode installation itself.
    case bundled
    /// Added to the toolchains directory.
    case installed
  }

  /// The toolchain's identifier: its `Info.plist`'s
  /// `ToolchainIdentifier`/`CFBundleIdentifier` when present, else the
  /// directory name without `.xctoolchain`.
  public var identifier: String
  /// The directory name without `.xctoolchain`.
  public var name: String
  /// The toolchain bundle directory.
  public var url: URL
  /// Bundled or installed.
  public var origin: Origin

  /// The `usr` directory inside the bundle.
  public var usr: URL { url.appending(path: "usr", directoryHint: .isDirectory) }
  /// `usr/bin/swift`, the frontend KCode invokes.
  public var swift: String { usr.appending(path: "bin/swift").path }

  /// Whether `url` looks like a usable toolchain (`usr/bin/swift` exists).
  public static func isToolchain(_ url: URL) -> Bool {
    FileManager.default.isExecutableFile(
      atPath: url.appending(path: "usr/bin/swift").path)
  }

  /// The identifier declared in a toolchain's `Info.klist` (or
  /// `Info.plist`, the Xcode format). Throws only when a file exists but
  /// cannot be read; missing files are not an error.
  static func declaredIdentifier(at url: URL) throws -> String? {
    let klistURL = url.appending(path: "Info.klist")
    if FileManager.default.fileExists(atPath: klistURL.path) {
      let entries = try Klist.dictionary(at: klistURL)
      return (entries["ToolchainIdentifier"] ?? entries["CFBundleIdentifier"]) as? String
    }
    let plistURL = url.appending(path: "Info.plist")
    guard let data = FileManager.default.contents(atPath: plistURL.path) else {
      return nil
    }
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
    guard let entries = plist as? [String: Any] else { return nil }
    return (entries["ToolchainIdentifier"] ?? entries["CFBundleIdentifier"]) as? String
  }

  /// The toolchain containing a `swift` path: `path` may be bare (looked
  /// up on `PATH`), and any `<root>/usr/bin/swift` yields the toolchain
  /// rooted at `<root>`. Nil when no toolchain layout matches.
  static func containing(swiftExecutable path: String, store: ToolchainStore) -> Toolchain? {
    guard let resolved = ExecutableLocator.find(path) else { return nil }
    let root = URL(fileURLWithPath: resolved)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    return store.toolchain(at: root, origin: .bundled)
      ?? store.toolchain(at: root, origin: .installed)
  }

  /// Reads a toolchain at `url`, or nil when it is not one. `identifier`
  /// overrides the declared one (`ToolchainStore` reads it so plist
  /// failures can be reported); defaulting to the directory name.
  init(url: URL, origin: Origin, identifier: String? = nil) {
    self.url = url
    self.origin = origin
    var name = url.lastPathComponent
    if name.hasSuffix(".xctoolchain") {
      name.removeLast(".xctoolchain".count)
    }
    self.name = name
    self.identifier = identifier ?? name
  }
}
