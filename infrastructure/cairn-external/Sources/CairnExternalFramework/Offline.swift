//! Portable Cairn offline archive workflow: `cairn offline unpack` reads a
//! `.tar.zst` snapshot or delta into an empty folder and advances it,
//! `cairn offline patch` produces a self-contained patch archive, and
//! `download`/`submit` move archives between the client and the server's
//! `/transport` routes. No daemon, checkout or network required for
//! `unpack` and `patch`.
//!
//! The wire format is the server's `docs/OFFLINE-TRANSPORT.md`: an LZFSE
//! compressed tar (Apple's Compression, KIOS's `KCompression` elsewhere)
//! holding `manifest.json` plus `blobs/<64-hex-BLAKE3>` contents. Archives
//! older Cairns wrote in zstd are refused with a message saying so; the
//! server still reads them.
//!
//! Port of `client/src/offline.rs`.

import CairnCompression
import CairnAPIExternalFramework
import Foundation


#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - tar

/// A tar entry, as `read` surfaces it; only regular files can ride the
/// `.tar.zst` wire format.
public struct TarEntry: Sendable, Equatable {
  /// The entry's path.
  public var path: String
  /// The entry's typeflag byte (`0`/`'0'` is a regular file).
  public var type: UInt8
  /// The entry's content.
  public var content: Data

  public init(path: String, type: UInt8, content: Data) {
    self.path = path
    self.type = type
    self.content = content
  }
}

/// A tar read/write failure, `std::io::Error` from `tar::Builder` and
/// `tar::Archive`.
public struct TarError: Error, Sendable, CustomStringConvertible {
  public var detail: String

  public init(_ detail: String) {
    self.detail = detail
  }

  public var description: String { detail }
}

/// The `.tar` half of `.tar.zst`: one 512-byte GNU header, the content,
/// zero padding to 512; two zero blocks end the archive — exactly the
/// archive `CairnServer`'s `transport.rs` produces.
public enum Tar {
  /// `tar::Builder` + `Header::new_gnu`, mode 0644 — byte-for-byte the
  /// archive the server writes.
  public static func write(_ entries: [TarEntry]) throws -> Data {
    var archive = Data()
    for entry in entries {
      guard entry.type == 0 || entry.type == UInt8(ascii: "0") else {
        throw TarError("only regular files can be written")
      }
      archive.append(try header(path: entry.path, size: entry.content.count))
      archive.append(entry.content)
      let remainder = entry.content.count % 512
      if remainder != 0 {
        archive.append(contentsOf: repeatElement(0, count: 512 - remainder))
      }
    }
    archive.append(contentsOf: repeatElement(0, count: 1024))
    return archive
  }

  /// `tar::Archive::entries()`: every header and content, stopping at the
  /// first all-zero block.
  public static func read(_ raw: Data) throws -> [TarEntry] {
    var entries: [TarEntry] = []
    var offset = 0
    while offset + 512 <= raw.count {
      let block = raw[offset..<(offset + 512)]
      if block.allSatisfy({ $0 == 0 }) {
        break
      }
      let nameEnd = block.prefix(100).firstIndex(of: 0) ?? (offset + 100)
      let path = String(decoding: block[block.startIndex..<nameEnd], as: UTF8.self)
      let type = block[block.startIndex + 156]
      let size = try octal(block[(block.startIndex + 124)..<(block.startIndex + 136)])
      let end = offset + 512 + size
      guard end <= raw.count else {
        throw TarError("the archive ends inside `\(path)`")
      }
      entries.append(
        TarEntry(path: path, type: type, content: Data(raw[(offset + 512)..<end])))
      offset = (end + 511) / 512 * 512
    }
    return entries
  }

  /// Whether the entry is a regular file — `EntryType::is_file` accepts
  /// `0`, `'0'` and `'7'` (contiguous, treated as regular by tar).
  public static func isFile(_ entry: TarEntry) -> Bool {
    entry.type == 0 || entry.type == UInt8(ascii: "0") || entry.type == UInt8(ascii: "7")
  }

