import TarwinObject

/// Appendix A.2: the part of every user address space kept for GPU address
/// spaces, the same half-open range on all three instruction sets.
public let gpuAddressReservationRegion: Range<UInt64> = (1 << 46)..<((1 << 47) - (1 << 36))

/// Section 13.9: the entropy, in bits, of a GPU address space's position.
public let gpuAddressReservationEntropyBits: UInt8 = 24

/// One range of the GPU reservation region held for one process GPU address
/// space. Only `GpuAddressReservations` makes one, so a base address a client
/// or driver names cannot stand in for a drawn position.
public struct GpuAddressReservation: Equatable {
  public let process: ProcessKey
  public let base: UInt64, bytes: UInt64

  fileprivate init(process: ProcessKey, base: UInt64, bytes: UInt64) {
    self.process = process
    self.base = base
    self.bytes = bytes
  }

  /// The trusted geometry of the address space that lives in this range.
  /// `pageBytes` is the device family's translation granule.
  public func geometry(pageBytes: UInt64) -> GpuAddressSpaceGeometry? {
    GpuAddressSpaceGeometry(base: base, bytes: bytes, pageBytes: pageBytes)
  }
}

/// Caller-owned fixed record of the reservation table. Equality is payload
/// equality; links are table-private positions.
public struct GpuAddressReservationRecord: Equatable {
  fileprivate var base: UInt64 = 0
  fileprivate var bytes: UInt64 = 0
  /// Free bytes between the reservation below this one (or the start of the
  /// region) and this one.
  fileprivate var gapBefore: UInt64 = 0
  /// Largest `gapBefore` in this record's subtree.
  fileprivate var maxGap: UInt64 = 0
  fileprivate var left: Int32 = -1
  fileprivate var right: Int32 = -1
  fileprivate var height: Int32 = 0
  fileprivate var nextFree: Int32 = -1

  public init() {}

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.base == rhs.base && lhs.bytes == rhs.bytes
  }

  fileprivate var pristine: Bool {
    base == 0 && bytes == 0 && gapBefore == 0 && maxGap == 0 && left == -1 && right == -1
      && height == 0 && nextFree == -1
  }
}

/// The GPU address-space reservations of one process (Tarwin.md section 13.9
/// and Appendix A.2, Ember.md section 29.3).
///
/// The kernel draws where a GPU address space sits: `reserve` takes one word
/// of the kernel's generator and uses its low 24 bits to pick one of 2^24
/// equally likely, evenly spaced positions that leave room for the requested
/// size inside the region. The reservation is the first free range at or above
/// that position and, when nothing is free from there to the end of the
/// region, the first free range of the region; this is the rule section 13.9
/// gives a mapping the caller named no address for. A size that leaves fewer
/// than 2^24 positions is refused, not placed with less entropy.
///
/// Every base and size is a multiple of one granule fixed at creation, so a
/// free range fits a request exactly when it is long enough. Reservations form
/// an AVL tree keyed by base in which each record carries the free bytes below
/// it and each subtree the largest such gap: reserve and release are
/// logarithmic in this process's own reservations and visit no other process,
/// device or translation.
public struct GpuAddressReservations: ~Copyable {
  public let process: ProcessKey
  public let granuleBytes: UInt64
  private let records: UnsafeMutableBufferPointer<GpuAddressReservationRecord>
  private var root: Int32 = -1
  private var freeHead: Int32 = -1
  /// End of the highest reservation, or the start of the region.
  private var highEnd: UInt64 = gpuAddressReservationRegion.lowerBound
  public private(set) var count: Int = 0

  /// `pageBytes` is the page size of the process's CPU translation; the
  /// granule is a power-of-two multiple of it small enough to leave 2^24
  /// positions in the region.
  public init?(
    process: ProcessKey, pageBytes: UInt64, granuleBytes: UInt64,
    storage: UnsafeMutableBufferPointer<GpuAddressReservationRecord>
  ) {
    guard process.id != 0, Self.accepts(pageBytes: pageBytes, granuleBytes: granuleBytes),
      !storage.isEmpty, storage.count <= Int(Int32.max)
    else { return nil }
    for record in storage where !record.pristine { return nil }
    self.process = process
    self.granuleBytes = granuleBytes
    records = storage
    var index = Int32(storage.count)
    while index != 0 {
      index -= 1
      records[Int(index)].nextFree = freeHead
      freeHead = index
    }
  }

