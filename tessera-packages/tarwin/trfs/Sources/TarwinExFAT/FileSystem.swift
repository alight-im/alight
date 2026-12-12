import TarwinFsWire
import TarwinReadOnlyFS

struct ExDirEntry {
  /// The slot of the set's first entry and the entries of the set.
  var slot: Int, count: Int
  var name: [UInt8]
  var key: [UInt16]
  var attr: Int, flags: UInt8
  var first: Int, size: Int, valid: Int
  var isDirectory: Bool { attr & 0x10 != 0 }
}

/// What one directory holds, read once and kept while the cache has room.
struct ExDirectory {
  var runs: ExRuns
  var used: [Bool]
  /// The first slot after which nothing was ever written.
  var end: Int
  /// Every byte from `end` on is zero.
  var tailClean = true
  /// The sets that can be named, by the slot of their first entry, and
  /// those slots in order: a listing's positions.
  var entries: [Int: ExDirEntry] = [:]
  var order: [Int32] = []
  var keys: [[UInt16]: Int] = [:]
  /// Sets that exist and cannot be named on the wire, or are damaged.
  var hidden = 0
  var stamp: UInt64
  /// No set can begin below this slot.
  var lowestFree = 0
  var capacity: Int { used.count }

  func rank(ofSlot slot: Int) -> Int {
    var low = 0, high = order.count
    while low < high {
      let middle = (low + high) / 2
      if Int(order[middle]) < slot { low = middle + 1 } else { high = middle }
    }
    return low
  }
  /// The first run of `count` free slots whose first two share a sector,
  /// or the slot where such a run begins at the end and how many slots
  /// are missing.
  func room(_ count: Int, perSector: Int) -> (slot: Int, missing: Int) {
    var slot = lowestFree
    while slot < capacity {
      if used[slot] || slot % perSector == perSector - 1 {
        slot += 1
        continue
      }
      var run = 0
      while slot + run < capacity, !used[slot + run], run < count { run += 1 }
      if run == count { return (slot, 0) }
      if slot + run == capacity { return (slot, count - run) }
      slot += run + 1
    }
    return (capacity, count)
  }
  mutating func settle(perSector: Int) {
    while lowestFree < capacity, used[lowestFree] || lowestFree % perSector == perSector - 1 {
      lowestFree += 1
    }
  }
}

/// A piece of the medium, in bytes.
struct ExPiece {
  var at: UInt64, count: Int
}

struct ExNode {
  var parent: UInt64
  var slot: Int, count: Int
  /// Where the node's entry set is on the medium.
  var pieces: [ExPiece]
  var name: [UInt8]
  var attr: Int, flags: UInt8
  var first: Int, size: Int, valid: Int
  var isDirectory: Bool { attr & 0x10 != 0 }
  /// The stream has no table chain: its clusters are adjacent.
  var contiguous: Bool { flags & 2 != 0 }
}
struct ExLocation: Hashable {
  let directory: UInt64, slot: Int
}
struct ExBlock {
  var bytes: [UInt8]
  var dirty = false
  var stamp: UInt64 = 0
}
/// A bounded cache of the blocks of the allocation table or the bitmap.
struct ExTable {
  var blocks: [Int: ExBlock] = [:]
  var dirty: [Int] = []
  mutating func hit(_ index: Int, _ tick: UInt64) -> Bool {
    guard blocks[index] != nil else { return false }
    blocks[index]!.stamp = tick
    return true
  }
  mutating func admit(_ index: Int, _ bytes: [UInt8], _ tick: UInt64, limit: Int) {
    if blocks.count >= limit {
      var oldest: Int?, stamp = UInt64.max
      for (key, value) in blocks where !value.dirty && value.stamp < stamp {
        oldest = key
        stamp = value.stamp
      }
      if let oldest { blocks[oldest] = nil }
    }
    blocks[index] = ExBlock(bytes: bytes, stamp: tick)
  }
  mutating func touch(_ index: Int) {
    if !blocks[index]!.dirty {
      blocks[index]!.dirty = true
      dirty.append(index)
    }
  }
}
struct ExInsert {
  var slot: Int, count: Int, units: [UInt16], key: [UInt16], name: [UInt8]
  var grow: [ExRun]
}

/// An exFAT volume that can be changed (Tarwin section 20.5: exFAT for
/// removable media). Nothing is read ahead of need: mounting reads the boot
/// region, the up-case table and the start of the root directory; a
/// directory is read when it is first named, a file's clusters when the
/// file is first used, the bitmap and the allocation table through bounded
/// caches of their blocks. A file the format stores without a table chain
/// is one run of clusters whatever its length.
///
/// The format has no journal. Every change is written in an order that a
/// removal of the medium at any write leaves a tree whose every entry set
/// names clusters that are its own: clusters are marked in the bitmap
/// before anything names them and cleared after nothing does, a stream
/// gets its table chain before its entry says it has one, and a set's
/// size, first cluster and checksum change in one write inside one sector.
/// The worst a cut leaves is marked clusters no file owns; the exception
/// is a rename to a new name, where the new set is written before the old
/// one is removed and a cut between the two leaves both. While changes
/// are outstanding the volume carries the format's dirty flag; `sync`
/// clears it, and a volume found with the flag is mounted read-only.
public final class ExFatFileSystem<M: MutableVolumeMedia> {
  public static var maxNameBytes: UInt32 { 255 }
  public let root: UInt64 = 1
  /// Changes are refused: the mount asked for it, or the volume was found
  /// in use or marked as failing.
  public private(set) var readOnly: Bool
  /// A write to the medium failed part-way through a change. What the
  /// medium holds is no longer known, so every later request fails.
  public private(set) var broken = false
  /// The current request has written to the medium.
  public var wrote = false
  var media: M
  var layout: ExLayout
  let clock: () -> ExFatStamp
  private(set) var upper: [UInt16]

