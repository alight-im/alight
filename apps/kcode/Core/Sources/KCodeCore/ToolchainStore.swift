import Foundation

/// The toolchains directory: every Swift toolchain KCode owns lives here,
/// one directory (an `.xctoolchain` bundle or a plain directory containing
/// `usr/bin/swift`) each. Like Xcode's `xcode-select`, a `default` file in
/// the directory names the toolchain KCode uses when nothing else picks
/// one.
///
/// Resolution order for the Swift executable (first match wins):
/// `--toolchain`/`-toolchain` → `KCODE_TOOLCHAIN` → `KCODE_SWIFT` → the
/// selected toolchain → KCode's bundled toolchain → `swift` on `PATH`.
public struct ToolchainStore: Sendable {
  /// The file inside the directory naming the selected toolchain.
  public static let selectionFile = "default"

  /// The toolchains directory.
  public var directory: URL
  /// Where diagnostics are written.
  public var console: Console

  /// Creates a store. The directory defaults to
  /// `$KCODE_TOOLCHAINS` → `$KCODE_HOME/toolchains` → `~/.kcode/toolchains`.
  public init(directory: URL? = nil, console: Console = .standard) {
    let environment = ProcessInfo.processInfo.environment
    if let directory {
      self.directory = directory
    } else if let toolchains = environment["KCODE_TOOLCHAINS"], !toolchains.isEmpty {
      self.directory = URL(fileURLWithPath: toolchains)
    } else {
      let home = environment["KCODE_HOME"].map(URL.init(fileURLWithPath:))
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".kcode")
      self.directory = home.appending(path: "toolchains", directoryHint: .isDirectory)
    }
    self.console = console
  }

  /// Where KCode's bundled toolchains live: a `Toolchains` directory next
  /// to the running program's directory (`<prefix>/bin/kcode` →
  /// `<prefix>/Toolchains`).
  public static var bundledDirectory: URL {
    let binary = Bundle.main.executableURL
      ?? URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
    return binary.deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Toolchains", directoryHint: .isDirectory)
  }

  /// Every usable toolchain in a directory (`.xctoolchain` bundles and
  /// plain directories alike), sorted by name.
  public func toolchains(in directory: URL, origin: Toolchain.Origin) -> [Toolchain] {
    // An absent toolchains directory means "none installed", not a failure.
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    let entries: [String]
    do {
      entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    } catch {
      console("note: could not list toolchains at \(directory.path): \(error)")
      return []
    }
    return entries.filter { !$0.hasPrefix(".") && $0 != Self.selectionFile }
      .sorted()
      .compactMap { toolchain(at: directory.appending(path: $0, directoryHint: .isDirectory), origin: origin) }
  }

  /// Every toolchain KCode can see: bundled first, then installed. When
  /// the bundled directory is the managed one (a `~/.kcode` install
  /// merges `Toolchains` and `toolchains` on a case-insensitive
  /// filesystem), its toolchains report as installed, not twice.
  public func toolchains() -> [Toolchain] {
    (Directories.same(Self.bundledDirectory, directory)
      ? [] : toolchains(in: Self.bundledDirectory, origin: .bundled))
      + toolchains(in: directory, origin: .installed)
  }

  /// A toolchain by name or identifier at `url`; nil when `url` is not a
  /// toolchain. A plist that exists but does not parse is noted on the
  /// console and the directory name is used.
  public func toolchain(at url: URL, origin: Toolchain.Origin) -> Toolchain? {
    guard Toolchain.isToolchain(url) else { return nil }
    var identifier: String?
    do {
      identifier = try Toolchain.declaredIdentifier(at: url)
    } catch {
      console("note: could not read \(url.path)/Info.plist: \(error)")
    }
    return Toolchain(url: url, origin: origin, identifier: identifier)
  }

  /// The installed toolchain the `default` file selects, if any.
  public func selected() -> Toolchain? {
    let file = directory.appending(path: Self.selectionFile)
    guard let contents = FileManager.default.contents(atPath: file.path),
      let name = String(decoding: contents, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .nilIfEmpty
    else { return nil }
    return toolchains(in: directory, origin: .installed)
      .first { $0.name == name || $0.identifier == name }
  }

  /// The toolchain bundled with this KCode installation, if present.
  /// `toolchains` are named `KCode<version>` or just the first usable
  /// bundle in the directory.
  public func bundled() -> Toolchain? {
    toolchains(in: Self.bundledDirectory, origin: .bundled).first
  }

  /// Finds a toolchain by id-or-path: an absolute or relative directory
  /// path when `idOrPath` contains `/`, else a name or identifier match
  /// across bundled and installed toolchains. `default` and `latest`
  /// resolve to the selected toolchain.
  public func find(_ idOrPath: String) -> Toolchain? {
    if idOrPath.contains("/") {
      return toolchain(at: URL(fileURLWithPath: idOrPath), origin: .installed)
    }
    if idOrPath == "default" || idOrPath == "latest" {
      return selected() ?? bundled()
    }
    return toolchains().first {
      $0.name == idOrPath || $0.identifier == idOrPath
        || $0.url.lastPathComponent == idOrPath
    }
  }

  /// Selects `id` (a toolchain name or identifier) as the default.
  /// Throws `KCodeError.invalidArgument` when nothing matches.
  public func select(_ id: String) throws {
    guard let toolchain = find(id), toolchain.origin == .installed else {
      throw KCodeError.invalidArgument(
        "no installed toolchain `\(id)`; `kcode toolchain list` shows what is installed"
      )
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(toolchain.name.utf8).write(
      to: directory.appending(path: Self.selectionFile), options: .atomic)
  }

  /// Copies the toolchain at `url` into the directory and returns the
  /// installed copy. Throws `KCodeError.invalidArgument` when `url` is not
  /// a toolchain, or `KCodeError.pathMissing`-style failures when a
  /// toolchain of the same name is already installed.
  @discardableResult
  public func install(from url: URL) throws -> Toolchain {
    guard let source = toolchain(at: url, origin: .installed) else {
      throw KCodeError.invalidArgument(
        "\(url.path) is not a toolchain: it has no usr/bin/swift"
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
    guard let installed = toolchain(at: destination, origin: .installed) else {
      throw KCodeError.artifactMissing("the installed toolchain at \(destination.path)")
    }
    return installed
  }
}

extension String {
  /// `self` when non-empty, else nil.
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
