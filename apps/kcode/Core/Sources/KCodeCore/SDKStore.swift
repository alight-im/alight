import Foundation

/// The SDKs KCode knows about: `.sdk` directories in the SDKs directory,
/// the `SDKs` directory bundled with KCode, and each toolchain's
/// `usr/lib/kios/SDKs`.
///
/// `-sdk`/`--sdk` and `KCODE_SDK` take a canonical name (`kios`) or a
/// path to an `.sdk` directory; a name is matched across the resolved
/// toolchain first, then installed, then bundled SDKs.
public struct SDKStore: Sendable {
  /// The SDKs directory.
  public var directory: URL
  /// Where diagnostics are written.
  public var console: Console

  /// Creates a store. The directory defaults to
  /// `$KCODE_SDKS` → `$KCODE_HOME/SDKs` → `~/.kcode/SDKs`.
  public init(directory: URL? = nil, console: Console = .standard) {
    let environment = ProcessInfo.processInfo.environment
    if let directory {
      self.directory = directory
    } else if let sdks = environment["KCODE_SDKS"], !sdks.isEmpty {
      self.directory = URL(fileURLWithPath: sdks)
    } else {
      let home = environment["KCODE_HOME"].map(URL.init(fileURLWithPath:))
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".kcode")
      self.directory = home.appending(path: "SDKs", directoryHint: .isDirectory)
    }
    self.console = console
  }

  /// Where KCode's bundled SDKs live: an `SDKs` directory next to the
  /// running program's directory (`<prefix>/bin/kcode` → `<prefix>/SDKs`),
  /// alongside `Toolchains`.
  public static var bundledDirectory: URL {
    let binary = Bundle.main.executableURL
      ?? URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
    return binary.deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "SDKs", directoryHint: .isDirectory)
  }

  /// The SDK directory a toolchain carries: `usr/lib/kios/SDKs`, inside
  /// the same `usr/lib/kios` root its loose K modules live in.
  public static func toolchainDirectory(_ toolchain: Toolchain) -> URL {
    toolchain.usr.appending(path: "lib/kios/SDKs", directoryHint: .isDirectory)
  }

  /// Every SDK in a directory, sorted by name. An absent directory means
  /// "none", not a failure.
  public func sdks(in directory: URL, origin: SDK.Origin) -> [SDK] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    let entries: [String]
    do {
      entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    } catch {
      console("note: could not list SDKs at \(directory.path): \(error)")
      return []
    }
    return entries.filter { !$0.hasPrefix(".") }
      .sorted()
      .compactMap { sdk(at: directory.appending(path: $0, directoryHint: .isDirectory), origin: origin) }
  }

  /// The SDKs a toolchain carries.
  public func sdks(in toolchain: Toolchain) -> [SDK] {
    sdks(in: Self.toolchainDirectory(toolchain), origin: .toolchain)
  }

  /// Every SDK KCode can see: bundled and installed (the toolchain's are
  /// toolchain-scoped — `all(in:)`). When the bundled directory is the
  /// managed one (`~/.kcode/SDKs` serves both in a single-directory
  /// install), its SDKs report as installed, not twice.
  public func sdks() -> [SDK] {
    (Directories.same(Self.bundledDirectory, directory)
      ? [] : sdks(in: Self.bundledDirectory, origin: .bundled))
      + sdks(in: directory, origin: .installed)
  }

  /// Every SDK visible to a build using `toolchain`: the toolchain's,
  /// then installed, then bundled.
  public func all(in toolchain: Toolchain? = nil) -> [SDK] {
    (toolchain.map { sdks(in: $0) } ?? [])
      + sdks(in: directory, origin: .installed)
      + (Directories.same(Self.bundledDirectory, directory)
        ? [] : sdks(in: Self.bundledDirectory, origin: .bundled))
  }

  /// An SDK at `url`; nil when `url` is not an SDK. A settings file that
  /// exists but does not parse is noted on the console and directory-name
  /// defaults are used.
  public func sdk(at url: URL, origin: SDK.Origin) -> SDK? {
    guard SDK.isSDK(url) else { return nil }
    var settings: [String: Any]?
    do {
      settings = try SDK.declaredSettings(at: url)
    } catch {
      console("note: could not read SDK settings at \(url.path): \(error)")
    }
    return SDK(url: url, origin: origin, settings: settings)
  }

  /// Finds an SDK by id-or-path: a directory path when `idOrPath`
  /// contains `/`, else a canonical or directory name match in the
  /// toolchain first, then installed, then bundled.
  public func find(_ idOrPath: String, in toolchain: Toolchain? = nil) -> SDK? {
    if idOrPath.contains("/") {
      return sdk(at: URL(fileURLWithPath: idOrPath), origin: .installed)
    }
    return all(in: toolchain).first {
      if idOrPath.lowercased() == "kios" {
        // A framework-set build interrupted before it writes SDKSettings still has the
        // directory spelling `KiOS.sdk`; the completed settings canonicalize that same SDK as
        // `kios`, so the canonical lookup must not depend on which side of that write it is on.
        return $0.name.caseInsensitiveCompare(idOrPath) == .orderedSame
          || $0.url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(idOrPath) == .orderedSame
      }
      return $0.name == idOrPath
        || $0.url.deletingPathExtension().lastPathComponent == idOrPath
    }
  }

  /// Copies the SDK at `url` into the directory and returns the
  /// installed copy. Throws `KCodeError.invalidArgument` when `url` is
  /// not an SDK or an SDK of the same name is already installed.
  @discardableResult
  public func install(from url: URL) throws -> SDK {
    guard let source = sdk(at: url, origin: .installed) else {
      throw KCodeError.invalidArgument(
        "\(url.path) is not an SDK: it is no .sdk directory and declares no SDKSettings"
      )
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appending(path: url.lastPathComponent, directoryHint: .isDirectory)
    guard !FileManager.default.fileExists(atPath: destination.path) else {
      throw KCodeError.invalidArgument(
        "\(source.name) is already installed at \(destination.path)"
      )
    }
    try FileManager.default.copyItem(at: url, to: destination)
    guard let installed = sdk(at: destination, origin: .installed) else {
      throw KCodeError.artifactMissing("the installed SDK at \(destination.path)")
    }
    return installed
  }
}