  /// The GNU header `Header::new_gnu` writes for a regular file of
  /// `size` bytes.
  private static func header(path: String, size: Int) throws -> Data {
    var block = [UInt8](repeating: 0, count: 512)
    let name = Array(path.utf8)
    guard name.count <= 100 else {
      throw TarError("`\(path)` does not fit a tar name field")
    }
    block.replaceSubrange(0..<name.count, with: name)
    // mode, uid, gid.
    try octal(0o644, into: &block, offset: 100, length: 8)
    try octal(0, into: &block, offset: 108, length: 8)
    try octal(0, into: &block, offset: 116, length: 8)
    // size and mtime.
    try octal(size, into: &block, offset: 124, length: 12)
    try octal(0, into: &block, offset: 136, length: 12)
    block[156] = UInt8(ascii: "0")
    // GNU magic: "ustar  \0".
    block.replaceSubrange(257..<265, with: Array("ustar  \0".utf8))
    // uname/gname stay empty; device numbers are 0.
    try octal(0, into: &block, offset: 329, length: 8)
    try octal(0, into: &block, offset: 337, length: 8)
    // The checksum is computed over a space-filled field, then written
    // as six octal digits, NUL, space — `Header::set_cksum`.
    for index in 148..<156 {
      block[index] = UInt8(ascii: " ")
    }
    let sum = block.reduce(0) { $0 + Int($1) }
    let digits = Array(String(format: "%06o", sum).utf8)
    block.replaceSubrange(148..<(148 + digits.count), with: digits)
    block[154] = 0
    block[155] = UInt8(ascii: " ")
    return Data(block)
  }

  /// Zero-padded octal digits ending in NUL, the way `tar` writes
  /// numeric header fields.
  private static func octal(
    _ value: Int, into block: inout [UInt8], offset: Int, length: Int
  ) throws {
    let digits = Array(String(format: "%0*o", length - 1, value).utf8)
    guard digits.count <= length - 1 else {
      throw TarError("\(value) does not fit a \(length)-byte tar field")
    }
    block.replaceSubrange(offset..<(offset + digits.count), with: digits)
  }

  /// A header's octal number field, NUL/space terminated.
  private static func octal(_ field: Data.SubSequence) throws -> Int {
    var value = 0
    for byte in field {
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "7"):
        value = value * 8 + Int(byte - UInt8(ascii: "0"))
      case 0, UInt8(ascii: " "):
        return value
      default:
        throw TarError("a tar header field is not octal")
      }
    }
    return value
  }
}

// MARK: - the manifest

/// One file of a manifest: a path, its blob id, its executable bit —
/// `offline.rs`'s `File`.
public struct ArchiveFile: Codable, Sendable, Equatable {
  public var path: String
  public var blob: String
  public var executable: Bool

  public init(path: String, blob: String, executable: Bool) {
    self.path = path
    self.blob = blob
    self.executable = executable
  }
}

/// `manifest.json`: what the archive brings and which sequences it
/// connects — `offline.rs`'s `Manifest`.
public struct Manifest: Codable, Sendable, Equatable {
  /// Always 1 in this version.
  public var version: UInt32
  /// `snapshot`, `delta` or `patch`.
  public var kind: String
  /// The repository the files belong to.
  public var repo: String
  /// The sequence a delta or patch applies to.
  public var base: UInt64
  /// The sequence the archive produces.
  public var sequence: UInt64
  /// What to write.
  public var files: [ArchiveFile]
  /// What to remove.
  public var deletes: [String]
  /// A patch's changeset request title and description.
  public var title: String
  public var description: String

  public init(
    version: UInt32 = 1, kind: String, repo: String, base: UInt64, sequence: UInt64,
    files: [ArchiveFile], deletes: [String] = [], title: String = "", description: String = ""
  ) {
    self.version = version
    self.kind = kind
    self.repo = repo
    self.base = base
    self.sequence = sequence
    self.files = files
    self.deletes = deletes
    self.title = title
    self.description = description
  }

  private enum CodingKeys: String, CodingKey {
    case version, kind, repo, base, sequence, files, deletes, title, description
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(UInt32.self, forKey: .version)
    kind = try container.decode(String.self, forKey: .kind)
    repo = try container.decode(String.self, forKey: .repo)
    base = try container.decode(UInt64.self, forKey: .base)
    sequence = try container.decode(UInt64.self, forKey: .sequence)
    files = try container.decode([ArchiveFile].self, forKey: .files)
    // `serde(default)`: an archive may leave these out.
    deletes = try container.decodeIfPresent([String].self, forKey: .deletes) ?? []
    title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
    description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
  }
}

