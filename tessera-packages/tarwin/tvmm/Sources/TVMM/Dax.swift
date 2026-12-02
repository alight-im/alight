// Window offsets address a VM-local PCI shared-memory region. Backing entries
// contain pinned volume-scoped file IDs, never a guest path or host fd.
public struct DaxExtent {
  public let start: UInt64
  public let end: UInt64
  public let file: UInt64
  public let offset: UInt64
  public let writable: Bool

  public init(start: UInt64, end: UInt64, file: UInt64, offset: UInt64, writable: Bool) {
    self.start = start
    self.end = end
    self.file = file
    self.offset = offset
    self.writable = writable
  }
}
public struct DaxWindow {
  public let size: UInt64
  public let align: UInt64
  public let extentLimit: Int
  public let epoch: UInt64
  public internal(set) var live: [DaxExtent] = []

  public init(size: UInt64, align: UInt64, extentLimit: Int, epoch: UInt64) {
    self.size = size
    self.align = align
    self.extentLimit = extentLimit
    self.epoch = epoch
  }

  // file == 0 removes a range. For setup the service first resolves 'file'
  // beneath the active picker grant, including aliases and symlinks. The
  // callback pins new extents, replaces translations, waits for shootdown and
  // releases old pins atomically, or leaves the previous snapshot intact.
  public mutating func replace(
    _ generation: UInt64, _ start: UInt64, _ length: UInt64, _ file: UInt64, _ offset: UInt64,
    _ fileSize: UInt64, _ writable: Bool, _ grantWrite: Bool,
    _ install: ([DaxExtent]) -> Bool
  ) -> Bool {
    if generation != epoch || align == 0 || (align & (align - 1)) != 0
      || start % align != 0 || length == 0 || length % align != 0 || start > size
      || length > size - start
    {
      return false
    }
    if file != 0
      && (offset % align != 0 || offset > fileSize || length > fileSize - offset
        || (writable && !grantWrite))
    {
      return false
    }
    let end = start + length
    var result: [DaxExtent] = []
    result.reserveCapacity(live.count + 1)
    let insertion = file == 0
      ? nil
      : DaxExtent(start: start, end: end, file: file, offset: offset, writable: writable)
    var inserted = insertion == nil
    for old in live {
      if old.end <= start {
        result.append(old)
        continue
      }
      if old.start >= end {
        if !inserted {
          result.append(insertion!)
          inserted = true
        }
        result.append(old)
        continue
      }
      if old.start < start {
        result.append(
          DaxExtent(
            start: old.start, end: start, file: old.file, offset: old.offset, writable: old.writable
          ))
      }
      if old.end > end {
        if !inserted {
          result.append(insertion!)
          inserted = true
        }
        result.append(
          DaxExtent(
            start: end, end: old.end, file: old.file,
            offset: old.offset + (end - old.start), writable: old.writable))
      }
    }
    if !inserted { result.append(insertion!) }
    // `live` is sorted and disjoint by construction. The single-pass edit
    // above preserves that order directly; sorting the array again would make
    // every replacement pay for comparisons that cannot change the result.
    if result.count > extentLimit || !install(result) { return false }
    live = result
    return true
  }

  /// Atomically remove a batch of driver-supplied ranges. Ranges must be
  /// disjoint: overlapping removals would make the result depend on entry
  /// order, while the FUSE operation has one atomic response. As with a single
  /// replacement, the backing installation is all-or-nothing and `live` keeps
  /// its previous snapshot when validation or installation fails.
  public mutating func removeBatch(
    _ generation: UInt64, _ ranges: [(start: UInt64, length: UInt64)],
    _ install: ([DaxExtent]) -> Bool
  ) -> Bool {
    guard generation == epoch, align != 0, (align & (align - 1)) == 0,
      !ranges.isEmpty, ranges.count <= 256
    else { return false }
    let ordered = ranges.sorted { $0.start < $1.start }
    var previousEnd: UInt64? = nil
    for range in ordered {
      guard range.length != 0, range.start % align == 0, range.length % align == 0,
        range.start <= size, range.length <= size - range.start
      else { return false }
      if let end = previousEnd {
        guard range.start >= end else { return false }
      }
      previousEnd = range.start + range.length
    }

    var result = live
    for range in ordered {
      result = Self.removing(range.start, range.start + range.length, from: result)
    }
    if result.count > extentLimit || !install(result) { return false }
    live = result
    return true
  }

  private static func removing(
    _ start: UInt64, _ end: UInt64, from input: [DaxExtent]
  ) -> [DaxExtent] {
    var result: [DaxExtent] = []
    for old in input {
      if old.end <= start || old.start >= end {
        result.append(old)
        continue
      }
      if old.start < start {
        result.append(
          DaxExtent(
            start: old.start, end: start, file: old.file, offset: old.offset,
            writable: old.writable))
      }
      if old.end > end {
        result.append(
          DaxExtent(
            start: end, end: old.end, file: old.file,
            offset: old.offset + (end - old.start), writable: old.writable))
      }
    }
    result.sort { $0.start < $1.start }
    return result
  }

  /// Find the extent containing one window offset in logarithmic time. The
  /// extent array is sorted and disjoint by construction; callers use this as
  /// the index for every CPU-memory access rather than scanning the mapping
  /// history.
  public func extent(at offset: UInt64) -> DaxExtent? {
    var low = 0
    var high = live.count
    while low < high {
      let middle = low + (high - low) / 2
      let candidate = live[middle]
      if offset < candidate.start {
        high = middle
      } else if offset >= candidate.end {
        low = middle + 1
      } else {
        return candidate
      }
    }
    return nil
  }
}
