import TarwinReadOnlyFS

public typealias FatMedia = VolumeMedia
public typealias FatError = VolumeError
public typealias FatStep = ReadOnlyStep
public typealias FatShares = ReadOnlyShares
public typealias FatServer<M: FatMedia> = ReadOnlyServer<FatVolume<M>>

public struct FatNode: ReadOnlyNode {
  public let id: UInt64, name: String, size: Int, directory: Bool
  fileprivate let chain: [Int]
}
private func word(_ b: [UInt8], _ p: Int, _ n: Int) -> Int {
  var v = 0
  for i in 0..<n { v |= Int(b[p + i]) << (8 * i) }
  return v
}
private func read<M: FatMedia>(_ media: M, _ offset: Int, _ bytes: Int) throws -> [UInt8] {
  guard offset >= 0, bytes >= 0, UInt64(offset) <= media.byteCount,
    UInt64(bytes) <= media.byteCount - UInt64(offset),
    let b = media.read(at: UInt64(offset), count: bytes), b.count == bytes
  else { throw FatError.io }
  return b
}
/// The display string of a stored UTF-16 name, or media damage when it is
/// not a name the file-system wire can carry.
private func displayName(_ units: [UInt16]) throws -> String {
  guard let bytes = fatDisplay(units) else { throw FatError.invalidMedia }
  return String(decoding: bytes, as: UTF8.self)
}
private func foldedKey(_ units: [UInt16]) -> String {
  String(decoding: fatKey(units), as: UTF16.self)
}
/// The case-folded key a wire lookup uses. A separator, control byte,
/// dot-only name or malformed UTF-8 remains invalid; characters FAT cannot
/// create simply do not fold onto a stored key.
private func lookupKey(_ name: [UInt8]) throws -> String {
  guard let units = fatUnits(name), fatDisplay(units) != nil else {
    throw FatError.invalidName
  }
  return foldedKey(units)
}

/// VFAT long-name assembly state. It belongs to one whole directory scan:
/// the entries of one set may cross a cluster boundary even though every
/// single 32-byte entry stays inside one cluster.
private struct LongNameScan {
  var long: [UInt16] = [], expect = 0, sum: UInt8 = 0
}

