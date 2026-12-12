import TarwinNetIPv6
/// The binding state of one endpoint object in a network worker. The value
/// is family independent: object identity is the table key, while listener,
/// stream, datagram, raw and tunnel state names only the pump object or
/// binding kind the worker already owns.
public enum EndpointBinding: Equatable, Sendable {
  /// Fresh from endpoint creation; options are settable and no transport
  /// tuple exists yet.
  case unbound
  /// A listening endpoint whose pump listener identifier is the value.
  case listener(UInt64)
  /// A stream endpoint. The first identifier is its pump connection; the
  /// optional second is the multipath session it adopted or created.
  case stream(connection: UInt64, session: UInt64?)
  /// A datagram endpoint. Its object key is also its mailbox identity.
  case datagram
  /// A raw or ICMP network-layer endpoint. Its object key is also its raw
  /// mailbox identity.
  case raw
  /// A VPN tunnel endpoint. Its object key is also its tunnel identity.
  case tunnel
}

/// Endpoint object bindings in owner-supplied fixed words. This is the
/// worker object-table mechanism: insertion refuses a new key when the
/// configured endpoint memory is full, lookup and update cost a short exact
/// key probe rather than unrelated endpoint population, and removal leaves
/// no dependence on Swift dictionary storage.
///
/// Three value words encode the binding: kind and stream-session presence,
/// the first identifier, and the second identifier. The wire encoding is
/// private to the table; callers use `EndpointBinding` values. Copies of
/// this value name the same owner storage, exactly as `WordMap` does.
public struct EndpointBindingTable {
  private let map: WordMap

  private static let valueWords = 3
  private static let sessionPresent: UInt64 = 1 << 32

  /// Words required for at most `capacity` live endpoint objects; nil for
  /// zero or a capacity outside the underlying exact-key index bounds.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  /// Format `storage` as an empty endpoint binding table. Nil when the
  /// memory does not cover the exact layout of `capacity`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as an endpoint binding table. Nil
  /// when the storage is not a three-value exact-key map.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == Self.valueWords
    else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  /// Whether one more distinct endpoint object can be admitted. Existing
  /// keys can always be rebound inside their existing record.
  public func canInsert(_ key: UInt64) -> Bool {
    map.contains(key) || count < capacity
  }

  private static func kind(_ binding: EndpointBinding) -> UInt64 {
    switch binding {
    case .unbound: return 0
    case .listener: return 1
    case .stream(_, let session): return 2 | (session == nil ? 0 : sessionPresent)
    case .datagram: return 3
    case .raw: return 4
    case .tunnel: return 5
    }
  }

  private static func values(_ binding: EndpointBinding) -> (UInt64, UInt64, UInt64) {
    switch binding {
    case .unbound, .datagram, .raw, .tunnel:
      return (kind(binding), 0, 0)
    case .listener(let listener):
      return (kind(binding), listener, 0)
    case .stream(let connection, let session):
      return (kind(binding), connection, session ?? 0)
    }
  }

  private static func binding(_ first: UInt64, _ second: UInt64, _ third: UInt64)
    -> EndpointBinding
  {
    switch first & 0xffff_ffff {
    case 0: return .unbound
    case 1: return .listener(second)
    case 2:
      return .stream(connection: second, session: first & sessionPresent == 0 ? nil : third)
    case 3: return .datagram
    case 4: return .raw
    default: return .tunnel
    }
  }

  /// The binding of `key`, or nil when no such endpoint object exists.
  public func binding(of key: UInt64) -> EndpointBinding? {
    guard let position = map.position(of: key) else { return nil }
    return Self.binding(map[position, 0], map[position, 1], map[position, 2])
  }

  /// Insert or replace `key`'s binding atomically at record granularity.
  /// False, changing nothing, means the table is full and `key` was absent.
  /// Replacing an existing key never consumes new memory and therefore
  /// cannot fail for capacity.
  @discardableResult
  public func set(_ binding: EndpointBinding, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    let values = Self.values(binding)
    map[position, 0] = values.0
    map[position, 1] = values.1
    map[position, 2] = values.2
    return true
  }

  /// Remove `key`. False means it was already absent.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Move every binding into empty compatible storage. False, changing
  /// nothing, when the destination cannot hold the live entries. The owner
  /// uses this when replacing one memory image with a larger fixed image.
  @discardableResult
  public func move(into other: EndpointBindingTable) -> Bool { map.move(into: other.map) }

  /// Visit every live endpoint exactly once. Iteration order is table order
  /// and carries no protocol meaning; callers that need submission or
  /// arrival order must keep that order in the operation-specific queue.
  public func forEach(_ body: (UInt64, EndpointBinding) -> Void) {
    map.forEachPosition { position in
      body(
        map.key(at: position),
        Self.binding(map[position, 0], map[position, 1], map[position, 2]))
    }
  }

  /// Dictionary-shaped access used by the hosted worker while the rest of
  /// its owner graph is converted. Assigning nil removes the key. Assigning
  /// a new binding when fixed memory is full is an owner geometry error;
  /// admission paths use `set` so they can report refusal before side
  /// effects.
  public subscript(key: UInt64) -> EndpointBinding? {
    get { binding(of: key) }
    nonmutating set {
      if let newValue {
        guard set(newValue, for: key) else { preconditionFailure() }
      } else {
        _ = remove(key)
      }
    }
  }
}

/// A reverse index from one pump object identifier to the endpoint object
/// that owns it. Workers need these indexes for readiness attribution: pump
/// invalidations name connection, session or listener identifiers, while the
/// endpoint object owns the signal. Keeping the index in owner-supplied
/// exact-key storage makes that attribution independent of unrelated endpoint
/// population and removes three growing dictionaries from the worker owner
/// graph.
///
/// Values are single endpoint koids. Copies of this value name the same
/// owner storage, exactly as `WordMap` does.
public struct EndpointReverseTable {
  private let map: WordMap

  /// Words required for at most `capacity` reverse associations; nil for
  /// zero or a capacity outside the exact-key index bounds.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  /// Format `storage` as an empty reverse index. Nil when the memory does
  /// not cover the exact layout of `capacity`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as a reverse index.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == 1 else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  /// Whether one more distinct pump object can be indexed. Replacing an
  /// existing object reuses its record and never consumes more memory.
  public func canInsert(_ object: UInt64) -> Bool {
    map.contains(object) || count < capacity
  }

  /// Endpoint object owning `object`, or nil when the object is not indexed.
  public func endpoint(of object: UInt64) -> UInt64? {
    guard let position = map.position(of: object) else { return nil }
    return map[position, 0]
  }

  /// Insert or replace one association atomically at record granularity.
  /// False, changing nothing, means fixed index memory is full and `object`
  /// was absent.
  @discardableResult
  public func setEndpoint(_ endpoint: UInt64, for object: UInt64) -> Bool {
    guard let position = map.insert(object) else { return false }
    map[position, 0] = endpoint
    return true
  }

  /// Remove one association. False means it was already absent.
  @discardableResult
  public func remove(_ object: UInt64) -> Bool { map.remove(object) }

  /// Move every association into empty compatible storage, leaving this
  /// index empty. False, changing nothing, when the destination cannot hold
  /// the live entries.
  @discardableResult
  public func move(into other: EndpointReverseTable) -> Bool { map.move(into: other.map) }

  /// Visit every association exactly once. Table order carries no protocol
  /// meaning.
  public func forEach(_ body: (UInt64, UInt64) -> Void) {
    map.forEachPosition { position in
      body(map.key(at: position), map[position, 0])
    }
  }

  /// Dictionary-shaped access used while the worker's remaining hosted
  /// surfaces are converted. Assigning nil removes the object. Assigning a
  /// new association when memory is full is an owner geometry error: the
  /// worker sizes each reverse index from its endpoint admission geometry.
  public subscript(object: UInt64) -> UInt64? {
    get { endpoint(of: object) }
    nonmutating set {
      if let newValue {
        guard setEndpoint(newValue, for: object) else { preconditionFailure() }
      } else {
        _ = remove(object)
      }
    }
  }
}

/// The IPv4 wire-tuple shadow owned by one dual-stack IPv6 endpoint. The
/// address word is wire order packed most-significant byte first: address
/// bytes `a.b.c.d` are `(a << 24) | (b << 16) | (c << 8) | d`. Keeping the
/// claim scalar makes it valid kernel-profile state; hosted surfaces render
/// bytes only when the port is claimed or released.
public struct EndpointShadowPortClaim: Equatable, Sendable {
  public var address: UInt32
  public var port: UInt16

