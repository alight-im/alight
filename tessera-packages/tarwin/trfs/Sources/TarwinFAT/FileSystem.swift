import TarwinFsWire
import TarwinReadOnlyFS

struct FatDirEntry {
  /// The slot of the short entry and the long-name slots before it.
  var slot: Int, longSlots: Int
  var short: [UInt8]
  var name: [UInt8]
  var key: [UInt16], aliasKey: [UInt16]
  var attr: UInt8, first: Int, size: Int
  var isDirectory: Bool { attr & 0x10 != 0 }
}

/// What one directory holds, read once and kept while the cache has room.
struct FatDirectory {
  /// The directory's clusters; empty for the fixed root of FAT12 and FAT16.
  var clusters: [Int]
  var used: [Bool]
  /// The first slot after which nothing was ever written.
  var end: Int
  /// Every byte from `end` on is zero.
  var tailClean: Bool
  /// The entries that can be named, by the slot of their short entry, and
  /// those slots in order: a listing's positions.
  var entries: [Int: FatDirEntry]
  var order: [Int32]
  var keys: [[UInt16]: Int]
  var shorts: Set<[UInt8]>
  /// Entries that exist and cannot be named on the wire.
  var hidden: Int
  var stamp: UInt64
  /// Every slot below this one is in use.
  var lowestFree = 0
  var capacity: Int { used.count }

  /// Where the slot `slot` is, or belongs, in `order`.
  func rank(ofSlot slot: Int) -> Int {
    var low = 0, high = order.count
    while low < high {
      let middle = (low + high) / 2
      if Int(order[middle]) < slot { low = middle + 1 } else { high = middle }
    }
    return low
  }
  /// The first run of `count` free slots, or the slot where the free tail
  /// begins and how many slots are missing.
  func room(_ count: Int) -> (slot: Int, missing: Int) {
    var run = 0
    for slot in lowestFree..<capacity {
      run = used[slot] ? 0 : run + 1
      if run == count { return (slot + 1 - count, 0) }
    }
    return (capacity - run, count - run)
  }
}

struct FatNodeRecord {
  var parent: UInt64
  var slot: Int, longSlots: Int
  /// Where the node's short entry is on the medium.
  var entryOffset: UInt64
  var name: [UInt8]
  var attr: UInt8, first: Int, size: Int
  var isDirectory: Bool { attr & 0x10 != 0 }
}
struct FatLocation: Hashable {
  let directory: UInt64, slot: Int
}
struct FatBlock {
  var bytes: [UInt8]
  var dirty = false
  var stamp: UInt64 = 0
}
struct FatInsert {
  var slot: Int, count: Int, short: [UInt8], flags: UInt8, long: Bool, units: [UInt16]
  var name: [UInt8]
  var grow: [Int]
}

/// A FAT12, FAT16 or FAT32 volume with long names that can be changed
/// (Tarwin section 20.5: FAT for removable media). Nothing is read ahead of
/// need: a directory is read when it is first named, a file's cluster chain
/// when the file is first read or written, and the allocation table through
/// a bounded cache of its blocks, so mounting costs the same on any volume.
///
/// The format has no journal. Every change is written in an order that a
/// removal of the medium at any write leaves a tree whose every entry names
/// clusters that are its own: clusters are reserved in the table before
/// anything points at them and released only after nothing does, so the
/// worst a cut leaves is reserved clusters no file owns. The one exception
/// is a rename to a new name, where the new entry is written before the old
/// one is removed and a cut between the two leaves both. While changes are
/// outstanding the volume carries the format's in-use mark; `sync` clears
/// it, and a volume found with the mark is mounted read-only.
public final class FatFileSystem<M: MutableVolumeMedia> {
  public static var maxNameBytes: UInt32 { 255 }
  public let root: UInt64 = 1
  public let kind: FatKind
  /// Changes are refused: the mount asked for it, or the volume was found
  /// in use or marked with an error.
  public private(set) var readOnly: Bool
  /// A write to the medium failed part-way through a change. What the
  /// medium holds is no longer known, so every later request fails.
  public private(set) var broken = false
  var media: M
  let layout: FatLayout
  let clock: () -> FatStamp

  // The allocation table.
  var blocks: [Int: FatBlock] = [:]
  var dirtyBlocks: [Int] = []
  var tick: UInt64 = 0
  let blockBytes: Int
  var nextFree = 2
  var freeClusters = 0
  /// `freeClusters` was counted (exact) or taken from the information
  /// sector of a volume found clean (hinted).
  var freeExact = false, freeHinted = false
  var marked = false
  /// The current request has written to the medium.
  public var wrote = false

  // Nodes, directories and chains.
  var nodes: [UInt64: FatNodeRecord] = [:]
  var located: [FatLocation: UInt64] = [:]
  var nextNode: UInt64 = 2
  var dirs: [UInt64: FatDirectory] = [:]
  var chains: [UInt64: (clusters: [Int], stamp: UInt64)] = [:]
  var staleTimes: Set<UInt64> = []
  /// Slots of all cached directories.
  var cachedSlots = 0

  static var eoc: Int { 0x0fff_ffff }
  static var maxFileBytes: Int { 0xffff_ffff }
  static var maxDirectorySlots: Int { 65536 }
  static var cachedBlocks: Int { 256 }
  static var cachedEntries: Int { 262_144 }
  static var cachedChainClusters: Int { 4_194_304 }

