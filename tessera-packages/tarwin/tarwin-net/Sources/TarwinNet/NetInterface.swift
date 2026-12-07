/// Interface object model (COMPOSITION.md step 1): one
/// `InterfaceRegistration` per driver registration, plus driverless
/// loopback, and the addresses assigned to it in an `InterfaceAddressList`.
/// Serialized by the owner exactly like the ring queues it composes. Epoch
/// discipline matches the existing mechanism convention: dependents
/// (neighbor tables, reassemblers, listener bindings) key off `epoch` and
/// are discarded by the owner on a restart, never by this object.
///
/// Allocation-free (decisions NET-036, NET-049): a registration is an
/// inline value, and the address list lives in words its owner supplies.

/// Hardware offload declarations (DeviceKit.md §11.2): what the driver says
/// the NIC does. Absent bits mean software fallback, never failure.
public struct InterfaceOffloads: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// IP/TCP/UDP checksum validation and generation.
  public static let checksum = InterfaceOffloads(rawValue: 1)
  /// TCP segmentation offload: the NIC splits large TCP writes.
  public static let tcpSegmentation = InterfaceOffloads(rawValue: 2)
  /// UDP segmentation offload both directions — segmentation of egress
  /// datagram trains and coalesced ingress delivery.
  public static let udpSegmentation = InterfaceOffloads(rawValue: 4)
  /// Receive coalescing: the driver merges one stream's in-order TCP
  /// segments into one receive frame (decision NET-035).
  public static let receiveCoalescing = InterfaceOffloads(rawValue: 8)
  /// VLAN tag insertion and stripping.
  public static let vlan = InterfaceOffloads(rawValue: 16)
}

public enum InterfaceKind: Equatable, Sendable {
  /// Driver-backed: hardware address, ring pairs, real link state.
  case hardware
  /// Driverless loopback: no hardware address, no rings, link always up.
  /// Transmit loops back into the input path of the same interface.
  case loopback
}

public enum LinkState: Equatable, Sendable { case down, up }

/// One assigned address. Lifetimes are monotonic-clock deadlines in ns;
/// nil means infinite. SLAAC lifetimes arrive from RouterDiscovery, static
/// and DHCP assignments from the network service.
public struct InterfaceAddress: Equatable, Sendable {
  public let address: NetAddress
  public let prefixLength: UInt8
  public let validUntil: UInt64?
  public let preferredUntil: UInt64?
  /// True when this is an RFC 8981 temporary address. Source selection
  /// prefers such an address for ordinary outgoing traffic.
  public let temporary: Bool

  /// Nil when the prefix is longer than the address, the address would
  /// be preferred after it stops being valid, or a non-IPv6 address is
  /// marked temporary (RFC 8981 temporary addresses are IPv6 SLAAC state).
  public init?(
    address: NetAddress, prefixLength: UInt8, validUntil: UInt64? = nil,
    preferredUntil: UInt64? = nil, temporary: Bool = false
  ) {
    guard Int(prefixLength) <= address.count * 8 else { return nil }
    if let v = validUntil, let p = preferredUntil, p > v { return nil }
    if temporary && !address.isV6 { return nil }
    self.address = address
    self.prefixLength = prefixLength
    self.validUntil = validUntil
    self.preferredUntil = preferredUntil
    self.temporary = temporary
  }

  public var family: IpFamily { address.family }

  public func valid(at now: UInt64) -> Bool {
    guard let validUntil else { return true }
    return now < validUntil
  }

  public func preferred(at now: UInt64) -> Bool {
    guard let preferredUntil else { return true }
    return now < preferredUntil
  }
}