  public init(address: UInt32, port: UInt16) {
    self.address = address
    self.port = port
  }
}

/// Dual-stack IPv4 shadow port claims in owner-supplied fixed words,
/// keyed by endpoint object. A dual-stack wildcard or explicitly mapped
/// IPv6 binding owns the corresponding IPv4 tuple even when the endpoint
/// was never explicitly bound; that ownership must survive as exactly as
/// the primary claim and must be released exactly once at destruction,
/// rebinding or connected-tuple migration.
///
/// The table is bounded by endpoint admission geometry. Lookup, replacement
/// and removal are exact-key operations rather than scans through unrelated
/// endpoints, and a full table refuses a new endpoint's claim before
/// mutating any existing one.
public struct EndpointShadowPortClaimTable {
  private let map: WordMap

  private static let valueWords = 2

  /// Words required for at most `capacity` endpoint shadow claims; nil for
  /// zero or a capacity outside the exact-key index bounds.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  /// Format `storage` as an empty shadow-claim table. Nil when the memory
  /// does not cover the exact layout of `capacity`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as a shadow-claim table. Nil when
  /// the storage is not a two-value exact-key map.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == Self.valueWords
    else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  /// Whether one more distinct endpoint claim can be admitted. Replacing
  /// an existing endpoint's claim reuses its record and never consumes new
  /// memory.
  public func canInsert(_ key: UInt64) -> Bool {
    map.contains(key) || count < capacity
  }

  /// The shadow claim of `key`, or nil when that endpoint owns no IPv4
  /// shadow tuple.
  public func claim(of key: UInt64) -> EndpointShadowPortClaim? {
    guard let position = map.position(of: key) else { return nil }
    return EndpointShadowPortClaim(
      address: UInt32(truncatingIfNeeded: map[position, 0]),
      port: UInt16(truncatingIfNeeded: map[position, 1]))
  }

  /// Insert or replace `key`'s claim atomically at record granularity.
  /// False, changing nothing, means fixed memory is full and `key` was
  /// absent. Replacement at capacity cannot fail.
  @discardableResult
  public func set(_ claim: EndpointShadowPortClaim, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    map[position, 0] = UInt64(claim.address)
    map[position, 1] = UInt64(claim.port)
    return true
  }

  /// Remove `key`. False means it had no shadow claim.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Remove and return `key`'s claim in one serialized worker operation.
  /// Nil means it had no shadow claim.
  public func take(_ key: UInt64) -> EndpointShadowPortClaim? {
    guard let claim = claim(of: key) else { return nil }
    _ = remove(key)
    return claim
  }

  /// Move every claim into empty compatible storage, leaving this table
  /// empty. False, changing nothing, when the destination cannot hold the
  /// live entries.
  @discardableResult
  public func move(into other: EndpointShadowPortClaimTable) -> Bool {
    map.move(into: other.map)
  }

  /// Visit every live claim exactly once. Table order carries no protocol
  /// meaning.
  public func forEach(_ body: (UInt64, EndpointShadowPortClaim) -> Void) {
    map.forEachPosition { position in
      body(
        map.key(at: position),
        EndpointShadowPortClaim(
          address: UInt32(truncatingIfNeeded: map[position, 0]),
          port: UInt16(truncatingIfNeeded: map[position, 1])))
    }
  }

  /// Dictionary-shaped access used while hosted worker surfaces are
  /// converted. Assigning nil removes the key. Assigning a new claim when
  /// fixed memory is full is owner geometry failure, because endpoint
  /// admission already proved the same bounded object count.
  public subscript(key: UInt64) -> EndpointShadowPortClaim? {
    get { claim(of: key) }
    nonmutating set {
      if let newValue {
        guard set(newValue, for: key) else { preconditionFailure() }
      } else {
        _ = remove(key)
      }
    }
  }
}

/// One endpoint's primary bound local tuple in scalar form. `high` and
/// `low` are the network-order address bytes packed most-significant byte
/// first: byte zero occupies bits 63...56 of `high`, byte seven bits
/// 7...0 of `high`, byte eight bits 63...56 of `low`, and unused trailing
/// bytes are zero. `width` is exactly four for IPv4 or sixteen for IPv6.
/// Scalar storage lets endpoint ownership participate in the kernel profile;
/// byte arrays are rendered only at hosted boundary surfaces.
public struct EndpointTupleClaim: Equatable, Sendable {
  public var high: UInt64
  public var low: UInt64
  public var width: UInt8
  public var port: UInt16

  public init?(high: UInt64, low: UInt64, width: UInt8, port: UInt16) {
    guard width == 4 || width == 16 else { return nil }
    // The representation is canonical: IPv4 occupies only the first four
    // network-order bytes, so unequal trailing padding can never make the
    // same wire tuple compare unequal.
    if width == 4 { guard high & 0xffff_ffff == 0, low == 0 else { return nil } }
    self.high = high
    self.low = low
    self.width = width
    self.port = port
  }
}

/// Primary local tuple ownership of endpoint objects in owner-supplied
/// fixed words, keyed by endpoint object. This is the endpoint-side memory
/// of the worker's tuple-ownership rule. The port-owner indexes still
/// answer overlap questions; this table answers which exact tuple one
/// endpoint owns so destruction, rebinding and connected-tuple migration
/// release precisely that claim without scanning unrelated endpoints.
///
/// Capacity is endpoint admission geometry. A full table refuses a new
/// endpoint's record before changing existing claims; replacing an existing
/// endpoint's tuple reuses its fixed record. Copies of this value name the
/// same owner storage, exactly as `WordMap` does.
public struct EndpointTupleClaimTable {
  private let map: WordMap

  private static let valueWords = 3

  /// Words required for at most `capacity` endpoint tuple claims; nil for
  /// zero or a capacity outside the exact-key index bounds.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  /// Format `storage` as an empty tuple-claim table. Nil when the memory
  /// does not cover the exact layout of `capacity`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as a tuple-claim table. Nil when
  /// the storage is not a three-value exact-key map.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == Self.valueWords
    else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  /// Whether one more distinct endpoint tuple can be admitted. Replacing
  /// an existing endpoint's tuple reuses its record and never consumes new
  /// memory.
  public func canInsert(_ key: UInt64) -> Bool {
    map.contains(key) || count < capacity
  }

  private static func facts(width: UInt8, port: UInt16) -> UInt64 {
    UInt64(width) << 16 | UInt64(port)
  }

  private static func decode(_ high: UInt64, _ low: UInt64, _ facts: UInt64)
    -> EndpointTupleClaim
  {
    guard let claim = EndpointTupleClaim(
      high: high, low: low,
      width: UInt8(truncatingIfNeeded: facts >> 16),
      port: UInt16(truncatingIfNeeded: facts))
    else { preconditionFailure() }
    return claim
  }

  /// The primary bound tuple of `key`, or nil when the endpoint is not
  /// bound. Absence is exact state; no wildcard tuple is invented.
  public func claim(of key: UInt64) -> EndpointTupleClaim? {
    guard let position = map.position(of: key) else { return nil }
    return Self.decode(map[position, 0], map[position, 1], map[position, 2])
  }

  /// Insert or replace `key`'s tuple atomically at record granularity.
  /// False, changing nothing, means fixed memory is full and `key` was
  /// absent. Replacement at capacity cannot fail.
  @discardableResult
  public func set(_ claim: EndpointTupleClaim, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    map[position, 0] = claim.high
    map[position, 1] = claim.low
    map[position, 2] = Self.facts(width: claim.width, port: claim.port)
    return true
  }

  /// Remove `key`. False means it had no tuple claim.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Remove and return `key`'s tuple in one serialized worker operation.
  /// Nil means it had no tuple claim.
  public func take(_ key: UInt64) -> EndpointTupleClaim? {
    guard let claim = claim(of: key) else { return nil }
    _ = remove(key)
    return claim
  }

  /// Move every claim into empty compatible storage, leaving this table
  /// empty. False, changing nothing, when the destination cannot hold the
  /// live entries.
  @discardableResult
  public func move(into other: EndpointTupleClaimTable) -> Bool {
    map.move(into: other.map)
  }

