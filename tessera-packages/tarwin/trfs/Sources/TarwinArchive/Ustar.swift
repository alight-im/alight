import TarwinReadOnlyFS

public struct ArchiveNode: ReadOnlyNode {
  public let id: UInt64, name: String, size: Int, directory: Bool
  public var symlink: Bool { target != nil }
  fileprivate let data: UInt64, target: [UInt8]?
}

private struct Component: Hashable {
  let parent: UInt64, bytes: [UInt8]
}

private func octal(_ b: ArraySlice<UInt8>) throws -> UInt64 {
  let field = b.drop(while: { $0 == 32 })
  let digits = field.prefix { (48...55).contains($0) }
  guard !digits.isEmpty, field.dropFirst(digits.count).allSatisfy({ $0 == 0 || $0 == 32 })
  else { throw VolumeError.invalidMedia }
  // Only the 8-byte checksum and 12-byte size fields enter here.
  return digits.reduce(0) { $0 * 8 + UInt64($1 - 48) }
}

/// The 12-byte size field of one header. When the first byte's high bit is
/// set the field is base-256 binary big-endian (the encoding writers use for
/// sizes the eleven octal digits cannot carry); the first byte is then the
/// positive marker exactly, because no size a u64 can hold uses the value
/// bits below it, and a negative size is damage.
private func fieldSize(_ b: ArraySlice<UInt8>) throws -> UInt64 {
  guard let first = b.first else { throw VolumeError.invalidMedia }
  if first & 0x80 == 0 { return try octal(b) }
  guard first == 0x80 else { throw VolumeError.invalidMedia }
  var value: UInt64 = 0
  for byte in b.dropFirst() {
    guard value <= UInt64.max >> 8 else { throw VolumeError.invalidMedia }
    value = value << 8 | UInt64(byte)
  }
  return value
}

/// One record of a PAX extended header's payload: `<len> <key>=<value>\n`
/// where len is the decimal length of the whole record, itself included.
/// The keys this server honors are path, linkpath and size; keywords the
/// volume does not model (times, ownership, vendor metadata) are ignored as
/// the standard requires, except GNU.sparse, which changes how the file's
/// bytes are laid out and so cannot be served truthfully.
private func paxRecords(
  _ payload: [UInt8]
) throws -> (path: [UInt8]?, linkpath: [UInt8]?, size: UInt64?) {
  var path: [UInt8]?, linkpath: [UInt8]?, size: UInt64?
  var at = 0
  while at < payload.count {
    var length = 0, digits = 0
    while at + digits < payload.count, (48...57).contains(payload[at + digits]) {
      // More digits than a bounded payload can ever use is damage, never
      // arithmetic: unchecked decimal accumulation could overflow first.
      guard digits < 9 else { throw VolumeError.invalidMedia }
      length = length * 10 + Int(payload[at + digits] - 48)
      digits += 1
    }
    guard digits > 0, at + digits < payload.count, payload[at + digits] == 32,
      length >= digits + 3, length <= payload.count - at
    else { throw VolumeError.invalidMedia }
    let record = payload[(at + digits + 1)..<(at + length - 1)]
    guard payload[at + length - 1] == 10, let equal = record.firstIndex(of: 61),
      equal > record.startIndex
    else { throw VolumeError.invalidMedia }
    let key = Array(record[..<equal]), value = Array(record[(equal + 1)...])
    if key.starts(with: Array("GNU.sparse".utf8)) { throw VolumeError.invalidMedia }
    switch key {
    case Array("path".utf8):
      guard path == nil else { throw VolumeError.invalidMedia }
      path = value
    case Array("linkpath".utf8):
      guard linkpath == nil else { throw VolumeError.invalidMedia }
      linkpath = value
    case Array("size".utf8):
      guard size == nil, !value.isEmpty, value.allSatisfy({ (48...57).contains($0) })
      else { throw VolumeError.invalidMedia }
      var parsed: UInt64 = 0
      for digit in value {
        guard parsed <= (UInt64.max - 9) / 10 else { throw VolumeError.invalidMedia }
        parsed = parsed * 10 + UInt64(digit - 48)
      }
      size = parsed
    default:
      break
    }
    at += length
  }
  return (path, linkpath, size)
}