public struct InterfaceStats: Equatable, Sendable {
  public private(set) var txPackets: UInt64 = 0, txBytes: UInt64 = 0
  public private(set) var rxPackets: UInt64 = 0, rxBytes: UInt64 = 0
  public private(set) var txErrors: UInt64 = 0, rxErrors: UInt64 = 0
  public init() {}
  public mutating func transmitted(bytes: UInt64) { txPackets += 1; txBytes += bytes }
  public mutating func received(bytes: UInt64) { rxPackets += 1; rxBytes += bytes }
  public mutating func txError() { txErrors += 1 }
  public mutating func rxError() { rxErrors += 1 }
}

private func utf8Continuation(
  _ bytes: PacketBytes, _ index: Int, lower: UInt8 = 0x80, upper: UInt8 = 0xbf
) -> Bool {
  guard index < bytes.count else { return false }
  let byte = bytes[index]
  return byte >= lower && byte <= upper
}

/// Strict UTF-8 validation for the string-shaped endpoint options. The
/// syscall boundary cannot treat invalid bytes as a string, and lossy
/// replacement would silently change interface identity.
func validUtf8(_ bytes: PacketBytes) -> Bool {
  var i = 0
  while i < bytes.count {
    let first = bytes[i]
    if first < 0x80 {
      i += 1
      continue
    }
    switch first {
    case 0xc2...0xdf:
      guard utf8Continuation(bytes, i + 1) else { return false }
      i += 2
    case 0xe0:
      guard utf8Continuation(bytes, i + 1, lower: 0xa0), utf8Continuation(bytes, i + 2)
      else { return false }
      i += 3
    case 0xe1...0xec, 0xee...0xef:
      guard utf8Continuation(bytes, i + 1), utf8Continuation(bytes, i + 2)
      else { return false }
      i += 3
    case 0xed:
      guard utf8Continuation(bytes, i + 1, upper: 0x9f), utf8Continuation(bytes, i + 2)
      else { return false }
      i += 3
    case 0xf0:
      guard utf8Continuation(bytes, i + 1, lower: 0x90), utf8Continuation(bytes, i + 2),
        utf8Continuation(bytes, i + 3)
      else { return false }
      i += 4
    case 0xf1...0xf3:
      guard utf8Continuation(bytes, i + 1), utf8Continuation(bytes, i + 2),
        utf8Continuation(bytes, i + 3)
      else { return false }
      i += 4
    case 0xf4:
      guard utf8Continuation(bytes, i + 1, upper: 0x8f), utf8Continuation(bytes, i + 2),
        utf8Continuation(bytes, i + 3)
      else { return false }
      i += 4
    default:
      return false
    }
  }
  return true
}

/// The composition-assigned UTF-8 identity of an interface, which
/// LibTessera's string-shaped BindToInterface option names. Held inline, so
/// it has a fixed longest length; empty means unnamed.
public struct InterfaceName: Equatable, Sendable {
  /// Bytes 8k..<8k+8 of the name in word k, first byte most significant;
  /// bytes past `count` are zero, so equal names are equal values.
  private let word0: UInt64, word1: UInt64, word2: UInt64, word3: UInt64
  public let count: Int

  /// The longest name, in bytes.
  public static var limit: Int { 32 }

  /// The unnamed interface.
  public init() {
    word0 = 0
    word1 = 0
    word2 = 0
    word3 = 0
    count = 0
  }