  /// Mounts the volume `media` holds. `clock` gives the time entries are
  /// stamped with; the format's first instant when the server has no clock.
  public init(_ media: M, readOnly: Bool = false, clock: @escaping () -> FatStamp = { .epoch })
    throws
  {
    guard media.byteCount >= 512, let boot = media.read(at: 0, count: 512), boot.count == 512
    else { throw FatFailure(.io) }
    let layout = try FatLayout(boot: boot, mediaBytes: media.byteCount)
    self.media = media
    self.layout = layout
    self.clock = clock
    kind = layout.kind
    self.readOnly = readOnly
    blockBytes = layout.kind == .fat12 ? layout.fatBytes : 4096
    nodes[1] = FatNodeRecord(
      parent: 0, slot: -1, longSlots: 0, entryOffset: 0, name: [], attr: 0x10,
      first: layout.rootCluster, size: 0)
    let zero = try fatRaw(0), one = try fatRaw(1)
    guard zero & 0xff == Int(boot[21]) else { throw FatFailure(.invalid) }
    var clean = layout.stateByte & 3 == 0
    switch kind {
    case .fat12: break
    case .fat16: clean = clean && one & 0xc000 == 0xc000
    case .fat32: clean = clean && one & 0x0c00_0000 == 0x0c00_0000
    }
    if !clean { self.readOnly = true }
    if let info = layout.infoOffset, let sector = media.read(at: info, count: 512),
      sector.count == 512, fatWord(sector, 0, 4) == 0x4161_5252,
      fatWord(sector, 484, 4) == 0x6141_7272, fatWord(sector, 508, 4) == 0xaa55_0000
    {
      let free = fatWord(sector, 488, 4), next = fatWord(sector, 492, 4)
      if clean, free <= layout.clusters {
        freeClusters = free
        freeHinted = true
      }
      if next >= 2, next < layout.clusters + 2 { nextFree = next }
    }
  }

  // MARK: Medium

  func readMedia(_ at: UInt64, _ count: Int) throws -> [UInt8] {
    guard count >= 0, at <= media.byteCount, UInt64(count) <= media.byteCount - at,
      let bytes = media.read(at: at, count: count), bytes.count == count
    else { throw FatFailure(.io) }
    return bytes
  }
  func writeMedia(_ at: UInt64, _ bytes: [UInt8]) throws {
    guard at <= media.byteCount, UInt64(bytes.count) <= media.byteCount - at else {
      throw FatFailure(.io)
    }
    wrote = true
    guard media.write(at: at, bytes: bytes) else {
      broken = true
      throw FatFailure(.io)
    }
  }
  /// Stops serving: the medium holds part of a change.
  public func fail() { broken = true }
  func flushMedia() throws {
    guard media.flush() else {
      broken = true
      throw FatFailure(.io)
    }
  }

  // MARK: Allocation table

  private func block(_ index: Int) throws {
    tick += 1
    if blocks[index] != nil {
      blocks[index]!.stamp = tick
      return
    }
    if blocks.count >= Self.cachedBlocks {
      var oldest: Int?, stamp = UInt64.max
      for (key, value) in blocks where !value.dirty && value.stamp < stamp {
        oldest = key
        stamp = value.stamp
      }
      if let oldest { blocks[oldest] = nil }
    }
    let start = index * blockBytes
    let count = min(blockBytes, layout.fatBytes - start)
    let at = layout.fatOffset + UInt64(layout.activeFat * layout.fatBytes + start)
    blocks[index] = FatBlock(bytes: try readMedia(at, count), stamp: tick)
  }
  private func touch(_ index: Int) {
    if !blocks[index]!.dirty {
      blocks[index]!.dirty = true
      dirtyBlocks.append(index)
    }
  }
  /// The stored value of a table entry.
  func fatRaw(_ cluster: Int) throws -> Int {
    switch kind {
    case .fat12:
      try block(0)
      let at = cluster * 3 / 2
      let pair = fatWord(blocks[0]!.bytes, at, 2)
      return cluster & 1 == 0 ? pair & 0xfff : pair >> 4
    case .fat16:
      try block(cluster * 2 / blockBytes)
      return fatWord(blocks[cluster * 2 / blockBytes]!.bytes, cluster * 2 % blockBytes, 2)
    case .fat32:
      try block(cluster * 4 / blockBytes)
      return fatWord(blocks[cluster * 4 / blockBytes]!.bytes, cluster * 4 % blockBytes, 4)
    }
  }
  func fatSetRaw(_ cluster: Int, _ value: Int) throws {
    switch kind {
    case .fat12:
      try block(0)
      let at = cluster * 3 / 2
      let pair = fatWord(blocks[0]!.bytes, at, 2)
      let merged = cluster & 1 == 0 ? (pair & 0xf000) | value : (pair & 0x000f) | value << 4
      fatPut(&blocks[0]!.bytes, at, 2, merged)
      touch(0)
    case .fat16:
      let index = cluster * 2 / blockBytes
      try block(index)
      fatPut(&blocks[index]!.bytes, cluster * 2 % blockBytes, 2, value)
      touch(index)
    case .fat32:
      let index = cluster * 4 / blockBytes
      try block(index)
      fatPut(&blocks[index]!.bytes, cluster * 4 % blockBytes, 4, value)
      touch(index)
    }
  }
  /// The cluster after `cluster`: 0 for a free cluster, `eoc` at the end
  /// of a chain, a value no cluster has for a bad one.
  func fatGet(_ cluster: Int) throws -> Int {
    let raw = try fatRaw(cluster)
    switch kind {
    case .fat12: return raw >= 0xff8 ? Self.eoc : raw == 0xff7 ? 0x0fff_fff7 : raw
    case .fat16: return raw >= 0xfff8 ? Self.eoc : raw == 0xfff7 ? 0x0fff_fff7 : raw
    case .fat32: return raw & 0x0fff_ffff >= 0x0fff_fff8 ? Self.eoc : raw & 0x0fff_ffff
    }
  }
  func fatSet(_ cluster: Int, _ next: Int) throws {
    switch kind {
    case .fat12: try fatSetRaw(cluster, next == Self.eoc ? 0xfff : next)
    case .fat16: try fatSetRaw(cluster, next == Self.eoc ? 0xffff : next)
    case .fat32: try fatSetRaw(cluster, (try fatRaw(cluster) & ~0x0fff_ffff) | next)
    }
  }
  /// Writes the changed blocks of the table to every copy the volume keeps.
  func flushFat() throws {
    guard !dirtyBlocks.isEmpty else { return }
    let copies = layout.mirrored ? Array(0..<layout.fatCopies) : [layout.activeFat]
    for index in dirtyBlocks.sorted() {
      for copy in copies {
        let at = layout.fatOffset + UInt64(copy * layout.fatBytes + index * blockBytes)
        try writeMedia(at, blocks[index]!.bytes)
      }
      blocks[index]!.dirty = false
    }
    dirtyBlocks.removeAll(keepingCapacity: true)
  }