  /// Whether a table can be made with this page size and granule: the page is
  /// one a process's CPU translation uses, and the granule a power-of-two
  /// multiple of it that leaves 2^24 positions in the region.
  public static func accepts(pageBytes: UInt64, granuleBytes: UInt64) -> Bool {
    (pageBytes == 4096 || pageBytes == 16384) && granuleBytes >= pageBytes
      && granuleBytes & (granuleBytes - 1) == 0
      && step(bytes: granuleBytes, granule: granuleBytes) != nil
  }

  /// Distance between neighbouring drawn positions for a reservation of
  /// `bytes`: the largest multiple of the granule that still puts all 2^24
  /// positions, each with room for `bytes`, inside the region. nil when even
  /// granule-spaced positions do not fit.
  private static func step(bytes: UInt64, granule: UInt64) -> UInt64? {
    let region = gpuAddressReservationRegion
    let size = region.upperBound - region.lowerBound
    guard bytes != 0, bytes <= size else { return nil }
    let positions = UInt64(1) << UInt64(gpuAddressReservationEntropyBits)
    let widest = (size - bytes) / (positions - 1)
    guard widest >= granule else { return nil }
    return widest & ~(granule - 1)
  }

  /// Whether a reservation of `bytes` can be drawn at all: a nonzero multiple
  /// of the granule that leaves 2^24 positions. `reserve` of such a size
  /// answers nil only when the table is full or no free range is long enough.
  public func admits(bytes: UInt64) -> Bool {
    bytes % granuleBytes == 0 && Self.step(bytes: bytes, granule: granuleBytes) != nil
  }

  /// Reserve `bytes` for one new GPU address space. `randomWord` is a fresh
  /// word from the kernel's generator; never a value a client or driver
  /// supplied. nil when the size is not a nonzero multiple of the granule,
  /// leaves fewer than 2^24 positions, the table is full or no free range of
  /// the region is long enough.
  public mutating func reserve(bytes: UInt64, randomWord: UInt64) -> GpuAddressReservation? {
    guard bytes % granuleBytes == 0, freeHead >= 0,
      let step = Self.step(bytes: bytes, granule: granuleBytes)
    else { return nil }
    let region = gpuAddressReservationRegion
    let mask = (UInt64(1) << UInt64(gpuAddressReservationEntropyBits)) - 1
    let start = region.lowerBound + (randomWord & mask) * step
    guard let base = place(bytes: bytes, from: start) else { return nil }
    let index = freeHead
    freeHead = records[Int(index)].nextFree
    records[Int(index)] = GpuAddressReservationRecord()
    records[Int(index)].base = base
    records[Int(index)].bytes = bytes
    records[Int(index)].height = 1
    let below = floor(below: base)
    let belowEnd =
      below >= 0
      ? records[Int(below)].base + records[Int(below)].bytes : region.lowerBound
    records[Int(index)].gapBefore = base - belowEnd
    records[Int(index)].maxGap = base - belowEnd
    let grown = insert(root, index)
    guard grown >= 0 else {
      // The links are damaged (a path longer than any valid tree's): the
      // slot goes back and nothing is reserved.
      records[Int(index)] = GpuAddressReservationRecord()
      records[Int(index)].nextFree = freeHead
      freeHead = index
      return nil
    }
    root = grown
    let above = ceiling(above: base)
    if above >= 0 {
      records[Int(above)].gapBefore = records[Int(above)].base - (base + bytes)
      root = refresh(root, key: records[Int(above)].base)
    } else {
      highEnd = base + bytes
    }
    count += 1
    return GpuAddressReservation(process: process, base: base, bytes: bytes)
  }

  /// Whether exactly this reservation is held.
  public func holds(_ reservation: GpuAddressReservation) -> Bool {
    guard reservation.process == process else { return false }
    let index = find(reservation.base)
    return index >= 0 && records[Int(index)].bytes == reservation.bytes
  }

  /// Give one reservation back. The caller does this only after the address
  /// space in it has retired every translation; the range is free for the
  /// next draw at once.
  public mutating func release(_ reservation: GpuAddressReservation) -> Bool {
    guard holds(reservation) else { return false }
    let region = gpuAddressReservationRegion
    var freed: Int32 = -1
    root = remove(root, key: reservation.base, freed: &freed)
    guard freed >= 0 else { return false }
    records[Int(freed)] = GpuAddressReservationRecord()
    records[Int(freed)].nextFree = freeHead
    freeHead = freed
    count -= 1
    let below = floor(below: reservation.base)
    let belowEnd =
      below >= 0
      ? records[Int(below)].base + records[Int(below)].bytes : region.lowerBound
    let above = ceiling(above: reservation.base)
    if above >= 0 {
      records[Int(above)].gapBefore = records[Int(above)].base - belowEnd
      root = refresh(root, key: records[Int(above)].base)
    } else {
      highEnd = belowEnd
    }
    return true
  }