  /// Nil when `bytes` is longer than `limit` or is not UTF-8: lossy bytes
  /// would silently change the identity.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count <= Self.limit, validUtf8(bytes) else { return nil }
    var words: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    var index = 0
    while index < bytes.count {
      let value = UInt64(bytes[index]) << (56 - 8 * UInt64(index & 7))
      switch index >> 3 {
      case 0: words.0 |= value
      case 1: words.1 |= value
      case 2: words.2 |= value
      default: words.3 |= value
      }
      index += 1
    }
    word0 = words.0
    word1 = words.1
    word2 = words.2
    word3 = words.3
    count = bytes.count
  }

  public var isEmpty: Bool { count == 0 }

  /// The four canonical storage words of the name, for fixed-memory tables
  /// in this module. The byte order is the one documented on the words.
  var storageWords: (UInt64, UInt64, UInt64, UInt64) { (word0, word1, word2, word3) }

  /// Reconstruct a name from its canonical storage words. Nil when the
  /// count is outside the fixed representation or nonzero padding would make
  /// two spellings of the same name compare unequal.
  init?(storageWords words: (UInt64, UInt64, UInt64, UInt64), count: Int) {
    guard count >= 0, count <= Self.limit else { return nil }
    var index = count
    while index < Self.limit {
      let word: UInt64
      switch index >> 3 {
      case 0: word = words.0
      case 1: word = words.1
      case 2: word = words.2
      default: word = words.3
      }
      if UInt8(truncatingIfNeeded: word >> (56 - 8 * UInt64(index & 7))) != 0 { return nil }
      index += 1
    }
    word0 = words.0
    word1 = words.1
    word2 = words.2
    word3 = words.3
    self.count = count
  }

  /// Byte `index` of the name.
  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < count)
    let word: UInt64
    switch index >> 3 {
    case 0: word = word0
    case 1: word = word1
    case 2: word = word2
    default: word = word3
    }
    return UInt8(truncatingIfNeeded: word >> (56 - 8 * UInt64(index & 7)))
  }

  /// True when `bytes` spells exactly this name.
  public func equals(_ bytes: PacketBytes) -> Bool {
    guard bytes.count == count else { return false }
    var index = 0
    while index < count {
      if bytes[index] != self[index] { return false }
      index += 1
    }
    return true
  }
}

/// The facts of one interface: what its driver registered (or that it is
/// the driverless loopback) and the state the owner keeps beside that.
public struct InterfaceRegistration: Equatable, Sendable {
  public let index: UInt32
  /// Empty means unnamed.
  public let name: InterfaceName
  public let kind: InterfaceKind
  /// Ethernet-format hardware address; nil on loopback.
  public let hardwareAddress: LinkAddress?
  /// Smallest and largest MTU the driver accepts. The path MTU the stack
  /// uses is the owner's policy inside this range.
  public let mtuRange: ClosedRange<UInt32>
  /// Ring pairs the driver registered, one per hardware queue. Zero on
  /// loopback, which has no rings.
  public let queueCount: UInt32
  public let offloads: InterfaceOffloads
  public private(set) var epoch: UInt64 = 1
  public private(set) var link: LinkState
  /// Bits per second; 0 means unknown or loopback (no meaningful speed).
  public private(set) var speed: UInt64
  public private(set) var stats = InterfaceStats()
  /// Owner-chosen bound on simultaneous addresses: the limit its
  /// `InterfaceAddressList` is formatted with.
  public let addressLimit: Int
  /// The driver-programmed receive-side scaling key (Tarwin §21.4). A
  /// multi-queue interface reproduces hardware flow steering in software
  /// through exactly this key — input reclassification can never guess it.
  public let rssKey: RssKey?
  /// Entries in the driver-programmed indirection table the hash's low
  /// bits index, which the owner holds. Required for non-power-of-two
  /// queue counts, optional otherwise — zero means the masked hash is the
  /// queue number directly.
  public let indirectionCount: Int