  /// Up to `want` free clusters, chained in order and ended, in the cached
  /// table only. Fewer when the volume has no more.
  func allocate(_ want: Int) throws -> [Int] {
    var found: [Int] = []
    if want <= 0 || (freeExact && freeClusters == 0) { return found }
    let limit = layout.clusters + 2
    let start = nextFree >= 2 && nextFree < limit ? nextFree : 2
    for range in [start..<limit, 2..<start] {
      var cluster = range.lowerBound
      while cluster < range.upperBound, found.count < want {
        if kind == .fat12 {
          if try fatRaw(cluster) == 0 { found.append(cluster) }
          cluster += 1
          continue
        }
        // One cached block at a time rather than one lookup per entry.
        let width = kind == .fat16 ? 2 : 4
        let index = cluster * width / blockBytes
        try block(index)
        let stop = min(range.upperBound, (index + 1) * blockBytes / width)
        blocks[index]!.bytes.withUnsafeBufferPointer { bytes in
          var at = cluster * width % blockBytes
          while cluster < stop, found.count < want {
            var free = bytes[at] == 0 && bytes[at + 1] == 0
            if width == 4 { free = free && bytes[at + 2] == 0 && bytes[at + 3] & 0x0f == 0 }
            if free { found.append(cluster) }
            cluster += 1
            at += width
          }
        }
      }
    }
    if found.count < want {
      // The whole table was read: what was found is everything free.
      freeExact = true
      freeClusters = found.count
    }
    for (index, cluster) in found.enumerated() {
      try fatSet(cluster, index + 1 < found.count ? found[index + 1] : Self.eoc)
    }
    if let last = found.last { nextFree = last + 1 }
    if freeExact || freeHinted { freeClusters = max(0, freeClusters - found.count) }
    return found
  }
  /// Marks clusters free in the cached table.
  func release(_ clusters: [Int]) throws {
    for cluster in clusters { try fatSet(cluster, 0) }
    if freeExact || freeHinted {
      freeClusters = min(layout.clusters, freeClusters + clusters.count)
    }
  }
  /// The free clusters of the volume: kept current once known, counted from
  /// the table the first time it is asked on a volume without a usable hint.
  func freeCount() throws -> Int {
    if freeExact || freeHinted { return freeClusters }
    var free = 0
    if kind == .fat12 {
      for cluster in 2..<(layout.clusters + 2) where try fatRaw(cluster) == 0 { free += 1 }
    } else {
      try flushFat()
      let width = kind == .fat16 ? 2 : 4
      let base = layout.fatOffset + UInt64(layout.activeFat * layout.fatBytes)
      var cluster = 2
      while cluster < layout.clusters + 2 {
        let count = min(layout.clusters + 2 - cluster, (1 << 20) / width)
        let bytes = try readMedia(base + UInt64(cluster * width), count * width)
        for index in 0..<count {
          let at = index * width
          var zero = bytes[at] == 0 && bytes[at + 1] == 0
          if width == 4 { zero = zero && bytes[at + 2] == 0 && bytes[at + 3] & 0x0f == 0 }
          if zero { free += 1 }
        }
        cluster += count
      }
    }
    freeClusters = free
    freeExact = true
    return free
  }

  /// The clusters of the chain that starts at `first`, in order. A chain
  /// that leaves the volume, reaches a free or bad cluster or does not end
  /// is damage and fails the request that needed it.
  func walk(_ first: Int) throws -> [Int] {
    var out: [Int] = []
    var cluster = first
    while true {
      guard cluster >= 2, cluster < layout.clusters + 2, out.count < layout.clusters else {
        throw FatFailure(.io)
      }
      out.append(cluster)
      let next = try fatGet(cluster)
      if next == Self.eoc { return out }
      cluster = next
    }
  }

  // MARK: In-use mark

  /// Before the first write of a change: the volume says it is in use.
  func beginChange() throws {
    guard !marked else { return }
    switch kind {
    case .fat12: break
    case .fat16: try fatSetRaw(1, try fatRaw(1) & ~0x8000)
    case .fat32: try fatSetRaw(1, try fatRaw(1) & ~0x0800_0000)
    }
    try flushFat()
    try flushMedia()
    marked = true
  }

  /// Everything changed so far is on stable media, and the volume says it
  /// is not in use.
  public func sync() throws {
    guard !readOnly else { return }
    if !staleTimes.isEmpty {
      try beginChange()
      let stamp = clock()
      for id in staleTimes {
        guard let node = nodes[id] else { continue }
        try storeEntry(node, stamp: stamp)
      }
      staleTimes.removeAll()
    }
    guard marked else {
      try flushMedia()
      return
    }
    try flushFat()
    if let info = layout.infoOffset {
      var sector = try readMedia(info, 512)
      if fatWord(sector, 0, 4) == 0x4161_5252, fatWord(sector, 484, 4) == 0x6141_7272 {
        fatPut(&sector, 488, 4, freeExact || freeHinted ? freeClusters : 0xffff_ffff)
        fatPut(&sector, 492, 4, nextFree < layout.clusters + 2 ? nextFree : 2)
        try writeMedia(info, sector)
      }
    }
    try flushMedia()
    switch kind {
    case .fat12: break
    case .fat16: try fatSetRaw(1, try fatRaw(1) | 0x8000)
    case .fat32: try fatSetRaw(1, try fatRaw(1) | 0x0800_0000)
    }
    try flushFat()
    try flushMedia()
    marked = false
  }

  // MARK: Directories

  private func position(_ directory: FatDirectory, _ byte: Int) -> UInt64 {
    if directory.clusters.isEmpty { return layout.rootOffset + UInt64(byte) }
    return layout.offset(ofCluster: directory.clusters[byte / layout.clusterBytes])
      + UInt64(byte % layout.clusterBytes)
  }

