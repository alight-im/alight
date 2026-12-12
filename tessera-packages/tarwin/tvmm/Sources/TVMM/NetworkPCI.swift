// Virtio 1.3 §5.1 network device over the modern PCI transport. Network
// ownership is atomic at the host link boundary: `.wait` is definite
// pre-transition backpressure and retains the descriptor head; `.completed`
// transfers the whole frame or segmented packet description exactly once.
// A host link may drop after accepting ownership — virtio-net TX has no
// completion status — but it may never report `.wait` after consuming bytes.
public enum NetIoAnswer: Equatable {
  case completed, wait
}
public enum NetFrameAnswer: Equatable {
  case frame([UInt8]), wait
}

public struct NetTxPacket: Equatable {
  public var frame: [UInt8]
  public var checksumStart: UInt16
  public var checksumOffset: UInt16
  public var gsoType: UInt8
  public var headerLength: UInt16
  public var segmentSize: UInt16

  public init(
    frame: [UInt8], checksumStart: UInt16 = .max, checksumOffset: UInt16 = 0,
    gsoType: UInt8 = 0, headerLength: UInt16 = 0, segmentSize: UInt16 = 0
  ) {
    self.frame = frame
    self.checksumStart = checksumStart
    self.checksumOffset = checksumOffset
    self.gsoType = gsoType
    self.headerLength = headerLength
    self.segmentSize = segmentSize
  }
}

public struct VirtioNetProfile {
  public let mac: [UInt8]
  public let mtu: UInt64
  public let pairs: Int
  public let checksum: Bool
  public let tso4: Bool
  public let tso6: Bool
  /// Toward the guest (VM-057/DV-135): frames whose transport checksum the
  /// guest trusts or finishes, TCP or UDP packets larger than a segment,
  /// and a packet spread over several receive buffers. ECN is its own TCP
  /// bit: a marked
  /// packet is delivered whole only when the driver took it, and otherwise
  /// becomes ordinary segments whose headers keep the marks.
  public let receiveChecksum: Bool
  public let receiveTso4: Bool
  public let receiveTso6: Bool
  public let receiveEcn: Bool
  /// UDP segmentation toward the guest, split by IP family exactly as
  /// virtio 1.3 GUEST_USO4/GUEST_USO6 are. UDP_L4 is one wire GSO type, so
  /// the device proves the family from frame bytes before publishing it.
  public let receiveUso4: Bool
  public let receiveUso6: Bool
  public let mergeable: Bool
  public let linkUp: Bool
  /// From the guest: UDP segmentation descriptions the link accepts. One
  /// HOST_USO bit covers both IP families, as virtio specifies.
  public let hostUso: Bool
  /// From the guest: TCP segmentation descriptions whose ECN bit the link
  /// can honor rather than rejecting as an unknown offload type.
  public let hostEcn: Bool
  /// Whether the device offers configurable receive-side scaling. RSS is a
  /// device-wide capability, not a preference for one queue: offering it
  /// publishes the key, indirection-table and hash-type capabilities in the
  /// fixed virtio-net configuration layout.
  public let rss: Bool
  /// Whether the device publishes per-packet Toeplitz hash evidence in the
  /// extended virtio-net header. With RSS the RSS command's key and hash
  /// types are the report configuration; without RSS the driver supplies
  /// them through VIRTIO_NET_CTRL_MQ_HASH_CONFIG.
  public let hashReport: Bool
  /// The hash types the device can calculate. tvmm implements the untunneled
  /// IPv4/IPv6, TCP and UDP forms and deliberately does not offer the
  /// extension-header-specific forms whose home-address and type-2 routing
  /// evidence it does not model.
  public let rssHashTypes: UInt32

  /// Every RSS hash type the reference device model calculates: IPv4,
  /// TCP/IPv4, UDP/IPv4, IPv6, TCP/IPv6 and UDP/IPv6, in virtio's bit order.
  public static let supportedRssHashTypes: UInt32 = 0x3f

  public init(
    mac: [UInt8], mtu: UInt64, pairs: Int, checksum: Bool, tso4: Bool, tso6: Bool,
    receiveChecksum: Bool = false, receiveTso4: Bool = false, receiveTso6: Bool = false,
    receiveEcn: Bool = false, receiveUso4: Bool = false, receiveUso6: Bool = false,
    mergeable: Bool = false, linkUp: Bool = true, hostUso: Bool = false,
    hostEcn: Bool = false, rss: Bool = false, hashReport: Bool = false,
    rssHashTypes: UInt32 = VirtioNetProfile.supportedRssHashTypes
  ) {
    self.rss = rss
    self.hashReport = hashReport
    self.rssHashTypes = rssHashTypes
    self.receiveChecksum = receiveChecksum
    self.receiveTso4 = receiveTso4
    self.receiveTso6 = receiveTso6
    self.receiveEcn = receiveEcn
    self.receiveUso4 = receiveUso4
    self.receiveUso6 = receiveUso6
    self.mergeable = mergeable
    self.hostUso = hostUso
    self.hostEcn = hostEcn
    self.mac = mac
    self.mtu = mtu
    self.pairs = pairs
    self.checksum = checksum
    self.tso4 = tso4
    self.tso6 = tso6
    self.linkUp = linkUp
  }
}

/// One VM's pinned RAM and grant-scoped host link. `receiveFrame` is
/// nonblocking and returns at most one complete frame no larger than the
/// supplied capacity, which is the largest frame of the device's MTU; the
/// device owns the frame from then on. The device asks through
/// `receivePacket` (NetworkReceive.swift), which a link that leaves
/// checksums or segmentation to the guest answers itself and every other
/// link answers with `receiveFrame`. `schedule` runs on the serialized VM
/// device loop: not waiting, the queue is to be resumed on a later turn;
/// waiting on a transmit queue arms level-triggered link readiness for
/// `resume`, and waiting on a receive queue means the link had no frame, so
/// the link calls `linkReady` when it has one.
public protocol NetHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>)
  func transmit(_ packet: NetTxPacket) -> NetIoAnswer
  func receiveFrame(maximumBytes: Int) -> NetFrameAnswer
  func receivePacket(_ offer: NetRxOffer) -> NetPacketAnswer
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

extension NetHost {
  public func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    for (index, byte) in contents.enumerated() { writeByte(address + UInt64(index), byte) }
  }
}

/// What the driver asked to be given (virtio 1.3 §5.1.6.5.1 and .2): the
/// receive modes and the two address tables of the control queue. A device
/// whose driver did not negotiate the receive-mode commands passes every
/// frame, as there is then nothing to select by.
struct NetReceiveFilter: Equatable {
  var promiscuous = false
  var allMulticast = false
  var allUnicast = false
  var noMulticast = false
  var noUnicast = false
  var noBroadcast = false
  var unicast: Set<UInt64> = []
  var multicast: Set<UInt64> = []
  /// A table the driver sent was longer than the device keeps: every
  /// address of that kind is accepted, which errs toward delivery.
  var unicastOverflow = false
  var multicastOverflow = false
  /// The VLAN identifiers the driver admitted while VLAN filtering is
  /// negotiated. Empty admits no tagged frame, as virtio specifies.
  var vlans: Set<UInt16> = []

  static let tableLimit = 256

  /// The outer 802.1Q/802.1ad VLAN identifier of `frame`, nil for an
  /// untagged frame. The twelve low TCI bits are the identifier; priority
  /// and drop-eligibility bits are not part of the filter key.
  static func vlanIdentifier(_ frame: [UInt8]) -> UInt16? {
    guard frame.count >= 18 else { return nil }
    let type = UInt16(frame[12]) << 8 | UInt16(frame[13])
    guard type == 0x8100 || type == 0x88a8 else { return nil }
    return (UInt16(frame[14]) << 8 | UInt16(frame[15])) & 0x0fff
  }

  /// Whether the VLAN table admits `frame`. Untagged frames are outside
  /// the table; when filtering was not negotiated every tagged frame passes.
  func vlanAccepts(_ frame: [UInt8], filtering: Bool) -> Bool {
    guard filtering, let identifier = Self.vlanIdentifier(frame) else { return true }
    return vlans.contains(identifier)
  }

  static func key(_ bytes: ArraySlice<UInt8>) -> UInt64 {
    var value: UInt64 = 0
    for byte in bytes.prefix(6) { value = value << 8 | UInt64(byte) }
    return value
  }

  func accepts(_ frame: [UInt8], station: [UInt8]) -> Bool {
    guard frame.count >= 6 else { return false }
    if promiscuous { return true }
    let destination = Self.key(frame[0..<6])
    if destination == 0xffff_ffff_ffff { return !noBroadcast }
    if frame[0] & 1 != 0 {
      if noMulticast { return false }
      return allMulticast || multicastOverflow || multicast.contains(destination)
    }
    if noUnicast { return false }
    return allUnicast || unicastOverflow || destination == Self.key(station[...])
      || unicast.contains(destination)
  }
}

/// Which receive queue a flow's frames go to (virtio 1.3 §5.1.6.5.6,
/// automatic receive steering): the pair the guest last sent that flow
/// on. A fixed table indexed by a hash that is the same for both
/// directions of a flow; two flows that share an entry share a queue,
/// which costs spread and never order.
struct NetSteering {
  static let slots = 1024
  private var pairs = [UInt8](repeating: 0, count: NetSteering.slots)