  public init?(
    index: UInt32, name: InterfaceName = InterfaceName(), kind: InterfaceKind,
    hardwareAddress: LinkAddress? = nil, mtuRange: ClosedRange<UInt32>, queueCount: UInt32,
    offloads: InterfaceOffloads = InterfaceOffloads(rawValue: 0), link: LinkState = .down,
    speed: UInt64 = 0, addressLimit: Int = 8, rssKey: RssKey? = nil, indirectionCount: Int = 0
  ) {
    switch kind {
    case .hardware:
      guard hardwareAddress != nil, queueCount > 0 else { return nil }
    case .loopback:
      // Loopback has no hardware queues or device offload engine: steering
      // state would describe rings that do not exist, and an offload claim
      // would make software-validated loopback bytes depend on a device
      // contract that is not there.
      guard hardwareAddress == nil, queueCount == 0, rssKey == nil, indirectionCount == 0,
        offloads.rawValue == 0
      else { return nil }
    }
    guard mtuRange.lowerBound >= 68, addressLimit > 0,
      addressLimit <= InterfaceAddressList.limitBound, indirectionCount >= 0
    else { return nil }
    self.index = index
    self.name = name
    self.kind = kind
    self.hardwareAddress = hardwareAddress
    self.mtuRange = mtuRange
    self.queueCount = queueCount
    self.offloads = offloads
    self.link = kind == .loopback ? .up : link
    self.speed = speed
    self.addressLimit = addressLimit
    self.rssKey = rssKey
    self.indirectionCount = indirectionCount
  }

  /// Format `storage` as input staging for this interface's registered
  /// shape, over the indirection table the driver programmed (nil when it
  /// programmed none). Nil when `indirection` is not the table this
  /// registration counts, when the shape cannot reproduce hardware
  /// steering — a multi-queue registration without its key — and on
  /// loopback, whose queueless path needs no staging at all.
  public func rssLanes(
    formatting storage: UnsafeMutableBufferPointer<UInt64>,
    indirection: UnsafeBufferPointer<Int>? = nil, capacity: Int
  ) -> RssLanes? {
    guard kind == .hardware, (indirection?.count ?? 0) == indirectionCount else { return nil }
    return RssLanes(
      formatting: storage, key: rssKey, queueCount: Int(queueCount), indirection: indirection,
      capacity: capacity)
  }

  /// Driver restart: the epoch invalidates every dependent object. Stats
  /// survive — they describe the interface, not the driver instance.
  public mutating func restart() {
    epoch &+= 1
  }

  public mutating func transmitted(bytes: UInt64) { stats.transmitted(bytes: bytes) }
  public mutating func received(bytes: UInt64) { stats.received(bytes: bytes) }
  public mutating func txError() { stats.txError() }
  public mutating func rxError() { stats.rxError() }

  public mutating func setLink(_ state: LinkState, speed: UInt64) {
    guard kind == .hardware else { return }
    link = state
    self.speed = speed
  }
}

/// The addresses assigned to one interface, in assignment order, in words
/// the owner supplies (`storageWords(limit:)`); copies of this value name
/// the same storage. The list is dense: live addresses occupy the first
/// `count` records and every word after them is zero, so two lists hold
/// the same addresses exactly when their words are equal.
///
/// An interface holds a handful of addresses, never a number that grows
/// with traffic, endpoints or other interfaces: `limitBound` caps the
/// list, and each operation passes over at most that many records.
///
/// Storage layout, in 64-bit words: 0 addresses held, 1 limit, then five
/// words per record: the address's high and low halves; family (bit 0, set
/// for IPv6), whether a valid-until and a preferred-until deadline are
/// given (bits 1 and 2) and the prefix length (bits 8...15); the two
/// deadlines.
public struct InterfaceAddressList {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 2
  private static let recordWords = 5

  /// The most addresses one interface can be given.
  public static var limitBound: Int { 64 }

  /// Words of storage for a list of at most `limit` addresses; nil when
  /// `limit` is outside 1...limitBound.
  public static func storageWords(limit: Int) -> Int? {
    guard limit >= 1, limit <= limitBound else { return nil }
    return header + limit * recordWords
  }