  /// Visit every live tuple exactly once. Table order carries no protocol
  /// meaning.
  public func forEach(_ body: (UInt64, EndpointTupleClaim) -> Void) {
    map.forEachPosition { position in
      body(map.key(at: position), Self.decode(map[position, 0], map[position, 1], map[position, 2]))
    }
  }

  /// Dictionary-shaped access used while hosted worker surfaces are
  /// converted. Assigning nil removes the key. Assigning a new tuple when
  /// fixed memory is full is owner geometry failure, because endpoint
  /// admission already proved the same bounded object count.
  public subscript(key: UInt64) -> EndpointTupleClaim? {
    get { claim(of: key) }
    nonmutating set {
      if let newValue {
        guard set(newValue, for: key) else { preconditionFailure() }
      } else {
        _ = remove(key)
      }
    }
  }
}

/// An exact-key index of scalar endpoint tuples whose values are intrusive
/// holder-chain heads. Unlike `WordMap`, the key is the complete four- or
/// sixteen-byte wire tuple, so equality never depends on a hash and a
/// collision can never conflate two addresses. The table is open addressed
/// at most half full and closed by backward-shift deletion, giving the same
/// bounded-probe behavior as `WordMap` while keeping the whole key in fixed
/// owner memory.
private struct EndpointTupleChainIndex {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 4
  private static let recordWords = 5

  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  static var capacityLimit: Int { 1 << 30 }

