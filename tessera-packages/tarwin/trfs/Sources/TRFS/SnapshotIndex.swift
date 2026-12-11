// The TRFS 1 index (TRFS.md, "Index"): a copy-on-write search tree of the
// live state at one metadata record, so a lookup reads a few authenticated
// nodes instead of walking history. Everything here works in the volume's one
// scratch page: a node is edited in place in that page, and where two nodes
// have to come out of one (a split) the unchanged original is read again.

/// Entries order by object, then tag, then key, so one object's entries are
/// adjacent: a directory's names, a file's inode, its pages and then its
/// reserved extent.
struct TrfsIndexKey: Equatable {
  var object: UInt64
  var tag: UInt8
  var key: UInt64
  init(_ object: UInt64, _ tag: UInt8, _ key: UInt64) {
    self.object = object
    self.tag = tag
    self.key = key
  }
  func precedes(_ other: TrfsIndexKey) -> Bool {
    if object != other.object { return object < other.object }
    if tag != other.tag { return tag < other.tag }
    return key < other.key
  }
  /// The smallest key after this one. Tags stop at 5, so the tag never wraps.
  var successor: TrfsIndexKey {
    key == .max ? .init(object, tag + 1, 0) : .init(object, tag, key + 1)
  }
}

/// One leaf entry to store. `name` is borrowed from outside the scratch page.
@safe
struct TrfsIndexEntry {
  var key: TrfsIndexKey
  var subtype: UInt8 = 0
  var value: UInt64 = 0
  var blob: TrfsSnapshot = .empty
  var parent: UInt64 = 0
  var parentKey: UInt64 = 0
  // Invariant: the empty buffer has a nil base and zero count, so constructing it reads no memory.
  var name = unsafe UnsafeRawBufferPointer(start: nil, count: 0)
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  var size: Int { unsafe 32 + (key.tag == 1 ? (name.count + 7) & ~7 : 40) }
}

/// The internal nodes from the root down to one leaf, with the child slot
/// taken in each, and the separators that bound the leaf's keys.
struct TrfsIndexPath {
  var refs = InlineArray<16, TrfsSnapshot>(repeating: .empty)
  var slots = InlineArray<16, Int>(repeating: 0)
  var depth = 0
  var leaf = TrfsSnapshot.empty
  var lower: TrfsIndexKey?
  var upper: TrfsIndexKey?
}

enum TrfsIndexFind { case failed, absent, at(Int) }
enum TrfsIndexCeil { case failed, end, at(Int) }
enum TrfsDirentFind {
  case failed
  /// Not present; `free` is the key a new entry for this name takes.
  case absent(free: UInt64)
  case found(key: UInt64, child: UInt64, kind: UInt8)
}
/// What a rewritten child means for its parent.
enum TrfsIndexUp {
  case replace(TrfsSnapshot)
  case split(TrfsSnapshot, TrfsIndexKey, TrfsSnapshot)
  case drop
}