  /// Nil for a frame that belongs to no flow (ARP, ICMP, fragments).
  static func slot(of frame: [UInt8]) -> Int? {
    guard frame.count >= 14 else { return nil }
    var at = 12
    var type = UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
    if type == 0x8100 {
      guard frame.count >= 18 else { return nil }
      at = 16
      type = UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
    }
    at += 2
    var mixed: UInt32 = 0
    var proto: UInt8
    var ports: Int
    switch type {
    case 0x0800:
      guard frame.count >= at + 20, frame[at] >> 4 == 4 else { return nil }
      let header = Int(frame[at] & 15) * 4
      // Only the first fragment has ports; the rest would land elsewhere.
      guard header >= 20, (UInt16(frame[at + 6]) << 8 | UInt16(frame[at + 7])) & 0x3fff == 0
      else { return nil }
      proto = frame[at + 9]
      for index in 0..<4 {
        mixed ^= UInt32(frame[at + 12 + index] ^ frame[at + 16 + index]) << (UInt32(index) * 8)
      }
      ports = at + header
    case 0x86dd:
      guard frame.count >= at + 40 else { return nil }
      proto = frame[at + 6]
      for index in 0..<16 {
        mixed ^= UInt32(frame[at + 8 + index] ^ frame[at + 24 + index]) << (UInt32(index % 4) * 8)
      }
      ports = at + 40
    default:
      return nil
    }
    guard proto == 6 || proto == 17, frame.count >= ports + 4 else { return nil }
    let port =
      UInt32(frame[ports] ^ frame[ports + 2]) << 8 | UInt32(frame[ports + 1] ^ frame[ports + 3])
    var hash = (mixed ^ port ^ UInt32(proto) << 16) &* 0x9e37_79b1
    hash ^= hash >> 15
    return Int(hash % UInt32(slots))
  }

  mutating func sent(_ frame: [UInt8], pair: Int) {
    guard let slot = Self.slot(of: frame) else { return }
    pairs[slot] = UInt8(truncatingIfNeeded: pair + 1)
  }

  /// The pair to receive on, among the first `active`; the first pair for
  /// a flow the guest has not sent on. `usable` is the transport's current
  /// receive-queue usability. When the steered queue is being reset, virtio's
  /// automatic-steering rule selects another queue and drops only when every
  /// active receive queue is being reset.
  func pair(for frame: [UInt8], active: Int, usable: (Int) -> Bool = { _ in true }) -> Int? {
    var preferred = 0
    if let slot = Self.slot(of: frame), pairs[slot] != 0 {
      let pair = Int(pairs[slot]) - 1
      if pair < active { preferred = pair }
    }
    if usable(preferred) { return preferred }
    var candidates: [Int] = []
    for candidate in 0..<active where usable(candidate) { candidates.append(candidate) }
    guard !candidates.isEmpty else { return nil }
    let choice: Int
    if let slot = Self.slot(of: frame) {
      choice = slot
    } else {
      // Frames outside a flow have no ordering constraint. Their bytes still
      // give the device a stable pseudo-random reselection input without a
      // host-randomness dependency in the serialized packet lane.
      var hash: UInt32 = 2_166_136_261
      for byte in frame { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
      choice = Int(hash % UInt32(candidates.count))
    }
    return candidates[choice % candidates.count]
  }

  mutating func clear() { pairs = [UInt8](repeating: 0, count: NetSteering.slots) }
}

/// Accepted hash-calculation parameters for HASH_REPORT without RSS. The
/// initial virtio state is represented by absence of this value: every hash
/// type is disabled and the report field is NONE. A nonzero enabled mask
/// requires a key, because a zero-length Toeplitz key would silently turn
/// every classified flow into the same all-zero-key hash rather than being
/// the driver's explicit configuration.
struct NetHashParameters: Equatable {
  var hashTypes: UInt32
  var key: [UInt8]
  var keyBits: [UInt8]
  var hashTable: [UInt32]

  init?(hashTypes: UInt32, key: [UInt8]) {
    guard hashTypes & ~NetRssState.supportedHashTypes == 0,
      key.count <= NetRssState.keyByteLimit,
      hashTypes == 0 || !key.isEmpty
    else { return nil }
    self.hashTypes = hashTypes
    self.key = key
    keyBits = NetRssState.keyBits(key)
    hashTable = NetToeplitz.byteTable(keyBits)
  }

  /// The calculated hash of one frame, nil when no enabled type applies.
  func hash(for frame: [UInt8]) -> NetRssHash? {
    NetToeplitz.classify(frame, enabled: hashTypes, keyBits: keyBits, hashTable: hashTable)
  }
}

/// One accepted configurable-RSS steering state. Queue numbers are the
/// zero-based receive pairs encoded by virtio's `rss_rq_id` (bits 1...16 of
/// the receive virtqueue index). `keyBits` is the key expanded once to 320
/// zero-padded MSB-first bits, so every packet hash is linear in tuple bytes.
struct NetRssState: Equatable {
  static let keyByteLimit = 40
  static let indirectionLimit = 128
  /// IPv4, TCPv4, UDPv4, IPv6, TCPv6 and UDPv6. The three extension-header
  /// forms are intentionally outside the model.
  static let supportedHashTypes = VirtioNetProfile.supportedRssHashTypes

  var hashTypes: UInt32
  var key: [UInt8]
  var keyBits: [UInt8]
  /// Byte-indexed Toeplitz contributions, flattened as 36 rows of 256
  /// words. RSS is on every receive packet, so the per-packet path must be
  /// table lookup and xor rather than bit-by-bit key compression.
  var hashTable: [UInt32]
  var unclassifiedPair: Int
  var indirection: [UInt16]
  var maxTransmitPairs: Int

  var mask: UInt32 { UInt32(indirection.count - 1) }

  static func keyBits(_ key: [UInt8]) -> [UInt8] {
    var bits = [UInt8](repeating: 0, count: 320)
    for (index, byte) in key.enumerated() {
      for bit in 0..<8 {
        let at = index * 8 + bit
        if at < bits.count { bits[at] = UInt8((Int(byte) >> (7 - bit)) & 1) }
      }
    }
    return bits
  }

  init?(
    hashTypes: UInt32, key: [UInt8], unclassifiedPair: Int, indirection: [UInt16],
    maxTransmitPairs: Int, pairLimit: Int
  ) {
    guard hashTypes & ~Self.supportedHashTypes == 0,
      key.count <= Self.keyByteLimit,
      hashTypes == 0 || !key.isEmpty,
      !indirection.isEmpty, indirection.count & (indirection.count - 1) == 0,
      indirection.count <= Self.indirectionLimit,
      unclassifiedPair >= 0, unclassifiedPair < pairLimit,
      indirection.allSatisfy({ Int($0) < pairLimit }),
      maxTransmitPairs >= 1, maxTransmitPairs <= pairLimit
    else { return nil }
    self.hashTypes = hashTypes
    self.key = key
    keyBits = Self.keyBits(key)
    hashTable = NetToeplitz.byteTable(keyBits)
    self.unclassifiedPair = unclassifiedPair
    self.indirection = indirection
    self.maxTransmitPairs = maxTransmitPairs
  }

  /// The pair selected for one frame: the classified hash through the
  /// indirection table, or the unclassified queue when no enabled hash type
  /// applies. This is the queue-selection half of virtio §5.1.6.5.7.3.
  func pair(for frame: [UInt8]) -> Int {
    guard
      let result = NetToeplitz.classify(
        frame, enabled: hashTypes, keyBits: keyBits, hashTable: hashTable)
    else { return unclassifiedPair }
    return Int(indirection[Int(result.value & mask)])
  }
}

/// The calculated hash and the virtio hash-report type of one frame, before
/// queue indirection. The report values are virtio's HASH_REPORT type
/// numbers written into the extended virtio-net header.
struct NetRssHash: Equatable {
  var value: UInt32
  var report: UInt16
}

/// Toeplitz hashing and packet classification for virtio RSS. The canonical
/// input is source then destination address, followed by source then
/// destination port for transport hashes. Key bytes beyond the supplied
/// length are zero, matching a short key written into a capability-sized
/// hardware key register.
enum NetToeplitz {
  /// Flattened byte contributions for the largest tuple tvmm hashes (36
  /// bytes): row `byteIndex`, column `byteValue`. Toeplitz compression is
  /// linear, so the table is built once from the key's bit windows and the
  /// packet path is one lookup and xor per input byte.
  static func byteTable(_ keyBits: [UInt8]) -> [UInt32] {
    guard keyBits.count >= 320 else { return [] }
    var windows = [UInt32](repeating: 0, count: 36 * 8)
    for position in 0..<(36 * 8) {
      var window: UInt32 = 0
      for offset in 0..<32 {
        window = (window << 1) | UInt32(keyBits[position + offset])
      }
      windows[position] = window
    }
    var table = [UInt32](repeating: 0, count: 36 * 256)
    for position in 0..<36 {
      for value in 0..<256 {
        var contribution: UInt32 = 0
        for bit in 0..<8 where value & (0x80 >> bit) != 0 {
          contribution ^= windows[position * 8 + bit]
        }
        table[position * 256 + value] = contribution
      }
    }
    return table
  }

  /// Reference Toeplitz compression. The 32-bit window slides one key bit
  /// for every input bit; when that input bit is one the window is xored
  /// into the result. With `hashTable`, the same linear compression is one
  /// table lookup per byte; the bit loop remains the reference oracle used
  /// to prove the table.
  static func hash(_ input: [UInt8], keyBits: [UInt8], hashTable: [UInt32]? = nil) -> UInt32 {
    if let hashTable, hashTable.count >= 36 * 256, input.count <= 36 {
      var output: UInt32 = 0
      for (index, byte) in input.enumerated() {
        output ^= hashTable[index * 256 + Int(byte)]
      }
      return output
    }
    guard keyBits.count >= 320 else { return 0 }
    var window: UInt32 = 0
    for index in 0..<32 { window = (window << 1) | UInt32(keyBits[index]) }
    var output: UInt32 = 0
    var keyAt = 32
    for byte in input {
      for bit in 0..<8 {
        if Int(byte) & (0x80 >> bit) != 0 { output ^= window }
        window = (window << 1) | UInt32(keyBits[keyAt])
        keyAt += 1
      }
    }
    return output
  }

