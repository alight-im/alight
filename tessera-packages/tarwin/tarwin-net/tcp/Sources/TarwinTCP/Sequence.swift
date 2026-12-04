/// TCP sequence arithmetic (RFC 9293 §3.3) as a distinct type rather than
/// ad-hoc UInt32 subtraction. All comparisons use the serial-number rule:
/// two numbers are comparable inside a half-sequence-space window.
public struct TcpSequenceNumber: Equatable, Hashable, Sendable {
  public var rawValue: UInt32

  public init(_ rawValue: UInt32) { self.rawValue = rawValue }

  public static func + (left: Self, right: UInt32) -> Self {
    Self(left.rawValue &+ right)
  }
  public static func + (left: Self, right: Int) -> Self {
    Self(left.rawValue &+ UInt32(truncatingIfNeeded: right))
  }
  public static func - (left: Self, right: UInt32) -> Self {
    Self(left.rawValue &- right)
  }

  /// Signed distance from `self` to `other`: positive when `other` is ahead,
  /// negative when it is behind, in the RFC 9293 serial-number sense.
  public func distance(to other: Self) -> Int32 {
    Int32(bitPattern: other.rawValue &- rawValue)
  }

  public func isBefore(_ other: Self) -> Bool { distance(to: other) > 0 }
  public func isAtOrBefore(_ other: Self) -> Bool { distance(to: other) >= 0 }
  public func isAfter(_ other: Self) -> Bool { distance(to: other) < 0 }
  public func isAtOrAfter(_ other: Self) -> Bool { distance(to: other) <= 0 }

  /// Nonnegative forward distance. Call only when the ordering is already
  /// known; the result is meaningless for distances above 2^31-1.
  public func bytesForward(to other: Self) -> Int {
    Int(distance(to: other))
  }
}

/// A half-open TCP sequence range `[start, end)`, modulo 2^32. Ranges used
/// by TCP machinery are always shorter than half the sequence space.
public struct TcpSequenceRange: Equatable, Hashable, Sendable {
  public var start: TcpSequenceNumber
  public var end: TcpSequenceNumber

  public init(start: TcpSequenceNumber, end: TcpSequenceNumber) {
    self.start = start
    self.end = end
  }

  public init(start: TcpSequenceNumber, length: Int) {
    self.init(start: start, end: start + length)
  }

  public var length: Int { start.bytesForward(to: end) }
  public var isEmpty: Bool { start == end }

  public func contains(_ sequence: TcpSequenceNumber) -> Bool {
    start.isAtOrBefore(sequence) && sequence.isBefore(end)
  }

  /// The overlap of two ranges, or nil when they do not overlap. Empty
  /// ranges have no intersection.
  public func intersection(_ other: Self) -> Self? {
    if isEmpty || other.isEmpty { return nil }
    let s = start.isAfter(other.start) ? start : other.start
    let e = end.isBefore(other.end) ? end : other.end
    guard s.isBefore(e) else { return nil }
    return Self(start: s, end: e)
  }

  /// Does this range lie entirely inside `other`?
  public func isContained(in other: Self) -> Bool {
    !isEmpty && other.start.isAtOrBefore(start) && end.isAtOrBefore(other.end)
  }

  /// Number of bytes of this range covered by `other`.
  public func coveredLength(by other: Self) -> Int {
    intersection(other)?.length ?? 0
  }
}

/// Up to the four blocks TCP's SACK option can carry. The type is inline
/// and allocation-free; normalization merges touching and overlapping
/// blocks so coverage questions never count one byte twice.
public struct TcpSackSet: Equatable, Sendable {
  public static func == (left: Self, right: Self) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<left.count where left[index] != right[index] { return false }
    return true
  }

  public private(set) var blocks: (
    TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?
  ) = (nil, nil, nil, nil)
  public private(set) var count = 0

  public init() {}

  public init(one range: TcpSequenceRange) { insert(range) }

  public subscript(index: Int) -> TcpSequenceRange? {
    switch index {
    case 0: return blocks.0
    case 1: return blocks.1
    case 2: return blocks.2
    case 3: return blocks.3
    default: return nil
    }
  }

  /// Insert a block, merging overlaps and exact adjacencies. When four
  /// disjoint blocks are already present a farther block is dropped, matching
  /// what can be reported on the wire.
  public mutating func insert(_ range: TcpSequenceRange) {
    guard !range.isEmpty else { return }
    var flat: (TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?) =
      (nil, nil, nil, nil)
    var total = 0
    // Merge the new range into any existing range it touches. At most four
    // iterations are needed because there are at most four old blocks.
    var merged = range
    for i in 0..<count {
      guard let old = self[i] else { continue }
      let disjoint = old.end.isAtOrBefore(merged.start) || merged.end.isAtOrBefore(old.start)
      let touching = old.end == merged.start || merged.end == old.start
      if !disjoint || touching {
        // Union, not intersection: keep the earliest edge and the latest
        // edge. Choosing the inner edges here would invert or erase blocks
        // that merely overlap.
        let s = old.start.isAfter(merged.start) ? merged.start : old.start
        let e = old.end.isBefore(merged.end) ? merged.end : old.end
        merged = TcpSequenceRange(start: s, end: e)
      }
    }
    for i in 0..<count {
      guard let old = self[i] else { continue }
      let disjoint = old.end.isAtOrBefore(merged.start) || merged.end.isAtOrBefore(old.start)
      let touching = old.end == merged.start || merged.end == old.start
      if disjoint && !touching {
        insertSorted(old, into: &flat, count: &total)
      }
    }
    insertSorted(merged, into: &flat, count: &total)
    blocks = flat
    count = min(total, 4)
  }

  private func insertSorted(
    _ value: TcpSequenceRange,
    into tuple: inout (
      TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?
    ), count: inout Int
  ) {
    if count >= 4 { return }
    var at = count
    while at > 0 {
      guard let before = tupleElement(at - 1, tuple), value.start.isBefore(before.start)
      else { break }
      setTupleElement(at, before, &tuple)
      at -= 1
    }
    setTupleElement(at, value, &tuple)
    count += 1
  }

  private func tupleElement(
    _ index: Int,
    _ tuple: (TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?)
  ) -> TcpSequenceRange? {
    switch index {
    case 0: return tuple.0
    case 1: return tuple.1
    case 2: return tuple.2
    default: return tuple.3
    }
  }
  private func setTupleElement(
    _ index: Int, _ value: TcpSequenceRange?,
    _ tuple: inout (TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?, TcpSequenceRange?)
  ) {
    switch index {
    case 0: tuple.0 = value
    case 1: tuple.1 = value
    case 2: tuple.2 = value
    default: tuple.3 = value
    }
  }

  public var farthestEnd: TcpSequenceNumber? {
    var result: TcpSequenceNumber?
    for i in 0..<count {
      guard let b = self[i] else { continue }
      if result == nil || result!.isBefore(b.end) { result = b.end }
    }
    return result
  }

  /// Bytes of `range` covered by the union of the SACK blocks. Blocks are
  /// normalized disjoint, so each intersection is counted exactly once.
  public func coverage(of range: TcpSequenceRange) -> Int {
    var total = 0
    for i in 0..<count {
      guard let block = self[i] else { continue }
      total += range.coveredLength(by: block)
    }
    return min(range.length, total)
  }

  public func coversAll(of range: TcpSequenceRange) -> Bool {
    coverage(of: range) == range.length
  }
}