  static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + slots(for: capacity) * recordWords
  }

  init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed
    else { return nil }
    words = storage
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[2] = UInt64(Self.slots(for: capacity))
    words[3] = UInt64(Self.recordWords)
  }

  init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] <= UInt64(Self.capacityLimit),
      storage[3] == UInt64(Self.recordWords)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[2] == UInt64(Self.slots(for: capacity)), storage[0] <= storage[1]
    else { return nil }
    words = storage
  }

  var count: Int { Int(words[0]) }
  var capacity: Int { Int(words[1]) }
  private var slotCount: Int { Int(words[2]) }

  private func record(_ slot: Int) -> Int { Self.header + slot * Self.recordWords }

  private static func facts(width: UInt8, port: UInt16) -> UInt64 {
    UInt64(width) << 16 | UInt64(port)
  }

  private func home(high: UInt64, low: UInt64, facts: UInt64) -> Int {
    var x = high &+ 0x9e37_79b9_7f4a_7c15
    x ^= low &* 0xbf58_476d_1ce4_e5b9
    x &+= facts &* 0x94d0_49bb_1331_11eb
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(slotCount - 1))
  }

  private func matches(_ slot: Int, high: UInt64, low: UInt64, facts: UInt64) -> Bool {
    let r = record(slot)
    return words[r + 1] == high && words[r + 2] == low && words[r + 3] == facts
  }

  /// Position of the exact scalar key, or nil when absent.
  func position(high: UInt64, low: UInt64, width: UInt8, port: UInt16) -> Int? {
    let facts = Self.facts(width: width, port: port)
    var slot = home(high: high, low: low, facts: facts)
    while true {
      let r = record(slot)
      if words[r] == 0 { return nil }
      if matches(slot, high: high, low: low, facts: facts) { return slot }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  /// Insert the exact scalar key with an empty chain when absent. Nil means
  /// fixed key memory is full; existing keys reuse their record and always fit.
  func insert(high: UInt64, low: UInt64, width: UInt8, port: UInt16) -> Int? {
    let facts = Self.facts(width: width, port: port)
    var slot = home(high: high, low: low, facts: facts)
    while true {
      let r = record(slot)
      if words[r] == 0 { break }
      if matches(slot, high: high, low: low, facts: facts) { return slot }
      slot = (slot + 1) & (slotCount - 1)
    }
    guard count < capacity else { return nil }
    let r = record(slot)
    words[r] = 1
    words[r + 1] = high
    words[r + 2] = low
    words[r + 3] = facts
    words[r + 4] = 0
    words[0] += 1
    return slot
  }

  /// Remove the exact scalar key. False means it was absent.
  @discardableResult
  func remove(high: UInt64, low: UInt64, width: UInt8, port: UInt16) -> Bool {
    guard var gap = position(high: high, low: low, width: width, port: port) else { return false }
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let r = record(slot)
      if words[r] == 0 { break }
      let keyHome = home(high: words[r + 1], low: words[r + 2], facts: words[r + 3])
      let distance = (slot &- keyHome) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        let g = record(gap)
        for i in 0..<Self.recordWords { words[g + i] = words[r + i] }
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[record(gap)] = 0
    words[0] -= 1
    return true
  }

  /// The one-based holder node at the head of this key's chain; zero is empty.
  func head(at position: Int) -> Int {
    Int(words[record(position) + 4])
  }

  func setHead(_ head: Int, at position: Int) {
    words[record(position) + 4] = UInt64(head)
  }
}

/// Fixed port-ownership indexes for one worker generation. Every endpoint
/// bind inserts one doubly linked intrusive node into two indexes: the exact
/// scalar tuple chain used by same-address and wildcard overlap queries, and
/// the width+port aggregate chain a wildcard bind must inspect. A dual-stack
/// endpoint can own one primary and one shadow tuple, so node memory is
/// exactly twice endpoint admission. ReuseAddress membership is an exact-key
/// presence table bounded by endpoint admission in the same owner image.
///
/// The structure replaces the hosted worker's tuple-keyed dictionaries of
/// holder sets. Lookup still inspects only holders of the queried tuple or
/// port; unrelated endpoints and unrelated ports cost nothing. Fixed-memory
/// fullness is owner geometry failure made explicit at insertion rather than
/// lazy allocation behind the transport's back.
public struct EndpointPortOwnership {
  private let exact: EndpointTupleChainIndex
  private let owners: EndpointTupleChainIndex
  private let reuse: WordMap
  private let nodes: UnsafeMutableBufferPointer<UInt64>

  private static let header = 5
  private static let nodeHeader = 4
  private static let nodeWords = 5
  private static let previousExactWord = 1
  private static let nextExactWord = 2
  private static let previousOwnersWord = 3
  private static let nextOwnersWord = 4
  private static let endpointLimitBound = 1 << 30

  private static func nodeCapacity(endpointLimit: Int) -> Int? {
    guard endpointLimit >= 1, endpointLimit <= endpointLimitBound else { return nil }
    return endpointLimit * 2
  }

  private static func nodeStorageWords(endpointLimit: Int) -> Int? {
    guard let capacity = nodeCapacity(endpointLimit: endpointLimit) else { return nil }
    return nodeHeader + capacity * nodeWords
  }

  /// Words required for one worker generation admitting `endpointLimit`
  /// endpoint objects. Nil when the geometry is outside the fixed-memory
  /// arithmetic bounds.
  public static func storageWords(endpointLimit: Int) -> Int? {
    guard let nodeCapacity = nodeCapacity(endpointLimit: endpointLimit),
      let exactWords = EndpointTupleChainIndex.storageWords(capacity: nodeCapacity),
      let ownerWords = EndpointTupleChainIndex.storageWords(capacity: nodeCapacity),
      let reuseWords = WordMap.storageWords(capacity: endpointLimit, valueWords: 0),
      let nodeWords = nodeStorageWords(endpointLimit: endpointLimit)
    else { return nil }
    return header + exactWords + ownerWords + reuseWords + nodeWords
  }

  private static func layout(endpointLimit: Int) -> (Int, Int, Int, Int, Int)? {
    guard let nodeCapacity = nodeCapacity(endpointLimit: endpointLimit),
      let exactWords = EndpointTupleChainIndex.storageWords(capacity: nodeCapacity),
      let ownerWords = EndpointTupleChainIndex.storageWords(capacity: nodeCapacity),
      let reuseWords = WordMap.storageWords(capacity: endpointLimit, valueWords: 0),
      let nodeWords = nodeStorageWords(endpointLimit: endpointLimit)
    else { return nil }
    return (exactWords, ownerWords, reuseWords, nodeWords, nodeCapacity)
  }

  /// Format `storage` as empty port-ownership memory for one worker
  /// generation. Nil when the memory does not cover the exact measured layout.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, endpointLimit: Int) {
    guard let layout = Self.layout(endpointLimit: endpointLimit),
      let needed = Self.storageWords(endpointLimit: endpointLimit), storage.count >= needed
    else { return nil }
    let (exactWords, ownerWords, reuseWords, nodeWords, nodeCapacity) = layout
    storage[0] = UInt64(endpointLimit)
    storage[1] = UInt64(exactWords)
    storage[2] = UInt64(ownerWords)
    storage[3] = UInt64(reuseWords)
    storage[4] = UInt64(nodeWords)
    var at = Self.header
    let exactStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + exactWords])
    at += exactWords
    let ownerStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + ownerWords])
    at += ownerWords
    let reuseStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + reuseWords])
    at += reuseWords
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + nodeWords])
    guard let exact = EndpointTupleChainIndex(formatting: exactStorage, capacity: nodeCapacity),
      let owners = EndpointTupleChainIndex(formatting: ownerStorage, capacity: nodeCapacity),
      let reuse = WordMap(formatting: reuseStorage, capacity: endpointLimit, valueWords: 0)
    else { return nil }
    self.exact = exact
    self.owners = owners
    self.reuse = reuse
    nodes = nodeStorage
    nodes[0] = UInt64(nodeCapacity)
    nodes[1] = 0
    nodes[2] = 1
    nodes[3] = 0
    for index in 0..<nodeCapacity {
      let r = Self.nodeRecord(index + 1)
      for word in 0..<Self.nodeWords { nodes[r + word] = 0 }
      nodes[r + Self.nextExactWord] = index + 1 == nodeCapacity ? 0 : UInt64(index + 2)
    }
  }

  /// Attach storage already formatted as endpoint port ownership. Nil when
  /// the section headers do not describe the exact layout of their endpoint
  /// geometry.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] <= UInt64(Int.max) else { return nil }
    let endpointLimit = Int(storage[0])
    guard let layout = Self.layout(endpointLimit: endpointLimit),
      let needed = Self.storageWords(endpointLimit: endpointLimit), storage.count >= needed
    else { return nil }
    let (exactWords, ownerWords, reuseWords, nodeWords, nodeCapacity) = layout
    guard storage[1] == UInt64(exactWords), storage[2] == UInt64(ownerWords),
      storage[3] == UInt64(reuseWords), storage[4] == UInt64(nodeWords)
    else { return nil }
    var at = Self.header
    let exactStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + exactWords])
    at += exactWords
    let ownerStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + ownerWords])
    at += ownerWords
    let reuseStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + reuseWords])
    at += reuseWords
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(rebasing: storage[at..<at + nodeWords])
    guard let exact = EndpointTupleChainIndex(attaching: exactStorage),
      let owners = EndpointTupleChainIndex(attaching: ownerStorage),
      let reuse = WordMap(attaching: reuseStorage), reuse.valueWords == 0,
      exact.capacity == nodeCapacity, owners.capacity == nodeCapacity,
      reuse.capacity == endpointLimit,
      nodeStorage.count >= Self.nodeHeader, nodeStorage[0] == UInt64(nodeCapacity),
      nodeStorage[1] <= nodeStorage[0], nodeStorage[2] <= nodeStorage[0]
    else { return nil }
    self.exact = exact
    self.owners = owners
    self.reuse = reuse
    nodes = nodeStorage
  }

  private static func nodeRecord(_ id: Int) -> Int { nodeHeader + (id - 1) * nodeWords }

  private func node(_ id: Int, _ word: Int) -> UInt64 {
    nodes[Self.nodeRecord(id) + word]
  }

  private func setNode(_ id: Int, _ word: Int, _ value: UInt64) {
    nodes[Self.nodeRecord(id) + word] = value
  }

  private var nodeCapacity: Int { Int(nodes[0]) }

  /// Live tuple claims, counting a dual-stack shadow separately from its
  /// primary tuple exactly as port ownership does.
  public var claimCount: Int { Int(nodes[1]) }

  /// Maximum simultaneous tuple claims: one primary and one dual-stack
  /// shadow per admitted endpoint.
  public var claimCapacity: Int { nodeCapacity }

  /// Whether one more tuple claim fits. Distinct index keys can never be
  /// fuller than claim nodes because every key is introduced by a claim.
  public var canInsertClaim: Bool { claimCount < claimCapacity }

  /// Set or clear ReuseAddress membership. False means fixed endpoint
  /// admission memory cannot admit a new marked endpoint; worker geometry
  /// sizes this table to endpoint admission, so live endpoints never reach it.
  @discardableResult
  public func setReuse(_ endpoint: UInt64, _ enabled: Bool) -> Bool {
    if enabled { return reuse.insert(endpoint) != nil }
    _ = reuse.remove(endpoint)
    return true
  }

  /// Whether the endpoint currently carries ReuseAddress.
  public func reusesAddress(_ endpoint: UInt64) -> Bool { reuse.contains(endpoint) }

  private func reuseShares(_ first: UInt64, _ second: UInt64) -> Bool {
    reuse.contains(first) && reuse.contains(second)
  }

  private func chainConflicts(
    head: Int, endpoint: UInt64, nextWord: Int, strict: Bool
  ) -> Bool {
    var nodeId = head
    while nodeId != 0 {
      let holder = node(nodeId, 0)
      if holder != endpoint, strict || !reuseShares(endpoint, holder) { return true }
      nodeId = Int(node(nodeId, nextWord))
    }
    return false
  }

  /// Whether claiming `claim` for `endpoint` would conflict under socket
  /// wildcard-overlap rules. Strict conflict is listener semantics;
  /// non-strict sharing requires ReuseAddress on both endpoints.
  public func conflict(endpoint: UInt64, claim: EndpointTupleClaim, strict: Bool) -> Bool {
    if claim.high == 0, claim.low == 0 {
      guard let position = owners.position(
        high: 0, low: 0, width: claim.width, port: claim.port)
      else { return false }
      return chainConflicts(
        head: owners.head(at: position), endpoint: endpoint,
        nextWord: Self.nextOwnersWord, strict: strict)
    }
    if let position = exact.position(
      high: claim.high, low: claim.low, width: claim.width, port: claim.port),
      chainConflicts(
        head: exact.head(at: position), endpoint: endpoint,
        nextWord: Self.nextExactWord, strict: strict)
    { return true }
    guard let wildcard = exact.position(
      high: 0, low: 0, width: claim.width, port: claim.port)
    else { return false }
    return chainConflicts(
      head: exact.head(at: wildcard), endpoint: endpoint,
      nextWord: Self.nextExactWord, strict: strict)
  }

  /// Whether `endpoint` already owns this exact tuple in the index.
  public func owns(_ endpoint: UInt64, claim: EndpointTupleClaim) -> Bool {
    guard let position = exact.position(
      high: claim.high, low: claim.low, width: claim.width, port: claim.port)
    else { return false }
    var nodeId = exact.head(at: position)
    while nodeId != 0 {
      if node(nodeId, 0) == endpoint { return true }
      nodeId = Int(node(nodeId, Self.nextExactWord))
    }
    return false
  }

  /// Insert one endpoint tuple claim into both ownership indexes. False,
  /// changing nothing, means the endpoint already owns the exact tuple or
  /// fixed claim memory is full.
  @discardableResult
  public func insert(endpoint: UInt64, claim: EndpointTupleClaim) -> Bool {
    guard canInsertClaim, !owns(endpoint, claim: claim) else { return false }
    let free = Int(nodes[2])
    guard free != 0 else { return false }
    let nextFree = node(free, Self.nextExactWord)
    nodes[2] = nextFree
    nodes[1] += 1
    setNode(free, 0, endpoint)
    setNode(free, Self.previousExactWord, 0)
    setNode(free, Self.nextExactWord, 0)
    setNode(free, Self.previousOwnersWord, 0)
    setNode(free, Self.nextOwnersWord, 0)

    guard let exactPosition = exact.insert(
      high: claim.high, low: claim.low, width: claim.width, port: claim.port)
    else { preconditionFailure() }
    let exactOldHead = exact.head(at: exactPosition)
    setNode(free, Self.nextExactWord, UInt64(exactOldHead))
    if exactOldHead != 0 { setNode(exactOldHead, Self.previousExactWord, UInt64(free)) }
    exact.setHead(free, at: exactPosition)
    guard let ownerPosition = owners.insert(
      high: 0, low: 0, width: claim.width, port: claim.port)
    else { preconditionFailure() }
    let ownerOldHead = owners.head(at: ownerPosition)
    setNode(free, Self.nextOwnersWord, UInt64(ownerOldHead))
    if ownerOldHead != 0 { setNode(ownerOldHead, Self.previousOwnersWord, UInt64(free)) }
    owners.setHead(free, at: ownerPosition)
    return true
  }

  /// Remove one endpoint tuple claim exactly once. False means that exact
  /// endpoint ownership was absent. The removal unlinks the same intrusive
  /// node from both indexes before returning it to the fixed free list.
  @discardableResult
  public func remove(endpoint: UInt64, claim: EndpointTupleClaim) -> Bool {
    guard let exactPosition = exact.position(
      high: claim.high, low: claim.low, width: claim.width, port: claim.port)
    else { return false }
    var nodeId = exact.head(at: exactPosition)
    var found = 0
    while nodeId != 0 {
      if node(nodeId, 0) == endpoint {
        found = nodeId
        break
      }
      nodeId = Int(node(nodeId, Self.nextExactWord))
    }
    guard found != 0 else { return false }

    let exactPrevious = Int(node(found, Self.previousExactWord))
    let exactNext = Int(node(found, Self.nextExactWord))
    if exactPrevious == 0 {
      exact.setHead(exactNext, at: exactPosition)
    } else {
      setNode(exactPrevious, Self.nextExactWord, UInt64(exactNext))
    }
    if exactNext != 0 { setNode(exactNext, Self.previousExactWord, UInt64(exactPrevious)) }
    if exact.head(at: exactPosition) == 0 {
      _ = exact.remove(high: claim.high, low: claim.low, width: claim.width, port: claim.port)
    }

    guard let ownerPosition = owners.position(
      high: 0, low: 0, width: claim.width, port: claim.port)
    else { preconditionFailure() }
    let ownerPrevious = Int(node(found, Self.previousOwnersWord))
    let ownerNext = Int(node(found, Self.nextOwnersWord))
    if ownerPrevious == 0 {
      owners.setHead(ownerNext, at: ownerPosition)
    } else {
      setNode(ownerPrevious, Self.nextOwnersWord, UInt64(ownerNext))
    }
    if ownerNext != 0 { setNode(ownerNext, Self.previousOwnersWord, UInt64(ownerPrevious)) }
    if owners.head(at: ownerPosition) == 0 {
      _ = owners.remove(high: 0, low: 0, width: claim.width, port: claim.port)
    }

    for word in 0..<Self.nodeWords { setNode(found, word, 0) }
    setNode(found, Self.nextExactWord, nodes[2])
    nodes[2] = UInt64(found)
    nodes[1] -= 1
    return true
  }

  /// Number of endpoints owning one exact tuple. This diagnostic traversal
  /// is confined to that tuple's chain; unrelated endpoint population is not
  /// inspected.
  public func exactHolderCount(_ claim: EndpointTupleClaim) -> Int {
    guard let position = exact.position(
      high: claim.high, low: claim.low, width: claim.width, port: claim.port)
    else { return 0 }
    var count = 0
    var nodeId = exact.head(at: position)
    while nodeId != 0 {
      count += 1
      nodeId = Int(node(nodeId, Self.nextExactWord))
    }
    return count
  }

  /// Number of endpoints owning any address on one width+port. This is the
  /// aggregate chain a wildcard claim inspects.
  public func portHolderCount(width: UInt8, port: UInt16) -> Int {
    guard let position = owners.position(high: 0, low: 0, width: width, port: port)
    else { return 0 }
    var count = 0
    var nodeId = owners.head(at: position)
    while nodeId != 0 {
      count += 1
      nodeId = Int(node(nodeId, Self.nextOwnersWord))
    }
    return count
  }
}

