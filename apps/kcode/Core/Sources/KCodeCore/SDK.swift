import Foundation
import Klist

/// An SDK KCode compiles against: a `<name>.sdk` directory carrying a
/// `SDKSettings.klist` (or `SDKSettings.plist`, for Xcode-format SDKs)
/// and the sysroot layout underneath it — `usr/lib/kios` for the K
/// modules the SDK ships.
///
/// SDKs come from three places: inside the resolved toolchain at
/// `usr/lib/kios/SDKs`, KCode's bundled `SDKs` directory, and the
/// installed SDKs directory (`kcode sdk list`).
public struct SDK: Sendable, Equatable {
  /// Where the SDK came from.
  public enum Origin: String, Sendable {
    /// Shipped inside a toolchain's `usr/lib/kios/SDKs`.
    case toolchain
    /// Shipped with the KCode installation.
    case bundled
    /// Added to the SDKs directory.
    case installed
  }

  /// The canonical name (`CanonicalName`, e.g. `kios`), defaulting to the
  /// directory name without `.sdk`.
  public var name: String
  /// The human-readable name (`DisplayName`), defaulting to `name`.
  public var displayName: String
  /// `ProductVersion`, when declared.
  public var version: String?
  /// `DefaultDeploymentTarget`, when declared.
  public var deploymentTarget: String?
  /// `PlatformName` (top-level or `DefaultProperties.PLATFORM_NAME`),
  /// when declared.
  public var platformName: String?
  /// Whether the SDK is a K-module overlay rather than a sysroot. An
  /// overlay is added to the platform SDK's module search paths; passing
  /// it as `-sdk` would cut the compile off from the platform's own
  /// libraries.
  public var isModuleOverlay: Bool
  /// The SDK directory.
  public var url: URL
  /// Toolchain-carried, bundled or installed.
  public var origin: Origin

  /// The `usr` directory inside the SDK.
  public var usr: URL { url.appending(path: "usr", directoryHint: .isDirectory) }
  /// `usr/lib/kios`: the SDK's host K-module set, added to a build's search
  /// paths the same way `--kios-modules` is.
  public var kiosModules: URL {
    usr.appending(path: "lib/kios", directoryHint: .isDirectory)
  }

  /// The K-module set for `destination`. A destination with a target
  /// triple lives in a child directory named for that triple, so one SDK
  /// can carry a host build and any number of cross-builds without one
  /// overwriting another. The host destination uses `kiosModules` itself.
  public func kiosModules(for destination: Destination?) -> URL {
    guard let triple = destination?.targetTriple else { return kiosModules }
    return kiosModules.appending(path: triple, directoryHint: .isDirectory)
  }

  /// Whether `url` names an SDK: a `.sdk` directory, or a directory
  /// carrying `SDKSettings.klist`/`.plist`.
  public static func isSDK(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
          isDirectory.boolValue
    else { return false }
    if url.lastPathComponent.hasSuffix(".sdk") { return true }
    return ["SDKSettings.klist", "SDKSettings.plist"].contains {
      FileManager.default.fileExists(
        atPath: url.appending(path: $0).path)
    }
  }

  /// The settings dictionary an SDK declares, from `SDKSettings.klist`
  /// first and `SDKSettings.plist` after. Nil when neither file exists;
  /// throws only when an existing file cannot be parsed.
  static func declaredSettings(at url: URL) throws -> [String: Any]? {
    let klist = url.appending(path: "SDKSettings.klist")
    if FileManager.default.fileExists(atPath: klist.path) {
      return try Klist.dictionary(at: klist)
    }
    let plist = url.appending(path: "SDKSettings.plist")
    guard let data = FileManager.default.contents(atPath: plist.path) else {
      return nil
    }
    return try PropertyListSerialization.propertyList(from: data, format: nil)
      as? [String: Any]
  }

  /// Reads an SDK at `url`, or nil when it is not one. `settings`
  /// overrides the declared ones (`SDKStore` reads them so parse failures
  /// can be reported); the directory name fills in what they omit.
  init(url: URL, origin: Origin, settings: [String: Any]? = nil) {
    self.url = url
    self.origin = origin
    var name = url.lastPathComponent
    if name.hasSuffix(".sdk") { name.removeLast(".sdk".count) }
    let declared = settings ?? [:]
    self.name = (declared["CanonicalName"] as? String) ?? name
    displayName = (declared["DisplayName"] as? String) ?? self.name
    version = declared["ProductVersion"] as? String
    deploymentTarget = declared["DefaultDeploymentTarget"] as? String
    let declaredPlatformName = declared["PlatformName"] as? String
      ?? (declared["DefaultProperties"] as? [String: Any])?["PLATFORM_NAME"] as? String
    platformName = declaredPlatformName
    // `kcode kios build` marks new overlays explicitly. Overlay SDKs
    // written before that key existed declare the `kios` platform and do
    // not carry a platform `System` tree; treat exactly that shape as an
    // overlay too. An interrupted framework-set build can predate even its
    // settings file, but its `usr/lib/kios` tree is still overlay-shaped:
    // treating that incomplete SDK as a sysroot would hide the platform
    // SDK from downstream compiles instead of merely using the modules
    // already present.
    let hasSystemTree = FileManager.default.fileExists(
      atPath: url.appending(path: "System", directoryHint: .isDirectory).path)
    let hasKiosModuleTree = FileManager.default.fileExists(
      atPath: url.appending(path: "usr/lib/kios", directoryHint: .isDirectory).path)
    isModuleOverlay = (declared["KiosModuleOverlay"] as? Bool)
      ?? ((declaredPlatformName == "kios" && !hasSystemTree)
        || (declaredPlatformName == nil && hasKiosModuleTree && !hasSystemTree))
  }
}