  // The allocation table and the bitmap.
  var fat = ExTable(), map = ExTable()
  var tick: UInt64 = 0
  let mapBlockBytes: Int, mapBytes: Int
  var mapRuns = ExRuns()
  /// The bit after the last one allocated.
  var nextFree = 0
  var freeClusters = 0, freeKnown = false
  var marked = false

  // Nodes, directories and chains.
  var nodes: [UInt64: ExNode] = [:]
  var located: [ExLocation: UInt64] = [:]
  var nextNode: UInt64 = 2
  var dirs: [UInt64: ExDirectory] = [:]
  var chains: [UInt64: (runs: ExRuns, stamp: UInt64)] = [:]
  var staleTimes: Set<UInt64> = []
  var cachedSlots = 0

  static var eoc: Int { 0xffff_ffff }
  static var maxDirectoryBytes: Int { 256 << 20 }
  static var cachedBlocks: Int { 256 }
  static var cachedEntries: Int { 262_144 }
  static var cachedRuns: Int { 1_048_576 }
  var maxFileBytes: Int { layout.clusters * layout.clusterBytes }
  var perSector: Int { layout.sectorBytes / 32 }

  /// Mounts the volume `media` holds. `clock` gives the time entries are
  /// stamped with; the format's first instant when the server has no clock.
  public init(_ media: M, readOnly: Bool = false, clock: @escaping () -> ExFatStamp = { .epoch })
    throws
  {
    let layout = try ExLayout(media)
    self.media = media
    self.layout = layout
    self.clock = clock
    self.readOnly = readOnly || layout.boot[106] & 6 != 0
    mapBlockBytes = min(4096, layout.clusterBytes)
    mapBytes = (layout.clusters + 7) / 8
    upper = []
    nodes[1] = ExNode(
      parent: 0, slot: -1, count: 0, pieces: [], name: [], attr: 0x10, flags: 1,
      first: layout.rootCluster, size: 0, valid: 0)
    // The bitmap and the up-case table are named by the root directory.
    let rootRuns = try walk(layout.rootCluster)
    var bitmap: [UInt8]?, table: [UInt8]?, ended = false
    try pieces(rootRuns, from: 0, to: rootRuns.count * layout.clusterBytes) { at, count in
      guard !ended, bitmap == nil || table == nil else { return }
      let bytes = try readMedia(at, count)
      for p in stride(from: 0, to: count, by: 32) {
        if bytes[p] == 0 {
          ended = true
          return
        }
        if bytes[p] == 0x81, bytes[p + 1] & 1 == 0, bitmap == nil {
          bitmap = Array(bytes[p..<(p + 32)])
        } else if bytes[p] == 0x82, table == nil {
          table = Array(bytes[p..<(p + 32)])
        }
      }
    }
    guard let bitmap, let table, exGet(bitmap, 24, 8) >= mapBytes,
      (1...131072).contains(exGet(table, 24, 8))
    else { throw FsFailure(.invalid) }
    mapRuns = try walk(exGet(bitmap, 20, 4))
    guard mapRuns.count * layout.clusterBytes >= mapBytes else { throw FsFailure(.invalid) }
    let tableRuns = try walk(exGet(table, 20, 4))
    let length = exGet(table, 24, 8)
    guard tableRuns.count * layout.clusterBytes >= length else { throw FsFailure(.invalid) }
    var packed: [UInt8] = []
    try pieces(tableRuns, from: 0, to: length) { packed += try readMedia($0, $1) }
    do {
      upper = try caseMapping(packed, checksum: le(table, 4, 4))
    } catch {
      throw FsFailure(.invalid)
    }
  }

  // MARK: Medium

  func readMedia(_ at: UInt64, _ count: Int) throws -> [UInt8] {
    guard count >= 0, at <= media.byteCount, UInt64(count) <= media.byteCount - at,
      let bytes = media.read(at: at, count: count), bytes.count == count
    else { throw FsFailure(.io) }
    return bytes
  }
  func writeMedia(_ at: UInt64, _ bytes: [UInt8]) throws {
    guard at <= media.byteCount, UInt64(bytes.count) <= media.byteCount - at else {
      throw FsFailure(.io)
    }
    wrote = true
    guard media.write(at: at, bytes: bytes) else {
      broken = true
      throw FsFailure(.io)
    }
  }
  /// Stops serving: the medium holds part of a change.
  public func fail() { broken = true }
  func flushMedia() throws {
    guard media.flush() else {
      broken = true
      throw FsFailure(.io)
    }
  }
  private func zeros(_ at: UInt64, _ count: Int) throws {
    var done = 0
    while done < count {
      let piece = min(count - done, 1 << 20)
      try writeMedia(at + UInt64(done), [UInt8](repeating: 0, count: piece))
      done += piece
    }
  }

  /// Runs `body` over the pieces of the byte range `[from, to)` of a
  /// stream, one piece per run of adjacent clusters and at most 1 MiB.
  private func pieces(
    _ runs: ExRuns, from: Int, to: Int, _ body: (UInt64, Int) throws -> Void
  ) throws {
    let size = layout.clusterBytes
    var at = from
    while at < to {
      guard let found = runs.locate(at / size) else { throw FsFailure(.io) }
      let within = at % size
      let count = min(found.left * size - within, to - at, 1 << 20)
      try body(layout.offset(ofCluster: found.cluster) + UInt64(within), count)
      at += count
    }
  }

  // MARK: Allocation table

