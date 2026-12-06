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

/// The immutable creation facts and pre-bind IPv6-only override of one
/// endpoint object. Family and protocol are endpoint identity, not facts
/// inferred from traffic; `dualStack` is meaningful only for IPv6 TCP/UDP
/// endpoints. `ipV6OnlyOverride` is nil until the application explicitly
/// mutates the pre-bind option, preserving the difference between absence
/// and an explicit false that enables dual-stack behavior.
public struct EndpointMetadata: Equatable, Sendable {
  public var family: UInt32
  public var proto: UInt32
  public var dualStack: Bool
  public var ipV6OnlyOverride: Bool?

  public init(
    family: UInt32, proto: UInt32, dualStack: Bool, ipV6OnlyOverride: Bool? = nil
  ) {
    self.family = family
    self.proto = proto
    self.dualStack = dualStack
    self.ipV6OnlyOverride = ipV6OnlyOverride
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
      (metadata.dualStack ? 1 : 0) | overrideBits << 1
    )
  }

  private static func decode(_ first: UInt64, _ second: UInt64) -> EndpointMetadata {
    let overrideBits = (second >> 1) & 3
    let override: Bool? = overrideBits == 0 ? nil : overrideBits == 2
    return EndpointMetadata(
      family: UInt32(truncatingIfNeeded: first),
      proto: UInt32(truncatingIfNeeded: first >> 32),
      dualStack: second & 1 != 0,
      ipV6OnlyOverride: override)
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