extension TrfsVolume {
  static var indexMagic: UInt64 { 0x0001_0000_5846_5254 }  // TRFX
  static var indexLeafBytes: Int { 4064 }
  static var indexFanout: Int { 63 }
  /// Tags that have index entries: names, inodes, pages and reserved extents.
  /// A truncate barrier (4) removes entries and leaves none.
  static func indexTag(_ tag: UInt8) -> Bool { (1...3).contains(tag) || tag == 5 }

  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  var indexCount: Int { unsafe Int(page[10]) | Int(page[11]) << 8 }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  var indexUsed: Int { unsafe Int(page[12]) | Int(page[13]) << 8 }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func setIndexCount(_ n: Int) {
    unsafe page[10] = UInt8(truncatingIfNeeded: n)
    unsafe page[11] = UInt8(truncatingIfNeeded: n >> 8)
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func setIndexUsed(_ n: Int) {
    unsafe page[12] = UInt8(truncatingIfNeeded: n)
    unsafe page[13] = UInt8(truncatingIfNeeded: n >> 8)
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func indexKey(_ o: Int) -> TrfsIndexKey { unsafe .init(p.word(o), page[o + 16], p.word(o + 8)) }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func leafSize(_ o: Int) -> Int { unsafe 32 + (page[o + 16] == 1 ? (Int(page[o + 18]) + 7) & ~7 : 40) }
  func slotOffset(_ i: Int) -> Int { 32 + 64 * i }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func zero(_ from: Int, _ to: Int) {
    if to > from { for i in from..<to { unsafe page[i] = 0 } }
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func move(_ from: Int, to: Int, count: Int) {
    guard count > 0, from != to, let base = unsafe page.baseAddress else { return }
    unsafe (base + to).copyMemory(from: base + from, byteCount: count)
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func startIndexNode(level: Int) {
    clear()
    unsafe page.put(0, Self.indexMagic)
    unsafe page[8] = UInt8(level)
  }

  /// Read and check one node; on success it is in the scratch page. A node is
  /// malformed, never partly usable: every offset used later is proved here.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func indexNode(_ r: TrfsSnapshot, level: Int?) -> Bool {
    guard read(r), unsafe p.word(0) == Self.indexMagic, unsafe page[9] == 0, blank(14, 32) else { return false }
    let lv = unsafe Int(page[8]), n = indexCount, used = indexUsed
    if let level, level != lv { return false }
    if lv == 0 {
      guard used <= Self.indexLeafBytes, blank(32 + used, 4096) else { return false }
      let end = 32 + used
      var o = 32
      var prev: TrfsIndexKey?
      for _ in 0..<n {
        guard o + 32 <= end else { return false }
        let k = indexKey(o), size = leafSize(o)
        guard Self.indexTag(k.tag), k.object != 0, blank(o + 19, o + 24), o + size <= end
        else { return false }
        if let prev, !prev.precedes(k) { return false }
        let value = unsafe p.word(o + 24), kind = unsafe page[o + 17], count = unsafe Int(page[o + 18])
        switch k.tag {
        case 1:
          if value == 0 {
            guard kind == 0, count == 0 else { return false }
          } else {
            guard (1...3).contains(kind), blank(o + 32 + count, o + size),
              unsafe Self.validName(.init(rebasing: p[(o + 32)..<(o + 32 + count)]))
            else { return false }
          }
        case 2:
          guard k.key == 0, count == 0, k.object > 1 else { return false }
          switch kind {
          case 1: guard blank(o + 32, o + 72) else { return false }
          case 2: guard value == 0, blank(o + 48, o + 72) else { return false }
          case 3:
            let blob = unsafe TrfsSnapshot(p, o + 32)
            guard (1...4096).contains(value), blob.block >= 2, blob.digest != .zero
            else { return false }
          default: return false
          }
        case 3:
          let blob = unsafe TrfsSnapshot(p, o + 32)
          guard kind == 0, count == 0, value == 0, k.key <= UInt64.max / 4096,
            blob.block >= 2, blob.digest != .zero
          else { return false }
        default:
          let first = unsafe p.word(o + 32)
          guard k.key == 0, kind == 0, count == 0, k.object > 1, value != 0, first >= 2,
            value <= UInt64.max - first, blank(o + 40, o + 72)
          else { return false }
        }
        prev = k
        o += size
      }
      return o == end
    }
    guard lv <= 15, n >= 1, n <= Self.indexFanout, used == 0, blank(slotOffset(n), 4096)
    else { return false }
    var prev = TrfsIndexKey(0, 0, 0)
    for i in 0..<n {
      let o = slotOffset(i), k = indexKey(o), child = unsafe TrfsSnapshot(p, o + 24)
      guard blank(o + 17, o + 24), child.block >= 2, child.digest != .zero else { return false }
      if i == 0 {
        guard k == prev else { return false }
      } else {
        guard Self.indexTag(k.tag), k.object != 0, prev.precedes(k) else { return false }
      }
      prev = k
    }
    return true
  }
  /// The checked node in the scratch page keeps to the bounds its parents set.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  private func indexWithin(_ lower: TrfsIndexKey?, _ upper: TrfsIndexKey?) -> Bool {
    let n = indexCount
    if unsafe page[8] == 0 {
      guard n > 0 else { return true }
      if let lower, indexKey(32).precedes(lower) { return false }
      guard let upper else { return true }
      var o = 32
      for _ in 1..<n { o += leafSize(o) }
      return indexKey(o).precedes(upper)
    }
    guard n > 1 else { return true }
    if let lower, !lower.precedes(indexKey(slotOffset(1))) { return false }
    if let upper, !indexKey(slotOffset(n - 1)).precedes(upper) { return false }
    return true
  }
  /// Offset of the first leaf entry at or after `k`, and whether it is `k`.
  func leafSeek(_ k: TrfsIndexKey) -> (Int, Bool) {
    let end = 32 + indexUsed
    var o = 32
    while o < end {
      let here = indexKey(o)
      if !here.precedes(k) { return (o, here == k) }
      o += leafSize(o)
    }
    return (end, false)
  }
  /// The child that holds `k`: the last separator at or before it.
  func childSlot(_ k: TrfsIndexKey) -> Int {
    var slot = 0
    for i in 1..<max(indexCount, 1) {
      if k.precedes(indexKey(slotOffset(i))) { break }
      slot = i
    }
    return slot
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func indexDescend(_ root: TrfsSnapshot, _ k: TrfsIndexKey, _ path: inout TrfsIndexPath) -> Bool {
    path.depth = 0
    path.lower = nil
    path.upper = nil
    var r = root
    var level: Int?
    while true {
      guard indexNode(r, level: level), indexWithin(path.lower, path.upper) else { return false }
      let lv = unsafe Int(page[8])
      if lv == 0 {
        path.leaf = r
        return true
      }
      guard path.depth < 16 else { return false }
      let slot = childSlot(k)
      if slot > 0 { path.lower = indexKey(slotOffset(slot)) }
      if slot + 1 < indexCount { path.upper = indexKey(slotOffset(slot + 1)) }
      path.refs[path.depth] = r
      path.slots[path.depth] = slot
      path.depth += 1
      r = unsafe TrfsSnapshot(p, slotOffset(slot) + 24)
      level = lv - 1
    }
  }
  /// The entry for `k`, left in the scratch page at the returned offset.
  func indexFind(_ root: TrfsSnapshot, _ k: TrfsIndexKey) -> TrfsIndexFind {
    if root == .empty { return .absent }
    var path = TrfsIndexPath()
    guard indexDescend(root, k, &path) else { return .failed }
    let (o, found) = leafSeek(k)
    return found ? .at(o) : .absent
  }
  /// The first entry at or after `k` and before `end`.
  func indexCeil(_ root: TrfsSnapshot, _ k: TrfsIndexKey, before end: TrfsIndexKey)
    -> TrfsIndexCeil
  {
    if root == .empty { return .end }
    var k = k
    var path = TrfsIndexPath()
    while k.precedes(end) {
      guard indexDescend(root, k, &path) else { return .failed }
      let (o, _) = leafSeek(k)
      if o < 32 + indexUsed { return indexKey(o).precedes(end) ? .at(o) : .end }
      guard let up = path.upper else { return .end }
      guard k.precedes(up) else { return .failed }
      k = up
    }
    return .end
  }

  /// A node written earlier in this transaction is in no snapshot yet, so it
  /// is rewritten where it is; a committed node is never touched.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  mutating func writeIndexNode(over old: TrfsSnapshot?) -> TrfsSnapshot? {
    guard let old, old.block >= txStart, old.block < next else { return unsafe appendPage(p) }
    let r = unsafe TrfsSnapshot(old.block, TrfsSHA256.hash(p))
    guard r.digest != .zero else { return nil }
    guard unsafe io.write(old.block, from: p) else {
      noteFailure(.media)
      return nil
    }
    return r
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  private func encode(_ e: TrfsIndexEntry, at o: Int) {
    zero(o, o + e.size)
    unsafe page.put(o, e.key.object)
    unsafe page.put(o + 8, e.key.key)
    unsafe page[o + 16] = e.key.tag
    unsafe page[o + 17] = e.subtype
    unsafe page.put(o + 24, e.value)
    if e.key.tag == 1 {
      unsafe page[o + 18] = UInt8(e.name.count)
      let nameBytes = unsafe e.name.count
      for i in 0..<nameBytes { unsafe page[o + 32 + i] = e.name[i] }
    } else if e.key.tag == 2 && e.subtype == 2 {
      unsafe page.put(o + 32, e.parent)
      unsafe page.put(o + 40, e.parentKey)
    } else {
      unsafe e.blob.put(page, o + 32)
    }
  }
  /// Put `e` at offset `o` of the leaf in the scratch page, over `old` bytes
  /// of the entry it replaces (zero when it is new).
  private func leafStore(_ e: TrfsIndexEntry, at o: Int, over old: Int) {
    let used = indexUsed, end = 32 + used, size = e.size
    move(o + old, to: o + size, count: end - o - old)
    if size < old { zero(end - (old - size), end) }
    encode(e, at: o)
    setIndexUsed(used - old + size)
    if old == 0 { setIndexCount(indexCount + 1) }
  }
  /// Keep only the leaf bytes in `a..<b`, which hold `count` whole entries.
  private func leafKeep(_ a: Int, _ b: Int) {
    let end = 32 + indexUsed
    var count = 0
    var o = a
    while o < b {
      count += 1
      o += leafSize(o)
    }
    move(a, to: 32, count: b - a)
    zero(32 + (b - a), end)
    setIndexUsed(b - a)
    setIndexCount(count)
  }
  /// Remove the leaf bytes in `a..<b`.
  private func leafCut(_ a: Int, _ b: Int) {
    let end = 32 + indexUsed
    var removed = 0
    var o = a
    while o < b {
      removed += 1
      o += leafSize(o)
    }
    move(b, to: a, count: end - b)
    zero(end - (b - a), end)
    setIndexUsed(indexUsed - (b - a))
    setIndexCount(indexCount - removed)
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  private func slotInsert(_ i: Int, _ k: TrfsIndexKey, _ child: TrfsSnapshot, count n: Int) {
    let o = slotOffset(i)
    move(o, to: o + 64, count: 64 * (n - i))
    zero(o, o + 64)
    unsafe page.put(o, k.object)
    unsafe page.put(o + 8, k.key)
    unsafe page[o + 16] = k.tag
    unsafe child.put(page, o + 24)
  }
  /// Remove slots `a..<b` of `n`; the first slot of a node carries no key.
  private func slotCut(_ a: Int, _ b: Int, count n: Int) {
    move(slotOffset(b), to: slotOffset(a), count: 64 * (n - b))
    zero(slotOffset(n - (b - a)), slotOffset(n))
    if a == 0 { zero(32, 32 + 24) }
    setIndexCount(n - (b - a))
  }

  /// Carry a rewritten child up the path. `depth` parents remain above it and
  /// `level` is the child's level. Returns the new root.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  mutating func indexAscend(
    _ path: borrowing TrfsIndexPath, depth: Int, level: Int, _ change: TrfsIndexUp
  ) -> TrfsSnapshot? {
    var up = change
    var d = depth
    var level = level
    while d > 0 {
      d -= 1
      let ref = path.refs[d], slot = path.slots[d]
      guard indexNode(ref, level: level + 1) else { return nil }
      level += 1
      let n = indexCount
      guard slot < n else { return nil }
      switch up {
      case .replace(let child):
        unsafe child.put(page, slotOffset(slot) + 24)
      case .drop:
        if n == 1 { continue }
        slotCut(slot, slot + 1, count: n)
        if d == 0 && n == 2 { return unsafe TrfsSnapshot(p, 32 + 24) }
      case .split(let left, let k, let right):
        if n < Self.indexFanout {
          unsafe left.put(page, slotOffset(slot) + 24)
          slotInsert(slot + 1, k, right, count: n)
          setIndexCount(n + 1)
        } else {
          // 64 entries into two nodes. A new last entry leaves the old node
          // full, so keys that only ever grow fill every node they leave.
          let new = slot + 1, s = new == n ? n : (n + 1) / 2
          let kept = s <= new ? s : s - 1
          unsafe left.put(page, slotOffset(slot) + 24)
          move(slotOffset(kept), to: 32, count: 64 * (n - kept))
          zero(slotOffset(n - kept), slotOffset(n))
          var count = n - kept
          if new >= s {
            slotInsert(new - s, k, right, count: count)
            count += 1
          }
          let upKey = indexKey(32)
          zero(32, 32 + 24)
          setIndexCount(count)
          guard let second = unsafe appendPage(p), indexNode(ref, level: level) else { return nil }
          unsafe left.put(page, slotOffset(slot) + 24)
          zero(slotOffset(kept), slotOffset(n))
          count = kept
          if new < s {
            slotInsert(new, k, right, count: count)
            count += 1
          }
          setIndexCount(count)
          guard let first = writeIndexNode(over: ref) else { return nil }
          up = .split(first, upKey, second)
          continue
        }
      }
      guard let written = writeIndexNode(over: ref) else { return nil }
      up = .replace(written)
    }
    switch up {
    case .replace(let root): return root
    case .drop:
      startIndexNode(level: 0)
      return unsafe appendPage(p)
    case .split(let left, let k, let right):
      guard level < 15 else { return nil }
      startIndexNode(level: level + 1)
      slotInsert(0, .init(0, 0, 0), left, count: 0)
      slotInsert(1, k, right, count: 1)
      setIndexCount(2)
      return unsafe appendPage(p)
    }
  }

  /// Store one entry, replacing the entry with its key. Returns the new root.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  mutating func indexPut(_ root: TrfsSnapshot, _ e: TrfsIndexEntry) -> TrfsSnapshot? {
    let size = e.size
    if root == .empty {
      startIndexNode(level: 0)
      leafStore(e, at: 32, over: 0)
      return unsafe appendPage(p)
    }
    var path = TrfsIndexPath()
    guard indexDescend(root, e.key, &path) else { return nil }
    let (o, found) = leafSeek(e.key)
    let old = found ? leafSize(o) : 0, used = indexUsed, end = 32 + used
    if unsafe found && e.key.tag != 1 && page[o + 17] == e.subtype && p.word(o + 24) == e.value {
      // Rewriting an unchanged inode or mapping would only spend sectors.
      let same =
        unsafe e.key.tag == 2 && e.subtype == 2
        ? p.word(o + 32) == e.parent && p.word(o + 40) == e.parentKey
        : TrfsSnapshot(p, o + 32) == e.blob
      if same { return root }
    }
    if used - old + size <= Self.indexLeafBytes {
      leafStore(e, at: o, over: old)
      guard let leaf = writeIndexNode(over: path.leaf) else { return nil }
      return indexAscend(path, depth: path.depth, level: 0, .replace(leaf))
    }
    // Split. A new last entry goes alone into the new leaf; otherwise the
    // bytes divide at the first entry that starts in the second half.
    var splitKey = e.key
    if found || o != end {
      let half = (used - old + size) / 2
      var bytes = 0
      var q = 32
      var placed = false
      while true {
        let k: TrfsIndexKey
        let n: Int
        if !placed && q == o {
          placed = true
          k = e.key
          n = size
          q += old
        } else {
          guard q < end else { return nil }
          k = indexKey(q)
          n = leafSize(q)
          q += n
        }
        if bytes >= half {
          splitKey = k
          break
        }
        bytes += n
      }
    }
    leafKeep(leafSeek(splitKey).0, end)
    if !e.key.precedes(splitKey) {
      let (at, there) = leafSeek(e.key)
      leafStore(e, at: at, over: there ? leafSize(at) : 0)
    }
    guard let second = unsafe appendPage(p), indexNode(path.leaf, level: 0) else { return nil }
    leafKeep(32, leafSeek(splitKey).0)
    if e.key.precedes(splitKey) {
      let (at, there) = leafSeek(e.key)
      leafStore(e, at: at, over: there ? leafSize(at) : 0)
    }
    guard let first = writeIndexNode(over: path.leaf) else { return nil }
    return indexAscend(path, depth: path.depth, level: 0, .split(first, splitKey, second))
  }

  /// Remove the entry for `k` if there is one. Returns the new root.
  mutating func indexRemove(_ root: TrfsSnapshot, _ k: TrfsIndexKey) -> TrfsSnapshot? {
    if root == .empty { return root }
    var path = TrfsIndexPath()
    guard indexDescend(root, k, &path) else { return nil }
    let (o, found) = leafSeek(k)
    guard found else { return root }
    if indexCount == 1 { return indexAscend(path, depth: path.depth, level: 0, .drop) }
    leafCut(o, o + leafSize(o))
    guard let leaf = writeIndexNode(over: path.leaf) else { return nil }
    return indexAscend(path, depth: path.depth, level: 0, .replace(leaf))
  }

  /// Remove every entry in `lo..<end`. Children that lie wholly inside the
  /// range are dropped unread, so the cost follows the tree's height and not
  /// the number of entries removed.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  mutating func indexRemoveRange(
    _ root: TrfsSnapshot, from lo: TrfsIndexKey, before end: TrfsIndexKey
  ) -> TrfsSnapshot? {
    var root = root
    var lo = lo
    var path = TrfsIndexPath()
    pass: while root != .empty && lo.precedes(end) {
      path.depth = 0
      path.lower = nil
      path.upper = nil
      var r = root
      var level: Int?
      while true {
        guard indexNode(r, level: level), indexWithin(path.lower, path.upper) else { return nil }
        let lv = unsafe Int(page[8]), n = indexCount
        if lv == 0 {
          let a = leafSeek(lo).0, b = leafSeek(end).0, stop = 32 + indexUsed
          if b > a {
            var up = TrfsIndexUp.drop
            if a != 32 || b != stop {
              leafCut(a, b)
              guard let leaf = writeIndexNode(over: r) else { return nil }
              up = .replace(leaf)
            }
            guard let changed = indexAscend(path, depth: path.depth, level: 0, up) else {
              return nil
            }
            root = changed
          }
          if b < stop { return root }
          guard let next = path.upper, next.precedes(end) else { return root }
          guard lo.precedes(next) else { return nil }
          lo = next
          continue pass
        }
        guard path.depth < 16 else { return nil }
        let slot = childSlot(lo)
        var first = slot + 1
        if let lower = slot > 0 ? indexKey(slotOffset(slot)) : path.lower, !lower.precedes(lo) {
          first = slot
        }
        var last = first
        while last < n {
          guard let upper = last + 1 < n ? indexKey(slotOffset(last + 1)) : path.upper,
            !end.precedes(upper)
          else { break }
          last += 1
        }
        if last > first {
          var up = TrfsIndexUp.drop
          if last - first < n {
            slotCut(first, last, count: n)
            if path.depth == 0 && indexCount == 1 {
              root = unsafe TrfsSnapshot(p, 32 + 24)
              continue pass
            }
            guard let node = writeIndexNode(over: r) else { return nil }
            up = .replace(node)
          }
          guard let changed = indexAscend(path, depth: path.depth, level: lv, up) else {
            return nil
          }
          root = changed
          continue pass
        }
        if slot > 0 { path.lower = indexKey(slotOffset(slot)) }
        if slot + 1 < n { path.upper = indexKey(slotOffset(slot + 1)) }
        path.refs[path.depth] = r
        path.slots[path.depth] = slot
        path.depth += 1
        r = unsafe TrfsSnapshot(p, slotOffset(slot) + 24)
        level = lv - 1
      }
    }
    return root
  }

  // Directory names. A name's key is the first eight bytes of its SHA-256;
  // two names with one key take the following keys in turn, and a removed
  // entry that others were placed after stays as a gap marker.

  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func nameKey(_ name: UnsafeRawBufferPointer) -> UInt64 {
    unsafe TrfsSHA256.hash(name).a & nameKeyMask
  }
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  func indexDirent(_ root: TrfsSnapshot, _ parent: UInt64, _ name: UnsafeRawBufferPointer)
    -> TrfsDirentFind
  {
    // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
    var k = unsafe nameKey(name)
    var free: UInt64?
    // A run of colliding names longer than this is not something a writer
    // produces; it is treated as damage instead of an unbounded walk.
    for _ in 0..<65536 {
      switch indexFind(root, .init(parent, 1, k)) {
      case .failed: return .failed
      case .absent: return .absent(free: free ?? k)
      case .at(let o):
        // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
        let child = unsafe p.word(o + 24), count = unsafe Int(page[o + 18])
        if child == 0 {
          if free == nil { free = k }
        } else if count == name.count {
          var same = true
          // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
          for i in 0..<count where unsafe page[o + 32 + i] != name[i] {
            same = false
            break
          }
          // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
          if same { return unsafe .found(key: k, child: child, kind: page[o + 17]) }
        }
      }
      k &+= 1
    }
    return .failed
  }
  /// Remove the name at `key`. It stays as a gap marker while the next key is
  /// taken, and markers before it that no longer lead anywhere go with it.
  // Invariant: the scratch page is pinned and exclusive; checked entry offsets and borrowed names stay valid.
  mutating func indexRemoveDirent(_ root: TrfsSnapshot, _ parent: UInt64, key: UInt64)
    -> TrfsSnapshot?
  {
    switch indexFind(root, .init(parent, 1, key &+ 1)) {
    case .failed: return nil
    case .at: return unsafe indexPut(root, .init(key: .init(parent, 1, key)))
    case .absent: break
    }
    guard var root = indexRemove(root, .init(parent, 1, key)) else { return nil }
    var k = key &- 1
    while true {
      switch indexFind(root, .init(parent, 1, k)) {
      case .failed: return nil
      case .absent: return root
      case .at(let o):
        guard unsafe p.word(o + 24) == 0 else { return root }
        guard let changed = indexRemove(root, .init(parent, 1, k)) else { return nil }
        root = changed
        k &-= 1
      }
    }
  }
}

/// Sizing a volume before it is written.
public enum TrfsLayout {
  /// Sectors that are always enough for a blank volume that then receives
  /// `names` creations (one transaction each) and `pages` single-page writes
  /// (one transaction each). An image builder sizes its device with this
  /// rather than restating the record layout.
  ///
  /// A transaction writes its records and data, a fresh copy of each index
  /// path it changes, and the nodes its splits add. A creation changes two
  /// paths (the name and the inode), a page write two (the page and the
  /// length); a path is at most `levels` nodes and one put splits at most one
  /// node per level and may add a root.
  public static func sectorBound(names: UInt64, pages: UInt64) -> UInt64 {
    let entries = names.multipliedReportingOverflow(by: 2).partialValue
      .addingReportingOverflow(pages).partialValue
    // A leaf left behind by a split holds at least four entries (the longest
    // entry is 288 bytes of 4064) and an internal node at least sixteen.
    var levels: UInt64 = 1, capacity: UInt64 = 4
    while capacity < entries, levels < 16 {
      levels += 1
      capacity = capacity.multipliedReportingOverflow(by: 16).overflow ? .max : capacity * 16
    }
    let perPut = 2 * levels + 1
    let name = 2 + 2 * perPut, page = 3 + 2 * perPut
    let total = names.multipliedReportingOverflow(by: name)
    let data = pages.multipliedReportingOverflow(by: page)
    let sum = total.partialValue.addingReportingOverflow(data.partialValue)
    guard !total.overflow, !data.overflow, !sum.overflow, sum.partialValue < .max - 2 else {
      return .max
    }
    return 2 + sum.partialValue
  }
}