  private func fatBlock(_ index: Int) throws {
    tick += 1
    if fat.hit(index, tick) { return }
    let start = index * 4096
    let bytes = try readMedia(
      layout.fatOffset + UInt64(start), min(4096, layout.fatBytes - start))
    fat.admit(index, bytes, tick, limit: Self.cachedBlocks)
  }
  func fatGet(_ cluster: Int) throws -> Int {
    try fatBlock(cluster / 1024)
    return exGet(fat.blocks[cluster / 1024]!.bytes, cluster % 1024 * 4, 4)
  }
  func fatSet(_ cluster: Int, _ next: Int) throws {
    try fatBlock(cluster / 1024)
    exPut(&fat.blocks[cluster / 1024]!.bytes, cluster % 1024 * 4, 4, next)
    fat.touch(cluster / 1024)
  }
  func flushFat() throws {
    for index in fat.dirty.sorted() {
      try writeMedia(layout.fatOffset + UInt64(index * 4096), fat.blocks[index]!.bytes)
      fat.blocks[index]!.dirty = false
    }
    fat.dirty.removeAll(keepingCapacity: true)
  }
  /// The clusters of the table chain that starts at `first`. A chain that
  /// leaves the volume, reaches a free or bad cluster or does not end is
  /// damage and fails the request that needed it.
  func walk(_ first: Int) throws -> ExRuns {
    var out = ExRuns()
    var cluster = first
    while true {
      guard cluster >= 2, cluster < layout.clusters + 2, out.count < layout.clusters else {
        throw FsFailure(.io)
      }
      out.append(ExRun(start: cluster, count: 1))
      let next = try fatGet(cluster)
      if next == Self.eoc { return out }
      cluster = next
    }
  }
  /// Gives the clusters of `runs` from index `from` on a chain: each names
  /// the next and the last ends it.
  private func chainTable(_ runs: ExRuns, from: Int) throws {
    var index = from
    while index < runs.count {
      let found = runs.locate(index)!
      for offset in 0..<found.left {
        let last = index + offset + 1 == runs.count
        let next = offset + 1 < found.left ? found.cluster + offset + 1
          : last ? Self.eoc : runs.locate(index + found.left)!.cluster
        try fatSet(found.cluster + offset, next)
      }
      index += found.left
    }
  }

  // MARK: Bitmap

  private func mapBlock(_ index: Int) throws {
    tick += 1
    if map.hit(index, tick) { return }
    let start = index * mapBlockBytes
    guard let found = mapRuns.locate(start / layout.clusterBytes) else { throw FsFailure(.io) }
    let at = layout.offset(ofCluster: found.cluster) + UInt64(start % layout.clusterBytes)
    map.admit(
      index, try readMedia(at, min(mapBlockBytes, mapBytes - start)), tick,
      limit: Self.cachedBlocks)
  }
  func flushMap() throws {
    for index in map.dirty.sorted() {
      let start = index * mapBlockBytes
      let found = mapRuns.locate(start / layout.clusterBytes)!
      try writeMedia(
        layout.offset(ofCluster: found.cluster) + UInt64(start % layout.clusterBytes),
        map.blocks[index]!.bytes)
      map.blocks[index]!.dirty = false
    }
    map.dirty.removeAll(keepingCapacity: true)
  }

  /// Up to `want` free clusters, marked in the cached bitmap only, taken
  /// from the cluster after `after` on when one is given so that a stream
  /// stays in one run where the volume allows. Fewer when the volume has
  /// no more.
  func allocate(_ want: Int, after: Int?) throws -> [ExRun] {
    var found: [ExRun] = []
    var got = 0
    if want <= 0 || (freeKnown && freeClusters == 0) { return found }
    let limit = layout.clusters
    var start = nextFree < limit ? nextFree : 0
    if let after, after - 1 < limit { start = after - 1 }
    let bits = mapBlockBytes * 8
    for range in [start..<limit, 0..<start] {
      var bit = range.lowerBound
      while bit < range.upperBound, got < want {
        let index = bit / bits
        try mapBlock(index)
        let base = index * bits
        let stop = min(range.upperBound, base + bits)
        var changed = false
        map.blocks[index]!.bytes.withUnsafeMutableBufferPointer { bytes in
          while bit < stop, got < want {
            let byte = (bit - base) / 8
            if bit % 8 == 0, bytes[byte] == 0xff {
              bit += 8
              continue
            }
            if bytes[byte] & (1 << UInt8(bit % 8)) == 0 {
              bytes[byte] |= 1 << UInt8(bit % 8)
              changed = true
              if let last = found.last, last.start + last.count == bit + 2 {
                found[found.count - 1].count += 1
              } else {
                found.append(ExRun(start: bit + 2, count: 1))
              }
              got += 1
            }
            bit += 1
          }
        }
        if changed { map.touch(index) }
      }
    }
    if got < want {
      // The whole bitmap was read: what was found is everything free.
      freeKnown = true
      freeClusters = got
    }
    if after == nil, let last = found.last { nextFree = last.start + last.count - 2 }
    if freeKnown { freeClusters = max(0, freeClusters - got) }
    return found
  }
  /// Marks clusters free in the cached bitmap.
  func release(_ runs: [ExRun]) throws {
    let bits = mapBlockBytes * 8
    for run in runs {
      var bit = run.start - 2
      let end = bit + run.count
      while bit < end {
        let index = bit / bits
        try mapBlock(index)
        let base = index * bits
        let stop = min(end, base + bits)
        map.blocks[index]!.bytes.withUnsafeMutableBufferPointer { bytes in
          while bit < stop {
            if bit % 8 == 0, stop - bit >= 8 {
              bytes[(bit - base) / 8] = 0
              bit += 8
            } else {
              bytes[(bit - base) / 8] &= ~(1 << UInt8(bit % 8))
              bit += 1
            }
          }
        }
        map.touch(index)
      }
      if freeKnown { freeClusters = min(layout.clusters, freeClusters + run.count) }
    }
  }
  /// The free clusters of the volume: kept current once known, counted
  /// from the bitmap the first time it is asked.
  func freeCount() throws -> Int {
    if freeKnown { return freeClusters }
    var used = 0
    for index in 0..<((mapBytes + mapBlockBytes - 1) / mapBlockBytes) {
      try mapBlock(index)
      let base = index * mapBlockBytes * 8
      for (offset, byte) in map.blocks[index]!.bytes.enumerated() {
        let left = layout.clusters - base - offset * 8
        used += (left >= 8 ? byte : byte & UInt8((1 << left) - 1)).nonzeroBitCount
      }
    }
    freeClusters = layout.clusters - used
    freeKnown = true
    return freeClusters
  }