/// The immutable creation facts and pre-bind IPv6-only override of one
/// endpoint object. Family and protocol are endpoint identity, not facts
/// inferred from traffic; `dualStack` is meaningful only for IPv6 TCP/UDP
/// endpoints. `ipV6OnlyOverride` is nil until the application explicitly
/// mutates the pre-bind option, preserving the difference between absence
/// and an explicit false that enables dual-stack behavior. `background` is
/// the immutable creation-time QoS fact inherited once by an accepted stream
/// before that stream's object is published.
public struct EndpointMetadata: Equatable, Sendable {
  public var family: UInt32
  public var proto: UInt32
  public var dualStack: Bool
  public var ipV6OnlyOverride: Bool?
  /// Whether the creating thread's QoS class was Background. This is part
  /// of creation identity and never becomes independent endpoint memory.
  public var background: Bool

  public init(
    family: UInt32, proto: UInt32, dualStack: Bool, ipV6OnlyOverride: Bool? = nil,
    background: Bool = false
  ) {
    self.family = family
    self.proto = proto
    self.dualStack = dualStack
    self.ipV6OnlyOverride = ipV6OnlyOverride
    self.background = background
  }
}

/// Endpoint creation metadata in owner-supplied fixed words. This table is
/// keyed by endpoint object and bounded by the same endpoint-admission
/// geometry as `EndpointBindingTable`, so creating an endpoint cannot grow
/// hidden metadata memory after admission succeeds.
public struct EndpointMetadataTable {
  private let map: WordMap

  private static let valueWords = 2

  /// Words required for at most `capacity` endpoint metadata records.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  /// Format `storage` as an empty metadata table.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as endpoint metadata.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == Self.valueWords
    else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  private static func encode(_ metadata: EndpointMetadata) -> (UInt64, UInt64) {
    let overrideBits: UInt64
    if let only = metadata.ipV6OnlyOverride {
      overrideBits = only ? 2 : 1
    } else {
      overrideBits = 0
    }
    return (
      UInt64(metadata.family) | UInt64(metadata.proto) << 32,
      (metadata.dualStack ? 1 : 0) | overrideBits << 1 | (metadata.background ? 8 : 0)
    )
  }

  private static func decode(_ first: UInt64, _ second: UInt64) -> EndpointMetadata {
    let overrideBits = (second >> 1) & 3
    let override: Bool? = overrideBits == 0 ? nil : overrideBits == 2
    return EndpointMetadata(
      family: UInt32(truncatingIfNeeded: first),
      proto: UInt32(truncatingIfNeeded: first >> 32),
      dualStack: second & 1 != 0,
      ipV6OnlyOverride: override,
      background: second & 8 != 0)
  }

  /// Metadata of `key`, or nil when no such endpoint exists.
  public func metadata(of key: UInt64) -> EndpointMetadata? {
    guard let position = map.position(of: key) else { return nil }
    return Self.decode(map[position, 0], map[position, 1])
  }

  /// Insert or replace metadata atomically at record granularity. False,
  /// changing nothing, means the fixed table is full and `key` was absent.
  @discardableResult
  public func set(_ metadata: EndpointMetadata, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    let encoded = Self.encode(metadata)
    map[position, 0] = encoded.0
    map[position, 1] = encoded.1
    return true
  }

  /// Change only the pre-bind IPv6-only override. False means the endpoint
  /// has no metadata record; the override never exists independently of
  /// creation identity.
  @discardableResult
  public func setIpV6OnlyOverride(_ only: Bool, for key: UInt64) -> Bool {
    guard let position = map.position(of: key) else { return false }
    var metadata = Self.decode(map[position, 0], map[position, 1])
    metadata.ipV6OnlyOverride = only
    let encoded = Self.encode(metadata)
    map[position, 0] = encoded.0
    map[position, 1] = encoded.1
    return true
  }

  /// Remove `key`. False means it was already absent.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Dictionary-shaped access used while hosted worker surfaces are
  /// converted. Assigning nil removes the key. Assigning a new record when
  /// fixed memory is full is owner geometry failure, because endpoint
  /// admission already proved the same bounded object count.
  public subscript(key: UInt64) -> EndpointMetadata? {
    get { metadata(of: key) }
    nonmutating set {
      if let newValue {
        guard set(newValue, for: key) else { preconditionFailure() }
      } else {
        _ = remove(key)
      }
    }
  }
}

/// The joint KeepAlive value carried by the stream endpoint option. Times
/// are nanoseconds in the mechanism surface; the numbered socket knobs keep
/// their separate second-unit parameter state in `EndpointOptionState`.
public struct EndpointPendingKeepAlive: Equatable, Sendable {
  public var idle: UInt64
  public var interval: UInt64
  public var count: UInt64

  public init(idle: UInt64, interval: UInt64, count: UInt64) {
    self.idle = idle
    self.interval = interval
    self.count = count
  }
}