  // MARK: Placement

  private func place(bytes: UInt64, from start: UInt64) -> UInt64? {
    let region = gpuAddressReservationRegion
    // The free range the drawn position falls in, or the one that begins
    // where the reservation covering it ends.
    let below = floor(atOrBelow: start)
    var first = start
    if below >= 0 {
      let end = records[Int(below)].base + records[Int(below)].bytes
      if end > start { first = end }
    }
    let above = ceiling(above: start)
    let limit = above >= 0 ? records[Int(above)].base : region.upperBound
    if first <= limit, bytes <= limit - first { return first }
    // Any later free range of the region.
    if above >= 0 {
      let later = firstGap(root, atLeast: bytes, above: records[Int(above)].base)
      if later >= 0 { return records[Int(later)].base - records[Int(later)].gapBefore }
      if highEnd > first, bytes <= region.upperBound - highEnd { return highEnd }
    }
    // Nothing from the drawn position to the end: the first free range.
    let lowest = firstGap(root, atLeast: bytes, above: nil)
    if lowest >= 0 { return records[Int(lowest)].base - records[Int(lowest)].gapBefore }
    if bytes <= region.upperBound - highEnd { return highEnd }
    return nil
  }

  /// Lowest record whose base exceeds `above` (any record when nil) and whose
  /// gap below it holds `bytes`. An in-order walk that enters only subtrees
  /// whose largest gap is long enough, over a fixed path: nothing recurses.
  private func firstGap(_ start: Int32, atLeast bytes: UInt64, above: UInt64?) -> Int32 {
    var path = TreePath()
    var node = start
    while true {
      while node >= 0, records[Int(node)].maxGap >= bytes {
        if let above, records[Int(node)].base <= above {
          // This record and everything left of it lie at or below the bound.
          node = records[Int(node)].right
        } else {
          guard path.push(node) else { return -1 }
          node = records[Int(node)].left
        }
      }
      let candidate = path.pop()
      guard candidate >= 0 else { return -1 }
      if records[Int(candidate)].gapBefore >= bytes { return candidate }
      node = records[Int(candidate)].right
    }
  }

  // MARK: Tree

  private func find(_ base: UInt64) -> Int32 {
    var node = root
    while node >= 0 {
      let key = records[Int(node)].base
      if base == key { return node }
      node = base < key ? records[Int(node)].left : records[Int(node)].right
    }
    return -1
  }

  /// Highest record with base at or below `address`.
  private func floor(atOrBelow address: UInt64) -> Int32 {
    var node = root
    var best: Int32 = -1
    while node >= 0 {
      if records[Int(node)].base <= address {
        best = node
        node = records[Int(node)].right
      } else {
        node = records[Int(node)].left
      }
    }
    return best
  }

  /// Highest record with base strictly below `address`.
  private func floor(below address: UInt64) -> Int32 {
    address == 0 ? -1 : floor(atOrBelow: address - 1)
  }

  /// Lowest record with base strictly above `address`.
  private func ceiling(above address: UInt64) -> Int32 {
    var node = root
    var best: Int32 = -1
    while node >= 0 {
      if records[Int(node)].base > address {
        best = node
        node = records[Int(node)].left
      } else {
        node = records[Int(node)].right
      }
    }
    return best
  }

  private func height(_ node: Int32) -> Int32 { node >= 0 ? records[Int(node)].height : 0 }

  private func update(_ node: Int32) {
    let record = records[Int(node)]
    var gap = record.gapBefore
    if record.left >= 0 { gap = max(gap, records[Int(record.left)].maxGap) }
    if record.right >= 0 { gap = max(gap, records[Int(record.right)].maxGap) }
    records[Int(node)].maxGap = gap
    records[Int(node)].height = max(height(record.left), height(record.right)) + 1
  }

  private func rotateRight(_ node: Int32) -> Int32 {
    let pivot = records[Int(node)].left
    records[Int(node)].left = records[Int(pivot)].right
    records[Int(pivot)].right = node
    update(node)
    update(pivot)
    return pivot
  }

  private func rotateLeft(_ node: Int32) -> Int32 {
    let pivot = records[Int(node)].right
    records[Int(node)].right = records[Int(pivot)].left
    records[Int(pivot)].left = node
    update(node)
    update(pivot)
    return pivot
  }