  // MARK: Dirty flag

  /// Before the first write of a change: the volume says it is in use.
  func beginChange() throws {
    guard !marked else { return }
    layout.boot[106] |= 2
    try writeMedia(0, layout.boot)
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
    try flushMap()
    try flushFat()
    try flushMedia()
    layout.boot[106] &= ~2
    if freeKnown {
      layout.boot[112] = UInt8((layout.clusters - freeClusters) * 100 / layout.clusters)
    }
    try writeMedia(0, layout.boot)
    try flushMedia()
    marked = false
  }

  // MARK: Streams

  /// The clusters of a node's stream.
  private func streamRuns(_ node: ExNode) throws -> ExRuns {
    if node.first == 0 { return ExRuns() }
    let size = layout.clusterBytes
    var runs = ExRuns()
    if node.contiguous {
      let count = (node.size + size - 1) / size
      guard node.first >= 2, count <= layout.clusters + 2 - node.first else {
        throw FsFailure(.io)
      }
      runs.append(ExRun(start: node.first, count: count))
    } else {
      runs = try walk(node.first)
      guard runs.count * size >= node.size else { throw FsFailure(.io) }
    }
    return runs
  }
  private func chain(_ id: UInt64, _ node: ExNode) throws -> ExRuns {
    tick += 1
    if chains[id] != nil {
      chains[id]!.stamp = tick
      return chains[id]!.runs
    }
    let runs = try streamRuns(node)
    chains[id] = (runs, tick)
    return runs
  }

  /// Joins clusters marked in the cached bitmap to a stream. The bitmap is
  /// written first. A stream without a table chain keeps none when the new
  /// clusters follow its last; otherwise every cluster of the stream gets
  /// its table entry before `flags` says the stream has a chain, and the
  /// caller writes `flags` with the stream's entry.
  private func join(_ runs: inout ExRuns, flags: inout UInt8, _ fresh: [ExRun]) throws {
    try flushMap()
    let had = runs.count
    let last = runs.last
    for run in fresh { runs.append(run) }
    if flags & 2 != 0 || had == 0 {
      if runs.runs == 1 {
        flags = 3
        return
      }
      try chainTable(runs, from: 0)
      try flushFat()
      flags = 1
      return
    }
    // The new clusters among themselves, then the old end names the first.
    try chainTable(runs, from: had)
    try flushFat()
    try fatSet(last!, fresh[0].start)
    try flushFat()
  }

  // MARK: Entry sets

  /// Where `count` slots from `slot` on are on the medium.
  private func setPieces(_ runs: ExRuns, slot: Int, count: Int) throws -> [ExPiece] {
    var out: [ExPiece] = []
    try pieces(runs, from: slot * 32, to: (slot + count) * 32) {
      out.append(ExPiece(at: $0, count: $1))
    }
    return out
  }
  private func readSet(_ pieces: [ExPiece]) throws -> [UInt8] {
    var out: [UInt8] = []
    for piece in pieces { out += try readMedia(piece.at, piece.count) }
    return out
  }
  /// Writes the bytes `range` of a set, one write per sector the range
  /// touches: in order, or the sector of the first entry last.
  private func writeSet(
    _ pieces: [ExPiece], _ set: [UInt8], _ range: Range<Int>, firstLast: Bool
  ) throws {
    var segments: [(at: UInt64, low: Int, high: Int)] = []
    var offset = 0
    let sector = UInt64(layout.sectorBytes)
    for piece in pieces {
      var done = 0
      while done < piece.count {
        let at = piece.at + UInt64(done)
        let count = min(piece.count - done, Int(sector - at % sector))
        let low = max(offset + done, range.lowerBound)
        let high = min(offset + done + count, range.upperBound)
        if low < high { segments.append((at + UInt64(low - offset - done), low, high)) }
        done += count
      }
      offset += piece.count
    }
    for segment in firstLast ? segments.reversed() : segments {
      try writeMedia(segment.at, Array(set[segment.low..<segment.high]))
    }
  }

  /// Writes a node's attributes, flags, first cluster and lengths into its
  /// set, with the write time when `stamp` is given: one write where the
  /// set's first two entries share a sector, as every set written here
  /// does.
  func storeEntry(_ node: ExNode, stamp: ExFatStamp?) throws {
    var set = try readSet(node.pieces)
    guard set.count >= 64 else { throw FsFailure(.io) }
    exPut(&set, 4, 2, node.attr)
    if let stamp {
      exPut(&set, 12, 4, Int(stamp.time))
      exPut(&set, 16, 4, Int(stamp.time))
      set[21] = stamp.centiseconds
      set[23] = stamp.utcOffset
      set[24] = stamp.utcOffset
    }
    set[33] = node.flags
    exPut(&set, 32 + 8, 8, node.valid)
    exPut(&set, 32 + 20, 4, node.first)
    exPut(&set, 32 + 24, 8, node.size)
    exPut(&set, 2, 2, exSetChecksum(set))
    try writeSet(node.pieces, set, 0..<64, firstLast: false)
    if dirs[node.parent]?.entries[node.slot] != nil {
      dirs[node.parent]!.entries[node.slot]!.attr = node.attr
      dirs[node.parent]!.entries[node.slot]!.flags = node.flags
      dirs[node.parent]!.entries[node.slot]!.first = node.first
      dirs[node.parent]!.entries[node.slot]!.size = node.size
      dirs[node.parent]!.entries[node.slot]!.valid = node.valid
    }
  }

