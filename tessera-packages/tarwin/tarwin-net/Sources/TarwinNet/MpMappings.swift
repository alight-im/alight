import TarwinNetIPv6
/// One mapping a subflow has bound: `length` units of the connection's data
/// sequence space starting at `dsn`, carried from the subflow sequence
/// number `ssn`. A DATA_FIN takes one unit of data sequence space; riding
/// payload it takes no subflow sequence number of its own, alone it rides
/// the subflow's FIN, which does (RFC 8684 section 3.3).
public struct MpSubflowMapping: Equatable, Sendable {
  public var ssn: UInt32
  public var dsn: UInt64
  public var length: UInt32
  public var fin: Bool

  public init(ssn: UInt32, dsn: UInt64, length: UInt32, fin: Bool) {
    self.ssn = ssn
    self.dsn = dsn
    self.length = length
    self.fin = fin
  }

  /// Subflow sequence numbers it occupies.
  public var span: UInt32 { fin && length > 1 ? length - 1 : length }
  /// The subflow sequence number after it.
  public var end: UInt32 { ssn &+ span }
}

/// The mappings a subflow has bound and its peer has not yet acknowledged
/// at the subflow level, in order of subflow sequence number: what every
/// DSS option the subflow sends is read from, first transmission and
/// retransmission alike, since a mapping once bound never changes
/// (RFC 8684 section 3.3.1).
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(mappings:)`. A subflow binds mappings
/// at its next sequence number and never before the end of the last one,
/// so the records are a ring in order: the mapping a segment starts is
/// found by bisection, and the mappings an acknowledgment covers are a run
/// at the head. A full ring refuses a mapping; the owner moves it into
/// larger storage with `move(into:)` or holds the chunk back. Copies of
/// this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 capacity, 1 head slot, 2 count,
///   then two words per slot: the data sequence number; the subflow
///   sequence number in the high half, DATA_FIN in bit 31 and the length
///   below it.
public struct MpMappingRing {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3
  private static let finBit: UInt64 = 1 << 31

  /// The most mappings one ring can be formatted for.
  public static var capacityLimit: Int { 1 << 40 }
  /// The longest mapping a record holds. The sequence space a ring spans
  /// stays below half the 32-bit space, so order is unambiguous.
  public static var lengthLimit: UInt32 { 1 << 30 }

  /// Words of storage a ring of `mappings` records needs; nil outside
  /// 1...capacityLimit.
  public static func storageWords(mappings: Int) -> Int? {
    guard mappings >= 1, mappings <= capacityLimit else { return nil }
    return header + mappings * 2
  }

  /// Format `storage` as an empty ring. Nil when the storage is shorter
  /// than `storageWords(mappings:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, mappings: Int) {
    guard let needed = Self.storageWords(mappings: mappings), storage.count >= needed
    else { return nil }
    words = storage
    // Invariant: `needed <= storage.count`; only the header needs a value,
    // since no slot is read before it is written.
    words[0] = UInt64(mappings)
    words[1] = 0
    words[2] = 0
  }

  /// Attach to storage a ring was formatted in. Nil when the header does
  /// not describe a ring that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] >= 1, storage[0] <= UInt64(Self.capacityLimit),
      storage.count >= Self.header + Int(storage[0]) * 2, storage[1] < storage[0],
      storage[2] <= storage[0]
    else { return nil }
    words = storage
  }

  public var capacity: Int { Int(words[0]) }
  public var count: Int { Int(words[2]) }
  public var isEmpty: Bool { words[2] == 0 }
  public var isFull: Bool { words[2] == words[0] }

  /// The word index of record `index`, counted from the oldest. The caller
  /// has proved `index < count`, so the slot is inside the storage the
  /// header was checked against.
  private func slot(_ index: Int) -> Int {
    var at = Int(words[1]) + index
    if at >= capacity { at -= capacity }
    return Self.header + at * 2
  }

  private func record(_ index: Int) -> MpSubflowMapping {
    let at = slot(index)
    let packed = words[at + 1]
    return MpSubflowMapping(
      ssn: UInt32(truncatingIfNeeded: packed >> 32), dsn: words[at],
      length: UInt32(truncatingIfNeeded: packed & (Self.finBit - 1)),
      fin: packed & Self.finBit != 0)
  }

  private func store(_ mapping: MpSubflowMapping, _ index: Int) {
    let at = slot(index)
    words[at] = mapping.dsn
    words[at + 1] =
      UInt64(mapping.ssn) << 32 | (mapping.fin ? Self.finBit : 0) | UInt64(mapping.length)
  }

  /// Mapping `index`, counted from the oldest; nil past the last.
  public func mapping(_ index: Int) -> MpSubflowMapping? {
    index >= 0 && index < count ? record(index) : nil
  }

  /// How far `sequence` lies after the oldest mapping's start; negative
  /// before it. Meaningful only for a ring that is not empty.
  private func offset(_ sequence: UInt32) -> Int {
    Int(Int32(bitPattern: sequence &- record(0).ssn))
  }

  /// The number of mappings starting before `sequence`: the index of the
  /// first one starting at or after it.
  private func lowerBound(_ sequence: UInt32) -> Int {
    guard !isEmpty else { return 0 }
    let wanted = offset(sequence)
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if offset(record(middle).ssn) < wanted { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// Bind `mapping` after every mapping already held. False, changing
  /// nothing, when the ring is full, the mapping is longer than
  /// `lengthLimit`, it starts before the last one ends, or it would
  /// stretch the ring over half the sequence space.
  public func append(_ mapping: MpSubflowMapping) -> Bool {
    guard !isFull, mapping.length <= Self.lengthLimit else { return false }
    if !isEmpty {
      let last = record(count - 1)
      guard Int32(bitPattern: mapping.ssn &- last.end) >= 0,
        offset(mapping.ssn) >= 0, offset(mapping.ssn) + Int(mapping.span) <= Int(Int32.max)
      else { return false }
    }
    words[2] += 1
    store(mapping, count - 1)
    return true
  }

  /// The index of the first mapping bound at `sequence`.
  public func index(startingAt sequence: UInt32) -> Int? {
    let index = lowerBound(sequence)
    return index < count && record(index).ssn == sequence ? index : nil
  }

  /// The first mapping bound at `sequence`.
  public func mapping(startingAt sequence: UInt32) -> MpSubflowMapping? {
    guard let index = index(startingAt: sequence) else { return nil }
    return record(index)
  }

  /// The index of `mapping` exactly as it was bound.
  public func index(of mapping: MpSubflowMapping) -> Int? {
    var index = lowerBound(mapping.ssn)
    // Mappings sharing a start are empty ones followed by at most one
    // that is not, so this run is as short as the binder made it.
    while index < count {
      let held = record(index)
      guard held.ssn == mapping.ssn else { return nil }
      if held == mapping { return index }
      index += 1
    }
    return nil
  }

  /// `sequence` lies inside a mapping, after its first unit: a segment
  /// starting there continues a mapping already published and starts none.
  public func continuesMapping(at sequence: UInt32) -> Bool {
    // Mappings do not overlap, so only the last one starting before
    // `sequence` can reach it.
    let before = lowerBound(sequence)
    guard before > 0 else { return false }
    let held = record(before - 1)
    let into = Int(Int32(bitPattern: sequence &- held.ssn))
    return into > 0 && into < Int(held.length)
  }

  /// Cut mapping `index` down to `length` units without a DATA_FIN: the
  /// subflow could take less of the chunk than was bound. False, changing
  /// nothing, when there is no such mapping or `length` exceeds the
  /// subflow sequence numbers it already occupies.
  public func shorten(_ index: Int, to length: Int) -> Bool {
    guard var held = mapping(index), length >= 0, length <= Int(held.span) else { return false }
    held.length = UInt32(length)
    held.fin = false
    store(held, index)
    return true
  }

  /// Drop every mapping whose subflow sequence numbers lie wholly before
  /// `acknowledged`, the peer's cumulative acknowledgment, giving `each`
  /// the data sequence number of every one dropped, oldest first. Returns
  /// how many were dropped.
  @discardableResult
  public func removeAcknowledged(through acknowledged: UInt32, each: (UInt64) -> Void) -> Int {
    var removed = 0
    while !isEmpty {
      let held = record(0)
      guard Int32(bitPattern: acknowledged &- held.end) >= 0 else { break }
      each(held.dsn)
      words[1] = words[1] + 1 == words[0] ? 0 : words[1] + 1
      words[2] -= 1
      removed += 1
    }
    return removed
  }

  /// Copy every mapping into `other`, in order, leaving this ring as it
  /// is. False, leaving `other` empty, when `other` is too small.
  public func move(into other: MpMappingRing) -> Bool {
    other.words[1] = 0
    other.words[2] = 0
    guard other.capacity >= count else { return false }
    for index in 0..<count {
      other.words[2] += 1
      other.store(record(index), index)
    }
    return true
  }
}