  private static func word(_ frame: [UInt8], _ at: Int) -> UInt16? {
    guard at >= 0, at + 1 < frame.count else { return nil }
    return UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
  }

  private static func hashed(
    _ input: [UInt8], report: UInt16, keyBits: [UInt8], hashTable: [UInt32]?
  ) -> NetRssHash {
    NetRssHash(value: hash(input, keyBits: keyBits, hashTable: hashTable), report: report)
  }

  /// Locate the IP tuple of one Ethernet frame. VLAN and provider tags move
  /// the network header. Length-encoded IPv6 extension headers are skipped;
  /// fragmented or opaque packets can still use the address-only hash but
  /// never invent transport ports.
  static func classify(
    _ frame: [UInt8], enabled: UInt32, keyBits: [UInt8], hashTable: [UInt32]? = nil
  ) -> NetRssHash? {
    guard frame.count >= 14, enabled != 0 else { return nil }
    var network = 14
    var type = word(frame, 12)
    while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
      guard let encapsulated = word(frame, network + 2) else { return nil }
      type = encapsulated
      network += 4
    }
    guard let ethertype = type else { return nil }

    if ethertype == 0x0800 {
      guard network + 20 <= frame.count, frame[network] >> 4 == 4 else { return nil }
      let header = Int(frame[network] & 15) * 4
      guard header >= 20, network + header <= frame.count else { return nil }
      let totalLength = Int(word(frame, network + 2) ?? 0)
      // Ethernet padding is outside the IPv4 packet. Transport ports after
      // the total-length boundary are padding bytes, not a TCP/UDP tuple.
      guard totalLength >= header, network + totalLength <= frame.count else { return nil }
      let packetEnd = network + totalLength
      let source = Array(frame[(network + 12)..<(network + 16)])
      let destination = Array(frame[(network + 16)..<(network + 20)])
      let transport = network + header
      let protocolNumber = frame[network + 9]
      let fragment = word(frame, network + 6) ?? 0xffff
      if fragment & 0x3fff == 0, packetEnd >= transport + 4 {
        if protocolNumber == 6, enabled & 2 != 0 {
          return hashed(
            source + destination + Array(frame[transport..<(transport + 4)]),
            report: 2, keyBits: keyBits, hashTable: hashTable)
        }
        if protocolNumber == 17, enabled & 4 != 0 {
          return hashed(
            source + destination + Array(frame[transport..<(transport + 4)]),
            report: 3, keyBits: keyBits, hashTable: hashTable)
        }
      }
      guard enabled & 1 != 0 else { return nil }
      return hashed(source + destination, report: 1, keyBits: keyBits, hashTable: hashTable)
    }

    guard ethertype == 0x86dd, network + 40 <= frame.count, frame[network] >> 4 == 6
    else { return nil }
    let payloadLength = Int(word(frame, network + 4) ?? 0)
    // The IPv6 payload-length boundary is authoritative for extension and
    // transport headers; bytes behind it are Ethernet padding.
    guard network + 40 + payloadLength <= frame.count else { return nil }
    let packetEnd = network + 40 + payloadLength
    let source = Array(frame[(network + 8)..<(network + 24)])
    let destination = Array(frame[(network + 24)..<(network + 40)])
    var next = frame[network + 6]
    var transport = network + 40
    var transportKnown = true
    while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
      || next == 135 || next == 139 || next == 140
    {
      if next == 44 { transportKnown = false; break }
      guard transport + 2 <= packetEnd else { transportKnown = false; break }
      let following = frame[transport]
      let encoded = frame[transport + 1]
      let length = next == 51 ? (Int(encoded) + 2) * 4 : (Int(encoded) + 1) * 8
      guard length >= 8, transport + length <= packetEnd else {
        transportKnown = false
        break
      }
      next = following
      transport += length
    }
    if transportKnown, packetEnd >= transport + 4 {
      if next == 6, enabled & 0x10 != 0 {
        return hashed(
          source + destination + Array(frame[transport..<(transport + 4)]),
          report: 5, keyBits: keyBits, hashTable: hashTable)
      }
      if next == 17, enabled & 0x20 != 0 {
        return hashed(
          source + destination + Array(frame[transport..<(transport + 4)]),
          report: 6, keyBits: keyBits, hashTable: hashTable)
      }
    }
    guard enabled & 8 != 0 else { return nil }
    return hashed(source + destination, report: 4, keyBits: keyBits, hashTable: hashTable)
  }
}

/// Modern virtio-net with queue pairs the driver chooses among through the
/// control virtqueue (VM-049), checksum completion and host TCP-segmentation
/// offload. The control queue, which follows the last pair, carries the
/// receive modes and address tables, the station address and the number of
/// pairs in use; frames from the link are steered to the pair their flow was
/// last sent on. Toward the guest (VM-057) a profile may leave the
/// transport checksum to the guest, give TCP packets larger than a segment
/// whole, preserve ECN marks exactly and spread a packet over several
/// receive buffers. The control queue also carries exact best-effort VLAN
/// filtering and the post-migration gratuitous-packet announcement handshake.
/// A profile with `rss` also carries configurable receive-side scaling: the
/// last accepted MQ or RSS control command chooses automatic or Toeplitz
/// steering, RSS state is exact machine state, and a selected RSS queue that
/// is reset drops rather than silently reclassifying the packet. A profile
/// with `hashReport` extends the negotiated virtio header to twenty bytes,
/// configures hashes either through RSS or HASH_CONFIG as virtio assigns
/// them, and publishes exact values or REPORT_NONE. UDP fragmentation
/// offload remains outside tvmm's profile.
public struct VirtioNet {
  public let function: VirtioPCIFunction
  public let pairCount: Int
  private let backend: NetBackend

  public static let pairLimit = 64
  public static let segmentLimit = 128

  static let controlGuestOffloadsFeature = 2
  static let controlQueueFeature = 17
  static let receiveModeFeature = 18
  static let vlanFeature = 19
  static let receiveExtraFeature = 20
  static let guestAnnounceFeature = 21
  static let multiqueueFeature = 22
  static let stationAddressFeature = 23
  static let hashReportFeature = 57
  static let guestHeaderLengthFeature = 59
  static let rssFeature = 60
  static let receiveChecksumFeature = 1
  static let receiveTso4Feature = 7
  static let mergeableFeature = 15

