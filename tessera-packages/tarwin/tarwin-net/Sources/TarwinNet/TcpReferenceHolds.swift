import TarwinNetIPv6
/// The pinned sources a stream still needs (Tarwin §21.2): each source it
/// was given to send by reference, with the bytes of it the peer has not
/// acknowledged, oldest first. Acknowledgment is cumulative, so sources
/// finish in the order they were given; a source the sender withdraws
/// leaves from anywhere.
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(holds:)`: a ring of records in the
/// order the sources were given, and a `WordMap` from a source to the
/// number of its record, so a withdrawn source is found without reading
/// the others. A withdrawn record stays in the ring, marked, until the
/// records before it are gone; it is passed over once and takes no part in
/// acknowledgment. A ring whose every record is taken refuses a source;
/// the owner moves the holds into larger storage with `move(into:)`,
/// which leaves the marked records behind. Copies of this value name the
/// same storage.
///
/// Storage layout, in 64-bit words:
///   0 capacity, 1 head slot, 2 records in the ring, 3 the number of the
///   oldest record (records are numbered from zero as they are added),
///   4 sources held, then two words per slot (the source; the bytes not
///   yet acknowledged, with bit 63 set once the source is withdrawn),
///   then the map's words.
public struct TcpReferenceHolds {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 5
  private static let withdrawn: UInt64 = 1 << 63

  /// The most sources one value can be formatted for.
  public static var capacityLimit: Int { 1 << 32 }
  /// The most bytes of one source.
  public static var bytesLimit: Int { 1 << 62 }

  /// Words of storage for `holds` sources; nil outside 1...capacityLimit.
  public static func storageWords(holds: Int) -> Int? {
    guard holds >= 1, holds <= capacityLimit,
      let map = WordMap.storageWords(capacity: holds, valueWords: 1)
    else { return nil }
    return header + holds * 2 + map
  }

  private static func mapStorage(
    _ storage: UnsafeMutableBufferPointer<UInt64>, holds: Int
  ) -> UnsafeMutableBufferPointer<UInt64> {
    // Invariant: the caller checked `storage` against `storageWords`, so
    // the map's words begin inside it.
    UnsafeMutableBufferPointer(rebasing: storage[(header + holds * 2)...])
  }

  /// Format `storage` as holding nothing. Nil when the storage is shorter
  /// than `storageWords(holds:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, holds: Int) {
    guard let needed = Self.storageWords(holds: holds), storage.count >= needed,
      WordMap(formatting: Self.mapStorage(storage, holds: holds), capacity: holds, valueWords: 1)
        != nil
    else { return nil }
    words = storage
    words[0] = UInt64(holds)
    words[1] = 0
    words[2] = 0
    words[3] = 0
    words[4] = 0
  }

  /// Attach to storage holds were formatted in. Nil when the header does
  /// not describe holds that fit the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] >= 1, storage[0] <= UInt64(Self.capacityLimit),
      let needed = Self.storageWords(holds: Int(storage[0])), storage.count >= needed,
      storage[1] < storage[0], storage[2] <= storage[0], storage[4] <= storage[2],
      let map = WordMap(attaching: Self.mapStorage(storage, holds: Int(storage[0]))),
      map.capacity == Int(storage[0]), map.valueWords == 1, map.count == Int(storage[4])
    else { return nil }
    words = storage
  }

  private var map: WordMap {
    // Invariant: both initializers attached a map to these words.
    WordMap(attaching: Self.mapStorage(words, holds: capacity))!
  }

  public var capacity: Int { Int(words[0]) }
  /// Sources held.
  public var count: Int { Int(words[4]) }
  public var isEmpty: Bool { words[4] == 0 }
  /// No record is free, though withdrawn sources may still occupy some.
  public var isFull: Bool { words[2] == words[0] }

  /// The word index of record `index`, counted from the oldest. The caller
  /// has proved `index` is below the records in the ring.
  private func slot(_ index: Int) -> Int {
    var at = Int(words[1]) + index
    if at >= capacity { at -= capacity }
    return Self.header + at * 2
  }

  /// Drop the oldest record and every withdrawn record behind it, so the
  /// oldest record of a ring that is not empty is always a held source.
  private func dropOldest() {
    repeat {
      words[1] = words[1] + 1 == words[0] ? 0 : words[1] + 1
      words[2] -= 1
      words[3] &+= 1
    } while words[2] != 0 && words[slot(0) + 1] & Self.withdrawn != 0
  }

  /// Hold `bytes` bytes of `source`, after every source already held.
  /// False, changing nothing, when no record is free, `bytes` is outside
  /// 1...bytesLimit or the source is already held.
  public func append(source: UInt64, bytes: Int) -> Bool {
    guard !isFull, bytes >= 1, bytes <= Self.bytesLimit else { return false }
    let map = map
    // A full ring was refused above, and the map holds as many keys as
    // the ring has records, so a new key always fits.
    guard !map.contains(source), let position = map.insert(source) else { return false }
    map[position, 0] = words[3] &+ words[2]
    words[2] += 1
    words[4] += 1
    let at = slot(Int(words[2]) - 1)
    words[at] = source
    words[at + 1] = UInt64(bytes)
    return true
  }

  /// The oldest source held.
  public var oldest: UInt64? { isEmpty ? nil : words[slot(0)] }

  /// `bytes` bytes of the oldest source were acknowledged. True when that
  /// finishes the source, which is then no longer held. False, changing
  /// nothing, when `source` is not the oldest source or `bytes` is not
  /// positive.
  public func acknowledge(source: UInt64, bytes: Int) -> Bool {
    guard bytes > 0, !isEmpty else { return false }
    let at = slot(0)
    guard words[at] == source else { return false }
    if words[at + 1] > UInt64(bytes) {
      words[at + 1] -= UInt64(bytes)
      return false
    }
    _ = map.remove(source)
    words[4] -= 1
    dropOldest()
    return true
  }

  /// Whether `source` is held.
  public func holds(_ source: UInt64) -> Bool { map.contains(source) }

  /// Stop holding `source` wherever it stands. False when it is not held.
  public func withdraw(_ source: UInt64) -> Bool {
    let map = map
    guard let position = map.position(of: source) else { return false }
    // Invariant: a mapped number is that of a record still in the ring,
    // so its distance from the oldest is below the records held.
    let index = Int(map[position, 0] &- words[3])
    _ = map.remove(source)
    words[4] -= 1
    if index == 0 {
      dropOldest()
    } else {
      words[slot(index) + 1] |= Self.withdrawn
    }
    return true
  }

  /// Give `body` every source held, oldest first.
  public func each(_ body: (UInt64) -> Void) {
    var index = 0
    let records = Int(words[2])
    while index < records {
      let at = slot(index)
      if words[at + 1] & Self.withdrawn == 0 { body(words[at]) }
      index += 1
    }
  }

  /// Stop holding every source.
  public func removeAll() {
    let records = Int(words[2])
    var index = 0
    let map = map
    while index < records {
      let at = slot(index)
      if words[at + 1] & Self.withdrawn == 0 { _ = map.remove(words[at]) }
      index += 1
    }
    words[1] = 0
    words[2] = 0
    words[4] = 0
  }

  /// Copy every source held into `other`, in order, leaving these holds as
  /// they are. False, leaving `other` empty, when `other` is too small.
  public func move(into other: TcpReferenceHolds) -> Bool {
    other.removeAll()
    guard other.capacity >= count else { return false }
    var index = 0
    let records = Int(words[2])
    while index < records {
      let at = slot(index)
      if words[at + 1] & Self.withdrawn == 0 {
        // `other` is empty with room for every source held, and no source
        // is held twice here.
        _ = other.append(source: words[at], bytes: Int(words[at + 1]))
      }
      index += 1
    }
    return true
  }
}