/// The NUL-terminated long name or link target of a GNU `L` or `K` entry.
private func gnuString(_ payload: [UInt8]) throws -> [UInt8] {
  guard let nul = payload.firstIndex(of: 0), nul > payload.startIndex,
    payload[(nul + 1)...].allSatisfy({ $0 == 0 })
  else { throw VolumeError.invalidMedia }
  return Array(payload[..<nul])
}

private func text(_ field: ArraySlice<UInt8>) throws -> [UInt8] {
  let bytes = field.prefix { $0 != 0 }
  guard field.dropFirst(bytes.count).allSatisfy({ $0 == 0 }) else { throw VolumeError.invalidMedia }
  return Array(bytes)
}

private func componentName(_ b: [UInt8]) throws -> String {
  guard (1...255).contains(b.count), b != [46], b != [46, 46],
    b.allSatisfy({ $0 >= 32 && $0 != 47 && $0 != 127 }),
    let name = String(validating: b, as: UTF8.self)
  else { throw VolumeError.invalidName }
  return name
}

/// The canonical archive-relative spelling of a hard link's target. Unlike
/// a symbolic link, this is never user text to preserve: it names another
/// member inside this same validated namespace, so parent traversal,
/// absolute paths and empty components are damage.
private func hardLinkPath(_ input: [UInt8]) throws -> [UInt8] {
  var path = input
  if path.starts(with: [46, 47]) { path.removeFirst(2) }
  let parts = path.split(separator: 47, omittingEmptySubsequences: false)
  guard !path.isEmpty, parts.count <= 64 else { throw VolumeError.invalidName }
  var out: [UInt8] = []
  for part in parts {
    let raw = Array(part)
    _ = try componentName(raw)
    if !out.isEmpty { out.append(47) }
    out += raw
  }
  return out
}

/// Read-only uncompressed POSIX ustar files, directories and links, with
/// the PAX extended-header (`x` per-file and consumed `g` global entries)
/// and GNU long-name/long-link (`L`/`K`) extensions real writers emit for
/// names, link targets and sizes the fixed header fields cannot carry, and
/// base-256 binary sizes. Build the whole namespace, including hard-link
/// aliases, before admitting the mount. Never extract to a host path;
/// reads address only offsets in the same immutable media snapshot.
public struct UstarVolume<M: VolumeMedia>: ReadOnlyVolume {
  public let root: UInt64 = 1
  public static var maxNameBytes: UInt32 { 255 }
  public let geometry: ReadOnlyVolumeGeometry
  private let media: M, nodes: [ArchiveNode], children: [Component: UInt64],
    order: [UInt64: [UInt64]]