  /// What a complete set says, nil for one that is damaged or cannot be
  /// named on the wire.
  private func parse(_ set: [UInt8], slot: Int) -> ExDirEntry? {
    let length = Int(set[32 + 3]), names = (length + 14) / 15
    let flags = set[33]
    let valid = le(set, 32 + 8, 8), size = le(set, 32 + 24, 8)
    let first = exGet(set, 32 + 20, 4), attr = exGet(set, 4, 2)
    guard set[32] == 0xc0, exGet(set, 2, 2) == exSetChecksum(set), length > 0,
      set.count / 32 >= 2 + names, flags & ~3 == 0, flags & 1 != 0, valid <= size,
      size <= UInt64(maxFileBytes), first == 0 || (first >= 2 && first < layout.clusters + 2),
      first != 0 || (size == 0 && flags == 1)
    else { return nil }
    var units: [UInt16] = []
    for part in 0..<names {
      let p = (2 + part) * 32
      guard set[p] == 0xc1 else { return nil }
      for index in 0..<15 where units.count < length {
        units.append(UInt16(exGet(set, p + 2 + 2 * index, 2)))
      }
    }
    guard let name = exDisplay(units) else { return nil }
    if attr & 0x10 != 0 {
      guard first != 0, size > 0, size % UInt64(layout.clusterBytes) == 0,
        size <= UInt64(Self.maxDirectoryBytes)
      else { return nil }
    }
    return ExDirEntry(
      slot: slot, count: set.count / 32, name: name, key: units.map { upper[Int($0)] },
      attr: attr, flags: flags, first: first, size: Int(size), valid: Int(valid))
  }

  // MARK: Directories

  /// The directory of the node `id`, read from the medium the first time.
  /// Callers then use `dirs[id]!` in place: a copy held across a change
  /// would make the change copy the whole directory.
  func load(_ id: UInt64) throws {
    tick += 1
    if dirs[id] != nil {
      dirs[id]!.stamp = tick
      return
    }
    guard let node = nodes[id] else { throw FsFailure(.notFound) }
    guard node.isDirectory else { throw FsFailure(.notDirectory) }
    let runs = id == root ? try walk(node.first) : try streamRuns(node)
    let total = id == root ? runs.count * layout.clusterBytes : node.size
    guard total <= Self.maxDirectoryBytes, total <= runs.count * layout.clusterBytes else {
      throw FsFailure(.io)
    }
    let slots = total / 32
    var found = ExDirectory(
      runs: runs, used: [Bool](repeating: false, count: slots), end: slots, stamp: tick)
    var set: [UInt8] = [], need = 0, setSlot = 0, ended = false, slot = 0
    func finish() {
      if let entry = parse(set, slot: setSlot), found.keys[entry.key] == nil {
        found.keys[entry.key] = setSlot
        found.order.append(Int32(setSlot))
        found.entries[setSlot] = entry
      } else {
        found.hidden += 1
      }
    }
    try pieces(runs, from: 0, to: total) { at, count in
      let bytes = try readMedia(at, count)
      var p = 0
      while p < count {
        if ended {
          if bytes[p...].contains(where: { $0 != 0 }) { found.tailClean = false }
          slot += (count - p) / 32
          return
        }
        let type = bytes[p]
        if type == 0 {
          found.end = slot
          ended = true
          continue
        }
        defer {
          p += 32
          slot += 1
        }
        if type & 0x80 == 0 {
          // A set cut short by a removed entry is damage.
          if need > 0 { found.hidden += 1 }
          need = 0
          continue
        }
        found.used[slot] = true
        if need > 0 {
          if type & 0x40 != 0 {
            set += bytes[p..<(p + 32)]
            need -= 1
            if need == 0 { finish() }
            continue
          }
          found.hidden += 1
          need = 0
        }
        if type == 0x85 {
          let secondary = Int(bytes[p + 1])
          if (2...18).contains(secondary) {
            set = Array(bytes[p..<(p + 32)])
            setSlot = slot
            need = secondary
          } else {
            found.hidden += 1
          }
        }
      }
    }
    if need > 0 { found.hidden += 1 }
    found.settle(perSector: perSector)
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
    var held = chains.values.reduce(0) { $0 + $1.runs.runs }
    while (held > Self.cachedRuns || chains.count > 64) && chains.count > 1,
      let oldest = chains.min(by: { $0.value.stamp < $1.value.stamp })
    {
      held -= oldest.value.runs.runs
      chains[oldest.key] = nil
    }
  }

  /// The node number of a directory entry, the same for as long as the
  /// entry exists.
  func node(in directoryID: UInt64, _ entry: ExDirEntry) throws -> UInt64 {
    let location = ExLocation(directory: directoryID, slot: entry.slot)
    if let id = located[location] { return id }
    try load(directoryID)
    let id = nextNode
    nextNode += 1
    nodes[id] = ExNode(
      parent: directoryID, slot: entry.slot, count: entry.count,
      pieces: try setPieces(dirs[directoryID]!.runs, slot: entry.slot, count: entry.count),
      name: entry.name, attr: entry.attr, flags: entry.flags, first: entry.first,
      size: entry.size, valid: entry.valid)
    located[location] = id
    return id
  }
  private func drop(_ id: UInt64) {
    if let directory = dirs.removeValue(forKey: id) { cachedSlots -= directory.capacity }
  }
  private func forget(_ id: UInt64) {
    guard let node = nodes[id] else { return }
    located[ExLocation(directory: node.parent, slot: node.slot)] = nil
    nodes[id] = nil
    drop(id)
    chains[id] = nil
    staleTimes.remove(id)
  }
  private func changeable() throws {
    guard !readOnly else { throw FsFailure(.readOnly) }
  }