/// FAT12, FAT16 and FAT32 with VFAT long filenames; metadata is verified before
/// exposing the root. Directory indices contain only discovered nodes, not
/// raw sectors. Lookup uses the format's case-insensitive Unicode comparison
/// and accepts either the long name or its short alias, as the writable
/// server does.
public struct FatVolume<M: FatMedia>: ReadOnlyVolume {
  public static var maxNameBytes: UInt32 { 255 }
  public let root: UInt64 = 1
  public let geometry: ReadOnlyVolumeGeometry
  private let media: M, clusterBytes: Int, dataStart: Int, nodes: [FatNode],
    children: [UInt64: [String: UInt64]], aliases: [UInt64: [String: UInt64]]
  private let order: [UInt64: [UInt64]]
  public init(_ media: M) throws {
    let b = try read(media, 0, 512)
    let sector = word(b, 11, 2)
    let spc = Int(b[13])
    let reserved = word(b, 14, 2)
    let copies = Int(b[16])
    let entries = word(b, 17, 2)
    let small = word(b, 19, 2)
    let large = word(b, 32, 4)
    let fat16Sectors = word(b, 22, 2)
    let fatSectors = fat16Sectors == 0 ? word(b, 36, 4) : fat16Sectors
    guard b[510] == 0x55, b[511] == 0xaa, [512, 1024, 2048, 4096].contains(sector),
      spc > 0, spc.nonzeroBitCount == 1, sector * spc <= 32768, reserved > 0,
      (1...2).contains(copies),
      fatSectors > 0, (small == 0) != (large == 0)
    else { throw FatError.invalidMedia }
    let total = max(small, large)
    let rootSector = reserved + copies * fatSectors
    let first = rootSector + (entries * 32 + sector - 1) / sector
    guard first < total, UInt64(total * sector) <= media.byteCount else {
      throw FatError.invalidMedia
    }
    let clusters = (total - first) / spc
    let cb = spc * sector
    let data = first * sector
    let wide = clusters >= 65525
    let twelve = clusters < 4085
    guard clusters > 0 else { throw FatError.invalidMedia }
    guard clusters <= 1_048_576 else { throw FatError.tooLarge }
    let tableEntries = clusters + 2
    let tableBytes =
      wide ? tableEntries * 4 : twelve ? (tableEntries * 3 + 1) / 2 : tableEntries * 2
    guard tableBytes <= fatSectors * sector else {
      throw FatError.invalidMedia
    }
    let flags = wide ? word(b, 40, 2) : 0
    let mirrored = flags & 0x80 == 0
    let active = mirrored ? 0 : flags & 15
    if wide {
      guard entries == 0, small == 0, fat16Sectors == 0, word(b, 42, 2) == 0,
        flags & 0xff70 == 0, active < copies
      else { throw FatError.invalidMedia }
    } else {
      guard entries != 0, fat16Sectors != 0,
        twelve || (4085...65518).contains(clusters)
      else { throw FatError.invalidMedia }
    }
    let mask = wide ? 0x0fff_ffff : twelve ? 0xfff : 0xffff
    let fat = try read(media, (reserved + active * fatSectors) * sector, tableBytes)
    func rawEntry(_ table: [UInt8], _ id: Int) -> Int {
      if wide { return word(table, id * 4, 4) & mask }
      if twelve {
        // A FAT12 entry is twelve bits at a nibble boundary: even entries
        // are the low twelve bits of their 16-bit pair and odd entries the
        // high twelve. The two entries packed in three bytes are inseparable.
        let pair = word(table, id * 3 / 2, 2)
        return (id & 1) == 0 ? pair & 0xfff : pair >> 4
      }
      return word(table, id * 2, 2) & mask
    }
    func entry(_ id: Int) -> Int { rawEntry(fat, id) }
    guard entry(0) == (mask & ~255) | Int(b[21]), entry(1) == mask else {
      throw FatError.invalidMedia
    }
    if mirrored && copies == 2 {
      let mirror = try read(media, (reserved + fatSectors) * sector, fat.count)
      for i in 0..<(clusters + 2) where entry(i) != rawEntry(mirror, i) {
        throw FatError.invalidMedia
      }
    }
    var claimed = [Bool](repeating: false, count: clusters + 2)
    func chain(_ first: Int) throws -> [Int] {
      var ids: [Int] = []
      var id = first
      while true {
        guard id >= 2, id < claimed.count, !claimed[id] else { throw FatError.invalidMedia }
        claimed[id] = true
        ids.append(id)
        id = entry(id)
        if id >= mask - 7 { return ids }
      }
    }
    var index = [
      FatNode(
        id: 1, name: "", size: 0, directory: true,
        chain: wide ? try chain(word(b, 44, 4)) : [])
    ]
    var byParent: [UInt64: [String: UInt64]] = [:]
    var byAlias: [UInt64: [String: UInt64]] = [:]
    var order: [UInt64: [UInt64]] = [:]
    var scanned = 0
    /// Scans one cluster of a directory. `state` belongs to the whole
    /// directory, since one long-name entry set may cross a cluster boundary.
    func scan(_ directory: FatNode, _ bytes: [UInt8], _ state: inout LongNameScan) throws -> Bool {
      for p in stride(from: 0, to: bytes.count, by: 32) {
        scanned += 1
        guard scanned <= 1_048_576 else { throw FatError.tooLarge }
        if bytes[p] == 0 { return false }
        if bytes[p] == 0xe5 {
          state.expect = 0
          continue
        }
        let attr = bytes[p + 11]
        if attr & 0x3f == 0x0f {
          guard bytes[p + 12] == 0, bytes[p + 26] == 0, bytes[p + 27] == 0 else {
            throw FatError.invalidMedia
          }
          let part = Int(bytes[p] & 0x3f)
          if bytes[p] & 0x40 != 0, (1...20).contains(part) {
            state.expect = part
            state.sum = bytes[p + 13]
            state.long = [UInt16](repeating: 0xffff, count: part * 13)
          } else if state.expect == 0 || part != state.expect || bytes[p + 13] != state.sum {
            state.expect = 0
            continue
          }
          for (offset, at) in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].enumerated() {
            state.long[(part - 1) * 13 + offset] = UInt16(bytes[p + at]) | UInt16(bytes[p + at + 1]) << 8
          }
          state.expect = part - 1
          if state.expect == 0 { state.expect = -1 }
          continue
        }
        // A short entry owns the long-name entries before it only when they
        // all arrived in descending order and their checksum is its own.
        let complete = state.expect == -1 && state.sum == fatShortSum(bytes[p..<(p + 11)])
        state.expect = 0
        if attr & 8 != 0 { continue }
        if bytes[p] == 0x2e {
          let rest = bytes[(p + 1)..<(p + 11)]
          if rest.allSatisfy({ $0 == 0x20 })
            || (bytes[p + 1] == 0x2e && rest.dropFirst().allSatisfy({ $0 == 0x20 }))
          { continue }
        }
        guard let aliasUnits = fatShortUnits(bytes[p..<(p + 13)]) else {
          throw FatError.invalidMedia
        }
        var units = aliasUnits
        if complete {
          var count = state.long.count
          if let end = state.long.firstIndex(of: 0) { count = end }
          units = Array(state.long[..<count])
        }
        let name = try displayName(units)
        let key = foldedKey(units), aliasKey = foldedKey(aliasUnits)
        let isDir = attr & 16 != 0
        let size = word(bytes, p + 28, 4)
        let hi = word(bytes, p + 20, 2)
        let cluster = (hi << 16) | word(bytes, p + 26, 2)
        guard attr & 0xc0 == 0, wide || hi == 0, index.count < 65536,
          byParent[directory.id]?[key] == nil,
          !isDir || size == 0
        else { throw FatError.invalidMedia }
        let ids = cluster == 0 ? [] : try chain(cluster)
        guard isDir ? !ids.isEmpty : ids.count == (size + cb - 1) / cb else {
          throw FatError.invalidMedia
        }
        let id = UInt64(index.count + 1)
        order[directory.id, default: []].append(id)
        byParent[directory.id, default: [:]][key] = id
        if aliasKey != key, byAlias[directory.id]?[aliasKey] == nil {
          byAlias[directory.id, default: [:]][aliasKey] = id
        }
        index.append(FatNode(id: id, name: name, size: size, directory: isDir, chain: ids))
      }
      return true
    }
    if !wide {
      var state = LongNameScan()
      _ = try scan(index[0], read(media, rootSector * sector, entries * 32), &state)
    }
    var i = wide ? 0 : 1
    while i < index.count {
      let node = index[i]
      i += 1
      if node.directory {
        var state = LongNameScan()
        for c in node.chain {
          if try !scan(node, read(media, data + (c - 2) * cb, cb), &state) { break }
        }
      }
    }
    var freeClusters = 0
    for cluster in 2..<(clusters + 2) where entry(cluster) == 0 { freeClusters += 1 }
    guard let geometry = ReadOnlyVolumeGeometry(
      blockBytes: UInt64(cb), totalBlocks: UInt64(clusters), freeBlocks: UInt64(freeClusters),
      totalNodes: UInt64(index.count))
    else { throw FatError.invalidMedia }
    self.media = media
    self.geometry = geometry
    self.clusterBytes = cb
    self.dataStart = data
    self.nodes = index
    self.children = byParent
    self.aliases = byAlias
    self.order = order
  }
  public func node(_ id: UInt64) throws -> FatNode {
    guard id > 0, id <= UInt64(nodes.count) else { throw FatError.notFound }
    return nodes[Int(id) - 1]
  }
  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    guard try node(parent).directory else { throw FatError.notDirectory }
    let key = try lookupKey(name)
    if let id = children[parent]?[key] { return id }
    guard let id = aliases[parent]?[key] else { throw FatError.notFound }
    return id
  }
  public func entry(parent: UInt64, index: UInt64) throws -> FatNode? {
    guard try node(parent).directory else { throw FatError.notDirectory }
    guard let ids = order[parent], index < UInt64(ids.count) else { return nil }
    return try node(ids[Int(index)])
  }
  public func bytes(node id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    let file = try node(id)
    guard !file.directory else { throw FatError.isDirectory }
    guard count >= 0, count <= 1 << 20 else { throw FatError.tooLarge }
    guard offset < file.size else { return [] }
    var at = Int(offset)
    var left = min(count, file.size - at)
    var out: [UInt8] = []
    out.reserveCapacity(left)
    while left > 0 {
      let within = at % clusterBytes
      let n = min(clusterBytes - within, left)
      let base = dataStart + (file.chain[at / clusterBytes] - 2) * clusterBytes
      out += try read(media, base + within, n)
      at += n
      left -= n
    }
    return out
  }
}