// MARK: - the archive workflow

/// `cairn offline …` — `offline.rs`'s functions.
public enum Offline {
  /// `LIMIT`: at most 1 GiB unpacked.
  public static let unpackedLimit: UInt64 = 1 << 30

  /// `verify_path`: archive paths are relative, never `.cairn`, and have
  /// no empty, `.`, `..`, backslash or NUL segments.
  public static func verifyPath(_ path: String) throws {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix(".cairn/"), path != ".cairn"
    else {
      throw ClientError("invalid path: \(path)")
    }
    guard path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
      !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("\0")
    }) else {
      throw ClientError("invalid path: \(path)")
    }
  }

  /// `is_executable`: the file has some `x` bit.
  private static func isExecutable(_ path: URL) throws -> Bool {
    guard let stat = try FileStat.lookupFollowing(path) else {
      throw posixFailure("look at", path: path)
    }
    return stat.isExecutable
  }

  /// `set_executable`: mode 0755 or 0644, like a checkout writes.
  private static func setExecutable(_ path: URL, _ executable: Bool) throws {
    if chmod(path.path(percentEncoded: false), mode_t(executable ? 0o755 : 0o644)) != 0 {
      throw posixFailure("set mode of", path: path)
    }
  }

  /// `safe_destination`: `name` under `root`, with no symlink on the way
  /// — an archive cannot write outside `root`.
  private static func safeDestination(root: URL, name: String) throws -> URL {
    try verifyPath(name)
    var destination = root
    for component in name.split(separator: "/") {
      destination.appendPathComponent(String(component))
      if let metadata = try FileStat.lookup(destination), metadata.isSymbolicLink {
        throw ClientError("refusing symlink at \(destination.path(percentEncoded: false))")
      }
    }
    return destination
  }

  /// The checkout marker: `.cairn/manifest.json`.
  private static func baseFile(_ root: URL) -> URL {
    root.appendingPathComponent(".cairn", isDirectory: true)
      .appendingPathComponent("manifest.json")
  }

  /// `decode`: an archive file to its manifest and blobs, checked end to
  /// end — paths safe, blobs verified by id, nothing unexpected,
  /// duplicated or unaccounted for.
  public static func decode(archive: URL) throws -> (manifest: Manifest, blobs: [String: Data]) {
    let bytes: Data
    do {
      bytes = try Data(contentsOf: archive)
    } catch {
      throw posixFailure("read", path: archive)
    }
    let raw: Data
    do {
      raw = try Lzfse.decompress(bytes, upTo: Int(unpackedLimit) + 1)
    } catch .overLimit {
      throw ClientError("archive exceeds 1 GiB unpacked")
    } catch .notLzfse(found: .zstd) {
      throw ClientError(
        "\(archive.path(percentEncoded: false)) is a zstd archive from an older Cairn; download it again")
    } catch {
      throw ClientError("decompress \(archive.path(percentEncoded: false))", underlying: error)
    }
    guard UInt64(raw.count) <= unpackedLimit else {
      throw ClientError("archive exceeds 1 GiB unpacked")
    }
    let entries: [TarEntry]
    do {
      entries = try Tar.read(raw)
    } catch {
      throw ClientError("unpack \(archive.path(percentEncoded: false))", underlying: error)
    }
    var manifest: Manifest? = nil
    var blobs: [String: Data] = [:]
    for entry in entries {
      guard Tar.isFile(entry) else {
        throw ClientError("archive contains non-regular file")
      }
      let name = entry.path
      if name == "manifest.json" {
        guard manifest == nil, entry.content.count < 16 * 1024 * 1024 else {
          throw ClientError("duplicate/oversize manifest")
        }
        do {
          manifest = try JSONDecoder().decode(Manifest.self, from: entry.content)
        } catch {
          throw ClientError("read the manifest", underlying: error)
        }
      } else if name.hasPrefix("blobs/") {
        let id = String(name.dropFirst(6))
        guard id.count == 64, blobId(of: entry.content) == id else {
          throw ClientError("corrupt blob \(id)")
        }
        guard blobs[id] == nil else {
          throw ClientError("duplicate blob \(id)")
        }
        blobs[id] = entry.content
      } else {
        throw ClientError("unexpected archive entry: \(name)")
      }
    }
    guard let manifest else {
      throw ClientError("no manifest.json")
    }
    guard manifest.version == 1 else {
      throw ClientError("unsupported archive version")
    }
    var seen = Set<String>()
    for file in manifest.files {
      try verifyPath(file.path)
      guard seen.insert(file.path).inserted else {
        throw ClientError("duplicate path")
      }
      guard blobs[file.blob] != nil else {
        throw ClientError("missing blob \(file.blob)")
      }
    }
    for delete in manifest.deletes {
      try verifyPath(delete)
      guard seen.insert(delete).inserted else {
        throw ClientError("duplicate path")
      }
    }
    let used = Set(manifest.files.map(\.blob))
    guard blobs.count == used.count else {
      throw ClientError("unused blobs")
    }
    return (manifest, blobs)
  }

  /// `encode`: a manifest and its blobs into an LZFSE tar at `out` —
  /// `manifest.json` first, blobs in id order.
  public static func encode(manifest: Manifest, blobs: [String: Data], to out: URL) throws {
    var entries = [
      TarEntry(path: "manifest.json", type: 0, content: manifestJSON(manifest))
    ]
    for id in blobs.keys.sorted() {
      guard let content = blobs[id] else { continue }
      entries.append(TarEntry(path: "blobs/\(id)", type: 0, content: content))
    }
    let raw = try Tar.write(entries)
    let compressed: Data
    do {
      compressed = try Lzfse.compress(raw)
    } catch {
      throw ClientError("compress the archive: \(error)")
    }
    do {
      try FileManager.default.createDirectory(
        at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
      try compressed.write(to: out)
    } catch {
      throw posixFailure("write", path: out)
    }
  }

  /// `current`: the saved manifest of an offline checkout.
  public static func current(at root: URL) throws -> Manifest {
    let bytes: Data
    do {
      bytes = try Data(contentsOf: baseFile(root))
    } catch {
      throw ClientError(
        "not an offline Cairn checkout: run `cairn offline unpack` first", underlying: error)
    }
    do {
      return try JSONDecoder().decode(Manifest.self, from: bytes)
    } catch {
      throw ClientError("read \(baseFile(root).path(percentEncoded: false))", underlying: error)
    }
  }

  /// `listed`: a manifest's files by path.
  private static func listed(_ manifest: Manifest) -> [String: ArchiveFile] {
    Dictionary(manifest.files.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
  }

  /// `clean`: every tracked file is exactly what the manifest says —
  /// a delta only applies to a clean checkout.
  private static func clean(root: URL, manifest: Manifest) throws {
    for file in manifest.files {
      let path = try safeDestination(root: root, name: file.path)
      let data: Data
      do {
        data = try Data(contentsOf: path)
      } catch {
        throw ClientError("missing tracked file \(file.path)", underlying: error)
      }
      guard blobId(of: data) == file.blob, try isExecutable(path) == file.executable
      else {
        throw ClientError(
          "uncommitted change in \(file.path): generate a patch before applying a delta")
      }
    }
  }

  /// `unpack`: import a snapshot into an empty folder, or advance a clean
  /// checkout with a delta. Answers the printed status line.
  @discardableResult
  public static func unpack(archive: URL, to root: URL) throws -> String {
    let (manifest, blobs) = try decode(archive: archive)
    guard manifest.kind == "snapshot" || manifest.kind == "delta" else {
      throw ClientError("expected snapshot or delta")
    }
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    } catch {
      throw posixFailure("create", path: root)
    }
    let previous = manifest.kind == "delta" ? try current(at: root) : nil
    if let old = previous {
      guard old.repo == manifest.repo, old.sequence == manifest.base else {
        throw ClientError(
          "delta applies to \(manifest.repo) at \(manifest.base), but local checkout is \(old.repo) at \(old.sequence)")
      }
      try clean(root: root, manifest: old)
    } else {
      guard !FileManager.default.fileExists(atPath: baseFile(root).path(percentEncoded: false))
      else {
        throw ClientError("snapshot checkout already exists; use delta")
      }
      guard (listDirectory(root) ?? []).isEmpty else {
        throw ClientError("snapshot destination must be empty")
      }
    }
    for file in manifest.files {
      let destination = try safeDestination(root: root, name: file.path)
      let destinationStat: FileStat?
      do {
        destinationStat = try FileStat.lookupFollowing(destination)
      } catch {
        destinationStat = nil
      }
      guard destinationStat?.isDirectory != true else {
        throw ClientError("destination is a folder: \(file.path)")
      }
      if let old = previous {
        guard !pathExistsOnDisk(destination)
          || old.files.contains(where: { $0.path == file.path })
        else {
          throw ClientError("delta would overwrite untracked file \(file.path)")
        }
      }
    }
    for delete in manifest.deletes {
      _ = try safeDestination(root: root, name: delete)
    }
    var tracked = previous.map { listed($0) } ?? [:]
    for delete in manifest.deletes {
      let destination = try safeDestination(root: root, name: delete)
      if pathExistsOnDisk(destination) {
        do {
          try FileManager.default.removeItem(at: destination)
        } catch {
          throw posixFailure("remove", path: destination)
        }
      }
      tracked.removeValue(forKey: delete)
    }
    for file in manifest.files {
      let destination = try safeDestination(root: root, name: file.path)
      do {
        try FileManager.default.createDirectory(
          at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      } catch {
        throw ClientError(
          "create \(destination.deletingLastPathComponent().path(percentEncoded: false))",
          underlying: error)
      }
      do {
        try (blobs[file.blob] ?? Data()).write(to: destination)
      } catch {
        throw posixFailure("write", path: destination)
      }
      try setExecutable(destination, file.executable)
      tracked[file.path] = file
    }
    let saved = Manifest(
      version: 1, kind: "snapshot", repo: manifest.repo, base: 0,
      sequence: manifest.sequence,
      files: tracked.sorted { $0.key < $1.key }.map(\.value),
      deletes: [], title: "", description: "")
    do {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(".cairn", isDirectory: true),
        withIntermediateDirectories: true)
      try manifestPrettyJSON(saved).write(to: baseFile(root))
    } catch {
      throw posixFailure("write", path: baseFile(root))
    }
    return "\(saved.repo) at sequence \(saved.sequence) (\(saved.files.count) tracked files)"
  }

  /// `patch`: a self-contained patch against the saved sequence;
  /// includes binary files. Answers the printed status line.
  @discardableResult
  public static func patch(root: URL, to out: URL, title: String, description: String) throws -> String {
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ClientError("patch title required")
    }
    let base = try current(at: root)
    let tracked = listed(base)
    var found = Set<String>()
    var files: [ArchiveFile] = []
    var blobs: [String: Data] = [:]
    // The `ignore` crate's walk: dotfiles included, `.gitignore` and
    // `.ignore` rules honored per folder, `.git/` and `.cairn/` skipped.
    var walk: [(path: String, full: URL)] = []
    try walkFiles(root: root, dir: "", rules: rootIgnores(root), into: &walk)
    for item in walk {
      let relative = item.path
      guard relative.hasPrefix(".cairn/") == false else { continue }
      try verifyPath(relative)
      found.insert(relative)
      let data: Data
      do {
        data = try Data(contentsOf: item.full)
      } catch {
        throw posixFailure("read", path: item.full)
      }
      let id = blobId(of: data)
      let executable = try isExecutable(item.full)
      if let file = tracked[relative], file.blob == id, file.executable == executable {
        continue
      }
      if blobs[id] == nil {
        blobs[id] = data
      }
      files.append(ArchiveFile(path: relative, blob: id, executable: executable))
    }
    // Ignore rules may hide tracked paths: check those independently.
    for (path, original) in tracked.sorted(by: { $0.key < $1.key }) {
      if found.contains(path) { continue }
      let local = try safeDestination(root: root, name: path)
      if let stat = try FileStat.lookupFollowing(local), stat.isFile {
        let data: Data
        do {
          data = try Data(contentsOf: local)
        } catch {
          throw posixFailure("read", path: local)
        }
        let id = blobId(of: data)
        let executable = try isExecutable(local)
        if original.blob != id || original.executable != executable {
          if blobs[id] == nil {
            blobs[id] = data
          }
          files.append(ArchiveFile(path: path, blob: id, executable: executable))
        }
        found.insert(path)
      }
    }
    let deletes = tracked.keys.filter { !found.contains($0) }.sorted()
    let manifest = Manifest(
      version: 1, kind: "patch", repo: base.repo, base: base.sequence,
      sequence: base.sequence, files: files, deletes: deletes,
      title: title, description: description)
    guard !manifest.files.isEmpty || !manifest.deletes.isEmpty else {
      throw ClientError("nothing changed")
    }
    try encode(manifest: manifest, blobs: blobs, to: out)
    return "patch for \(manifest.repo) at sequence \(manifest.base): \(manifest.files.count) written, \(manifest.deletes.count) deleted -> \(out.path(percentEncoded: false))"
  }

  /// `download`: save a transport archive (`snapshot` for the whole
  /// repository, `delta` from `from`) to `out`.
  public static func download(
    api: any WorkspaceApi, repo: String, from: UInt64?, to: UInt64?, out: URL
  ) async throws {
    var path = "/repos/\(percentEncode(repo))/transport"
    var query: [String] = []
    if let from { query.append("from=\(from)") }
    if let to { query.append("to=\(to)") }
    if !query.isEmpty {
      path += "?" + query.joined(separator: "&")
    }
    let bytes = try await api.bytes(path)
    do {
      try bytes.write(to: out)
    } catch {
      throw posixFailure("write", path: out)
    }
  }

  /// `submit`: hand a patch archive to the server for review; answers the
  /// server's `{"changeset", "revision"}`.
  public static func submit(
    api: any WorkspaceApi, repo: String, archive: URL
  ) async throws -> JSONValue {
    let (manifest, _) = try decode(archive: archive)
    guard manifest.kind == "patch", manifest.repo == repo else {
      throw ClientError("patch repository mismatch")
    }
    let bytes: Data
    do {
      bytes = try Data(contentsOf: archive)
    } catch {
      throw posixFailure("read", path: archive)
    }
    return try await api.postBytes("/repos/\(percentEncode(repo))/transport/submit", bytes)
  }
}

