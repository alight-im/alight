import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleDNS

#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif

/// Linux: `/etc/resolv.conf` pointed straight at Magic DNS on loopback.
///
/// Magic DNS answers mesh names itself and forwards everything else
/// upstream over the host network, so resolution keeps working whether or
/// not the mesh is up — the mesh never depends on the resolution it is
/// supposed to serve. The design this replaces routed through
/// systemd-resolved, whose uplink servers Amazon Linux never populates:
/// once it activated, ordinary resolution died, rendezvous died with it,
/// and finally Magic DNS itself. Nothing may sit between the system
/// resolver and Magic DNS again.
///
/// Zone and names no longer matter here — every query reaches Magic DNS —
/// but the resolved drop-ins earlier versions wrote are removed so
/// resolved-native clients do not half-work beside the real path.
public actor SystemdResolvedIntegration: ResolverIntegration {
  private let dropIn: URL
  private let resolvConf: URL
  private var installed: String?
  /// Where `/etc/resolv.conf` pointed before the integration repointed it.
  private var replacedResolvConf: OriginalResolvConf?

  /// systemd applies `resolved.conf.d` drop-ins in name order, the last one
  /// winning. Distributions ship their own (Amazon Linux's turns the stub
  /// listener off), so this one is named to sort after any of them.
  public static let dropInName = "zz-meshscale.conf"
  /// The name earlier versions wrote, removed on install.
  static let formerDropInName = "meshscale.conf"

  public init(
    dropIn: URL = URL(filePath: "/etc/systemd/resolved.conf.d/\(SystemdResolvedIntegration.dropInName)"),
    resolvConf: URL = URL(filePath: "/etc/resolv.conf")
  ) {
    self.dropIn = dropIn
    self.resolvConf = resolvConf
  }

  public func route(zone: String, names: [String], to server: Endpoint) async throws {
    // Nothing between the system resolver and Magic DNS: resolv.conf names
    // the loopback listener directly, and every query reaches it — mesh
    // names answered locally, everything else forwarded upstream over the
    // host network. Resolution therefore never depends on the mesh, so
    // the rendezvous the mesh depends on cannot die with it.
    guard server.port == 53 else {
      #log(.error, "magic dns is not on port 53; resolv.conf cannot carry a port", in: "meshscale.dns") {
        "server" => server.description
      }
      throw MeshScaleError.malformed("magic dns must listen on port 53 for the linux resolver integration")
    }
    // Whatever resolved drop-ins earlier versions wrote, gone: resolved
    // native clients are rare on these machines and a half-working second
    // path is worse than one true one. No restart — resolved is no longer
    // part of resolution.
    for name in [Self.dropInName, Self.formerDropInName] {
      let legacy = dropIn.deletingLastPathComponent().appending(path: name)
      if FileManager.default.fileExists(atPath: legacy.path()) { try? FileManager.default.removeItem(at: legacy) }
    }
    let contents = """
      # Written by meshscaled: Magic DNS on loopback answers mesh names and
      # forwards everything else upstream. Restored on release.
      nameserver \(server.host)

      """
    guard contents != installed else { return }
    let current = try OriginalResolvConf(reading: resolvConf)
    // Already ours from an earlier incarnation: nothing is rewritten, but
    // the original stays remembered for restore.
    if case .file(let data) = current, String(decoding: data, as: UTF8.self) == contents {
      installed = contents
      return
    }
    try Self.writeFile(resolvConf, contents: Data(contents.utf8))
    if replacedResolvConf == nil { replacedResolvConf = current }
    installed = contents
    #log(.notice, "/etc/resolv.conf now points at magic dns", in: "meshscale.dns") {
      "previous" => current.description
      "server" => server.description
    }
  }

  /// Writes `contents` as a regular file at `file`, replacing whatever is
  /// there — including a symlink, which an ordinary write would follow —
  /// in one `rename`.
  private static func writeFile(_ file: URL, contents: Data) throws {
    let staged = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).meshscale")
    try contents.write(to: staged)
    guard rename(staged.path(), file.path()) == 0 else {
      throw MeshScaleError.tunnelUnavailable("rename onto \(file.path()) failed: errno \(errno)")
    }
  }

  /// Puts `/etc/resolv.conf` back the way it was.
  private func restoreResolvConf() {
    guard let original = replacedResolvConf else { return }
    replacedResolvConf = nil
    do {
      switch original {
      case .link(let target): try Self.link(resolvConf, to: target)
      case .file(let contents): try contents.write(to: resolvConf, options: .atomic)
      case .absent: try FileManager.default.removeItem(at: resolvConf)
      }
      #log(.info, "/etc/resolv.conf was restored", in: "meshscale.dns") { "to" => original.description }
    } catch {
      #log(.error, "/etc/resolv.conf was not restored", in: "meshscale.dns") { "error" => "\(error)" }
    }
  }

  /// Makes `file` a symbolic link to `target`, replacing whatever it is
  /// (the link itself, never what it points at) in one `rename`.
  private static func link(_ file: URL, to target: String) throws {
    let staged = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).meshscale")
    if (try? FileManager.default.destinationOfSymbolicLink(atPath: staged.path())) != nil
      || FileManager.default.fileExists(atPath: staged.path())
    {
      try FileManager.default.removeItem(at: staged)
    }
    try FileManager.default.createSymbolicLink(atPath: staged.path(), withDestinationPath: target)
    guard rename(staged.path(), file.path()) == 0 else {
      throw MeshScaleError.tunnelUnavailable("rename onto \(file.path()) failed: errno \(errno)")
    }
  }

  public func release() async {
    restoreResolvConf()
    installed = nil
  }
}

