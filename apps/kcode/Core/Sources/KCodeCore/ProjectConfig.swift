import Foundation
import Klist

/// A package's `kcode.klist`: project-level build settings applied when
/// the command line does not set them — a pinned toolchain or SDK, the
/// default scheme, extra compiler flags, and project-defined
/// Apple→KiOS alias pairs.
///
/// Recognized keys (all optional):
/// `Toolchain` (string), `SDK` (string), `Scheme` (string),
/// `Configuration` (string), `Destination` (string),
/// `KiosModules` (string path), `KiOSTree` (string path),
/// `Aliases` (dict of Apple→K module pairs),
/// `ExtraSwiftFlags` (array of strings) and `SDKPlatforms` (array of
/// SwiftPM platform names, such as `linux`).
public struct ProjectConfig: Sendable {
  /// The config's file name, looked for in the package directory.
  public static let fileName = "kcode.klist"

  /// `Toolchain`.
  public var toolchain: String?
  /// `SDK`.
  public var sdk: String?
  /// `Scheme`.
  public var scheme: String?
  /// `Configuration`.
  public var configuration: String?
  /// `Destination`.
  public var destination: String?
  /// `KiosModules`: a directory of prebuilt K modules.
  public var kiosModules: String?
  /// `KiOSTree`: where the `kios/` framework tree lives.
  public var kiosTree: String?
  /// `Aliases`: project-defined Apple→KiOS module pairs.
  public var aliases: [String: String]
  /// `ExtraSwiftFlags`: extra `-Xswiftc` arguments.
  public var extraSwiftFlags: [String]
  /// `SDKPlatforms`: the platforms `kcode kios build` puts this package in
  /// the SDK for, as SwiftPM platform names (`linux`, `windows`, `android`,
  /// `wasi`, `macOS`, …); nil means every platform. KFoundation, Foundation
  /// for platforms without their own, names only those.
  public var sdkPlatforms: [String]?

  /// The `kcode.klist` in `package`, or nil when absent. A config that
  /// exists but does not parse throws.
  public static func load(for package: URL) throws -> ProjectConfig? {
    let file = package.appending(path: fileName)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    let entries = try Klist.dictionary(at: file)
    var config = ProjectConfig()
    config.toolchain = entries["Toolchain"] as? String
    config.sdk = entries["SDK"] as? String
    config.scheme = entries["Scheme"] as? String
    config.configuration = entries["Configuration"] as? String
    config.destination = entries["Destination"] as? String
    config.kiosModules = entries["KiosModules"] as? String
    config.kiosTree = entries["KiOSTree"] as? String
    if let aliases = entries["Aliases"] as? [String: String] {
      config.aliases = aliases
    }
    if let flags = entries["ExtraSwiftFlags"] as? [Any] {
      config.extraSwiftFlags = flags.compactMap { $0 as? String }
    }
    if let platforms = entries["SDKPlatforms"] as? [Any] {
      config.sdkPlatforms = platforms.compactMap { $0 as? String }
    }
    return config
  }

  /// An empty config: nothing set.
  init() {
    toolchain = nil
    sdk = nil
    scheme = nil
    configuration = nil
    destination = nil
    kiosModules = nil
    kiosTree = nil
    aliases = [:]
    extraSwiftFlags = []
    sdkPlatforms = nil
  }

  /// Fills the fields `request` leaves unset. The command line always
  /// wins; `ExtraSwiftFlags` land before the request's own so explicit
  /// flags can still override.
  public func apply(to request: inout BuildRequest) throws {
    if request.toolchain == nil { request.toolchain = toolchain }
    if request.sdk == nil { request.sdk = sdk }
    if request.destination == nil, let destination {
      request.destination = try Destination(specifier: destination)
    }
    if request.kiosModules == nil, let kiosModules {
      request.kiosModules = URL(fileURLWithPath: kiosModules)
    }
    request.customAliases.merge(aliases) { current, _ in current }
    request.extraSwiftFlags = extraSwiftFlags + request.extraSwiftFlags
  }
}