// MARK: - manifest JSON

/// `serde_json::to_vec`: the manifest as compact JSON, keys in the
/// struct's field order — the archive byte format.
func manifestJSON(_ manifest: Manifest) -> Data {
  var out = "{\"version\":\(manifest.version)"
  out += ",\"kind\":\(jsonString(manifest.kind))"
  out += ",\"repo\":\(jsonString(manifest.repo))"
  out += ",\"base\":\(manifest.base)"
  out += ",\"sequence\":\(manifest.sequence)"
  out += ",\"files\":["
  out += manifest.files.map { file in
    "{\"path\":\(jsonString(file.path)),\"blob\":\(jsonString(file.blob)),\"executable\":\(file.executable)}"
  }.joined(separator: ",")
  out += "]"
  out += ",\"deletes\":[\(manifest.deletes.map(jsonString).joined(separator: ","))]"
  out += ",\"title\":\(jsonString(manifest.title))"
  out += ",\"description\":\(jsonString(manifest.description))"
  out += "}"
  return Data(out.utf8)
}

/// `serde_json::to_string_pretty`: the saved checkout manifest, indented
/// two spaces.
func manifestPrettyJSON(_ manifest: Manifest) -> Data {
  var out = "{\n"
  out += "  \"version\": \(manifest.version),\n"
  out += "  \"kind\": \(jsonString(manifest.kind)),\n"
  out += "  \"repo\": \(jsonString(manifest.repo)),\n"
  out += "  \"base\": \(manifest.base),\n"
  out += "  \"sequence\": \(manifest.sequence),\n"
  if manifest.files.isEmpty {
    out += "  \"files\": [],\n"
  } else {
    out += "  \"files\": [\n"
    for (index, file) in manifest.files.enumerated() {
      let comma = index + 1 < manifest.files.count ? "," : ""
      out += "    {\n"
      out += "      \"path\": \(jsonString(file.path)),\n"
      out += "      \"blob\": \(jsonString(file.blob)),\n"
      out += "      \"executable\": \(file.executable)\n"
      out += "    }\(comma)\n"
    }
    out += "  ],\n"
  }
  if manifest.deletes.isEmpty {
    out += "  \"deletes\": [],\n"
  } else {
    out += "  \"deletes\": [\n"
    for (index, delete) in manifest.deletes.enumerated() {
      let comma = index + 1 < manifest.deletes.count ? "," : ""
      out += "    \(jsonString(delete))\(comma)\n"
    }
    out += "  ],\n"
  }
  out += "  \"title\": \(jsonString(manifest.title)),\n"
  out += "  \"description\": \(jsonString(manifest.description))\n"
  out += "}"
  return Data(out.utf8)
}