  public init(_ media: M) throws {
    let length = media.byteCount
    guard length >= 1024, length % 512 == 0 else { throw VolumeError.invalidMedia }
    func read(_ at: UInt64, _ count: Int) throws -> [UInt8] {
      guard at <= length, UInt64(count) <= length - at else { throw VolumeError.invalidMedia }
      guard let b = media.read(at: at, count: count), b.count == count else { throw VolumeError.io }
      return b
    }
    var nodes = [ArchiveNode(id: 1, name: "", size: 0, directory: true, data: 0, target: nil)]
    var children: [Component: UInt64] = [:]
    var order: [UInt64: [UInt64]] = [:]
    var paths: [[UInt8]: UInt64] = [:]
    var hardTargets: [(id: UInt64, target: [UInt8])] = []
    var explicit = Set<UInt64>()
    var offset: UInt64 = 0
    var headers = 0
    // Per-file overrides carried by extension entries (`x` PAX records and
    // the GNU `L`/`K` long strings) that precede the header they describe.
    var paxPath: [UInt8]?, paxLink: [UInt8]?, paxSize: UInt64?
    var gnuName: [UInt8]?, gnuLink: [UInt8]?
    while true {
      let b = try read(offset, 512)
      offset += 512
      if b.allSatisfy({ $0 == 0 }) {
        // Two zero records followed only by bounded zero tape padding.
        let remaining = length - offset
        guard remaining >= 512, remaining <= 1 << 20,
          try read(offset, Int(remaining)).allSatisfy({ $0 == 0 })
        else { throw VolumeError.invalidMedia }
        break
      }
      headers += 1
      guard headers <= 65536 else { throw VolumeError.tooLarge }
      let type = b[156]
      guard b[257..<265].elementsEqual([117, 115, 116, 97, 114, 0, 48, 48]),
        [0, 48, 49, 50, 53, 76, 75, 103, 120].contains(type)
      else { throw VolumeError.invalidMedia }
      var linkTarget: [UInt8]?
      var hardTarget: [UInt8]?
      if type == 49 || type == 50 {
        let target = try text(b[157..<257])
        guard !target.isEmpty else { throw VolumeError.invalidMedia }
        if type == 50 { linkTarget = target } else { hardTarget = target }
      } else {
        guard b[157..<257].allSatisfy({ $0 == 0 }) else { throw VolumeError.invalidMedia }
      }
      var sum: UInt64 = 8 * 32
      for i in b.indices where !(148..<156).contains(i) { sum += UInt64(b[i]) }
      guard try octal(b[148..<156]) == sum else { throw VolumeError.invalidMedia }
      let size = try fieldSize(b[124..<136])
      // The bound precedes the rounding: a size near the top of u64 would
      // overflow the padding arithmetic before any media bound could reject
      // it.
      guard size <= length - offset else { throw VolumeError.invalidMedia }
      let padded = (size + 511) & ~511
      guard padded <= length - offset else { throw VolumeError.invalidMedia }
      if type == 120 || type == 103 || type == 76 || type == 75 {
        // An extension entry carries no namespace member of its own. Its
        // payload is bounded like every other metadata read: a path cannot
        // exceed the namespace's own limits, so a larger extension is damage.
        guard size <= 1 << 20 else { throw VolumeError.invalidMedia }
        let payload = size == 0 ? [] : try read(offset, Int(size))
        offset += padded
        switch type {
        case 120:
          let records = try paxRecords(payload)
          if let value = records.path {
            guard paxPath == nil else { throw VolumeError.invalidMedia }
            paxPath = value
          }
          if let value = records.linkpath {
            guard paxLink == nil else { throw VolumeError.invalidMedia }
            paxLink = value
          }
          if let value = records.size {
            guard paxSize == nil else { throw VolumeError.invalidMedia }
            paxSize = value
          }
        case 103:
          // A global extended header names nothing a read-only volume
          // models; it is consumed so the entries after it line up.
          break
        case 76:
          guard gnuName == nil else { throw VolumeError.invalidMedia }
          gnuName = try gnuString(payload)
        default:
          guard gnuLink == nil else { throw VolumeError.invalidMedia }
          gnuLink = try gnuString(payload)
        }
        continue
      }
      let effectiveSize = paxSize ?? size
      guard effectiveSize <= length - offset else { throw VolumeError.invalidMedia }
      let effectivePadded = (effectiveSize + 511) & ~511
      if type == 50, let target = paxLink ?? gnuLink { linkTarget = target }
      if type == 49, let target = paxLink ?? gnuLink { hardTarget = target }
      defer {
        paxPath = nil
        paxLink = nil
        paxSize = nil
        gnuName = nil
        gnuLink = nil
      }
      let directory = type == 53
      guard !(directory || type == 49 || type == 50) || effectiveSize == 0,
        effectivePadded <= length - offset
      else { throw VolumeError.invalidMedia }
      if type == 49 { hardTarget = try hardLinkPath(hardTarget ?? []) }
      let prefix = try text(b[345..<500])
      let leaf = try text(b[0..<100])
      guard !leaf.isEmpty else { throw VolumeError.invalidName }
      var path = paxPath ?? gnuName ?? (prefix.isEmpty ? leaf : prefix + [47] + leaf)
      if directory && path.last == 47 { path.removeLast() }
      if path == [46], directory {
        guard explicit.insert(1).inserted else { throw VolumeError.invalidMedia }
        continue
      }
      if path.starts(with: [46, 47]) { path.removeFirst(2) }
      let parts = path.split(separator: 47, omittingEmptySubsequences: false)
      guard !path.isEmpty, parts.count <= 64 else { throw VolumeError.invalidName }
      var parent: UInt64 = 1
      var fullPath: [UInt8] = []
      for (i, part) in parts.enumerated() {
        let raw = Array(part)
        if !fullPath.isEmpty { fullPath.append(47) }
        fullPath += raw
        let name = try componentName(raw)
        let end = i + 1 == parts.count
        let key = Component(parent: parent, bytes: raw)
        let id: UInt64
        if let existing = children[key] {
          guard nodes[Int(existing) - 1].directory, !end || directory else {
            throw VolumeError.invalidMedia
          }
          id = existing
        } else {
          guard nodes.count < 65536 else { throw VolumeError.tooLarge }
          id = UInt64(nodes.count) + 1
          let dir = !end || directory
          let link = end && type == 50
          let hard = end && type == 49
          nodes.append(
            ArchiveNode(
              id: id, name: name, size: dir || link || hard ? 0 : Int(effectiveSize), directory: dir,
              data: dir || link || hard ? 0 : offset, target: link ? linkTarget : nil)
          )
          children[key] = id
          order[parent, default: []].append(id)
        }
        if end {
          paths[fullPath] = id
          if type == 49, let hardTarget { hardTargets.append((id: id, target: hardTarget)) }
          guard explicit.insert(id).inserted else { throw VolumeError.invalidMedia }
        }
        parent = id
      }
      offset += effectivePadded
    }
    // Hard links are aliases inside the archive namespace. Resolve them only
    // after the whole namespace exists: the target may precede or follow the
    // alias, and a chain of aliases has one regular-file endpoint. Memoized
    // resolution keeps that cost linear in the aliases rather than in the
    // length of every chain squared.
    var hardTargetIDs: [UInt64: UInt64] = [:]
    for link in hardTargets {
      guard let target = paths[link.target] else { throw VolumeError.invalidMedia }
      hardTargetIDs[link.id] = target
    }
    var resolvedHardTarget: [UInt64: UInt64] = [:]
    for start in hardTargetIDs.keys {
      var chain: [UInt64] = []
      var visiting = Set<UInt64>()
      var at = start
      while let next = hardTargetIDs[at] {
        if let resolved = resolvedHardTarget[at] {
          at = resolved
          break
        }
        guard visiting.insert(at).inserted else { throw VolumeError.invalidMedia }
        chain.append(at)
        at = next
      }
      let endpoint = nodes[Int(at) - 1]
      guard !endpoint.directory && !endpoint.symlink, hardTargetIDs[at] == nil else {
        throw VolumeError.invalidMedia
      }
      for id in chain {
        resolvedHardTarget[id] = at
        let alias = nodes[Int(id) - 1]
        nodes[Int(id) - 1] = ArchiveNode(
          id: alias.id, name: alias.name, size: endpoint.size, directory: false,
          data: endpoint.data, target: nil)
      }
    }
    guard let geometry = ReadOnlyVolumeGeometry(
      blockBytes: 512, totalBlocks: length / 512, freeBlocks: 0, totalNodes: UInt64(nodes.count))
    else { throw VolumeError.invalidMedia }
    self.geometry = geometry
    self.media = media
    self.nodes = nodes
    self.children = children
    self.order = order
  }