/// Stream options chosen before connection or listener creation. Presence is exact: an
/// absent option inherits mechanism defaults, while a present false or zero
/// is an application choice. Each option is last-set-wins; keeping one joint
/// record per endpoint means repeated mutation never grows memory.
public struct EndpointPendingTcpOptions: Equatable, Sendable {
  /// NoDelay, when the application has chosen it.
  public var noDelay: Bool?
  /// Joint KeepAlive idle, interval and probe count, when chosen.
  public var keepAlive: EndpointPendingKeepAlive?
  /// RFC 5482 user-timeout ceiling in nanoseconds, when chosen.
  public var userTimeout: UInt64?
  /// RFC 7413 Fast Open enable, when chosen.
  public var tcpFastOpen: Bool?

  public init(
    noDelay: Bool? = nil, keepAlive: EndpointPendingKeepAlive? = nil,
    userTimeout: UInt64? = nil, tcpFastOpen: Bool? = nil
  ) {
    self.noDelay = noDelay
    self.keepAlive = keepAlive
    self.userTimeout = userTimeout
    self.tcpFastOpen = tcpFastOpen
  }
}

/// The application-visible KeepAlive parameter template in the numbered
/// option's units: idle and interval in seconds and count as a probe count.
/// The enable bit is independent so disabling probes does not erase the
/// configured parameters.
public struct EndpointKeepAliveParameters: Equatable, Sendable {
  public var idle: UInt32
  public var interval: UInt32
  public var count: UInt32
  public var enabled: Bool

  public init(idle: UInt32, interval: UInt32, count: UInt32, enabled: Bool) {
    self.idle = idle
    self.interval = interval
    self.count = count
    self.enabled = enabled
  }
}

/// All small per-endpoint option facts whose memory must be fixed kernel
/// state rather than hosted dictionaries. Optional scalar fields preserve
/// the difference between absence and an explicitly configured value where
/// that difference affects inheritance or later fallback. Boolean fields
/// are false by default and need no presence bit.
///
/// `bindToInterface` is the inline fixed-size interface identity. Clearing
/// the option is absence, never a retained variable-length byte array.
public struct EndpointOptionState: Equatable, Sendable {
  /// Pre-handshake TCP option choices held until the worker consumes them.
  public var pendingTcp: EndpointPendingTcpOptions
  /// Numbered KeepAlive knob accumulation, present after the first mutation.
  public var keepAliveParameters: EndpointKeepAliveParameters?
  /// SO_BROADCAST-style limited-broadcast permission.
  public var broadcast: Bool
  /// Explicit DSCP mark. Nil is the zero default.
  public var dscp: UInt8?
  /// Explicit TTL/hop limit. Nil is the composition default.
  public var hopLimit: UInt8?
  /// Whether datagram receive completions carry admission timestamps.
  public var receiveTimestamps: Bool
  /// Stream orphan abort deadline in seconds. Nil is the zero default.
  public var lingerSeconds: UInt32?
  /// Exact interface constraint, or nil when unconstrained.
  public var bindToInterface: InterfaceName?
  /// Configured stream receive memory in bytes.
  public var streamReceiveBuffer: UInt32?
  /// Configured stream send memory in bytes.
  public var streamSendBuffer: UInt32?
  /// Configured datagram receive queue bytes.
  public var datagramReceiveBuffer: UInt32?
  /// Configured datagram send queue bytes.
  public var datagramSendBuffer: UInt32?
  /// Configured raw/ICMP receive queue bytes.
  public var rawReceiveBuffer: UInt32?
  /// Whether this datagram endpoint receives extended ICMP errors.
  public var receiveErrorQueue: Bool

  public init(
    pendingTcp: EndpointPendingTcpOptions = EndpointPendingTcpOptions(),
    keepAliveParameters: EndpointKeepAliveParameters? = nil,
    broadcast: Bool = false,
    dscp: UInt8? = nil,
    hopLimit: UInt8? = nil,
    receiveTimestamps: Bool = false,
    lingerSeconds: UInt32? = nil,
    bindToInterface: InterfaceName? = nil,
    streamReceiveBuffer: UInt32? = nil,
    streamSendBuffer: UInt32? = nil,
    datagramReceiveBuffer: UInt32? = nil,
    datagramSendBuffer: UInt32? = nil,
    rawReceiveBuffer: UInt32? = nil,
    receiveErrorQueue: Bool = false
  ) {
    self.pendingTcp = pendingTcp
    self.keepAliveParameters = keepAliveParameters
    self.broadcast = broadcast
    self.dscp = dscp
    self.hopLimit = hopLimit
    self.receiveTimestamps = receiveTimestamps
    self.lingerSeconds = lingerSeconds
    self.bindToInterface = bindToInterface
    self.streamReceiveBuffer = streamReceiveBuffer
    self.streamSendBuffer = streamSendBuffer
    self.datagramReceiveBuffer = datagramReceiveBuffer
    self.datagramSendBuffer = datagramSendBuffer
    self.rawReceiveBuffer = rawReceiveBuffer
    self.receiveErrorQueue = receiveErrorQueue
  }

  /// Whether no option fact is present. The owner canonically removes empty
  /// records so clearing the last option returns its fixed record immediately.
  public var isEmpty: Bool { self == EndpointOptionState() }
}

/// Per-endpoint option state in owner-supplied fixed words (decision
/// NET-143). One exact-key record has room for every small option fact of
/// one endpoint, so mutation is bounded by endpoint admission rather than by
/// how often an application sets options. Lookup and replacement cost the
/// same short exact-key probe whatever unrelated endpoints hold, and removal
/// releases every option fact of a destroyed endpoint atomically.
///
/// Copies of this value name the same owner storage, exactly as `WordMap`
/// does. The record encoding is private; callers use `EndpointOptionState`.
public struct EndpointOptionStateTable {
  private let map: WordMap

  private static let valueWords = 14

  private static let noDelayPresent: UInt64 = 1 << 0
  private static let noDelayValue: UInt64 = 1 << 1
  private static let pendingKeepAlivePresent: UInt64 = 1 << 2
  private static let userTimeoutPresent: UInt64 = 1 << 3
  private static let tcpFastOpenPresent: UInt64 = 1 << 4
  private static let tcpFastOpenValue: UInt64 = 1 << 5
  private static let keepAliveParametersPresent: UInt64 = 1 << 6
  private static let keepAliveEnabled: UInt64 = 1 << 7
  private static let broadcast: UInt64 = 1 << 8
  private static let dscpPresent: UInt64 = 1 << 9
  private static let hopLimitPresent: UInt64 = 1 << 10
  private static let receiveTimestamps: UInt64 = 1 << 11
  private static let lingerPresent: UInt64 = 1 << 12
  private static let bindToInterfacePresent: UInt64 = 1 << 13
  private static let streamReceivePresent: UInt64 = 1 << 14
  private static let streamSendPresent: UInt64 = 1 << 15
  private static let datagramReceivePresent: UInt64 = 1 << 16
  private static let datagramSendPresent: UInt64 = 1 << 17
  private static let rawReceivePresent: UInt64 = 1 << 18
  private static let receiveErrorQueue: UInt64 = 1 << 19

  /// Words required for at most `capacity` endpoint option records; nil for
  /// zero or a capacity outside the exact-key index bounds.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  /// Format `storage` as an empty endpoint option table. Nil when the
  /// memory does not cover the exact layout of `capacity`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as an endpoint option table. Nil
  /// when the storage is not a fourteen-value exact-key map.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == Self.valueWords
    else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  /// Whether one more distinct endpoint record can be admitted. Replacing
  /// an existing endpoint's record reuses fixed memory and never consumes
  /// new capacity.
  public func canInsert(_ key: UInt64) -> Bool {
    map.contains(key) || count < capacity
  }