/// `serde_json`'s string escaping: quotes, backslashes, and control
/// characters (as `\n` and friends or `\u00XX`); non-ASCII passes through
/// as UTF-8.
func jsonString(_ text: String) -> String {
  var out = "\""
  for scalar in text.unicodeScalars {
    switch scalar {
    case "\"": out += "\\\""
    case "\\": out += "\\\\"
    case "\n": out += "\\n"
    case "\r": out += "\\r"
    case "\t": out += "\\t"
    case "\u{08}": out += "\\b"
    case "\u{0C}": out += "\\f"
    default:
      if scalar.value < 0x20 {
        out += String(format: "\\u%04x", scalar.value)
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
  }
  out += "\""
  return out
}

// MARK: - the patch walk

/// The ignore rules `patch` reads at `root`: the global gitignore,
/// `.git/info/exclude`, then the folder's own `.gitignore` and `.ignore`
/// — the `ignore` crate's order of precedence.
private func rootIgnores(_ root: URL) -> Gitignore {
  var rules = Gitignore()
  let global = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/git/ignore")
  addIgnoreLines(at: global, to: &rules)
  let exclude = root.appendingPathComponent(".git/info/exclude")
  addIgnoreLines(at: exclude, to: &rules)
  addIgnoreLines(at: root.appendingPathComponent(".gitignore"), to: &rules)
  addIgnoreLines(at: root.appendingPathComponent(".ignore"), to: &rules)
  return rules
}

/// Adds a file's ignore lines to `rules`; a missing file adds nothing.
private func addIgnoreLines(at file: URL, to rules: inout Gitignore) {
  let text: String
  do {
    text = try String(contentsOf: file, encoding: .utf8)
  } catch {
    return
  }
  for line in text.components(separatedBy: .newlines) {
    rules.addLine(line)
  }
}

/// `ignore::WalkBuilder` with `.hidden(false)`: every file under `dir`,
/// folders pruned where the rules that apply at that point ignore them.
private func walkFiles(
  root: URL, dir: String, rules: Gitignore, into out: inout [(path: String, full: URL)]
) throws {
  guard let names = listDirectory(diskPath(root, dir)) else { return }
  var rules = rules
  if !dir.isEmpty {
    // Nested folders bring their own rules; the root's are already in.
    for ignoreFile in [".gitignore", ".ignore"] {
      addIgnoreLines(at: diskPath(root, dir).appendingPathComponent(ignoreFile), to: &rules)
    }
  }
  for name in names.sorted() {
    let path = join(dir, name)
    let full = diskPath(root, path)
    guard let stat = try FileStat.lookup(full) else { continue }
    if stat.isDirectory {
      // `.git` is skipped outright, like `WalkBuilder` always does.
      // `.cairn/` is not: its files are filtered by the caller's path
      // check, exactly as the Rust walk does.
      if name == ".git" { continue }
      if rules.isIgnored(path, isDirectory: true) { continue }
      try walkFiles(root: root, dir: path, rules: rules, into: &out)
    } else if stat.isFile {
      if rules.isIgnored(path, isDirectory: false) { continue }
      out.append((path, full))
    }
    // Symlinks and other kinds are not files: the walker skips them.
  }
}