  /// Reads runs of adjacent clusters with one read each.
  private func readClusters(_ clusters: ArraySlice<Int>) throws -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(clusters.count * layout.clusterBytes)
    var index = clusters.startIndex
    while index < clusters.endIndex {
      var run = 1
      while index + run < clusters.endIndex, clusters[index + run] == clusters[index] + run,
        run * layout.clusterBytes < 1 << 20
      { run += 1 }
      out += try readMedia(layout.offset(ofCluster: clusters[index]), run * layout.clusterBytes)
      index += run
    }
    return out
  }

  /// The directory of the node `id`, read from the medium the first time.
  /// Callers then use `dirs[id]!` in place: a copy held across a change
  /// would make the change copy the whole directory.
  func load(_ id: UInt64) throws {
    tick += 1
    if dirs[id] != nil {
      dirs[id]!.stamp = tick
      return
    }
    guard let node = nodes[id] else { throw FatFailure(.notFound) }
    guard node.isDirectory else { throw FatFailure(.notDirectory) }
    var clusters: [Int] = []
    let bytes: [UInt8]
    if id == root && kind != .fat32 {
      bytes = try readMedia(layout.rootOffset, layout.rootSlots * 32)
    } else {
      clusters = try walk(node.first)
      guard clusters.count * layout.clusterBytes <= Self.maxDirectorySlots * 32 else {
        throw FatFailure(.io)
      }
      bytes = try readClusters(clusters[...])
    }
    let slots = bytes.count / 32
    var found = FatDirectory(
      clusters: clusters, used: [Bool](repeating: false, count: slots), end: slots,
      tailClean: true, entries: [:], order: [], keys: [:], shorts: [], hidden: 0, stamp: tick)
    var long: [UInt16] = [], expect = 0, sum: UInt8 = 0, parts = 0
    for slot in 0..<slots {
      let p = slot * 32
      if bytes[p] == 0 {
        found.end = slot
        for index in p..<bytes.count where bytes[index] != 0 {
          found.tailClean = false
          break
        }
        break
      }
      if bytes[p] == 0xe5 {
        expect = 0
        continue
      }
      found.used[slot] = true
      let attr = bytes[p + 11]
      if attr & 0x3f == 0x0f {
        let order = Int(bytes[p] & 0x3f)
        if bytes[p] & 0x40 != 0, (1...20).contains(order) {
          parts = order
          expect = order
          sum = bytes[p + 13]
          long = [UInt16](repeating: 0xffff, count: order * 13)
        } else if expect == 0 || order != expect || bytes[p + 13] != sum {
          expect = 0
          continue
        }
        for (offset, at) in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].enumerated() {
          long[(order - 1) * 13 + offset] = UInt16(bytes[p + at]) | UInt16(bytes[p + at + 1]) << 8
        }
        expect = order - 1
        if expect == 0 { expect = -1 }
        continue
      }
      // A short entry: the long name before it is its own only when every
      // part came, in order, with this entry's checksum.
      let complete = expect == -1 && sum == fatShortSum(bytes[p..<(p + 11)])
      expect = 0
      if attr & 0x08 != 0 { continue }
      if bytes[p] == 0x2e {
        let rest = bytes[(p + 1)..<(p + 11)]
        if rest.allSatisfy({ $0 == 0x20 }) || (bytes[p + 1] == 0x2e
          && rest.dropFirst().allSatisfy({ $0 == 0x20 }))
        { continue }
      }
      var units: [UInt16]?
      let alias = fatShortUnits(bytes[p..<(p + 13)])
      if complete {
        var count = long.count
        if let end = long.firstIndex(of: 0) { count = end }
        units = Array(long[..<count])
      } else {
        units = alias
      }
      let first = fatWord(bytes, p + 26, 2) | (kind == .fat32 ? fatWord(bytes, p + 20, 2) << 16 : 0)
      guard let units, let name = fatDisplay(units), found.keys[fatKey(units)] == nil,
        attr & 0x10 == 0 || first != 0
      else {
        found.hidden += 1
        continue
      }
      let key = fatKey(units), aliasKey = alias.map(fatKey) ?? key
      found.keys[key] = slot
      if found.keys[aliasKey] == nil { found.keys[aliasKey] = slot }
      found.shorts.insert(Array(bytes[p..<(p + 11)]))
      found.order.append(Int32(slot))
      found.entries[slot] =
        FatDirEntry(
          slot: slot, longSlots: complete ? parts : 0, short: Array(bytes[p..<(p + 11)]),
          name: name, key: key, aliasKey: aliasKey, attr: attr, first: first,
          size: attr & 0x10 != 0 ? 0 : fatWord(bytes, p + 28, 4))
    }
    dirs[id] = found
    cachedSlots += slots
  }

  /// Forgets the directories and chains used longest ago once the caches
  /// hold more than their budget. Called between requests only.
  public func trim() {
    while cachedSlots > Self.cachedEntries, dirs.count > 1,
      let oldest = dirs.min(by: { $0.value.stamp < $1.value.stamp })
    {
      drop(oldest.key)
    }
    var held = chains.values.reduce(0) { $0 + $1.clusters.count }
    while (held > Self.cachedChainClusters || chains.count > 64) && chains.count > 1,
      let oldest = chains.min(by: { $0.value.stamp < $1.value.stamp })
    {
      held -= oldest.value.clusters.count
      chains[oldest.key] = nil
    }
  }

  /// Changes `count` slots from `slot` on: the sectors that hold them are
  /// read, edited and written one sector at a time, the last sector first
  /// when `lastFirst` is set and last otherwise.
  private func patch(
    _ directory: FatDirectory, slot: Int, count: Int, lastFirst: Bool,
    _ edit: (inout [UInt8]) -> Void
  ) throws {
    let size = layout.sectorBytes
    let from = slot * 32, to = (slot + count) * 32
    let firstSector = from / size, lastSector = (to - 1) / size
    var sectors: [[UInt8]] = []
    for sector in firstSector...lastSector {
      sectors.append(try readMedia(position(directory, sector * size), size))
    }
    var joined = sectors.flatMap { $0 }
    var range = Array(joined[(from - firstSector * size)..<(to - firstSector * size)])
    edit(&range)
    joined.replaceSubrange((from - firstSector * size)..<(to - firstSector * size), with: range)
    var order = Array(firstSector...lastSector)
    if lastFirst { order = [lastSector] + order.dropLast() }
    for sector in order {
      let at = (sector - firstSector) * size
      try writeMedia(position(directory, sector * size), Array(joined[at..<(at + size)]))
    }
  }

  /// The node number of a directory entry, the same for as long as the
  /// entry exists.
  func node(in directoryID: UInt64, _ entry: FatDirEntry) throws -> UInt64 {
    let location = FatLocation(directory: directoryID, slot: entry.slot)
    if let id = located[location] { return id }
    try load(directoryID)
    let id = nextNode
    nextNode += 1
    nodes[id] = FatNodeRecord(
      parent: directoryID, slot: entry.slot, longSlots: entry.longSlots,
      entryOffset: position(dirs[directoryID]!, entry.slot * 32), name: entry.name, attr: entry.attr,
      first: entry.first, size: entry.size)
    located[location] = id
    return id
  }
  private func drop(_ id: UInt64) {
    if let directory = dirs.removeValue(forKey: id) { cachedSlots -= directory.capacity }
  }
  private func forget(_ id: UInt64) {
    guard let node = nodes[id] else { return }
    located[FatLocation(directory: node.parent, slot: node.slot)] = nil
    nodes[id] = nil
    drop(id)
    chains[id] = nil
    staleTimes.remove(id)
  }

  /// Writes a node's attributes, first cluster, size and write time into
  /// its short entry: one sector.
  func storeEntry(_ node: FatNodeRecord, stamp: FatStamp) throws {
    let size = UInt64(layout.sectorBytes)
    let base = node.entryOffset / size * size, at = Int(node.entryOffset - base)
    var sector = try readMedia(base, layout.sectorBytes)
    sector[at + 11] = node.attr
    fatPut(&sector, at + 18, 2, Int(stamp.date))
    fatPut(&sector, at + 20, 2, kind == .fat32 ? node.first >> 16 : 0)
    fatPut(&sector, at + 22, 2, Int(stamp.time))
    fatPut(&sector, at + 24, 2, Int(stamp.date))
    fatPut(&sector, at + 26, 2, node.first & 0xffff)
    fatPut(&sector, at + 28, 4, node.isDirectory ? 0 : node.size)
    try writeMedia(base, sector)
    if dirs[node.parent]?.entries[node.slot] != nil {
      dirs[node.parent]!.entries[node.slot]!.attr = node.attr
      dirs[node.parent]!.entries[node.slot]!.first = node.first
      dirs[node.parent]!.entries[node.slot]!.size = node.size
    }
  }

  private func changeable() throws {
    guard !readOnly else { throw FatFailure(.readOnly) }
  }
  private func key(_ name: [UInt8]) throws -> [UInt16] {
    guard let units = fatUnits(name), !units.isEmpty else { throw FatFailure(.notFound) }
    return fatKey(units)
  }
  private func zeros(_ at: UInt64, _ count: Int) throws {
    var done = 0
    while done < count {
      let piece = min(count - done, 1 << 20)
      try writeMedia(at + UInt64(done), [UInt8](repeating: 0, count: piece))
      done += piece
    }
  }

  /// Chooses the slots and the short name of a new entry named `name` in
  /// the directory `id`, reserving clusters for the directory when it has
  /// to grow. Nothing is written.
  private func plan(in id: UInt64, name: [UInt8]) throws -> FatInsert {
    guard let units = fatNewName(name) else { throw FatFailure(.invalid) }
    try load(id)
    guard dirs[id]!.keys[fatKey(units)] == nil else { throw FatFailure(.exists) }
    var short: [UInt8], flags: UInt8 = 0, long = false
    if let exact = fatExactShort(units), !dirs[id]!.shorts.contains(exact.short) {
      (short, flags) = exact
    } else {
      guard let alias = fatAlias(units, taken: dirs[id]!.shorts) else {
        throw FatFailure(.noSpace)
      }
      short = alias
      long = true
    }
    let count = long ? (units.count + 12) / 13 + 1 : 1
    let room = dirs[id]!.room(count)
    let chained = !dirs[id]!.clusters.isEmpty, capacity = dirs[id]!.capacity
    var grow: [Int] = []
    if room.missing > 0 {
      let perCluster = layout.clusterBytes / 32
      let more = (room.missing + perCluster - 1) / perCluster
      guard chained, capacity + more * perCluster <= Self.maxDirectorySlots
      else { throw FatFailure(.noSpace) }
      grow = try allocate(more)
      guard grow.count == more else {
        try release(grow)
        throw FatFailure(.noSpace)
      }
    }
    return FatInsert(
      slot: room.slot, count: count, short: short, flags: flags, long: long, units: units,
      name: name, grow: grow)
  }

  /// Writes a planned entry whose short entry is `template` with the
  /// planned name. The directory grows first: its new clusters are zeroed
  /// and joined to its chain before an entry is put in them.
  private func insert(_ plan: FatInsert, in id: UInt64, template: [UInt8]) throws -> FatDirEntry {
    if !plan.grow.isEmpty {
      try flushFat()
      for cluster in plan.grow { try zeros(layout.offset(ofCluster: cluster), layout.clusterBytes) }
      try fatSet(dirs[id]!.clusters.last!, plan.grow[0])
      try flushFat()
      dirs[id]!.clusters += plan.grow
      dirs[id]!.used += [Bool](
        repeating: false, count: plan.grow.count * layout.clusterBytes / 32)
      cachedSlots += plan.grow.count * layout.clusterBytes / 32
    }
    if plan.slot + plan.count > dirs[id]!.end && !dirs[id]!.tailClean {
      // Bytes after the end mark were never promised to be zero: make
      // them so before the mark moves past them.
      let end = dirs[id]!.end
      try patch(dirs[id]!, slot: end, count: dirs[id]!.capacity - end, lastFirst: false) {
        for index in $0.indices { $0[index] = 0 }
      }
      dirs[id]!.tailClean = true
    }
    let set = fatEntrySet(
      units: plan.units, short: plan.short, flags: plan.flags, long: plan.long,
      template: template)
    // The long-name sectors first: until the short entry is written they
    // name nothing.
    try patch(dirs[id]!, slot: plan.slot, count: plan.count, lastFirst: false) { $0 = set }
    let slot = plan.slot + plan.count - 1
    let short = Array(set[(set.count - 32)...])
    let key = fatKey(plan.units)
    let aliasKey = fatShortUnits(short[0..<13]).map(fatKey) ?? key
    let entry = FatDirEntry(
      slot: slot, longSlots: plan.count - 1, short: Array(short[0..<11]), name: plan.name,
      key: key, aliasKey: aliasKey, attr: short[11],
      first: fatWord(short, 26, 2) | (kind == .fat32 ? fatWord(short, 20, 2) << 16 : 0),
      size: short[11] & 0x10 != 0 ? 0 : fatWord(short, 28, 4))
    for used in plan.slot...slot { dirs[id]!.used[used] = true }
    dirs[id]!.end = max(dirs[id]!.end, slot + 1)
    while dirs[id]!.lowestFree < dirs[id]!.capacity, dirs[id]!.used[dirs[id]!.lowestFree] {
      dirs[id]!.lowestFree += 1
    }
    dirs[id]!.order.insert(Int32(slot), at: dirs[id]!.rank(ofSlot: slot))
    dirs[id]!.entries[slot] = entry
    dirs[id]!.keys[key] = slot
    if dirs[id]!.keys[aliasKey] == nil { dirs[id]!.keys[aliasKey] = slot }
    dirs[id]!.shorts.insert(entry.short)
    return entry
  }

  /// Removes an entry's slots: the short entry's sector first, after which
  /// the name is gone and what is left of its long name names nothing.
  private func erase(_ entry: FatDirEntry, in id: UInt64) throws {
    let first = entry.slot - entry.longSlots
    try patch(dirs[id]!, slot: first, count: entry.longSlots + 1, lastFirst: true) {
      for slot in 0...entry.longSlots { $0[slot * 32] = 0xe5 }
    }
    for slot in first...entry.slot { dirs[id]!.used[slot] = false }
    dirs[id]!.lowestFree = min(dirs[id]!.lowestFree, first)
    dirs[id]!.order.remove(at: dirs[id]!.rank(ofSlot: entry.slot))
    dirs[id]!.entries[entry.slot] = nil
    if dirs[id]!.keys[entry.key] == entry.slot { dirs[id]!.keys[entry.key] = nil }
    if dirs[id]!.keys[entry.aliasKey] == entry.slot { dirs[id]!.keys[entry.aliasKey] = nil }
    dirs[id]!.shorts.remove(entry.short)
  }

  private func template(attr: UInt8, first: Int, size: Int, stamp: FatStamp) -> [UInt8] {
    var entry = [UInt8](repeating: 0, count: 32)
    entry[11] = attr
    entry[13] = stamp.hundredths
    fatPut(&entry, 14, 2, Int(stamp.time))
    fatPut(&entry, 16, 2, Int(stamp.date))
    fatPut(&entry, 18, 2, Int(stamp.date))
    fatPut(&entry, 20, 2, kind == .fat32 ? first >> 16 : 0)
    fatPut(&entry, 22, 2, Int(stamp.time))
    fatPut(&entry, 24, 2, Int(stamp.date))
    fatPut(&entry, 26, 2, first & 0xffff)
    fatPut(&entry, 28, 4, size)
    return entry
  }

  // MARK: Names

  /// The entry `name` names in the directory `parent`, nil for none.
  private func held(_ parent: UInt64, _ name: [UInt8]) throws -> FatDirEntry? {
    try load(parent)
    guard let slot = dirs[parent]!.keys[try key(name)] else { return nil }
    return dirs[parent]!.entries[slot]
  }
  private func isEmpty(_ id: UInt64) throws -> Bool {
    try load(id)
    return dirs[id]!.order.isEmpty && dirs[id]!.hidden == 0
  }

  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    guard let entry = try held(parent, name) else { throw FatFailure(.notFound) }
    return try node(in: parent, entry)
  }

  /// The entry at `index` of a directory in the order of its slots, nil
  /// past the last.
  public func entry(parent: UInt64, index: UInt64) throws -> FsEntry? {
    try load(parent)
    guard index < UInt64(dirs[parent]!.order.count) else { return nil }
    let entry = dirs[parent]!.entries[Int(dirs[parent]!.order[Int(index)])]!
    return try attributes(try node(in: parent, entry))
  }

  public func attributes(_ id: UInt64) throws -> FsEntry {
    guard let node = nodes[id],
      let entry = FsEntry(
        id: id, size: node.isDirectory ? 0 : UInt64(node.size),
        type: node.isDirectory ? .directory : .file, name: node.name)
    else { throw FatFailure(.notFound) }
    return entry
  }

  /// Makes an empty file or directory named `name` in `parent`.
  public func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64 {
    try changeable()
    let plan = try self.plan(in: parent, name: name)
    var body: [Int] = []
    if directory {
      body = try allocate(1)
      guard body.count == 1 else {
        try release(plan.grow)
        throw FatFailure(.noSpace)
      }
    }
    try beginChange()
    let stamp = clock()
    if directory {
      try flushFat()
      let parentFirst = parent == root ? 0 : nodes[parent]!.first
      var cluster = [UInt8](repeating: 0, count: layout.clusterBytes)
      var dot = template(attr: 0x10, first: body[0], size: 0, stamp: stamp)
      for index in 0..<11 { dot[index] = index == 0 ? 0x2e : 0x20 }
      var dotDot = template(attr: 0x10, first: parentFirst, size: 0, stamp: stamp)
      for index in 0..<11 { dotDot[index] = index < 2 ? 0x2e : 0x20 }
      cluster.replaceSubrange(0..<32, with: dot)
      cluster.replaceSubrange(32..<64, with: dotDot)
      try writeMedia(layout.offset(ofCluster: body[0]), cluster)
    }
    let entry = try insert(
      plan, in: parent,
      template: template(
        attr: directory ? 0x10 : 0x20, first: directory ? body[0] : 0, size: 0, stamp: stamp))
    return try node(in: parent, entry)
  }

  /// Removes the file or the empty directory named `name` of `parent`.
  public func remove(parent: UInt64, name: [UInt8]) throws {
    try changeable()
    guard let entry = try held(parent, name) else { throw FatFailure(.notFound) }
    let id = try node(in: parent, entry)
    let record = nodes[id]!
    if record.isDirectory {
      guard try isEmpty(id) else { throw FatFailure(.notEmpty) }
    }
    let chain = record.first == 0 ? [] : try walk(record.first)
    try beginChange()
    try erase(entry, in: parent)
    try release(chain)
    try flushFat()
    forget(id)
  }

  /// Moves the name `name` of `parent` to `newName` of `destination` under
  /// the A.5 `mode`. Replace displaces a file that holds the new name: its
  /// entry is made to name the moved data in one sector write, so the name
  /// never stops naming something. Replace never displaces a directory and
  /// a directory moves only to an absent destination; no-replace fails when
  /// the destination exists.
  public func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8],
    mode: FsRenameMode = .replace
  ) throws {
    try changeable()
    guard fatNewName(newName) != nil else { throw FatFailure(.invalid) }
    guard let source = try held(parent, name) else { throw FatFailure(.notFound) }
    let id = try node(in: parent, source)
    var record = nodes[id]!
    var target = try held(destination, newName)
    if parent == destination, let found = target, found.slot == source.slot {
      // Even when the namespace layer normally answers the exact same-name
      // no-op without a wire request, the server operation itself must keep
      // no-replace truthful: that destination is occupied.
      if source.name == newName {
        if mode == .noReplace { throw FatFailure(.exists) }
        return
      }
      // The same entry under another spelling: it is written anew.
      target = nil
    }
    // The format cannot swap two names without a partial-change window on
    // a power cut, so an exchange is never emulated. This refusal follows
    // the exact same-entry no-op above: no host operation is needed to keep
    // one name swapped with itself.
    guard mode != .exchange else { throw FatFailure(.unsupported) }
    if let target {
      if mode == .noReplace { throw FatFailure(.exists) }
      if target.isDirectory || record.isDirectory { throw FatFailure(.unsupported) }
    }
    if record.isDirectory {
      var ancestor = destination
      while ancestor != 0 {
        guard ancestor != id else { throw FatFailure(.invalid) }
        ancestor = nodes[ancestor]?.parent ?? 0
      }
    }
    let stamp = clock()
    let size = UInt64(layout.sectorBytes)
    let oldBase = record.entryOffset / size * size
    let old = Array(
      try readMedia(oldBase, layout.sectorBytes)[Int(record.entryOffset - oldBase)...].prefix(32))
    if let target {
      guard target.isDirectory == record.isDirectory else {
        throw FatFailure(record.isDirectory ? .notDirectory : .exists)
      }
      let replaced = try node(in: destination, target)
      if target.isDirectory {
        guard try isEmpty(replaced) else { throw FatFailure(.notEmpty) }
      }
      let chain = target.first == 0 ? [] : try walk(target.first)
      try beginChange()
      var moved = nodes[replaced]!
      moved.attr = record.attr
      moved.first = record.first
      moved.size = record.size
      let kept = chains[id]
      forget(replaced)
      try storeEntry(moved, stamp: stamp)
      try erase(source, in: parent)
      try release(chain)
      try flushFat()
      forget(id)
      nodes[id] = moved
      located[FatLocation(directory: destination, slot: moved.slot)] = id
      chains[id] = kept
      record = moved
    } else {
      let plan = try self.plan(
        in: destination, name: newName, replacing: parent == destination ? source : nil)
      try beginChange()
      var short = old
      short[11] = record.attr
      fatPut(&short, 20, 2, kind == .fat32 ? record.first >> 16 : 0)
      fatPut(&short, 26, 2, record.first & 0xffff)
      fatPut(&short, 28, 4, record.isDirectory ? 0 : record.size)
      let entry = try insert(plan, in: destination, template: short)
      try erase(source, in: parent)
      dirs[destination]!.shorts.insert(entry.short)
      let kept = chains[id], inside = dirs[id], stale = staleTimes.contains(id)
      if inside != nil { cachedSlots += inside!.capacity }
      forget(id)
      record.parent = destination
      record.slot = entry.slot
      record.longSlots = entry.longSlots
      record.name = entry.name
      record.entryOffset = position(dirs[destination]!, entry.slot * 32)
      nodes[id] = record
      located[FatLocation(directory: destination, slot: entry.slot)] = id
      chains[id] = kept
      dirs[id] = inside
      if stale { staleTimes.insert(id) }
    }
    if record.isDirectory && parent != destination {
      // The moved directory's `..` names its new parent.
      let at = layout.offset(ofCluster: record.first)
      var sector = try readMedia(at, layout.sectorBytes)
      if sector[32] == 0x2e, sector[33] == 0x2e {
        let first = destination == root ? 0 : nodes[destination]!.first
        fatPut(&sector, 32 + 20, 2, kind == .fat32 ? first >> 16 : 0)
        fatPut(&sector, 32 + 26, 2, first & 0xffff)
        try writeMedia(at, sector)
      }
    }
    if target != nil || parent != destination {
      nodes[id]!.parent = destination
    }
  }

  /// `plan(in:name:)` for a rename inside one directory, where the entry
  /// being renamed may hold the new name under another spelling.
  private func plan(in id: UInt64, name: [UInt8], replacing: FatDirEntry?) throws -> FatInsert {
    guard let replacing, let units = fatUnits(name) else { return try plan(in: id, name: name) }
    let key = fatKey(units)
    guard dirs[id]!.keys[key] == replacing.slot else { return try plan(in: id, name: name) }
    // Step the old spelling out of the way of the search for the new one.
    dirs[id]!.keys[key] = nil
    dirs[id]!.shorts.remove(replacing.short)
    defer {
      dirs[id]!.keys[key] = replacing.slot
      dirs[id]!.shorts.insert(replacing.short)
    }
    return try plan(in: id, name: name)
  }

  // MARK: Data

  private func chain(_ id: UInt64, _ node: FatNodeRecord) throws -> [Int] {
    tick += 1
    if chains[id] != nil {
      chains[id]!.stamp = tick
      return chains[id]!.clusters
    }
    let clusters = node.first == 0 ? [] : try walk(node.first)
    guard clusters.count * layout.clusterBytes >= node.size else { throw FatFailure(.io) }
    chains[id] = (clusters, tick)
    return clusters
  }

  /// Runs `body` over the pieces of the byte range `[from, to)` of a chain,
  /// one piece per run of adjacent clusters.
  private func pieces(
    _ clusters: [Int], from: Int, to: Int, _ body: (UInt64, Int) throws -> Void
  ) throws {
    let size = layout.clusterBytes
    var at = from
    while at < to {
      let index = at / size, within = at % size
      var run = 1
      while index + run < clusters.count, clusters[index + run] == clusters[index] + run,
        within + (to - at) > run * size, run * size < 1 << 20
      { run += 1 }
      let count = min(run * size - within, to - at)
      try body(layout.offset(ofCluster: clusters[index]) + UInt64(within), count)
      at += count
    }
  }

  /// Up to `count` bytes of a file from `offset`; fewer only at its end.
  public func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    guard let node = nodes[id] else { throw FatFailure(.notFound) }
    guard !node.isDirectory, count >= 0, count <= 1 << 20 else { throw FatFailure(.invalid) }
    guard offset < UInt64(node.size) else { return [] }
    let clusters = try chain(id, node)
    let from = Int(offset), to = min(node.size, from + count)
    var out: [UInt8] = []
    out.reserveCapacity(to - from)
    try pieces(clusters, from: from, to: to) { out += try readMedia($0, $1) }
    return out
  }

  /// Makes a file's chain reach `end` bytes, zeroes what lies between its
  /// size and `from`, and answers the clusters added and the end that was
  /// reached: short of `end` when the volume ran out, never short of `from`.
  /// The new clusters are reserved on the medium and not yet joined to the
  /// file.
  private func extend(_ id: UInt64, _ node: FatNodeRecord, from: Int, end: Int) throws -> (
    fresh: [Int], end: Int
  ) {
    let size = layout.clusterBytes
    let have = try chain(id, node).count
    var end = end
    var fresh: [Int] = []
    let need = (end + size - 1) / size - have
    if need > 0 {
      fresh = try allocate(need)
      if fresh.count < need {
        let reach = (have + fresh.count) * size
        guard reach > from else {
          try release(fresh)
          throw FatFailure(.noSpace)
        }
        end = reach
      }
    }
    try beginChange()
    if !fresh.isEmpty {
      try flushFat()
      // Appended in place: a long file's chain is not copied per write.
      chains[id]!.clusters.append(contentsOf: fresh)
    }
    if from > node.size {
      try pieces(chains[id]!.clusters, from: node.size, to: from) { try zeros($0, $1) }
    }
    return (fresh, end)
  }

  /// Joins reserved clusters to a file and records its new size.
  private func commit(_ id: UInt64, _ node: FatNodeRecord, fresh: [Int], size: Int) throws {
    var node = node
    if let first = fresh.first {
      let count = chains[id]!.clusters.count
      if count > fresh.count {
        try fatSet(chains[id]!.clusters[count - fresh.count - 1], first)
        try flushFat()
      } else {
        node.first = first
      }
    }
    if size != node.size || node.first != nodes[id]!.first {
      node.size = size
      node.attr |= 0x20
      try storeEntry(node, stamp: clock())
      nodes[id] = node
      staleTimes.remove(id)
    } else {
      // A write inside the file changes no entry: its time is written at
      // the next sync, not once per write.
      staleTimes.insert(id)
    }
  }

  /// Writes `bytes` at `offset` of a file, `UInt64.max` for its end, and
  /// answers how many were written: fewer when the volume ran out or the
  /// file reached the format's largest size.
  public func write(_ id: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int {
    try changeable()
    guard let node = nodes[id] else { throw FatFailure(.notFound) }
    guard !node.isDirectory else { throw FatFailure(.invalid) }
    let at = offset == .max ? UInt64(node.size) : offset
    if bytes.isEmpty { return 0 }
    guard at < UInt64(Self.maxFileBytes) else { throw FatFailure(.noSpace) }
    let from = Int(at)
    // Form the capped end in u64. The format ceiling is small enough for
    // Int, but the caller's byte count need not be small enough for
    // `from + bytes.count` never to overflow before the cap is applied.
    let end = at + min(UInt64(bytes.count), UInt64(Self.maxFileBytes) - at)
    let grown = try extend(id, node, from: from, end: Int(end))
    var done = 0
    try pieces(chains[id]!.clusters, from: from, to: grown.end) { position, count in
      try writeMedia(position, Array(bytes[done..<(done + count)]))
      done += count
    }
    try commit(id, node, fresh: grown.fresh, size: max(node.size, grown.end))
    return grown.end - from
  }

  /// Sets a file's length. A longer file reads zeros where it grew; the
  /// clusters of a shorter one are released after the entry and the chain
  /// stopped naming them.
  public func resize(_ id: UInt64, to size: UInt64) throws {
    try changeable()
    guard var node = nodes[id] else { throw FatFailure(.notFound) }
    guard !node.isDirectory else { throw FatFailure(.invalid) }
    guard size <= UInt64(Self.maxFileBytes) else { throw FatFailure(.noSpace) }
    let length = Int(size)
    if length == node.size { return }
    if length > node.size {
      // All or nothing: `extend` reaches `from` or changes nothing.
      let grown = try extend(id, node, from: length, end: length)
      try commit(id, node, fresh: grown.fresh, size: length)
      return
    }
    let clusters = try chain(id, node)
    let keep = (length + layout.clusterBytes - 1) / layout.clusterBytes
    try beginChange()
    node.size = length
    node.attr |= 0x20
    if keep == 0 { node.first = 0 }
    try storeEntry(node, stamp: clock())
    nodes[id] = node
    staleTimes.remove(id)
    if keep < clusters.count {
      if keep > 0 {
        try fatSet(clusters[keep - 1], Self.eoc)
        try flushFat()
      }
      try release(Array(clusters[keep...]))
      try flushFat()
      chains[id] = (Array(clusters[..<keep]), tick)
    }
  }

  /// The volume's size in clusters, its free clusters and the nodes named
  /// so far.
  public func statistics() throws -> FsVolumeStatistics {
    let free = try freeCount()
    guard
      let found = FsVolumeStatistics(
        blockBytes: UInt64(layout.clusterBytes), totalBlocks: UInt64(layout.clusters),
        freeBlocks: UInt64(free), availableBlocks: readOnly ? 0 : UInt64(free),
        totalNodes: UInt64(nodes.count), freeNodes: 0,
        flags: readOnly ? FsVolumeStatistics.readOnly : 0, maxNameBytes: 255)
    else { throw FatFailure(.io) }
    return found
  }
}