  private static func facts(_ state: EndpointOptionState) -> UInt64 {
    var facts: UInt64 = 0
    if let noDelay = state.pendingTcp.noDelay {
      facts |= noDelayPresent
      if noDelay { facts |= noDelayValue }
    }
    if state.pendingTcp.keepAlive != nil { facts |= pendingKeepAlivePresent }
    if state.pendingTcp.userTimeout != nil { facts |= userTimeoutPresent }
    if let fastOpen = state.pendingTcp.tcpFastOpen {
      facts |= tcpFastOpenPresent
      if fastOpen { facts |= tcpFastOpenValue }
    }
    if let parameters = state.keepAliveParameters {
      facts |= keepAliveParametersPresent
      if parameters.enabled { facts |= keepAliveEnabled }
    }
    if state.broadcast { facts |= broadcast }
    if let dscp = state.dscp {
      facts |= dscpPresent | UInt64(dscp) << 32
    }
    if let hopLimit = state.hopLimit {
      facts |= hopLimitPresent | UInt64(hopLimit) << 40
    }
    if state.receiveTimestamps { facts |= receiveTimestamps }
    if state.lingerSeconds != nil { facts |= lingerPresent }
    if let interface = state.bindToInterface {
      facts |= bindToInterfacePresent | UInt64(interface.count) << 20
    }
    if state.streamReceiveBuffer != nil { facts |= streamReceivePresent }
    if state.streamSendBuffer != nil { facts |= streamSendPresent }
    if state.datagramReceiveBuffer != nil { facts |= datagramReceivePresent }
    if state.datagramSendBuffer != nil { facts |= datagramSendPresent }
    if state.rawReceiveBuffer != nil { facts |= rawReceivePresent }
    if state.receiveErrorQueue { facts |= receiveErrorQueue }
    return facts
  }

  private static func decode(
    _ facts: UInt64, _ keepAliveIdle: UInt64, _ keepAliveInterval: UInt64,
    _ pendingCount: UInt64, _ userTimeout: UInt64, _ parameterTimes: UInt64,
    _ parameterCountAndLinger: UInt64, _ streamBuffers: UInt64,
    _ datagramBuffers: UInt64, _ rawReceiveBuffer: UInt64,
    _ interface0: UInt64, _ interface1: UInt64, _ interface2: UInt64, _ interface3: UInt64
  ) -> EndpointOptionState {
    var pending = EndpointPendingTcpOptions()
    if facts & noDelayPresent != 0 { pending.noDelay = facts & noDelayValue != 0 }
    if facts & pendingKeepAlivePresent != 0 {
      pending.keepAlive = EndpointPendingKeepAlive(
        idle: keepAliveIdle, interval: keepAliveInterval, count: pendingCount)
    }
    if facts & userTimeoutPresent != 0 { pending.userTimeout = userTimeout }
    if facts & tcpFastOpenPresent != 0 { pending.tcpFastOpen = facts & tcpFastOpenValue != 0 }

    var parameters: EndpointKeepAliveParameters?
    if facts & keepAliveParametersPresent != 0 {
      parameters = EndpointKeepAliveParameters(
        idle: UInt32(truncatingIfNeeded: parameterTimes),
        interval: UInt32(truncatingIfNeeded: parameterTimes >> 32),
        count: UInt32(truncatingIfNeeded: parameterCountAndLinger),
        enabled: facts & keepAliveEnabled != 0)
    }

    var interface: InterfaceName?
    if facts & bindToInterfacePresent != 0 {
      guard let name = InterfaceName(
        storageWords: (interface0, interface1, interface2, interface3),
        count: Int((facts >> 20) & 0x3f))
      else { preconditionFailure() }
      interface = name
    }

    return EndpointOptionState(
      pendingTcp: pending,
      keepAliveParameters: parameters,
      broadcast: facts & broadcast != 0,
      dscp: facts & dscpPresent == 0 ? nil : UInt8(truncatingIfNeeded: facts >> 32),
      hopLimit: facts & hopLimitPresent == 0 ? nil : UInt8(truncatingIfNeeded: facts >> 40),
      receiveTimestamps: facts & receiveTimestamps != 0,
      lingerSeconds: facts & lingerPresent == 0
        ? nil : UInt32(truncatingIfNeeded: parameterCountAndLinger >> 32),
      bindToInterface: interface,
      streamReceiveBuffer: facts & streamReceivePresent == 0
        ? nil : UInt32(truncatingIfNeeded: streamBuffers),
      streamSendBuffer: facts & streamSendPresent == 0
        ? nil : UInt32(truncatingIfNeeded: streamBuffers >> 32),
      datagramReceiveBuffer: facts & datagramReceivePresent == 0
        ? nil : UInt32(truncatingIfNeeded: datagramBuffers),
      datagramSendBuffer: facts & datagramSendPresent == 0
        ? nil : UInt32(truncatingIfNeeded: datagramBuffers >> 32),
      rawReceiveBuffer: facts & rawReceivePresent == 0
        ? nil : UInt32(truncatingIfNeeded: rawReceiveBuffer),
      receiveErrorQueue: facts & receiveErrorQueue != 0)
  }

  /// The complete option state of `key`, or nil when no record exists.
  public func state(of key: UInt64) -> EndpointOptionState? {
    guard let position = map.position(of: key) else { return nil }
    return Self.decode(
      map[position, 0], map[position, 1], map[position, 2], map[position, 3],
      map[position, 4], map[position, 5], map[position, 6], map[position, 7],
      map[position, 8], map[position, 9], map[position, 10], map[position, 11],
      map[position, 12], map[position, 13])
  }

  /// Insert or replace the complete record atomically at record granularity.
  /// False, changing nothing, means fixed memory is full and `key` was
  /// absent. Replacing an existing endpoint at capacity cannot fail.
  @discardableResult
  public func set(_ state: EndpointOptionState, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    let interfaceWords = state.bindToInterface?.storageWords ?? (0, 0, 0, 0)
    let parameters = state.keepAliveParameters
    map[position, 0] = Self.facts(state)
    map[position, 1] = state.pendingTcp.keepAlive?.idle ?? 0
    map[position, 2] = state.pendingTcp.keepAlive?.interval ?? 0
    map[position, 3] = state.pendingTcp.keepAlive?.count ?? 0
    map[position, 4] = state.pendingTcp.userTimeout ?? 0
    map[position, 5] = UInt64(parameters?.idle ?? 0) | UInt64(parameters?.interval ?? 0) << 32
    map[position, 6] = UInt64(parameters?.count ?? 0) | UInt64(state.lingerSeconds ?? 0) << 32
    map[position, 7] = UInt64(state.streamReceiveBuffer ?? 0) | UInt64(state.streamSendBuffer ?? 0) << 32
    map[position, 8] = UInt64(state.datagramReceiveBuffer ?? 0) | UInt64(state.datagramSendBuffer ?? 0) << 32
    map[position, 9] = UInt64(state.rawReceiveBuffer ?? 0)
    map[position, 10] = interfaceWords.0
    map[position, 11] = interfaceWords.1
    map[position, 12] = interfaceWords.2
    map[position, 13] = interfaceWords.3
    return true
  }

  /// Remove `key`. False means it was already absent.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Move every record into empty compatible storage, leaving this table
  /// empty. False, changing nothing, when the destination cannot hold the
  /// live entries.
  @discardableResult
  public func move(into other: EndpointOptionStateTable) -> Bool { map.move(into: other.map) }

  /// Visit every live endpoint option record exactly once. Table order is
  /// probe order and carries no option or endpoint lifecycle meaning.
  public func forEach(_ body: (UInt64, EndpointOptionState) -> Void) {
    map.forEachPosition { position in
      guard let state = state(of: map.key(at: position)) else { preconditionFailure() }
      body(map.key(at: position), state)
    }
  }

  /// Dictionary-shaped access used while the hosted worker finishes its
  /// conversion. Assigning nil removes the endpoint's record. Assigning a
  /// new record when memory is full is owner geometry failure because the
  /// table is sized by endpoint admission.
  public subscript(key: UInt64) -> EndpointOptionState? {
    get { state(of: key) }
    nonmutating set {
      if let newValue {
        guard set(newValue, for: key) else { preconditionFailure() }
      } else {
        _ = remove(key)
      }
    }
  }
}

/// Worker-local endpoint facts that are neither binding nor socket option
/// state: Background attribution, local read shutdown and the latest rendered
/// readiness word. `lastSignaled` is optional because absence means the first
/// rendering must publish even when the computed bits are zero.
public struct EndpointLocalState: Equatable, Sendable {
  public var background: Bool
  public var readShut: Bool
  public var lastSignaled: UInt32?

  public init(background: Bool = false, readShut: Bool = false, lastSignaled: UInt32? = nil) {
    self.background = background
    self.readShut = readShut
    self.lastSignaled = lastSignaled
  }