/// macOS: `/etc/resolver/<suffix>` files, one per distinct last label of
/// the mesh's names plus the zone, each pointing at Magic DNS. Only files
/// carrying this integration's marker are ever rewritten or removed.
public actor DarwinResolverIntegration: ResolverIntegration {
  private let directory: URL
  private var installed: Set<String> = []
  private static let marker = "# meshscaled"

  public init(directory: URL = URL(filePath: "/etc/resolver")) {
    self.directory = directory
  }

  public func route(zone: String, names: [String], to server: Endpoint) async throws {
    var suffixes: Set<String> = [zone]
    for name in names {
      if let last = name.split(separator: ".").last { suffixes.insert(String(last)) }
    }
    guard suffixes != installed else { return }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let contents = "\(Self.marker)\nnameserver \(server.host)\nport \(server.port)\n"
    for suffix in suffixes.subtracting(installed) {
      let file = directory.appending(path: suffix)
      guard ownedOrAbsent(file) else {
        #log(.notice, "an /etc/resolver file meshscaled did not write is in the way", in: "meshscale.dns") {
          "suffix" => suffix
        }
        continue
      }
      try Data(contents.utf8).write(to: file, options: .atomic)
    }
    for suffix in installed.subtracting(suffixes) {
      remove(directory.appending(path: suffix))
    }
    installed = suffixes
  }

  public func release() async {
    for suffix in installed { remove(directory.appending(path: suffix)) }
    installed = []
  }

  private func ownedOrAbsent(_ file: URL) -> Bool {
    guard let data = FileManager.default.contents(atPath: file.path()) else { return true }
    return String(decoding: data, as: UTF8.self).hasPrefix(Self.marker)
  }

  private func remove(_ file: URL) {
    guard ownedOrAbsent(file), FileManager.default.fileExists(atPath: file.path()) else { return }
    do {
      try FileManager.default.removeItem(at: file)
    } catch {
      #log(.notice, "could not remove a resolver file", in: "meshscale.dns") {
        "file" => file.path()
        "error" => "\(error)"
      }
    }
  }
}

/// What `/etc/resolv.conf` was before the integration repointed it.
enum OriginalResolvConf: CustomStringConvertible {
  case link(String)
  case file(Data)
  case absent

  init(reading file: URL) throws {
    let fm = FileManager.default
    let path = file.path()
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try fm.attributesOfItem(atPath: path)
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      self = .absent
      return
    }
    if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
      self = .link(try fm.destinationOfSymbolicLink(atPath: path))
    } else {
      self = .file(try Data(contentsOf: file))
    }
  }

  var description: String {
    switch self {
    case .link(let target): "a link to \(target)"
    case .file(let contents): "a file of \(contents.count) bytes"
    case .absent: "absent"
    }
  }
}
