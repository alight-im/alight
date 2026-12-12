import TarwinNetIPv6
/// The bridge-owned pin tokens outstanding in an interface transmit queue,
/// and what each token means to the bridge.
///
/// Allocation-free (decisions NET-036, NET-092). Every fact lives in words
/// the owner supplies. The token index and the reverse index of caller-owned
/// pins are keyed tables, so dispatch, completion and duplicate-pin
/// validation cost a short probe however many other packets the interface
/// holds. The release owner or closure of a referenced pin is composition
/// state, not a word fact; this table carries the identity and metadata the
/// kernel fast path needs.
///
/// Storage layout, in 64-bit words:
///   0 capacity, 1 where the token index starts, 2 where the caller-pin
///   index starts, 3...7 unused; then a `WordMap` from bridge token to
///   eight value words (kind, pool slot plus one, flow, caller pin,
///   offloads, segment size, scatter-vector count, VLAN tag), then a
///   `WordMap` from caller pin to bridge token. Copies of this value name
///   the same storage.
public struct TxPinTable {
  public enum Kind: UInt64 {
    case pool = 1
    case referenced = 2
  }

  public struct Entry: Equatable {
    public let kind: Kind
    /// Copy-pool slot for `.pool`, nil for a caller-referenced packet.
    public let poolSlot: Int?
    public let flow: UInt64
    /// Caller-owned pin for `.referenced`, zero for `.pool`.
    public let external: UInt64
    public let offloads: UInt32, segmentSize: UInt32, scatterVectors: UInt32
    /// The 802.1Q tag the device inserts when `offloads` carries the VLAN
    /// bit; zero otherwise.
    public let vlanTag: UInt16
  }

  private let words: UnsafeMutableBufferPointer<UInt64>
  private let byToken: WordMap
  private let byExternal: WordMap

  private static let header = 8
  private static let valueWords = 8

  /// The largest number of simultaneously outstanding transmit pins one
  /// table tracks, far above the queue geometries this stack composes.
  public static var capacityLimit: Int { 1 << 20 }

  private static func tokenWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  private static func externalWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  private static func offsets(capacity: Int) -> (token: Int, external: Int, needed: Int)? {
    guard capacity >= 1, capacity <= capacityLimit,
      let tokenWords = tokenWords(capacity: capacity),
      let externalWords = externalWords(capacity: capacity)
    else { return nil }
    let token = header
    let external = token + tokenWords
    return (token, external, external + externalWords)
  }