  /// Whether no local fact is present. Owners canonically remove empty
  /// records so clearing flags returns fixed memory immediately.
  public var isEmpty: Bool { self == EndpointLocalState() }
}

/// Per-endpoint local state in owner-supplied fixed words (decision NET-148).
/// One exact-key word per endpoint carries every flag and the optional
/// readiness snapshot. Mutation cost is the same short exact-key probe
/// however many unrelated endpoints exist, and destroying an endpoint removes
/// every local fact atomically.
public struct EndpointLocalStateTable {
  private let map: WordMap

  private static let valueWords = 1
  private static let background: UInt64 = 1 << 32
  private static let readShut: UInt64 = 1 << 33
  private static let lastSignaledPresent: UInt64 = 1 << 34

  /// Words required for at most `capacity` endpoint local-state records.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  /// Format `storage` as an empty local-state table.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    self.map = map
  }

  /// Attach storage already formatted as a local-state table.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == Self.valueWords else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }

  private static func word(_ state: EndpointLocalState) -> UInt64 {
    var word = UInt64(state.lastSignaled ?? 0)
    if state.lastSignaled != nil { word |= lastSignaledPresent }
    if state.background { word |= background }
    if state.readShut { word |= readShut }
    return word
  }

  private static func state(_ word: UInt64) -> EndpointLocalState {
    EndpointLocalState(
      background: word & background != 0,
      readShut: word & readShut != 0,
      lastSignaled: word & lastSignaledPresent == 0 ? nil : UInt32(truncatingIfNeeded: word))
  }

  /// The complete state of `key`, or nil when no non-default fact exists.
  public func state(of key: UInt64) -> EndpointLocalState? {
    guard let position = map.position(of: key) else { return nil }
    return Self.state(map[position, 0])
  }

  /// Insert or replace one complete state atomically at record granularity.
  /// False, changing nothing, means fixed memory is full and `key` was absent.
  @discardableResult
  public func set(_ state: EndpointLocalState, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    map[position, 0] = Self.word(state)
    return true
  }

  /// Remove every local fact of `key`. False when no record existed.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Move every record into empty compatible storage, leaving this table
  /// empty. False, changing nothing, when the destination cannot hold them.
  @discardableResult
  public func move(into other: EndpointLocalStateTable) -> Bool { map.move(into: other.map) }

  /// Visit every live record exactly once. Table order is probe order and
  /// carries no endpoint lifecycle meaning.
  public func forEach(_ body: (UInt64, EndpointLocalState) -> Void) {
    map.forEachPosition { position in
      body(map.key(at: position), Self.state(map[position, 0]))
    }
  }

  /// Dictionary-shaped access used by the hosted worker. Assigning nil
  /// removes the endpoint's record. Capacity refusal is owner geometry
  /// failure because the table is sized by endpoint admission.
  public subscript(key: UInt64) -> EndpointLocalState? {
    get { state(of: key) }
    nonmutating set {
      if let newValue {
        guard set(newValue, for: key) else { preconditionFailure() }
      } else {
        _ = remove(key)
      }
    }
  }
}


/// The ordered set of endpoints whose readiness rendering is dirty, in
/// owner-supplied fixed words. Marking the same endpoint twice is idempotent,
/// destruction can remove it from the middle of the queue, and draining pops
/// the oldest invalidation first. A doubly linked exact-key queue keeps every
/// one of those operations constant however many unrelated endpoints exist;
/// no readiness pass scans the endpoint table.
///
/// Storage layout, in 64-bit words:
///   0 head-present flag, 1 head endpoint key,
///   2 tail-present flag, 3 tail endpoint key,
///   then a four-value-word `WordMap` keyed by endpoint. The values are the
///   previous presence flag, previous key, next presence flag and next key.
///   Presence flags keep every endpoint key, including zero, exact.
/// Copies of this value name the same owner storage.
public struct EndpointSignalDirtyTable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let map: WordMap

  private static let header = 4
  private static let valueWords = 4

  /// Words required for at most `capacity` simultaneously dirty endpoints.
  public static func storageWords(capacity: Int) -> Int? {
    guard let mapWords = WordMap.storageWords(capacity: capacity, valueWords: valueWords)
    else { return nil }
    guard mapWords <= Int.max - header else { return nil }
    return header + mapWords
  }

  private static func mapStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = WordMap.storageWords(capacity: capacity, valueWords: valueWords),
      let base = words.baseAddress, words.count >= header + count
    else { return nil }
    return UnsafeMutableBufferPointer(start: base.advanced(by: header), count: count)
  }

  /// Format `storage` as an empty dirty-invalidation queue.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      let mapStorage = Self.mapStorage(storage, capacity: capacity),
      let map = WordMap(formatting: mapStorage, capacity: capacity, valueWords: Self.valueWords)
    else { return nil }
    words = storage
    self.map = map
    for i in 0..<Self.header { words[i] = 0 }
  }

  /// Attach storage already formatted as a dirty-invalidation queue. Nil
  /// when its head and tail facts do not name records of the exact-key map.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, let base = storage.baseAddress else { return nil }
    let mapStorage = UnsafeMutableBufferPointer(
      start: base.advanced(by: Self.header), count: storage.count - Self.header)
    guard let map = WordMap(attaching: mapStorage), map.valueWords == Self.valueWords
    else { return nil }
    if map.count == 0 {
      guard storage[0] == 0, storage[2] == 0 else { return nil }
    } else {
      guard storage[0] == 1, storage[2] == 1,
        map.position(of: storage[1]) != nil, map.position(of: storage[3]) != nil
      else { return nil }
    }
    words = storage
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }
  public var isEmpty: Bool { map.count == 0 }

  public func contains(_ key: UInt64) -> Bool { map.contains(key) }

  private func setPrevious(_ present: Bool, _ key: UInt64, of position: Int) {
    map[position, 0] = present ? 1 : 0
    map[position, 1] = key
  }

  private func setNext(_ present: Bool, _ key: UInt64, of position: Int) {
    map[position, 2] = present ? 1 : 0
    map[position, 3] = key
  }

  /// Mark `key` dirty, appending it when it was not already queued. False,
  /// changing nothing, means fixed memory is full; a table sized by endpoint
  /// admission cannot honestly reach that case.
  @discardableResult
  public func insert(_ key: UInt64) -> Bool {
    if map.contains(key) { return true }
    guard let position = map.insert(key) else { return false }
    setPrevious(false, 0, of: position)
    setNext(false, 0, of: position)
    if words[2] == 1 {
      guard let tail = map.position(of: words[3]) else { preconditionFailure() }
      setNext(true, key, of: tail)
      setPrevious(true, words[3], of: position)
    } else {
      words[0] = 1
      words[1] = key
    }
    words[2] = 1
    words[3] = key
    return true
  }

  /// Remove `key` whether it is at the head, tail or middle. False when it
  /// was not dirty. Queue order of every other endpoint is unchanged.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool {
    guard let position = map.position(of: key) else { return false }
    let hasPrevious = map[position, 0] == 1
    let previous = map[position, 1]
    let hasNext = map[position, 2] == 1
    let next = map[position, 3]
    if hasPrevious {
      guard let previousPosition = map.position(of: previous) else { preconditionFailure() }
      setNext(hasNext, next, of: previousPosition)
    } else {
      words[0] = hasNext ? 1 : 0
      words[1] = next
    }
    if hasNext {
      guard let nextPosition = map.position(of: next) else { preconditionFailure() }
      setPrevious(hasPrevious, previous, of: nextPosition)
    } else {
      words[2] = hasPrevious ? 1 : 0
      words[3] = previous
    }
    guard map.remove(key) else { preconditionFailure() }
    return true
  }

  /// Remove and return the oldest dirty endpoint.
  public func popFirst() -> UInt64? {
    guard words[0] == 1 else { return nil }
    let key = words[1]
    guard remove(key) else { preconditionFailure() }
    return key
  }

  /// Move every queued invalidation into empty compatible storage, keeping
  /// their order and leaving this queue empty. False, changing nothing, when
  /// the destination cannot hold them.
  @discardableResult
  public func move(into other: EndpointSignalDirtyTable) -> Bool {
    guard other.count == 0, other.capacity >= count,
      other.words.baseAddress != words.baseAddress
    else { return false }
    while let key = popFirst() {
      guard other.insert(key) else { preconditionFailure() }
    }
    return true
  }
}