  public init?(
    queueSize: UInt16, vectors: UInt16, profile: VirtioNetProfile, host: any NetHost
  ) {
    guard profile.mac.count == 6, (1...Self.pairLimit).contains(profile.pairs),
      profile.mtu >= 68, profile.mtu <= 65_535,
      (!profile.tso4 || profile.checksum), (!profile.tso6 || profile.checksum),
      (!profile.receiveTso4 || profile.receiveChecksum),
      (!profile.receiveTso6 || profile.receiveChecksum),
      (!profile.receiveUso4 || profile.receiveChecksum),
      (!profile.receiveUso6 || profile.receiveChecksum),
      (!profile.receiveEcn || profile.receiveTso4 || profile.receiveTso6),
      (!profile.hostUso || profile.checksum),
      (!profile.hostEcn || profile.tso4 || profile.tso6),
      (!(profile.rss || profile.hashReport)
        || profile.rssHashTypes & ~NetRssState.supportedHashTypes == 0)
    else { return nil }
    let queueCount = profile.pairs * 2 + 1
    let backend = NetBackend(host, profile: profile)
    var features: UInt64 = (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
      | (1 << 3) | (1 << 5) | (1 << 16)
    features |= 1 << Self.controlGuestOffloadsFeature
    features |= 1 << Self.controlQueueFeature | 1 << Self.receiveModeFeature
    features |= 1 << Self.vlanFeature | 1 << Self.receiveExtraFeature
    features |= 1 << Self.guestAnnounceFeature
    features |= 1 << Self.stationAddressFeature
    if profile.checksum { features |= 1 << 0 }
    if profile.tso4 { features |= 1 << 11 }
    if profile.tso6 { features |= 1 << 12 }
    if profile.hostUso { features |= 1 << Self.hostUsoFeature }
    if profile.hostEcn { features |= 1 << Self.hostEcnFeature }
    if profile.tso4 || profile.tso6 || profile.hostUso {
      features |= 1 << Self.guestHeaderLengthFeature
    }
    if profile.pairs > 1 { features |= 1 << Self.multiqueueFeature }
    if profile.rss { features |= 1 << Self.rssFeature }
    if profile.hashReport { features |= 1 << Self.hashReportFeature }
    if profile.receiveChecksum { features |= 1 << Self.receiveChecksumFeature }
    if profile.receiveTso4 { features |= 1 << Self.receiveTso4Feature }
    if profile.receiveTso6 { features |= 1 << Self.receiveTso6Feature }
    if profile.receiveEcn { features |= 1 << Self.receiveEcnFeature }
    if profile.receiveUso4 { features |= 1 << Self.receiveUso4Feature }
    if profile.receiveUso6 { features |= 1 << Self.receiveUso6Feature }
    if profile.mergeable { features |= 1 << Self.mergeableFeature }
    guard
      let function = VirtioPCIFunction(
        device: 1, classCode: 0x020000, features: features,
        queues: Array(repeating: queueSize, count: queueCount), vectors: vectors,
        configLength: profile.rss || profile.hashReport ? 24 : 12, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    pairCount = profile.pairs
    backend.function = function
  }

  /// The pairs the driver said it uses; one until it says otherwise.
  public var activePairs: Int { backend.activePairs }
  /// The station address, which the driver may have replaced.
  public var mac: [UInt8] { backend.mac }
  /// Packets handed to the guest on each pair's receive queue since the
  /// device was made; a packet larger than a segment given whole is one.
  public var receivedFrames: [UInt64] { backend.delivered }

  /// Whether the device configuration presently asks the guest to announce
  /// itself on the network. This bit is exact machine state across snapshots.
  public var guestAnnouncementPending: Bool { backend.announcePending }

  /// The dynamic guest receive offload bitmask currently in force. Negotiated
  /// offloads start enabled for backward compatibility; an accepted
  /// CTRL_GUEST_OFFLOADS_SET command replaces exactly this state and cannot
  /// widen it beyond negotiation.
  public var enabledGuestOffloads: UInt64 { backend.enabledGuestOffloads }

  /// Validate a requested feature set against virtio-net's dependency rules
  /// before FEATURES_OK can commit it. This deliberately exposes the same
  /// decision the PCI transport uses: segmentation, checksum, ECN, receive
  /// mode and control-queue feature combinations are exact negotiation
  /// behavior, not a post-hoc packet-path surprise.
  public func validateFeatures(_ requested: UInt64) -> Bool {
    backend.validateFeatures(requested)
  }

  /// Ask the guest to emit gratuitous network announcements, normally after
  /// its link or host migration moved the machine. The request is committed
  /// when this returns; the boolean is the configuration-change interrupt's
  /// delivery result, not whether the status bit exists. False without the
  /// negotiated feature or a ready transport, or when interrupt injection
  /// failed after the bit was committed. Called on the machine lane.
  @discardableResult public func requestGuestAnnouncement() -> Bool {
    guard function.common.transport.ready(),
      Self.feature(function.common.transport.accepted, Self.guestAnnounceFeature)
    else { return false }
    backend.announcePending = true
    return function.configChanged()
  }

  /// The link has a frame and had none: hand it, and what follows it, to
  /// the guest. Called on the serialized VM device loop.
  public func linkReady() {
    guard function.common.transport.ready() else { return }
    backend.feed()
  }

  /// Retry one queue after link readiness. Called on the serialized VM device
  /// loop; a host wait never consumes the guest's descriptor head.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue),
      function.common.queues[queue].enabled
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  static func feature(_ accepted: UInt64, _ bit: Int) -> Bool {
    accepted & (UInt64(1) << bit) != 0
  }

  static let receiveTso6Feature = 8
  static let receiveEcnFeature = 9
  static let hostEcnFeature = 13
  static let receiveUso4Feature = 54
  static let receiveUso6Feature = 55
  static let hostUsoFeature = 56

  /// The negotiated modern header length. HASH_REPORT extends the one
  /// virtio-net header layout used in both directions; the extra fields are
  /// written only for receive packets and ignored on transmit.
  static func headerBytes(acceptedFeatures: UInt64) -> Int {
    feature(acceptedFeatures, hashReportFeature) ? 20 : 12
  }

  private static func gather(_ segments: [Segment], _ host: any NetHost) -> [UInt8]? {
    var total = 0
    for span in segments where !span.writable { total += Int(span.length) }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(total)
    for span in segments where !span.writable {
      let part = host.read(span.address, count: Int(span.length))
      guard part.count == Int(span.length) else { return nil }
      bytes.append(contentsOf: part)
    }
    return bytes
  }

  private static func scatter(
    _ segments: [Segment], _ bytes: ArraySlice<UInt8>, _ host: any NetHost
  ) -> Bool {
    var capacity = 0
    for span in segments where span.writable { capacity += Int(span.length) }
    guard bytes.count <= capacity else { return false }
    var done = bytes.startIndex
    for span in segments where span.writable && done < bytes.endIndex {
      let take = min(Int(span.length), bytes.endIndex - done)
      host.writeBytes(span.address, bytes[done..<(done + take)])
      done += take
    }
    return done == bytes.endIndex
  }

  private static func checked(_ segments: [Segment], writable: Bool) -> UInt64? {
    guard !segments.isEmpty, segments.count <= VirtioNet.segmentLimit else { return nil }
    var total: UInt64 = 0
    for span in segments {
      guard span.writable == writable,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address,
        span.length <= DeviceIoLimit.bytes - total
      else { return nil }
      total += span.length
    }
    return total
  }

  private static func validFrameSize(_ count: Int, _ profile: VirtioNetProfile) -> Bool {
    count >= 14 && UInt64(count) <= profile.mtu + 18
  }

  private static func checksumFields(
    _ frame: [UInt8], _ start: UInt64, _ offset: UInt64
  ) -> Bool {
    start < UInt64(frame.count) && offset <= 65_535 && start + offset + 2 <= UInt64(frame.count)
  }

  /// Complete a network-order one's-complement checksum in an unsegmented
  /// frame. The guest-supplied field is part of the sum, as virtio requires
  /// for the partial pseudo-header checksum.
  private static func completeChecksum(_ frame: inout [UInt8], start: Int, offset: Int) {
    let at = start + offset
    var sum: UInt64 = 0
    for index in start..<frame.count {
      sum += ((index - start) % 2 == 0) ? UInt64(frame[index]) << 8 : UInt64(frame[index])
    }
    while sum > 65_535 { sum = (sum & 65_535) + (sum >> 16) }
    let value = sum ^ 65_535
    frame[at] = UInt8(value >> 8)
    frame[at + 1] = UInt8(value & 255)
  }

  private static func transmit(
    segments: [Segment], host: any NetHost, profile: VirtioNetProfile,
    acceptedFeatures: UInt64, packetOverride: NetTxPacket? = nil,
    snapshot: ((NetTxPacket) -> Void)? = nil, sent: ([UInt8]) -> Void
  ) -> QueueTransfer {
    let headerBytes = Self.headerBytes(acceptedFeatures: acceptedFeatures)
    guard let total = checked(segments, writable: false), total >= UInt64(headerBytes + 14) else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      let packet: NetTxPacket
      let frame: [UInt8]
      if let retained = packetOverride {
        packet = retained
        frame = retained.frame
      } else {
        guard let command = gather(segments, host), command.count == Int(total) else {
          return .invalid
        }
        let flags = command[0]
        let gso = command[1]
        // DATA_VALID and RSC_INFO are receive-only flags the driver must
        // never transmit. Higher unrecognized bits are ignored exactly as
        // virtio's transmit rule requires, so future flag extensions do not
        // break the queue. `num_buffers` is receive-side mergeable-buffer
        // output and is reserved zero in a transmit header.
        guard flags & 0x06 == 0, command[10] == 0, command[11] == 0 else {
          return .invalid
        }
        let wantsChecksum = flags & 1 != 0
        guard !wantsChecksum || feature(acceptedFeatures, 0) else { return .invalid }
        let headerLength = vword(command, 2, 2)
        let segmentSize = vword(command, 4, 2)
        let checksumStart = vword(command, 6, 2)
        let checksumOffset = vword(command, 8, 2)
        var decodedFrame = Array(command[headerBytes...])
        guard gso != 0 || validFrameSize(decodedFrame.count, profile) else { return .invalid }

        let needsChecksumFields = wantsChecksum || gso != 0
        if needsChecksumFields
          && !checksumFields(decodedFrame, checksumStart, checksumOffset)
        { return .invalid }

        // A segmentation request has no meaning without its partial
        // checksum or MSS. hdr_len is not trusted: the device parses the
        // frame and publishes the real replicated-header length to the
        // link. When GUEST_HDRLEN was negotiated the supplied field is
        // contractual and must agree with it.
        var exactHeaderLength: UInt16 = 0
        if gso != 0 {
          guard wantsChecksum, segmentSize != 0,
            let exact = NetSegmenter.transmitHeaderLength(
              frame: decodedFrame, gsoType: gso,
              checksumStart: UInt16(checksumStart), checksumOffset: UInt16(checksumOffset),
              acceptedFeatures: acceptedFeatures)
          else { return .invalid }
          if feature(acceptedFeatures, Self.guestHeaderLengthFeature),
            headerLength != UInt64(exact)
          { return .invalid }
          exactHeaderLength = exact
        }

        var packetChecksumStart: UInt16 = .max
        var packetChecksumOffset: UInt16 = 0
        if gso == 0 && wantsChecksum {
          completeChecksum(
            &decodedFrame, start: Int(checksumStart), offset: Int(checksumOffset))
        } else if needsChecksumFields {
          packetChecksumStart = UInt16(checksumStart)
          packetChecksumOffset = UInt16(checksumOffset)
        }

        let decoded = NetTxPacket(
          frame: decodedFrame, checksumStart: packetChecksumStart,
          checksumOffset: packetChecksumOffset, gsoType: UInt8(gso),
          headerLength: exactHeaderLength, segmentSize: UInt16(segmentSize))
        snapshot?(decoded)
        packet = decoded
        frame = decodedFrame
      }
      switch host.transmit(packet) {
      case .wait: return .waitForHost
      case .completed:
        sent(frame)
        return .complete(0)
      }
    }
  }

  /// What a receive chain can hold, nil for one nothing may be written
  /// to: with mergeable buffers a chain holds at least the header, without
  /// them at least the header and the smallest frame.
  fileprivate static func capacity(_ segments: [Segment], merged: Bool, headerBytes: Int) -> Int? {
    guard let capacity = checked(segments, writable: true),
      capacity >= UInt64(headerBytes + (merged ? 0 : 14))
    else { return nil }
    return Int(capacity)
  }

  /// Write a chain's part of a packet into it.
  fileprivate static func place(
    _ bytes: ArraySlice<UInt8>, segments: [Segment], host: any NetHost
  ) -> Bool {
    host.withPinnedPayload(segments) {
      scatter(segments, bytes, host) ? .complete(UInt64(bytes.count)) : .invalid
    } == .complete(UInt64(bytes.count))
  }

  fileprivate static func frameLimit(_ profile: VirtioNetProfile) -> Int { Int(profile.mtu) + 18 }
  fileprivate static func deliverable(_ frame: [UInt8], _ profile: VirtioNetProfile) -> Bool {
    validFrameSize(frame.count, profile)
  }
  /// The most chains one packet is spread over.
  fileprivate static let mergeLimit = 256

  /// One command of the control queue: class, command and its data, all
  /// driver-readable, then the byte the device answers in. A command the
  /// driver had no right to send, or that is not whole, is answered as an
  /// error and changes nothing; only a chain with no place for the answer
  /// is the driver's fault at the queue.
  fileprivate static func control(
    segments: [Segment], host: any NetHost, apply: ([UInt8]) -> Bool
  ) -> QueueTransfer {
    guard segments.count <= segmentLimit, let answer = segments.last, answer.writable,
      answer.length >= 1
    else { return .invalid }
    var total: UInt64 = 0
    for span in segments.dropLast() {
      guard !span.writable, span.length <= DeviceIoLimit.bytes - total else { return .invalid }
      total += span.length
    }
    guard total >= 2 else { return .invalid }
    return host.withPinnedPayload(segments) {
      guard let command = gather(Array(segments.dropLast()), host), command.count == Int(total)
      else { return .invalid }
      host.writeByte(answer.address, apply(command) ? 0 : 1)
      return .complete(1)
    }
  }

  /// Validate and execute one TX descriptor chain: entirely
  /// driver-readable, never fragmented across atomic host ownership.
  static func transfer(
    segments: [Segment], host: any NetHost, profile: VirtioNetProfile,
    acceptedFeatures: UInt64, packetOverride: NetTxPacket? = nil,
    snapshot: ((NetTxPacket) -> Void)? = nil, sent: ([UInt8]) -> Void = { _ in }
  ) -> QueueTransfer {
    transmit(
      segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures,
      packetOverride: packetOverride, snapshot: snapshot, sent: sent)
  }
}

private final class NetBackend: VirtioPCIBackend {
  let host: any NetHost
  let profile: VirtioNetProfile
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The validated packet of each transmit queue's retained head. Link
  /// `.wait` is pre-transfer backpressure, so the retry must offer the same
  /// packet rather than reinterpret memory the uncompleted driver owns.
  var retainedPackets: [Int: NetTxPacket] = [:]
  var master = false
  var acceptedFeatures: UInt64 = 0
  var ram: GuestAperture { host.ram }

