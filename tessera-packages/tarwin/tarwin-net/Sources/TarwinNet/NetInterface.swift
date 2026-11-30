/// Interface object model (COMPOSITION.md step 1): one `NetInterface` per
/// driver registration, plus driverless loopback. Serialized by the owner
/// exactly like the ring queues it composes. Epoch discipline matches the
/// existing mechanism convention: dependents (neighbor tables, reassemblers,
/// listener bindings) key off `epoch` and are discarded by the owner on a
/// restart, never by this object.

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
  /// Receive coalescing beyond segmentation (generic receive offload).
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
  public let family: IpFamily
  public let bytes: [UInt8]
  public let prefixLength: UInt8
  public let validUntil: UInt64?
  public let preferredUntil: UInt64?
  public init?(
    family: IpFamily, bytes: [UInt8], prefixLength: UInt8,
    validUntil: UInt64? = nil, preferredUntil: UInt64? = nil
  ) {
    let width = family == .v4 ? 4 : 16
    guard bytes.count == width, prefixLength <= width * 8 else { return nil }
    if let v = validUntil, let p = preferredUntil, p > v { return nil }
    self.family = family
    self.bytes = bytes
    self.prefixLength = prefixLength
    self.validUntil = validUntil
    self.preferredUntil = preferredUntil
  }
  public func valid(at now: UInt64) -> Bool { validUntil.map { now < $0 } ?? true }
  public func preferred(at now: UInt64) -> Bool { preferredUntil.map { now < $0 } ?? true }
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
  _ bytes: [UInt8], _ index: Int, lower: UInt8 = 0x80, upper: UInt8 = 0xbf
) -> Bool {
  guard index < bytes.count else { return false }
  let byte = bytes[index]
  return byte >= lower && byte <= upper
}

/// Strict UTF-8 validation for the string-shaped endpoint options. The
/// syscall boundary cannot treat invalid bytes as a string, and lossy
/// replacement would silently change interface identity.
func validUtf8(_ bytes: [UInt8]) -> Bool {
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


public struct NetInterface: Equatable, Sendable {
  public let index: UInt32
  /// Composition-assigned UTF-8 interface identity used by LibTessera's
  /// string-shaped BindToInterface option. Empty means unnamed; invalid
  /// UTF-8 is rejected because lossy bytes would silently change identity.
  public let name: [UInt8]
  public let kind: InterfaceKind
  /// Ethernet-format hardware address; empty on loopback.
  public let hardwareAddress: [UInt8]
  /// Smallest and largest MTU the driver accepts. The path MTU the stack
  /// uses is the owner's policy inside this range.
  public let mtuRange: ClosedRange<UInt32>
  /// Ring pairs the driver registered, one per hardware queue. Zero on
  /// loopback, which has no rings.
  public let queueCount: UInt32
  /// Toeplitz key the driver programmed for receive-side scaling. Nil means
  /// no multi-queue RSS steering information was registered; loopback never
  /// carries one. The key is metadata needed to reproduce the hardware's
  /// flow-to-queue decision in software, not a cryptographic secret.
  public let rssKey: RssKey?
  /// Hardware indirection entries indexed by low hash bits. Required only
  /// when the queue count is not itself a power of two; nil means direct
  /// power-of-two steering.
  public let rssIndirection: [Int]?
  public let offloads: InterfaceOffloads
  public private(set) var epoch: UInt64 = 1
  public private(set) var link: LinkState
  /// Bits per second; 0 means unknown or loopback (no meaningful speed).
  public private(set) var speed: UInt64
  public private(set) var stats = InterfaceStats()
  public private(set) var addresses: [InterfaceAddress] = []
  /// Owner-chosen bound on simultaneous addresses, enforced at assignment.
  public let addressLimit: Int

  public init?(
    index: UInt32, name: [UInt8] = [], kind: InterfaceKind, hardwareAddress: [UInt8] = [],
    mtuRange: ClosedRange<UInt32>, queueCount: UInt32, rssKey: RssKey? = nil,
    rssIndirection: [Int]? = nil,
    offloads: InterfaceOffloads = [], link: LinkState = .down, speed: UInt64 = 0,
    addressLimit: Int = 8
  ) {
    switch kind {
    case .hardware:
      guard hardwareAddress.count == 6, queueCount > 0 else { return nil }
    case .loopback:
      guard hardwareAddress.isEmpty, queueCount == 0, rssKey == nil, rssIndirection == nil
      else { return nil }
    }
    guard mtuRange.lowerBound >= 68, addressLimit > 0, validUtf8(name) else { return nil }
    self.index = index
    self.name = name
    self.kind = kind
    self.hardwareAddress = hardwareAddress
    self.mtuRange = mtuRange
    self.queueCount = queueCount
    self.rssKey = rssKey
    self.rssIndirection = rssIndirection
    self.offloads = offloads
    self.link = kind == .loopback ? .up : link
    self.speed = speed
    self.addressLimit = addressLimit
  }

  /// Input staging for this interface's registered queue shape. One queue
  /// needs no key and degrades to the single-stream lane; multiple queues
  /// require the registered RSS key and the power-of-two indirection shape
  /// RssKey implements. Nil means the registration cannot steer input.
  public func rssIngress() -> RssIngress? {
    guard kind == .hardware, queueCount > 0, let count = Int(exactly: queueCount) else {
      return nil
    }
    if count == 1 { return RssIngress(queueCount: 1) }
    guard let rssKey else { return nil }
    return RssIngress(key: rssKey, queueCount: count, indirection: rssIndirection)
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

  /// Assign or refresh an address. Same bytes+family refreshes lifetimes;
  /// expired entries are reclaimed lazily on mutation.
  @discardableResult public mutating func assign(_ address: InterfaceAddress, at now: UInt64)
    -> Bool
  {
    addresses.removeAll { !$0.valid(at: now) }
    if let i = addresses.firstIndex(where: {
      $0.family == address.family && $0.bytes == address.bytes
    }) {
      addresses[i] = address
      return true
    }
    guard addresses.count < addressLimit else { return false }
    addresses.append(address)
    return true
  }

  public mutating func unassign(family: IpFamily, bytes: [UInt8]) {
    addresses.removeAll { $0.family == family && $0.bytes == bytes }
  }

  /// The first valid, preferred address of a family — source selection's
    /// simplest correct answer before policy exists.
  public func sourceAddress(family: IpFamily, at now: UInt64) -> [UInt8]? {
    addresses.first { $0.family == family && $0.valid(at: now) && $0.preferred(at: now) }?.bytes
  }
}