  /// Chooses the slots of a new set named `name` in the directory `id`,
  /// marking clusters for the directory when it has to grow. Nothing is
  /// written. `replacing` is a set of the directory that may hold the name
  /// under another spelling.
  private func plan(in id: UInt64, name: [UInt8], replacing: ExDirEntry? = nil) throws -> ExInsert {
    guard let units = exNewName(name) else { throw FsFailure(.invalid) }
    try load(id)
    let key = units.map { upper[Int($0)] }
    if let slot = dirs[id]!.keys[key], slot != replacing?.slot { throw FsFailure(.exists) }
    let count = 2 + (units.count + 14) / 15
    let room = dirs[id]!.room(count, perSector: perSector)
    var grow: [ExRun] = []
    if room.missing > 0 {
      let perCluster = layout.clusterBytes / 32
      let more = (room.missing + perCluster - 1) / perCluster
      guard (dirs[id]!.capacity + more * perCluster) * 32 <= Self.maxDirectoryBytes else {
        throw FsFailure(.noSpace)
      }
      grow = try allocate(more, after: dirs[id]!.runs.last)
      guard grow.reduce(0, { $0 + $1.count }) == more else {
        try release(grow)
        throw FsFailure(.noSpace)
      }
    }
    return ExInsert(slot: room.slot, count: count, units: units, key: key, name: name, grow: grow)
  }

  /// Writes a planned set. The directory grows first: its new clusters
  /// are zeroed and joined to it, and its own entry says so, before a set
  /// is put in them. The set's first sector is written last, and slots
  /// skipped past the end mark after it: until then the set names nothing.
  private func insert(_ plan: ExInsert, in id: UInt64, set: [UInt8]) throws -> ExDirEntry {
    if !plan.grow.isEmpty {
      try flushMap()
      for run in plan.grow {
        try zeros(layout.offset(ofCluster: run.start), run.count * layout.clusterBytes)
      }
      var node = nodes[id]!
      var runs = dirs[id]!.runs
      try join(&runs, flags: &node.flags, plan.grow)
      if id != root {
        node.size = runs.count * layout.clusterBytes
        node.valid = node.size
        try storeEntry(node, stamp: nil)
      }
      nodes[id] = node
      let added = runs.count * layout.clusterBytes / 32 - dirs[id]!.capacity
      dirs[id]!.runs = runs
      dirs[id]!.used += [Bool](repeating: false, count: added)
      cachedSlots += added
    }
    let end = dirs[id]!.end
    if plan.slot + plan.count > end && !dirs[id]!.tailClean {
      // Bytes after the end mark were never promised to be zero: make
      // them so before the mark moves past them.
      try pieces(dirs[id]!.runs, from: end * 32, to: dirs[id]!.capacity * 32) { try zeros($0, $1) }
      dirs[id]!.tailClean = true
    }
    let where_ = try setPieces(dirs[id]!.runs, slot: plan.slot, count: plan.count)
    try writeSet(where_, set, 0..<set.count, firstLast: true)
    if plan.slot > end {
      var filler = [UInt8](repeating: 0, count: (plan.slot - end) * 32)
      for index in stride(from: 0, to: filler.count, by: 32) { filler[index] = 0x05 }
      let gap = try setPieces(dirs[id]!.runs, slot: end, count: plan.slot - end)
      try writeSet(gap, filler, 0..<filler.count, firstLast: true)
    }
    guard var entry = parse(set, slot: plan.slot) else { throw FsFailure(.io) }
    entry.name = plan.name
    for used in plan.slot..<(plan.slot + plan.count) { dirs[id]!.used[used] = true }
    dirs[id]!.end = max(end, plan.slot + plan.count)
    dirs[id]!.settle(perSector: perSector)
    dirs[id]!.order.insert(Int32(plan.slot), at: dirs[id]!.rank(ofSlot: plan.slot))
    dirs[id]!.entries[plan.slot] = entry
    dirs[id]!.keys[plan.key] = plan.slot
    return entry
  }

  /// Removes a set: the sector of its first entry first, after which the
  /// name is gone and what is left of the set names nothing.
  private func erase(_ entry: ExDirEntry, in id: UInt64) throws {
    let where_ = try setPieces(dirs[id]!.runs, slot: entry.slot, count: entry.count)
    var set = try readSet(where_)
    for index in stride(from: 0, to: set.count, by: 32) { set[index] &= 0x7f }
    try writeSet(where_, set, 0..<set.count, firstLast: false)
    for slot in entry.slot..<(entry.slot + entry.count) { dirs[id]!.used[slot] = false }
    // A set may begin one slot earlier now.
    dirs[id]!.lowestFree = min(dirs[id]!.lowestFree, max(0, entry.slot - 1))
    dirs[id]!.settle(perSector: perSector)
    dirs[id]!.order.remove(at: dirs[id]!.rank(ofSlot: entry.slot))
    dirs[id]!.entries[entry.slot] = nil
    if dirs[id]!.keys[entry.key] == entry.slot { dirs[id]!.keys[entry.key] = nil }
  }

  private func template(attr: Int, flags: UInt8, first: Int, size: Int, stamp: ExFatStamp)
    -> (primary: [UInt8], stream: [UInt8])
  {
    var primary = [UInt8](repeating: 0, count: 32), stream = [UInt8](repeating: 0, count: 32)
    exPut(&primary, 4, 2, attr)
    for at in [8, 12, 16] { exPut(&primary, at, 4, Int(stamp.time)) }
    primary[20] = stamp.centiseconds
    primary[21] = stamp.centiseconds
    for at in 22...24 { primary[at] = stamp.utcOffset }
    stream[1] = flags
    exPut(&stream, 8, 8, size)
    exPut(&stream, 20, 4, first)
    exPut(&stream, 24, 8, size)
    return (primary, stream)
  }

  // MARK: Names