  var activePairs = 1
  var mac: [UInt8]
  var filter = NetReceiveFilter()
  var steering = NetSteering()
  /// The last accepted steering command chooses the mode. `rss` retains the
  /// accepted key and table even if a later MQ command returns receive
  /// steering to automatic mode; only device reset discards it.
  var steeringUsesRss = false
  var rss: NetRssState?
  /// Guest receive offloads currently enabled by the dynamic offload
  /// control. Feature negotiation starts each negotiated offload enabled for
  /// backward compatibility; CTRL_GUEST_OFFLOADS_SET replaces exactly the
  /// configurable bits and never widens them beyond the negotiated features.
  var enabledGuestOffloads: UInt64 = 0
  /// VIRTIO_NET_S_ANNOUNCE in the status byte: the device asks the guest
  /// for gratuitous network announcements until the driver's control ACK.
  var announcePending = false
  /// HASH_CONFIG state used when RSS is not negotiated. Nil is virtio's
  /// initial state exactly: all hash types disabled and every report NONE.
  var hashParameters: NetHashParameters?
  /// A frame taken from the link whose receive queue had no buffer for it
  /// yet. Frames behind it wait in the link, so order holds across queues
  /// and nothing is lost to a slow queue.
  var held: (pair: Int, packet: NetRxPacket)?
  /// The rest of a large packet the device made plain frames of, last
  /// first. They go before anything else the link has.
  var spill: [NetRxPacket] = []
  var delivered: [UInt64]
  var feeding = false

  /// Frames handed over in one turn of the device loop before the rest is
  /// left to a later turn.
  static let framesPerTurn = 256

  init(_ host: any NetHost, profile: VirtioNetProfile) {
    self.host = host
    self.profile = profile
    mac = profile.mac
    delivered = [UInt64](repeating: 0, count: profile.pairs)
  }

  private var controlQueue: Int { profile.pairs * 2 }
  private func accepted(_ bit: Int) -> Bool { VirtioNet.feature(acceptedFeatures, bit) }

  /// The receive offload bits VIRTIO_NET_CTRL_GUEST_OFFLOADS_SET may name.
  /// UFO is absent because tvmm does not offer or implement UDP
  /// fragmentation offload; every other bit is one this device can honor.
  private static let configurableGuestOffloads: UInt64 = (1 << VirtioNet.receiveChecksumFeature)
    | (1 << VirtioNet.receiveTso4Feature) | (1 << VirtioNet.receiveTso6Feature)
    | (1 << VirtioNet.receiveEcnFeature) | (1 << VirtioNet.receiveUso4Feature)
    | (1 << VirtioNet.receiveUso6Feature)

  private var defaultGuestOffloads: UInt64 {
    acceptedFeatures & Self.configurableGuestOffloads
  }