  public func node(_ id: UInt64) throws -> ArchiveNode {
    guard id > 0, id <= UInt64(nodes.count) else { throw VolumeError.notFound }
    return nodes[Int(id) - 1]
  }
  public func entry(parent: UInt64, index: UInt64) throws -> ArchiveNode? {
    guard try node(parent).directory else { throw VolumeError.notDirectory }
    guard let ids = order[parent], index < UInt64(ids.count) else { return nil }
    return try node(ids[Int(index)])
  }
  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    guard try node(parent).directory else { throw VolumeError.notDirectory }
    _ = try componentName(name)
    guard let id = children[Component(parent: parent, bytes: name)] else {
      throw VolumeError.notFound
    }
    return id
  }
  public func linkTarget(node id: UInt64) throws -> [UInt8]? {
    try node(id).target
  }
  public func bytes(node id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    let file = try node(id)
    guard !file.directory else { throw VolumeError.isDirectory }
    guard (0...(1 << 20)).contains(count) else { throw VolumeError.tooLarge }
    guard offset < UInt64(file.size), count > 0 else { return [] }
    let n = min(count, file.size - Int(offset))
    guard let bytes = media.read(at: file.data + offset, count: n), bytes.count == n else {
      throw VolumeError.io
    }
    return bytes
  }
}
