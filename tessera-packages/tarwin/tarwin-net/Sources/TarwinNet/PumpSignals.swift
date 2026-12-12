import TarwinNetIPv6
/// Endpoint-readiness invalidations in owner-supplied fixed words
/// (decision NET-150). Input, timer and error events mark the transport
/// object whose endpoint-visible state may have changed; composition drains
/// the marks after each serialized pass and recomputes current bits, so a
/// mark is a fact about an object, never an ordered event: duplicate input
/// events do not change the answer and must not cost storage.
///
/// Object kinds share one table keyed by object id with a mask of the kinds
/// the id was marked in, because the transport and endpoint namespaces can
/// spell the same number for unrelated objects. One object therefore costs
/// one record however many kinds and repeated events mark it, and storage
/// is bounded by the registered objects rather than by packet count. The
/// index is a `WordMap`; copies of this value name the same storage.
public struct PumpSignalTable {
  private let map: WordMap

  /// Kind bits of one object's mask. These are storage spellings inside
  /// the kernel image, never wire numbers.
  public static var connectionMask: UInt64 { 1 }
  public static var listenerMask: UInt64 { 2 }
  public static var sessionMask: UInt64 { 4 }
  public static var datagramMask: UInt64 { 8 }
  public static var rawMask: UInt64 { 16 }

  /// The largest capacity one table can be formatted with.
  public static var capacityLimit: Int { WordMap.capacityLimit }

  /// Words of storage a table of `capacity` marked objects needs; nil when
  /// capacity is outside `1...capacityLimit`.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  /// Format `storage` as an empty table. Nil when the storage is shorter
  /// than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.map = map
  }

  /// Use `storage` a table was formatted in. Nil when it is not a
  /// one-value word map that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == 1 else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }
  public var isEmpty: Bool { map.count == 0 }

  /// Mark `id` in kind `mask`. Marking again in a kind already recorded
  /// changes nothing; false means the id is new, the table is full and no
  /// mark was recorded.
  @discardableResult
  public func mark(_ id: UInt64, mask: UInt64) -> Bool {
    guard mask != 0, let position = map.insert(id) else { return false }
    map[position, 0] = map[position, 0] | mask
    return true
  }

  /// The kinds `id` is marked in; zero when it is not marked.
  public func mask(of id: UInt64) -> UInt64 {
    guard let position = map.position(of: id) else { return 0 }
    return map[position, 0]
  }

  /// Remove kind bits from one marked object, dropping the record when no
  /// kind remains. Object retirement uses this so table capacity is a fact
  /// about live registrations rather than about every registration the pump
  /// has ever serviced. False means the object was not marked.
  @discardableResult
  public func unmark(_ id: UInt64, mask: UInt64) -> Bool {
    guard mask != 0, let position = map.position(of: id) else { return false }
    let remaining = map[position, 0] & ~mask
    if remaining == 0 {
      _ = map.remove(id)
    } else {
      map[position, 0] = remaining
    }
    return true
  }

  /// Visit every marked object exactly once with its kind mask. Positions
  /// are probe-table slots, not insertion order — composition recomputes
  /// current bits after the pass, so drain order is not semantic. The
  /// closure runs synchronously and must not mutate the table.
  public func forEach(_ body: (UInt64, UInt64) -> Void) {
    map.forEachPosition { position in
      body(map.key(at: position), map[position, 0])
    }
  }

  /// Drop every mark. Draining is the composition pass boundary: the table
  /// keeps no undrained fact afterwards.
  public func removeAll() {
    map.removeAll()
  }

  /// Move every mark into `other`, which must be empty and hold at least
  /// `count`; false, changing nothing, otherwise. This table is empty
  /// afterwards.
  public func move(into other: PumpSignalTable) -> Bool {
    map.move(into: other.map)
  }
}