  private static func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64, _ width: Int) {
    for index in 0..<width { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  var configuration: [UInt8] {
    var bytes = [UInt8](repeating: 0, count: profile.rss || profile.hashReport ? 24 : 12)
    for index in 0..<6 { bytes[index] = mac[index] }
    bytes[6] = (profile.linkUp ? 1 : 0) | (announcePending ? 2 : 0)
    Self.put(&bytes, 8, UInt64(profile.pairs), 2)
    Self.put(&bytes, 10, profile.mtu, 2)
    if profile.rss || profile.hashReport {
      // Virtio's fixed layout leaves bytes 12...15 for duplex and speed;
      // neither exists in tvmm's exact link model. Byte 16 is speed duplex's
      // reserved byte in that layout. Hash capabilities begin at byte 17;
      // the indirection-table capability exists only with RSS and remains
      // zero for a hash-report-only device.
      bytes[17] = UInt8(NetRssState.keyByteLimit)
      if profile.rss { Self.put(&bytes, 18, UInt64(NetRssState.indirectionLimit), 2) }
      Self.put(&bytes, 20, UInt64(profile.rssHashTypes), 4)
    }
    return bytes
  }

  /// A driver has the control queue only by negotiating it, and pairs
  /// past the first only with the means to say how many it uses.
  private func supported(_ queue: Int) -> Bool {
    if queue == controlQueue { return accepted(VirtioNet.controlQueueFeature) }
    return queue / 2 == 0
      || ((accepted(VirtioNet.multiqueueFeature) || accepted(VirtioNet.rssFeature))
        && accepted(VirtioNet.controlQueueFeature))
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue >= 0, queue <= controlQueue, supported(queue), pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    // Feature support restricts pin. Resetting a valid but never enabled
    // queue is trivially complete because it has no ring state.
    guard queue >= 0, queue <= controlQueue else { return false }
    pumps[queue] = nil
    // Only a transmit queue can retain a packet. The link had not accepted
    // it, so queue reset cancels that retry without consuming or completing
    // it; control effects and already accepted receive frames are device
    // state rather than ring state and survive.
    retainedPackets[queue] = nil
    return true
  }

  private func forget() {
    pumps.removeAll()
    // Reset is the cancellation point of pre-transfer backpressure. No link
    // accepted these packets, so they are dropped with the queue pumps.
    retainedPackets.removeAll()
    acceptedFeatures = 0
    activePairs = 1
    mac = profile.mac
    filter = NetReceiveFilter()
    steering.clear()
    steeringUsesRss = false
    rss = nil
    enabledGuestOffloads = 0
    hashParameters = nil
    held = nil
    spill = []
    announcePending = false
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    forget()
    return true
  }

  func validateFeatures(_ requested: UInt64) -> Bool {
    func has(_ bit: Int) -> Bool { requested & (UInt64(1) << bit) != 0 }
    if has(VirtioNet.receiveTso4Feature) || has(VirtioNet.receiveTso6Feature) {
      guard has(VirtioNet.receiveChecksumFeature) else { return false }
    }
    if has(11) || has(12) || has(VirtioNet.hostUsoFeature) {
      guard has(0) else { return false }
    }
    if has(VirtioNet.receiveUso4Feature) || has(VirtioNet.receiveUso6Feature) {
      guard has(VirtioNet.receiveChecksumFeature) else { return false }
    }
    if has(VirtioNet.receiveEcnFeature),
      !has(VirtioNet.receiveTso4Feature), !has(VirtioNet.receiveTso6Feature)
    { return false }
    if has(VirtioNet.hostEcnFeature), !has(11), !has(12) { return false }
    if has(VirtioNet.controlGuestOffloadsFeature) || has(VirtioNet.receiveModeFeature)
      || has(VirtioNet.vlanFeature) || has(VirtioNet.receiveExtraFeature)
      || has(VirtioNet.guestAnnounceFeature)
      || has(VirtioNet.multiqueueFeature) || has(VirtioNet.stationAddressFeature)
      || has(VirtioNet.hashReportFeature) || has(VirtioNet.rssFeature)
    {
      guard has(VirtioNet.controlQueueFeature) else { return false }
    }
    return true
  }

  func transportStateDidChange() {
    let accepted = function?.common.transport.accepted ?? 0
    if accepted != acceptedFeatures {
      enabledGuestOffloads = accepted & Self.configurableGuestOffloads
    }
    acceptedFeatures = accepted
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.keys { host.schedule(queue: queue, waiting: false) }
    }
    return true
  }

  // MARK: Control queue

  private func word(_ bytes: [UInt8], _ at: Int, _ width: Int) -> Int {
    var value = 0
    for index in 0..<width { value |= Int(bytes[at + index]) << (index * 8) }
    return value
  }

  /// False for a command that is refused; nothing has changed then.
  private func command(_ bytes: [UInt8]) -> Bool {
    let data = Array(bytes[2...])
    switch (bytes[0], bytes[1]) {
    case (0, 0), (0, 1):
      guard accepted(VirtioNet.receiveModeFeature), data.count == 1, data[0] <= 1 else {
        return false
      }
      if bytes[1] == 0 { filter.promiscuous = data[0] == 1 }
      else { filter.allMulticast = data[0] == 1 }
      return true
    case (0, 2...5):
      // ALLUNI, NOMULTI, NOUNI and NOBCAST are the CTRL_RX_EXTRA command
      // set. CTRL_RX alone carries only PROMISC and ALLMULTI.
      guard accepted(VirtioNet.receiveExtraFeature), data.count == 1, data[0] <= 1 else {
        return false
      }
      let on = data[0] == 1
      switch bytes[1] {
      case 2: filter.allUnicast = on
      case 3: filter.noMulticast = on
      case 4: filter.noUnicast = on
      default: filter.noBroadcast = on
      }
      return true
    case (1, 0):
      // Two tables, each a count and that many addresses: unicast, then
      // multicast.
      guard accepted(VirtioNet.receiveModeFeature) else { return false }
      var tables: [[UInt64]] = []
      var at = 0
      for _ in 0..<2 {
        guard data.count - at >= 4 else { return false }
        let count = word(data, at, 4)
        at += 4
        guard count <= (data.count - at) / 6 else { return false }
        var table: [UInt64] = []
        // Past what the device keeps the addresses are not read: the
        // table is then held as "all of this kind".
        for index in 0..<min(count, NetReceiveFilter.tableLimit + 1) {
          table.append(NetReceiveFilter.key(data[(at + index * 6)..<(at + index * 6 + 6)]))
        }
        at += count * 6
        tables.append(table)
      }
      guard at == data.count else { return false }
      filter.unicastOverflow = tables[0].count > NetReceiveFilter.tableLimit
      filter.unicast = filter.unicastOverflow ? [] : Set(tables[0])
      filter.multicastOverflow = tables[1].count > NetReceiveFilter.tableLimit
      filter.multicast = filter.multicastOverflow ? [] : Set(tables[1])
      return true
    case (1, 1):
      // A station address is one station's: not a group address.
      guard accepted(VirtioNet.stationAddressFeature), data.count == 6, data[0] & 1 == 0 else {
        return false
      }
      mac = data
      return true
    case (2, 0), (2, 1):
      // VLAN_ADD/DEL carry exactly one little-endian twelve-bit VLAN id.
      guard accepted(VirtioNet.vlanFeature), data.count == 2 else { return false }
      let identifier = word(data, 0, 2)
      guard identifier <= 0xfff else { return false }
      if bytes[1] == 0 {
        filter.vlans.insert(UInt16(identifier))
      } else {
        filter.vlans.remove(UInt16(identifier))
      }
      return true
    case (3, 0):
      // ANNOUNCE_ACK has no command-specific data; the acknowledgement
      // clears the status bit before the control chain is marked used.
      guard accepted(VirtioNet.guestAnnounceFeature), data.isEmpty else { return false }
      announcePending = false
      return true
    case (5, 0):
      // CTRL_GUEST_OFFLOADS_SET carries exactly the little-endian feature
      // bitmask of guest receive offloads. Negotiated offloads begin enabled;
      // this command replaces that dynamic state but cannot enable an
      // offload whose feature negotiation did not admit it.
      guard accepted(VirtioNet.controlGuestOffloadsFeature), data.count == 8 else {
        return false
      }
      var offloads: UInt64 = 0
      for index in 0..<8 { offloads |= UInt64(data[index]) << (index * 8) }
      guard offloads & ~Self.configurableGuestOffloads == 0,
        offloads & ~acceptedFeatures == 0
      else { return false }
      enabledGuestOffloads = offloads
      return true
    case (4, 0):
      guard accepted(VirtioNet.multiqueueFeature), data.count == 2 else { return false }
      let pairs = word(data, 0, 2)
      guard (1...profile.pairs).contains(pairs) else { return false }
      activePairs = pairs
      // Virtio's steering mode is last-command-wins whenever both automatic
      // steering and configurable RSS are negotiated.
      steeringUsesRss = false
      return true
    case (4, 1):
      guard accepted(VirtioNet.rssFeature), data.count >= 12 else { return false }
      let hashTypes = UInt32(word(data, 0, 4))
      guard hashTypes & ~profile.rssHashTypes == 0 else { return false }
      let mask = word(data, 4, 2) + 1
      guard mask <= NetRssState.indirectionLimit, mask & (mask - 1) == 0 else { return false }
      // `rss_rq_id` carries bits 1...16 of the receive virtqueue index as
      // the low fifteen bits of the wire word; bit 15 is reserved. Because
      // receive pair p is virtqueue index 2p, the wire value is p itself —
      // receiveq4 (virtqueue index 6) is encoded as 3, not shifted left as
      // the virtqueue index would be.
      let encodedUnclassified = word(data, 6, 2)
      guard encodedUnclassified & 0x8000 == 0 else { return false }
      let unclassified = encodedUnclassified
      var table: [UInt16] = []
      for index in 0..<mask {
        let encoded = word(data, 8 + index * 2, 2)
        guard encoded & 0x8000 == 0 else { return false }
        table.append(UInt16(encoded))
      }
      let transmitAt = 8 + mask * 2
      guard data.count >= transmitAt + 3 else { return false }
      let maximumTransmit = word(data, transmitAt, 2)
      let keyLength = Int(data[transmitAt + 2])
      guard keyLength <= NetRssState.keyByteLimit,
        data.count == transmitAt + 3 + keyLength
      else { return false }
      let key = keyLength == 0 ? [] : Array(data[(transmitAt + 3)..<(transmitAt + 3 + keyLength)])
      func queueExists(_ pair: Int) -> Bool {
        pair >= 0 && pair < profile.pairs && pumps[pair * 2] != nil
          && pumps[pair * 2]?.broken == false
      }
      guard queueExists(unclassified), table.allSatisfy({ queueExists(Int($0)) }),
        let accepted = NetRssState(
          hashTypes: hashTypes, key: key, unclassifiedPair: unclassified,
          indirection: table, maxTransmitPairs: maximumTransmit, pairLimit: profile.pairs)
      else { return false }
      rss = accepted
      steeringUsesRss = true
      return true
    case (4, 2):
      // HASH_CONFIG is the hash-report parameter command of a device that
      // does not use RSS. virtio gives the RSS command this role when RSS
      // is negotiated, so accepting both parameter spaces would make the
      // last-command-wins rule ambiguous here.
      guard accepted(VirtioNet.hashReportFeature), !accepted(VirtioNet.rssFeature),
        data.count >= 13
      else { return false }
      let hashTypes = UInt32(word(data, 0, 4))
      guard hashTypes & ~profile.rssHashTypes == 0,
        data[4..<12].allSatisfy({ $0 == 0 })
      else { return false }
      let keyLength = Int(data[12])
      guard keyLength <= NetRssState.keyByteLimit, data.count == 13 + keyLength else {
        return false
      }
      let key = keyLength == 0 ? [] : Array(data[13..<(13 + keyLength)])
      if hashTypes == 0, key.isEmpty {
        hashParameters = nil
      } else {
        guard let parameters = NetHashParameters(hashTypes: hashTypes, key: key) else {
          return false
        }
        hashParameters = parameters
      }
      steeringUsesRss = false
      return true
    default:
      return false
    }
  }

  // MARK: Queues

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard supported(queue), master, let function, var pump = pumps[queue] else { return false }
    if queue != controlQueue && queue % 2 == 0 {
      feed()
      return pumps[queue]?.broken == false
    }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        if queue == controlQueue {
          return VirtioNet.control(segments: segments, host: host, apply: command)
        }
        var produced: NetTxPacket?
        let transfer = VirtioNet.transfer(
          segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures,
          packetOverride: retainedPackets[queue], snapshot: { produced = $0 },
          sent: { self.steering.sent($0, pair: queue / 2) })
        if transfer == .waitForHost {
          if retainedPackets[queue] == nil, let produced { retainedPackets[queue] = produced }
        } else {
          retainedPackets[queue] = nil
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    // The driver may have just changed what is received and where.
    if queue == controlQueue { feed() }
    return result != .broken && delivered
  }

  /// The pair a frame goes to: the one its flow was sent on, or the first
  /// when that one has no usable queue. Nil when no queue can take it.
  private func target(_ frame: [UInt8]) -> Int? {
    if steeringUsesRss, let rss {
      let pair = rss.pair(for: frame)
      // A queue selected by RSS is authoritative. virtio drops the packet
      // when that receive queue is reset; silently falling back to queue 0
      // would reorder and duplicate traffic that the guest explicitly
      // classified elsewhere.
      guard let pump = pumps[pair * 2], !pump.broken else { return nil }
      return pair
    }
    return steering.pair(for: frame, active: activePairs) { candidate in
      guard let pump = pumps[candidate * 2] else { return false }
      return !pump.broken
    }
  }

  private var guestChecksum: Bool {
    enabledGuestOffloads & (1 << VirtioNet.receiveChecksumFeature) != 0
  }
  /// A driver may take large packets only with the checksum left to it.
  /// The offer covers any TCP or UDP family the driver negotiated; the
  /// packet itself is checked below before it is given whole.
  private var guestLarge: Bool {
    guestChecksum
      && (enabledGuestOffloads & ((1 << VirtioNet.receiveTso4Feature) | (1 << VirtioNet.receiveTso6Feature)
        | (1 << VirtioNet.receiveUso4Feature) | (1 << VirtioNet.receiveUso6Feature))) != 0
  }

  private func guestTakesWhole(_ packet: NetRxPacket) -> Bool {
    guard guestChecksum, packet.large, let version = NetSegmenter.version(packet),
      let transport = NetSegmenter.transportProtocol(packet)
    else { return false }
    if transport == 17 {
      // UDP_L4 is family-neutral in the virtio header but GUEST_USO4 and
      // GUEST_USO6 are not. Admission therefore uses the parsed frame's
      // family, never the fact that a link called the packet UDP.
      return version == 6
        ? enabledGuestOffloads & (1 << VirtioNet.receiveUso6Feature) != 0
        : enabledGuestOffloads & (1 << VirtioNet.receiveUso4Feature) != 0
    }
    guard transport == 6 else { return false }
    let family = version == 6
      ? enabledGuestOffloads & (1 << VirtioNet.receiveTso6Feature) != 0
      : enabledGuestOffloads & (1 << VirtioNet.receiveTso4Feature) != 0
    return family
      && (!NetSegmenter.ecnCapable(packet)
        || enabledGuestOffloads & (1 << VirtioNet.receiveEcnFeature) != 0)
  }

  /// Make plain frames of a large packet: the first is returned, the rest
  /// go before whatever the link has next. Nil for a packet no frame of
  /// this device's MTU can be made of.
  private func split(_ packet: NetRxPacket) -> NetRxPacket? {
    guard let frames = NetSegmenter.frames(of: packet),
      frames.allSatisfy({ VirtioNet.deliverable($0, profile) })
    else { return nil }
    spill = frames.dropFirst().reversed().map { NetRxPacket(frame: $0) }
    return NetRxPacket(frame: frames[0])
  }

  /// The next packet the guest is to have from the link, already filtered
  /// and in a form its driver took.
  private func pull() -> NetRxPacket? {
    if let next = spill.popLast() { return next }
    let offer = NetRxOffer(
      frameBytes: VirtioNet.frameLimit(profile), checksum: guestChecksum,
      largeBytes: guestLarge ? NetSegmenter.largeLimit : 0)
    while true {
      switch host.receivePacket(offer) {
      case .wait: return nil
      case .packet(var packet):
        if packet.large {
          guard NetSegmenter.valid(packet) else { continue }
        } else {
          guard VirtioNet.deliverable(packet.frame, profile) else { continue }
        }
        if !filter.vlanAccepts(
          packet.frame, filtering: accepted(VirtioNet.vlanFeature))
          || (accepted(VirtioNet.receiveModeFeature)
            && !filter.accepts(packet.frame, station: mac))
        { continue }
        // What the link left to a guest that did not take it is done here.
        // TCP/IPv4 or TCP/IPv6 is whole only with that family's own offload;
        // ECN marks are whole only with the ECN bit, otherwise the marks are
        // carried by every segment the packet becomes.
        if packet.large, !guestTakesWhole(packet) {
          guard let first = split(packet) else { continue }
          packet = first
        } else if packet.partial, !guestChecksum {
          guard let frame = NetSegmenter.completed(packet) else { continue }
          packet = NetRxPacket(frame: frame)
        } else if packet.partial {
          guard NetSegmenter.checksumInside(packet) else { continue }
        }
        return packet
      }
    }
  }

  private enum Delivery {
    /// The guest has the packet.
    case placed
    /// The queue has no buffers for it yet.
    case full
    /// No buffer of this queue will ever hold it.
    case lost
    /// A large packet the buffers there are cannot hold: as plain frames.
    case divide
    case broken
  }

  /// The hash evidence the negotiated receive header carries for one frame.
  /// virtio gives the RSS configuration precedence whenever RSS itself was
  /// negotiated; otherwise HASH_CONFIG supplies the automatic-steering
  /// parameters. In both cases nil is the wire's REPORT_NONE state.
  private func calculatedHash(for frame: [UInt8]) -> NetRssHash? {
    guard accepted(VirtioNet.hashReportFeature) else { return nil }
    if accepted(VirtioNet.rssFeature) {
      guard let rss else { return nil }
      return NetToeplitz.classify(
        frame, enabled: rss.hashTypes, keyBits: rss.keyBits, hashTable: rss.hashTable)
    }
    return hashParameters?.hash(for: frame)
  }

  /// Give one packet to a receive queue: into the next chain, or with
  /// mergeable buffers across as many as it needs, all taken together.
  private func deliver(_ packet: NetRxPacket, queue: Int, layout: SplitQueueLayout) -> Delivery {
    guard var pump = pumps[queue] else { return .broken }
    defer { pumps[queue] = pump }
    let merged = accepted(VirtioNet.mergeableFeature)
    let extendedHeader = accepted(VirtioNet.hashReportFeature)
    let headerBytes = VirtioNet.headerBytes(acceptedFeatures: acceptedFeatures)
    let need = headerBytes + packet.frame.count
    var chains: [(head: UInt64, segments: [Segment], capacity: Int)] = []
    var capacity = 0
    while capacity < need {
      if chains.count == (merged ? VirtioNet.mergeLimit : 1) {
        // A buffer smaller than a frame of the device's MTU loses the
        // frame, as a short buffer does on any link.
        return packet.large ? .divide : .lost
      }
      switch pump.peek(
        layout, in: ram, memory: host,
        eventIndex: (acceptedFeatures & VirtioPCITransportFeature.eventIndex) != 0,
        indirectDescriptors: (acceptedFeatures
          & VirtioPCITransportFeature.indirectDescriptors) != 0,
        ahead: chains.count)
      {
      case .broken:
        return .broken
      case .none:
        // Rather than wait for buffers a guest may only give after it
        // received something, a large packet goes as frames.
        return chains.isEmpty || !packet.large ? .full : .divide
      case .chain(let head, let segments):
        guard let room = VirtioNet.capacity(segments, merged: merged, headerBytes: headerBytes) else {
          pump.broken = true
          return .broken
        }
        chains.append((head, segments, room))
        capacity += room
      }
    }
    var bytes = NetSegmenter.header(
      packet, buffers: chains.count, extended: extendedHeader,
      hash: extendedHeader ? calculatedHash(for: packet.frame) : nil)
    bytes.append(contentsOf: packet.frame)
    var done = 0
    var used: [(head: UInt64, used: UInt64)] = []
    used.reserveCapacity(chains.count)
    for chain in chains {
      let take = min(chain.capacity, bytes.count - done)
      guard VirtioNet.place(bytes[done..<(done + take)], segments: chain.segments, host: host)
      else {
        pump.broken = true
        return .broken
      }
      used.append((chain.head, UInt64(take)))
      done += take
    }
    pump.complete(
      layout, memory: host,
      eventIndex: (acceptedFeatures & VirtioPCITransportFeature.eventIndex) != 0,
      chains: used)
    return .placed
  }

  /// Move packets from the link into the receive queues until the link has
  /// none, the queue the next packet belongs to has no buffer, or this
  /// turn's share is used. A guest kick on a receive queue, the link
  /// becoming ready and a later turn all come here, so no queue has to be
  /// kicked for another's packets to move. The driver of each queue that
  /// was given something is told once, at the end.
  func feed() {
    guard master, let function, !feeding else { return }
    feeding = true
    var before: [Int: UInt64] = [:]
    defer {
      for (queue, previous) in before {
        guard let pump = pumps[queue] else { continue }
        if pump.wantsInterrupt(
          function.common.queues[queue], memory: host,
          eventIndex: (acceptedFeatures & VirtioPCITransportFeature.eventIndex) != 0,
          since: previous) {
          _ = function.queueInterrupt(queue)
        }
      }
      feeding = false
    }
    var budget = Self.framesPerTurn
    while true {
      if let waiting = held {
        // Its queue may have gone since it was taken.
        guard let pair = target(waiting.packet.frame) else {
          held = nil
          continue
        }
        held!.pair = pair
      } else {
        guard budget > 0 else {
          host.schedule(queue: 0, waiting: false)
          return
        }
        guard let packet = pull() else {
          host.schedule(queue: 0, waiting: true)
          return
        }
        // With no queue to take it the packet is lost.
        guard let pair = target(packet.frame) else { continue }
        held = (pair, packet)
      }
      let (pair, packet) = held!
      let queue = pair * 2
      if before[queue] == nil { before[queue] = pumps[queue]!.nextUsed }
      switch deliver(packet, queue: queue, layout: function.common.queues[queue]) {
      case .placed:
        held = nil
        budget -= 1
        delivered[pair] &+= 1
      case .lost:
        held = nil
      case .divide:
        held = split(packet).map { (pair, $0) }
      case .full:
        // The guest's next kick on this queue comes back here.
        return
      case .broken:
        // The packet goes to another queue, or nowhere.
        pumps[queue]?.broken = true
      }
    }
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= configuration.count
    else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= UInt64(configuration[offset + byte]) << (byte * 8)
    }
    return result
  }