  /// The entry `name` names in the directory `parent`, nil for none.
  private func held(_ parent: UInt64, _ name: [UInt8]) throws -> ExDirEntry? {
    try load(parent)
    guard let units = exUnits(name), !units.isEmpty else { throw FsFailure(.notFound) }
    guard let slot = dirs[parent]!.keys[units.map { upper[Int($0)] }] else { return nil }
    return dirs[parent]!.entries[slot]
  }
  private func isEmpty(_ id: UInt64) throws -> Bool {
    try load(id)
    return dirs[id]!.order.isEmpty && dirs[id]!.hidden == 0
  }

  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    guard let entry = try held(parent, name) else { throw FsFailure(.notFound) }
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
    else { throw FsFailure(.notFound) }
    return entry
  }

  /// Makes an empty file or directory named `name` in `parent`.
  public func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64 {
    try changeable()
    let plan = try self.plan(in: parent, name: name)
    var body: [ExRun] = []
    if directory {
      body = try allocate(1, after: nil)
      guard body.count == 1 else {
        try release(plan.grow)
        throw FsFailure(.noSpace)
      }
    }
    try beginChange()
    if directory {
      try flushMap()
      try zeros(layout.offset(ofCluster: body[0].start), layout.clusterBytes)
    }
    let parts = template(
      attr: directory ? 0x10 : 0x20, flags: directory ? 3 : 1,
      first: directory ? body[0].start : 0, size: directory ? layout.clusterBytes : 0,
      stamp: clock())
    let entry = try insert(
      plan, in: parent,
      set: exEntrySet(
        primary: parts.primary, stream: parts.stream, units: plan.units, key: plan.key, extra: []))
    return try node(in: parent, entry)
  }

  /// Removes the file or the empty directory named `name` of `parent`.
  public func remove(parent: UInt64, name: [UInt8]) throws {
    try changeable()
    guard let entry = try held(parent, name) else { throw FsFailure(.notFound) }
    let id = try node(in: parent, entry)
    let record = nodes[id]!
    if record.isDirectory {
      guard try isEmpty(id) else { throw FsFailure(.notEmpty) }
    }
    let runs = try streamRuns(record)
    try beginChange()
    try erase(entry, in: parent)
    try release(runs.all)
    try flushMap()
    forget(id)
  }

  /// Moves the name `name` of `parent` to `newName` of `destination` under
  /// the A.5 `mode`. Replace displaces a file that holds the new name: its
  /// set is made to name the moved data in one write, so the name never
  /// stops naming something. Replace never displaces a directory and a
  /// directory moves only to an absent destination; no-replace fails when
  /// the destination exists.
  public func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8],
    mode: FsRenameMode = .replace
  ) throws {
    try changeable()
    guard exNewName(newName) != nil else { throw FsFailure(.invalid) }
    guard let source = try held(parent, name) else { throw FsFailure(.notFound) }
    let id = try node(in: parent, source)
    var record = nodes[id]!
    var target = try held(destination, newName)
    if parent == destination, let found = target, found.slot == source.slot {
      // Even when the namespace layer normally answers the exact same-name
      // no-op without a wire request, the server operation itself must keep
      // no-replace truthful: that destination is occupied.
      if source.name == newName {
        if mode == .noReplace { throw FsFailure(.exists) }
        return
      }
      // The same set under another spelling: it is written anew.
      target = nil
    }
    // The format cannot swap two names without a partial-change window on
    // a power cut, so an exchange is never emulated. This refusal follows
    // the exact same-entry no-op above: no host operation is needed to keep
    // one name swapped with itself.
    guard mode != .exchange else { throw FsFailure(.unsupported) }
    if let target {
      if mode == .noReplace { throw FsFailure(.exists) }
      if target.isDirectory || record.isDirectory { throw FsFailure(.unsupported) }
    }
    if record.isDirectory {
      var ancestor = destination
      while ancestor != 0 {
        guard ancestor != id else { throw FsFailure(.invalid) }
        ancestor = nodes[ancestor]?.parent ?? 0
      }
    }
    let stamp = clock()
    if let target {
      guard target.isDirectory == record.isDirectory else {
        throw FsFailure(record.isDirectory ? .notDirectory : .exists)
      }
      let replaced = try node(in: destination, target)
      if target.isDirectory {
        guard try isEmpty(replaced) else { throw FsFailure(.notEmpty) }
      }
      let gone = try streamRuns(nodes[replaced]!)
      try beginChange()
      var moved = nodes[replaced]!
      moved.attr = record.attr
      moved.flags = record.flags
      moved.first = record.first
      moved.size = record.size
      moved.valid = record.valid
      let kept = chains[id], inside = dirs[id]
      if inside != nil { cachedSlots += inside!.capacity }
      forget(replaced)
      try storeEntry(moved, stamp: stamp)
      try erase(source, in: parent)
      try release(gone.all)
      try flushMap()
      forget(id)
      nodes[id] = moved
      located[ExLocation(directory: destination, slot: moved.slot)] = id
      chains[id] = kept
      dirs[id] = inside
    } else {
      let plan = try self.plan(
        in: destination, name: newName, replacing: parent == destination ? source : nil)
      try beginChange()
      let old = try readSet(record.pieces)
      guard old.count >= 64 else { throw FsFailure(.io) }
      let names = (Int(old[32 + 3]) + 14) / 15
      var stream = Array(old[32..<64])
      stream[1] = record.flags
      exPut(&stream, 8, 8, record.valid)
      exPut(&stream, 20, 4, record.first)
      exPut(&stream, 24, 8, record.size)
      var primary = Array(old[0..<32])
      exPut(&primary, 4, 2, record.attr)
      let extra = old.count > (2 + names) * 32 ? Array(old[((2 + names) * 32)...]) : []
      let entry = try insert(
        plan, in: destination,
        set: exEntrySet(
          primary: primary, stream: stream, units: plan.units, key: plan.key, extra: extra))
      // The old spelling's key was stepped over by the plan; the erase
      // must not take the new set's key with it.
      var leaving = source
      if parent == destination, leaving.key == plan.key { leaving.key = [] }
      try erase(leaving, in: parent)
      let kept = chains[id], inside = dirs[id], stale = staleTimes.contains(id)
      if inside != nil { cachedSlots += inside!.capacity }
      forget(id)
      record.parent = destination
      record.slot = entry.slot
      record.count = entry.count
      record.name = entry.name
      record.pieces = try setPieces(dirs[destination]!.runs, slot: entry.slot, count: entry.count)
      nodes[id] = record
      located[ExLocation(directory: destination, slot: entry.slot)] = id
      chains[id] = kept
      dirs[id] = inside
      if stale { staleTimes.insert(id) }
    }
    nodes[id]!.parent = destination
  }

  // MARK: Data

  /// Up to `count` bytes of a file from `offset`; fewer only at its end.
  /// Bytes the file has and never wrote read as zeros.
  public func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    guard let node = nodes[id] else { throw FsFailure(.notFound) }
    guard !node.isDirectory, count >= 0, count <= 1 << 20 else { throw FsFailure(.invalid) }
    guard offset < UInt64(node.size) else { return [] }
    let from = Int(offset), to = min(node.size, from + count)
    var out: [UInt8] = []
    out.reserveCapacity(to - from)
    if from < node.valid {
      let runs = try chain(id, node)
      try pieces(runs, from: from, to: min(to, node.valid)) { out += try readMedia($0, $1) }
    }
    out += [UInt8](repeating: 0, count: to - from - out.count)
    return out
  }

  /// Marks clusters for a file to reach `end` bytes; all of them, or with
  /// `partial` as many as the volume has when they reach past `from`.
  /// Answers the clusters and the end reached.
  private func reserve(_ runs: ExRuns, from: Int, end: Int, partial: Bool) throws -> (
    fresh: [ExRun], end: Int
  ) {
    let size = layout.clusterBytes
    let need = (end + size - 1) / size - runs.count
    guard need > 0 else { return ([], end) }
    let fresh = try allocate(need, after: runs.last)
    let got = fresh.reduce(0) { $0 + $1.count }
    if got == need { return (fresh, end) }
    let reach = (runs.count + got) * size
    guard partial, reach > from else {
      try release(fresh)
      throw FsFailure(.noSpace)
    }
    return (fresh, reach)
  }

  /// Writes `bytes` at `offset` of a file, `UInt64.max` for its end, and
  /// answers how many were written: fewer when the volume ran out.
  public func write(_ id: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int {
    try changeable()
    guard var node = nodes[id] else { throw FsFailure(.notFound) }
    guard !node.isDirectory else { throw FsFailure(.invalid) }
    let at = offset == .max ? UInt64(node.size) : offset
    if bytes.isEmpty { return 0 }
    guard at < UInt64(maxFileBytes) else { throw FsFailure(.noSpace) }
    let from = Int(at)
    var runs = try chain(id, node)
    // Cap in u64 before converting back to the implementation's Int byte
    // positions: a huge caller input must never overflow `from + count`
    // before the volume ceiling is applied.
    let end = at + min(UInt64(bytes.count), UInt64(maxFileBytes) - at)
    let grown = try reserve(
      runs, from: from, end: Int(end), partial: true)
    try beginChange()
    let before = node
    if !grown.fresh.isEmpty {
      try join(&runs, flags: &node.flags, grown.fresh)
      node.first = runs.first!
      chains[id] = (runs, tick)
    }
    // What lies between the bytes ever written and this write is zeros.
    if from > node.valid { try pieces(runs, from: node.valid, to: from) { try zeros($0, $1) } }
    var done = 0
    try pieces(runs, from: from, to: grown.end) { position, count in
      try writeMedia(position, Array(bytes[done..<(done + count)]))
      done += count
    }
    node.size = max(node.size, grown.end)
    node.valid = max(node.valid, grown.end)
    if node.size != before.size || node.valid != before.valid || node.flags != before.flags
      || node.first != before.first
    {
      node.attr |= 0x20
      try storeEntry(node, stamp: clock())
      nodes[id] = node
      staleTimes.remove(id)
    } else {
      // A write inside the file changes no entry: its time is written at
      // the next sync, not once per write.
      staleTimes.insert(id)
    }
    return grown.end - from
  }

  /// Sets a file's length. A longer file reads zeros where it grew, which
  /// the format records without writing them; the clusters of a shorter
  /// one are released after the entry and the chain stopped naming them.
  public func resize(_ id: UInt64, to size: UInt64) throws {
    try changeable()
    guard var node = nodes[id] else { throw FsFailure(.notFound) }
    guard !node.isDirectory else { throw FsFailure(.invalid) }
    guard size <= UInt64(maxFileBytes) else { throw FsFailure(.noSpace) }
    let length = Int(size)
    if length == node.size { return }
    var runs = try chain(id, node)
    if length > node.size {
      let grown = try reserve(runs, from: length, end: length, partial: false)
      try beginChange()
      if !grown.fresh.isEmpty {
        try join(&runs, flags: &node.flags, grown.fresh)
        node.first = runs.first!
        chains[id] = (runs, tick)
      }
      node.size = length
      node.attr |= 0x20
      try storeEntry(node, stamp: clock())
      nodes[id] = node
      staleTimes.remove(id)
      return
    }
    let keep = (length + layout.clusterBytes - 1) / layout.clusterBytes
    let chained = !node.contiguous
    try beginChange()
    node.size = length
    node.valid = min(node.valid, length)
    node.attr |= 0x20
    if keep == 0 {
      node.first = 0
      node.flags = 1
    }
    try storeEntry(node, stamp: clock())
    nodes[id] = node
    staleTimes.remove(id)
    if keep < runs.count {
      if chained, keep > 0 {
        try fatSet(runs.locate(keep - 1)!.cluster, Self.eoc)
        try flushFat()
      }
      try release(runs.truncate(keep))
      try flushMap()
      chains[id] = (runs, tick)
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
    else { throw FsFailure(.io) }
    return found
  }
}

extension ExFatFileSystem: WritableVolume {}

/// Answers the A.5 requests of one mounted exFAT volume; the request
/// shapes are `WritableRequestHandler`'s. The format has no links and no
/// extended attributes, so those operations are unsupported.
public typealias ExFatRequestHandler<M: MutableVolumeMedia> = WritableRequestHandler<
  ExFatFileSystem<M>
>

/// The user-space server of one writable exFAT volume.
public typealias ExFatFileServer<M: MutableVolumeMedia> = FsRequestServer<ExFatRequestHandler<M>>