  /// Format `storage` as an empty list of at most `limit` addresses. Nil
  /// when the limit is out of range or the storage is shorter than
  /// `storageWords`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, limit: Int) {
    guard let needed = Self.storageWords(limit: limit), storage.count >= needed else {
      return nil
    }
    words = storage
    // Invariant: `needed <= storage.count`.
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(limit)
  }

  /// Use `storage` a list was formatted in. Nil when its header does not
  /// describe a list that fits.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] >= 1,
      storage[1] <= UInt64(Self.limitBound),
      let needed = Self.storageWords(limit: Int(storage[1])), storage.count >= needed,
      storage[0] <= storage[1]
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var limit: Int { Int(words[1]) }
  public var isEmpty: Bool { words[0] == 0 }

  private func base(_ position: Int) -> Int { Self.header + position * Self.recordWords }

  /// The address at `position` in assignment order.
  public subscript(position: Int) -> InterfaceAddress {
    precondition(position >= 0 && position < count)
    // Invariant: `position < count <= limit`, and the storage holds
    // `limit` records.
    let at = base(position)
    let meta = words[at + 2]
    let address =
      meta & 1 == 1
      ? NetAddress(v6High: words[at], low: words[at + 1])
      : NetAddress(v4: UInt32(truncatingIfNeeded: words[at] >> 32))
    // A record is written only from a checked `InterfaceAddress`, so the
    // checks pass again; storage that says otherwise is not a list.
    guard
      let value = InterfaceAddress(
        address: address, prefixLength: UInt8(truncatingIfNeeded: meta >> 8),
        validUntil: meta & 2 == 2 ? words[at + 3] : nil,
        preferredUntil: meta & 4 == 4 ? words[at + 4] : nil,
        temporary: meta & 8 == 8)
    else { preconditionFailure() }
    return value
  }

  private func write(_ address: InterfaceAddress, at position: Int) {
    let at = base(position)
    words[at] = address.address.high
    words[at + 1] = address.address.low
    var meta: UInt64 = UInt64(address.prefixLength) << 8
    if address.address.isV6 { meta |= 1 }
    if address.validUntil != nil { meta |= 2 }
    if address.preferredUntil != nil { meta |= 4 }
    if address.temporary { meta |= 8 }
    words[at + 2] = meta
    words[at + 3] = address.validUntil ?? 0
    words[at + 4] = address.preferredUntil ?? 0
  }

  /// Keep the records `keep` accepts, in order, and zero what they leave.
  private func retain(_ keep: (InterfaceAddress) -> Bool) {
    let held = count
    var kept = 0
    var position = 0
    while position < held {
      let address = self[position]
      if keep(address) {
        if kept != position { write(address, at: kept) }
        kept += 1
      }
      position += 1
    }
    var at = base(kept)
    let end = base(held)
    while at < end {
      words[at] = 0
      at += 1
    }
    words[0] = UInt64(kept)
  }

  /// The position of `address`, whatever its prefix and lifetimes.
  public func position(of address: NetAddress) -> Int? {
    var position = 0
    while position < count {
      if self[position].address == address { return position }
      position += 1
    }
    return nil
  }

  /// Assign or refresh an address. The same address refreshes its prefix
  /// and lifetimes in place; expired entries are reclaimed first. False
  /// when the list is full.
  @discardableResult public func assign(_ address: InterfaceAddress, at now: UInt64) -> Bool {
    retain { $0.valid(at: now) }
    if let position = position(of: address.address) {
      write(address, at: position)
      return true
    }
    guard count < limit else { return false }
    write(address, at: count)
    words[0] += 1
    return true
  }

  public func unassign(_ address: NetAddress) {
    retain { $0.address != address }
  }

  /// Empty the list.
  public func removeAll() {
    retain { _ in false }
  }

  /// The first valid, preferred address of a family, except that IPv6
  /// source selection applies RFC 6724 rule 7: a temporary address is
  /// preferred over the stable addresses of the same interface.
  public func sourceAddress(family: IpFamily, at now: UInt64) -> NetAddress? {
    var fallback: NetAddress?
    var position = 0
    while position < count {
      let address = self[position]
      if address.family == family, address.valid(at: now), address.preferred(at: now) {
        if family == .v6 && address.temporary { return address.address }
        if fallback == nil { fallback = address.address }
      }
      position += 1
    }
    return fallback
  }
}