  // The station address is set through the control queue; status and the
  // pair limit are the device's.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // The link's own state (a NAT's connections, a bridge's peers) is the
  // host's and is not carried: after a restore the guest's connections
  // find no peer and are reset, as when a router restarts. Nor are held
  // frames or the steering table: the frames are lost as on any link, and a
  // flow is steered again by the next frame the guest sends on it.
  func stoppedState() -> [UInt8]? {
    guard retainedPackets.isEmpty, stoppedMasterMatches(master, function: function) else { return nil }
    var out = StateWriter()
    out.put(counted: encodeQueues((0...controlQueue).map { pumps[$0] }, master: master))
    out.put(UInt64(activePairs), 2)
    for byte in mac { out.put(UInt64(byte), 1) }
    for flag in [
      filter.promiscuous, filter.allMulticast, filter.allUnicast, filter.noMulticast,
      filter.noUnicast, filter.noBroadcast, filter.unicastOverflow, filter.multicastOverflow,
    ] { out.put(flag) }
    for table in [filter.unicast, filter.multicast] {
      out.put(UInt64(table.count), 2)
      for address in table.sorted() { out.put(address, 6) }
    }
    out.put(UInt64(filter.vlans.count), 2)
    for identifier in filter.vlans.sorted() { out.put(UInt64(identifier), 2) }
    out.put(announcePending)
    // Hash and dynamic-offload state are extensions. Form 1 is the original
    // active-RSS record and remains byte-for-byte stable; form 2 carries the
    // retained RSS parameters independently of the last steering command and
    // the HASH_CONFIG parameters of a hash-report-only device. Form 3 is form
    // 2 plus the dynamic guest-offload bitmask and is used only when that
    // bitmask differs from the negotiation default, so an unmodified driver
    // keeps the older snapshot shape. No extension at all remains the pre-RSS
    // automatic form with every hash type disabled.
    func putRss(_ rss: NetRssState) {
      out.put(UInt64(rss.hashTypes), 4)
      out.put(UInt64(rss.key.count), 1)
      for byte in rss.key { out.put(UInt64(byte), 1) }
      out.put(UInt64(rss.unclassifiedPair), 2)
      out.put(UInt64(rss.indirection.count), 2)
      for pair in rss.indirection { out.put(UInt64(pair), 2) }
      out.put(UInt64(rss.maxTransmitPairs), 2)
    }
    // Retained-but-inactive RSS parameters are observable only through
    // HASH_REPORT: a later RSS command replaces them wholesale, so dropping
    // them without that feature preserves the older automatic record exactly.
    let retainedRssObservable = accepted(VirtioNet.hashReportFeature)
    let carriesGuestOffloads = enabledGuestOffloads != defaultGuestOffloads
    if !carriesGuestOffloads, steeringUsesRss, let rss, hashParameters == nil {
      out.put(true)
      putRss(rss)
    } else if carriesGuestOffloads || (retainedRssObservable && rss != nil)
      || hashParameters != nil
    {
      out.put(UInt64(carriesGuestOffloads ? 3 : 2), 1)
      out.put(steeringUsesRss)
      out.put(rss != nil)
      if let rss { putRss(rss) }
      out.put(hashParameters != nil)
      if let hashParameters {
        out.put(UInt64(hashParameters.hashTypes), 4)
        out.put(UInt64(hashParameters.key.count), 1)
        for byte in hashParameters.key { out.put(UInt64(byte), 1) }
      }
      if carriesGuestOffloads { out.put(enabledGuestOffloads, 8) }
    }
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    guard
      let state = decodeQueues(input.counted(), count: controlQueue + 1, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    let pairs = Int(input.take(2))
    var station: [UInt8] = []
    for _ in 0..<6 { station.append(UInt8(input.take(1))) }
    var restored = NetReceiveFilter()
    restored.promiscuous = input.flag()
    restored.allMulticast = input.flag()
    restored.allUnicast = input.flag()
    restored.noMulticast = input.flag()
    restored.noUnicast = input.flag()
    restored.noBroadcast = input.flag()
    restored.unicastOverflow = input.flag()
    restored.multicastOverflow = input.flag()
    var tables: [Set<UInt64>] = []
    for _ in 0..<2 {
      let count = Int(input.take(2))
      guard count <= NetReceiveFilter.tableLimit else { return false }
      var table: Set<UInt64> = []
      for _ in 0..<count { table.insert(input.take(6)) }
      guard table.count == count else { return false }
      tables.append(table)
    }
    let vlanCount = Int(input.take(2))
    guard vlanCount <= 4096 else { return false }
    var vlans: Set<UInt16> = []
    for _ in 0..<vlanCount {
      let identifier = input.take(2)
      guard identifier <= 0xfff else { return false }
      vlans.insert(UInt16(identifier))
    }
    guard vlans.count == vlanCount else { return false }
    let pending = input.flag()
    var rssValues: (
      hashTypes: UInt32, key: [UInt8], unclassifiedPair: Int, indirection: [UInt16],
      maxTransmitPairs: Int
    )?
    var hashValues: (hashTypes: UInt32, key: [UInt8])?
    var guestOffloadValues: UInt64?
    var steeringWanted = false
    func takeRss() -> (
      hashTypes: UInt32, key: [UInt8], unclassifiedPair: Int, indirection: [UInt16],
      maxTransmitPairs: Int
    ) {
      let hashTypes = UInt32(input.take(4))
      let keyLength = Int(input.take(1))
      var key: [UInt8] = []
      for _ in 0..<keyLength { key.append(UInt8(input.take(1))) }
      let unclassifiedPair = Int(input.take(2))
      let tableLength = Int(input.take(2))
      var indirection: [UInt16] = []
      for _ in 0..<tableLength { indirection.append(UInt16(input.take(2))) }
      let maxTransmitPairs = Int(input.take(2))
      return (hashTypes, key, unclassifiedPair, indirection, maxTransmitPairs)
    }
    if !input.finished {
      // Marker 1 is the original active-RSS extension. Marker 2 carries
      // steering mode, retained RSS state and HASH_CONFIG state separately.
      let marker = input.take(1)
      if marker == 1 {
        steeringWanted = true
        rssValues = takeRss()
      } else if marker == 2 || marker == 3 {
        steeringWanted = input.flag()
        if input.flag() { rssValues = takeRss() }
        if input.flag() {
          let hashTypes = UInt32(input.take(4))
          let keyLength = Int(input.take(1))
          var key: [UInt8] = []
          for _ in 0..<keyLength { key.append(UInt8(input.take(1))) }
          hashValues = (hashTypes, key)
        }
        if marker == 3 { guestOffloadValues = input.take(8) }
      } else {
        return false
      }
    }
    guard input.finished, (1...profile.pairs).contains(pairs), station[0] & 1 == 0 else {
      return false
    }
    restored.unicast = tables[0]
    restored.multicast = tables[1]
    restored.vlans = vlans
    // Which queues exist depends on what the driver negotiated.
    transportStateDidChange()
    guard pairs == 1 || accepted(VirtioNet.multiqueueFeature) else { return false }
    for (queue, position) in state.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    var restoredGuestOffloads = acceptedFeatures & Self.configurableGuestOffloads
    if let values = guestOffloadValues {
      // Without the control feature a same-shaped driver cannot have moved
      // the bitmask away from its negotiation default. With the feature the
      // record still may name only offload bits negotiation admitted.
      guard values & ~Self.configurableGuestOffloads == 0,
        values & ~acceptedFeatures == 0,
        accepted(VirtioNet.controlGuestOffloadsFeature) || values == restoredGuestOffloads
      else {
        _ = reset()
        return false
      }
      restoredGuestOffloads = values
    }
    var restoredRss: NetRssState?
    if let values = rssValues {
      func restoredQueueExists(_ pair: Int) -> Bool {
        pair >= 0 && pair < profile.pairs && state.queues[pair * 2]?.broken == false
      }
      guard accepted(VirtioNet.rssFeature),
        values.hashTypes & ~profile.rssHashTypes == 0,
        restoredQueueExists(values.unclassifiedPair),
        values.indirection.allSatisfy({ restoredQueueExists(Int($0)) }),
        let rssState = NetRssState(
          hashTypes: values.hashTypes, key: values.key,
          unclassifiedPair: values.unclassifiedPair, indirection: values.indirection,
          maxTransmitPairs: values.maxTransmitPairs, pairLimit: profile.pairs)
      else {
        _ = reset()
        return false
      }
      restoredRss = rssState
    }
    var restoredHash: NetHashParameters?
    if let values = hashValues {
      guard accepted(VirtioNet.hashReportFeature), !accepted(VirtioNet.rssFeature),
        values.hashTypes & ~profile.rssHashTypes == 0,
        let parameters = NetHashParameters(hashTypes: values.hashTypes, key: values.key)
      else {
        _ = reset()
        return false
      }
      restoredHash = parameters
    }
    // A record cannot select configurable steering without carrying the RSS
    // state that defines it; retaining RSS in automatic mode is valid.
    guard !steeringWanted || restoredRss != nil else {
      _ = reset()
      return false
    }
    activePairs = pairs
    mac = station
    filter = restored
    announcePending = pending
    rss = restoredRss
    hashParameters = restoredHash
    enabledGuestOffloads = restoredGuestOffloads
    steeringUsesRss = steeringWanted
    return setBusMaster(state.master)
  }
}