  /// Words of storage a table for `capacity` outstanding transmit pins
  /// needs; nil when `capacity` is outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    offsets(capacity: capacity)?.needed
  }

  /// Format `storage` as an empty pin table. Nil when the geometry is out
  /// of range or the storage is short.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let offsets = Self.offsets(capacity: capacity), storage.count >= offsets.needed,
      let byToken = WordMap(
        formatting: UnsafeMutableBufferPointer(
          rebasing: storage[offsets.token..<offsets.external]),
        capacity: capacity, valueWords: Self.valueWords),
      let byExternal = WordMap(
        formatting: UnsafeMutableBufferPointer(
          rebasing: storage[offsets.external..<offsets.needed]),
        capacity: capacity, valueWords: 1)
    else { return nil }
    words = storage
    self.byToken = byToken
    self.byExternal = byExternal
    for i in 0..<Self.header { words[i] = 0 }
    words[0] = UInt64(capacity)
    words[1] = UInt64(offsets.token)
    words[2] = UInt64(offsets.external)
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] >= 1,
      storage[0] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[0])
    guard let offsets = Self.offsets(capacity: capacity), storage.count >= offsets.needed,
      storage[1] == UInt64(offsets.token), storage[2] == UInt64(offsets.external),
      let byToken = WordMap(
        attaching: UnsafeMutableBufferPointer(
          rebasing: storage[offsets.token..<offsets.external])),
      let byExternal = WordMap(
        attaching: UnsafeMutableBufferPointer(
          rebasing: storage[offsets.external..<offsets.needed])),
      byToken.capacity == capacity, byToken.valueWords == Self.valueWords,
      byExternal.capacity == capacity, byExternal.valueWords == 1
    else { return nil }
    words = storage
    self.byToken = byToken
    self.byExternal = byExternal
  }

  public var capacity: Int { Int(words[0]) }
  public var count: Int { byToken.count }

  /// Whether caller-owned `pin` is already referenced by an outstanding
  /// packet.
  public func containsExternal(_ pin: UInt64) -> Bool {
    pin != 0 && byExternal.contains(pin)
  }

  private func entry(at position: Int) -> Entry {
    let kind = Kind(rawValue: byToken[position, 0])!
    let slotWord = byToken[position, 1]
    return Entry(
      kind: kind,
      poolSlot: slotWord == 0 ? nil : Int(slotWord - 1),
      flow: byToken[position, 2],
      external: byToken[position, 3],
      offloads: UInt32(byToken[position, 4]),
      segmentSize: UInt32(byToken[position, 5]),
      scatterVectors: UInt32(byToken[position, 6]),
      vlanTag: UInt16(byToken[position, 7]))
  }

  /// What bridge `token` names, or nil when no outstanding packet uses it.
  public func entry(_ token: UInt64) -> Entry? {
    guard token != 0, let position = byToken.position(of: token) else { return nil }
    return entry(at: position)
  }

  private func insert(
    token: UInt64, kind: Kind, poolSlot: Int?, flow: UInt64, external: UInt64,
    offloads: UInt32, segmentSize: UInt32, scatterVectors: UInt32, vlanTag: UInt16
  ) -> Bool {
    guard token != 0, flow != 0, byToken.position(of: token) == nil,
      let position = byToken.insert(token)
    else { return false }
    byToken[position, 0] = kind.rawValue
    byToken[position, 1] = poolSlot.map { UInt64($0) + 1 } ?? 0
    byToken[position, 2] = flow
    byToken[position, 3] = external
    byToken[position, 4] = UInt64(offloads)
    byToken[position, 5] = UInt64(segmentSize)
    byToken[position, 6] = UInt64(scatterVectors)
    byToken[position, 7] = UInt64(vlanTag)
    return true
  }

  /// Remember bridge `token` as copy-pool `slot` carrying `flow` and the
  /// packet's offload request. False, changing nothing, when the token is
  /// zero, the flow is zero, the token is already present or the table is full.
  @discardableResult
  public func insertPool(
    token: UInt64, slot: Int, flow: UInt64, offloads: UInt32, segmentSize: UInt32,
    vlanTag: UInt16 = 0
  ) -> Bool {
    guard slot >= 0 else { return false }
    return insert(
      token: token, kind: .pool, poolSlot: slot, flow: flow, external: 0,
      offloads: offloads, segmentSize: segmentSize, scatterVectors: 0, vlanTag: vlanTag)
  }

  /// Remember bridge `token` as caller-owned `pin` carrying `flow`, the
  /// packet's offload request and its scatter-vector count. False, changing
  /// nothing, when either pin identity or the flow is zero, either identity is
  /// already present or the table is full.
  @discardableResult
  public func insertReferenced(
    token: UInt64, external: UInt64, flow: UInt64, scatterVectors: UInt32,
    offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16 = 0
  ) -> Bool {
    guard external != 0, !byExternal.contains(external) else { return false }
    guard insert(
      token: token, kind: .referenced, poolSlot: nil, flow: flow, external: external,
      offloads: offloads, segmentSize: segmentSize, scatterVectors: scatterVectors,
      vlanTag: vlanTag)
    else { return false }
    // The reverse index has the same capacity and never holds more entries
    // than the token index just proved it has room for.
    if let reverse = byExternal.insert(external) {
      byExternal[reverse, 0] = token
      return true
    }
    _ = byToken.remove(token)
    return false
  }

  /// Forget bridge `token` after completion or removal and answer what it
  /// named. Nil when the token was not outstanding.
  @discardableResult
  public func remove(_ token: UInt64) -> Entry? {
    guard let entry = entry(token) else { return nil }
    if entry.kind == .referenced { _ = byExternal.remove(entry.external) }
    _ = byToken.remove(token)
    return entry
  }
}