  private func balance(_ node: Int32) -> Int32 {
    update(node)
    let lean = height(records[Int(node)].left) - height(records[Int(node)].right)
    if lean > 1 {
      let left = records[Int(node)].left
      if height(records[Int(left)].left) < height(records[Int(left)].right) {
        records[Int(node)].left = rotateLeft(left)
      }
      return rotateRight(node)
    }
    if lean < -1 {
      let right = records[Int(node)].right
      if height(records[Int(right)].right) < height(records[Int(right)].left) {
        records[Int(node)].right = rotateRight(right)
      }
      return rotateLeft(node)
    }
    return node
  }

  /// The records from a subtree's root down to one record, in a fixed array
  /// on the caller's stack. An AVL tree of `n` records is at most
  /// `1.45 * log2(n + 2)` high and a table holds fewer than 2^31 records, so
  /// no path is longer than 45; a longer one means the links are damaged, and
  /// the walk stops instead of following them.
  private struct TreePath: ~Copyable {
    static let capacity = 48
    private var nodes = InlineArray<48, Int32>(repeating: -1)
    private(set) var count = 0

    mutating func push(_ node: Int32) -> Bool {
      guard count < Self.capacity else { return false }
      nodes[count] = node
      count += 1
      return true
    }

    /// The deepest record, removed from the path; -1 when the path is empty.
    mutating func pop() -> Int32 {
      guard count > 0 else { return -1 }
      count -= 1
      return nodes[count]
    }

    subscript(_ index: Int) -> Int32 { nodes[index] }
  }

  /// Put `replacement` where `old` hung: below the last record of `path`, or
  /// at the root (the returned value) when the path is empty.
  private func relink(
    _ path: borrowing TreePath, old: Int32, replacement: Int32, root: Int32
  ) -> Int32 {
    guard path.count > 0 else { return replacement }
    let parent = Int(path[path.count - 1])
    if records[parent].left == old {
      records[parent].left = replacement
    } else {
      records[parent].right = replacement
    }
    return root
  }

  /// Balance every record of `path` from the deepest to the root of the
  /// tree, which is returned.
  private func rebalance(_ path: consuming TreePath, root: Int32) -> Int32 {
    var root = root
    while true {
      let node = path.pop()
      guard node >= 0 else { return root }
      root = relink(path, old: node, replacement: balance(node), root: root)
    }
  }

  /// The root of the tree with `new` in it; -1, with the tree as it was, when
  /// the way down is longer than a path holds.
  private func insert(_ root: Int32, _ new: Int32) -> Int32 {
    guard root >= 0 else { return new }
    var path = TreePath()
    var node = root
    while node >= 0 {
      guard path.push(node) else { return -1 }
      node =
        records[Int(new)].base < records[Int(node)].base
        ? records[Int(node)].left : records[Int(node)].right
    }
    let parent = Int(path[path.count - 1])
    if records[Int(new)].base < records[parent].base {
      records[parent].left = new
    } else {
      records[parent].right = new
    }
    return rebalance(path, root: root)
  }

  /// Recompute the summaries from the record with `key` up to the root after
  /// its gap changed.
  private func refresh(_ root: Int32, key: UInt64) -> Int32 {
    var path = TreePath()
    var node = root
    while node >= 0 {
      guard path.push(node) else { break }
      let base = records[Int(node)].base
      if key == base { break }
      node = key < base ? records[Int(node)].left : records[Int(node)].right
    }
    while true {
      let node = path.pop()
      guard node >= 0 else { return root }
      update(node)
    }
  }

  /// Take the record with `key` out of the tree. `freed` is the slot that
  /// left it: the record itself, or, when it had two children, the next
  /// record up, whose reservation moved into the record's slot.
  private func remove(_ root: Int32, key: UInt64, freed: inout Int32) -> Int32 {
    var path = TreePath()
    var node = root
    while node >= 0, records[Int(node)].base != key {
      guard path.push(node) else { return root }
      node = key < records[Int(node)].base ? records[Int(node)].left : records[Int(node)].right
    }
    guard node >= 0 else { return root }
    var leaving = node
    if records[Int(node)].left >= 0, records[Int(node)].right >= 0 {
      // Two children: the next record up takes this place in the tree.
      guard path.push(node) else { return root }
      leaving = records[Int(node)].right
      while records[Int(leaving)].left >= 0 {
        guard path.push(leaving) else { return root }
        leaving = records[Int(leaving)].left
      }
      records[Int(node)].base = records[Int(leaving)].base
      records[Int(node)].bytes = records[Int(leaving)].bytes
      records[Int(node)].gapBefore = records[Int(leaving)].gapBefore
    }
    let record = records[Int(leaving)]
    let child = record.left >= 0 ? record.left : record.right
    freed = leaving
    let top = relink(path, old: leaving, replacement: child, root: root)
    return rebalance(path, root: top)
  }
}
