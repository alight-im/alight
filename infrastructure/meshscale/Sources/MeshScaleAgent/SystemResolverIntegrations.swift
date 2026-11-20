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

/// Linux: a `systemd-resolved` drop-in that routes mesh names to Magic DNS,
/// and `/etc/resolv.conf` pointed at resolved's stub so every program
/// reaches it.
///
/// Each mesh name's last label (and the zone) is a routing domain, which
/// outranks a link's default route, so only Magic DNS answers mesh names.
/// Everything else keeps going to the links' own DNS servers, so a dead
/// agent degrades to ordinary resolution.
///
/// The drop-in reaches only queries resolved sees. A system whose
/// `/etc/resolv.conf` is resolved's uplink file (the links' servers, as on
/// Amazon Linux) sends every program that reads it (static binaries, musl,
/// glibc's `dns` source) straight to those servers, past Magic DNS. The
/// integration points it at the stub and restores it on release.
public actor SystemdResolvedIntegration: ResolverIntegration {
  private let dropIn: URL
  private let resolvConf: URL
  private var installed: String?
  /// Where `/etc/resolv.conf` pointed before the integration repointed it.
  private var replacedResolvConf: OriginalResolvConf?

  static let stubResolvConf = "/run/systemd/resolve/stub-resolv.conf"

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
    var suffixes: Set<String> = [zone]
    for name in names {
      if let last = name.split(separator: ".").last { suffixes.insert(String(last)) }
    }
    let domains = suffixes.sorted().map { "~\($0)" }.joined(separator: " ")
    let contents = """
      # Written by meshscaled: Magic DNS answers mesh names (\(zone) and
      # explicit names); ordinary names stay on the links' resolvers.
      # The stub listener is on: /etc/resolv.conf points at it, so every
      # program reaches resolved (Amazon Linux ships it off).
      [Resolve]
      DNS=\(server)
      Domains=\(domains)
      DNSStubListener=yes

      """
    guard contents != installed else { return }
    try FileManager.default.createDirectory(
      at: dropIn.deletingLastPathComponent(), withIntermediateDirectories: true)
    let former = dropIn.deletingLastPathComponent().appending(path: Self.formerDropInName)
    if FileManager.default.fileExists(atPath: former.path()) { try FileManager.default.removeItem(at: former) }
    try Data(contents.utf8).write(to: dropIn, options: .atomic)
    try await SystemCommand.run("/usr/bin/systemctl", ["restart", "systemd-resolved"])
    installed = contents
    // After the restart, so the stub file names the stub listener.
    try useStubResolver()
    #log(.info, "systemd-resolved routes queries to magic dns", in: "meshscale.dns") {
      "server" => server.description
      "domains" => suffixes.sorted()
      "dropIns" => Self.dropIns()
    }
  }

  /// Every `resolved.conf.d` drop-in on the system, in the order systemd
  /// applies them.
  static func dropIns() -> [String] {
    let directories = ["/etc/systemd/resolved.conf.d", "/run/systemd/resolved.conf.d", "/usr/lib/systemd/resolved.conf.d"]
    var names: Set<String> = []
    for directory in directories {
      guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else { continue }
      names.formUnion(entries.filter { $0.hasSuffix(".conf") })
    }
    return names.sorted()
  }

  /// Points `/etc/resolv.conf` at resolved's stub when it names other
  /// servers, remembering the original.
  private func useStubResolver() throws {
    let fm = FileManager.default
    guard fm.fileExists(atPath: Self.stubResolvConf) else {
      #log(.warning, "systemd-resolved has no stub resolv.conf; programs reading /etc/resolv.conf miss magic dns", in: "meshscale.dns") {
        "stub" => Self.stubResolvConf
      }
      return
    }
    let stub = (try String(contentsOfFile: Self.stubResolvConf, encoding: .utf8))
      .split(separator: "\n").filter { $0.hasPrefix("nameserver") }.map(String.init)
    guard stub.contains(where: { $0.contains("127.0.0.53") }) else {
      #log(.error, "the systemd-resolved stub file does not name the stub listener", in: "meshscale.dns") {
        "stub" => Self.stubResolvConf
        "nameservers" => stub
      }
      return
    }
    let current = try OriginalResolvConf(reading: resolvConf)
    if case .link(Self.stubResolvConf) = current { return }
    try Self.link(resolvConf, to: Self.stubResolvConf)
    if replacedResolvConf == nil { replacedResolvConf = current }
    #log(.notice, "/etc/resolv.conf now points at the systemd-resolved stub", in: "meshscale.dns") {
      "previous" => current.description
      "stub" => Self.stubResolvConf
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
    guard installed != nil else { return }
    installed = nil
    do {
      try FileManager.default.removeItem(at: dropIn)
      try await SystemCommand.run("/usr/bin/systemctl", ["restart", "systemd-resolved"])
    } catch {
      #log(.notice, "could not remove the resolved drop-in", in: "meshscale.dns") { "error" => "\(error)" }
    }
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
