// Modern single-buffer virtio-net. Receive checksum validation and TCP/UDP
// receive segmentation, transmit checksum completion and host TCP/UDP
// segmentation are negotiated; mergeable receive buffers and HASH_REPORT
// remain absent. The virtio 1.x base header is twelve bytes.
public let virtioNetChecksumFeature: UInt64 = 1
public let virtioNetGuestChecksumFeature: UInt64 = 1 << 1
public let virtioNetGuestTso4Feature: UInt64 = 1 << 7
public let virtioNetGuestTso6Feature: UInt64 = 1 << 8
public let virtioNetGuestEcnFeature: UInt64 = 1 << 9
public let virtioNetHostTso4Feature: UInt64 = 1 << 11
public let virtioNetHostTso6Feature: UInt64 = 1 << 12
public let virtioNetHostEcnFeature: UInt64 = 1 << 13
public let virtioNetGuestUso4Feature: UInt64 = 1 << 54
public let virtioNetGuestUso6Feature: UInt64 = 1 << 55
public let virtioNetHostUsoFeature: UInt64 = 1 << 56
public let virtioNetGuestHdrLenFeature: UInt64 = 1 << 59
/// VIRTIO_NET_F_CTRL_VQ: the device has a control virtqueue. Multi-queue
/// depends on it; by itself it changes nothing the device does.
public let virtioNetCtrlVqFeature: UInt64 = 1 << 17
/// VIRTIO_NET_F_CTRL_RX: the control queue carries promiscuous/all-multicast
/// mode commands and the MAC filtering tables. CTRL_VLAN and CTRL_RX_EXTRA
/// are never negotiated: the family contract has no VLAN filtering — a
/// negotiated device's empty VLAN table would drop every tagged frame — and
/// no filter state needs the extra suppression modes.
public let virtioNetCtrlRxFeature: UInt64 = 1 << 18
/// VIRTIO_NET_F_MQ: the device can use more than one transmit/receive queue
/// pair once the control queue selects them. Multiqueue is disabled by
/// default, so negotiating it alone keeps the device on its first pair.
public let virtioNetMqFeature: UInt64 = 1 << 22
/// VIRTIO_NET_F_RSS: configurable receive-side scaling through the control
/// virtqueue. It depends on CTRL_VQ, not on automatic-steering MQ.
public let virtioNetRssFeature: UInt64 = 1 << 60

// VIRTIO_NET_HASH_TYPE_* values offered in `supported_hash_types` and
// selected in an RSS command.
public let virtioNetHashTypeIPv4: UInt32 = 1
public let virtioNetHashTypeTCPv4: UInt32 = 1 << 1
public let virtioNetHashTypeUDPv4: UInt32 = 1 << 2
public let virtioNetHashTypeIPv6: UInt32 = 1 << 3
public let virtioNetHashTypeTCPv6: UInt32 = 1 << 4
public let virtioNetHashTypeUDPv6: UInt32 = 1 << 5
public let virtioNetHashTypeIPEx: UInt32 = 1 << 6
public let virtioNetHashTypeTCPEx: UInt32 = 1 << 7
public let virtioNetHashTypeUDPEx: UInt32 = 1 << 8
public let virtioNetHashTypes: UInt32 = 0x1ff

/// The RSS capabilities of one consistent configuration snapshot. Queue ids
/// in RSS commands are zero-based receive queue numbers: bits 1...16 of the
/// virtqueue index, so receiveq1 is 0 and receiveq4 is 3.
public struct NetRssCapabilities: Equatable, Sendable {
  public let keyBytes: UInt8
  public let indirectionEntries: UInt16
  public let hashTypes: UInt32

  public init(keyBytes: UInt8, indirectionEntries: UInt16, hashTypes: UInt32) {
    self.keyBytes = keyBytes
    self.indirectionEntries = indirectionEntries
    self.hashTypes = hashTypes
  }
}

public struct NetConfiguration: Equatable {
  public static let deviceBits: UInt64 = virtioNetGuestHdrLenFeature | virtioNetHostUsoFeature
    | virtioNetGuestUso6Feature | virtioNetGuestUso4Feature
    | virtioNetHostEcnFeature | virtioNetHostTso6Feature | virtioNetHostTso4Feature | virtioNetGuestEcnFeature
    | virtioNetGuestTso6Feature | virtioNetGuestTso4Feature | virtioNetMqFeature
    | virtioNetRssFeature | virtioNetCtrlVqFeature | virtioNetCtrlRxFeature | (1 << 16) | (1 << 5) | (1 << 3)
    | virtioNetGuestChecksumFeature | virtioNetChecksumFeature
  // STATUS, MAC, MTU, CTRL_VQ, MQ, RSS, checksums, TCP and UDP segmentation
  // in both directions, exact header lengths
  public let mac: [UInt8], linkUp: Bool?, mtu: UInt16?
  /// The most transmit/receive queue pairs the device can use: the validated
  /// `max_virtqueue_pairs` when MQ or RSS was negotiated, exactly one
  /// otherwise. Tarwin registers one network ring pair per hardware queue in
  /// use (Tarwin.md §21.4); the composition chooses how many pairs to create
  /// and steer to, never more than this count.
  public let queuePairs: UInt32
  /// RSS capability evidence when VIRTIO_NET_F_RSS was negotiated.
  public let rss: NetRssCapabilities?
  /// Whether VIRTIO_NET_F_CTRL_RX was negotiated: the control queue may
  /// carry receive-filtering commands. Without it the driver MUST NOT issue
  /// them, and exact family filtering is software-only.
  public let receiveFiltering: Bool

  public init(
    mac: [UInt8], linkUp: Bool?, mtu: UInt16?, queuePairs: UInt32 = 1,
    rss: NetRssCapabilities? = nil, receiveFiltering: Bool = false
  ) {
    self.mac = mac
    self.linkUp = linkUp
    self.mtu = mtu
    self.queuePairs = queuePairs
    self.rss = rss
    self.receiveFiltering = receiveFiltering
  }

  /// The net feature mask against one concrete offer. Virtio forbids taking
  /// host TCP/UDP segmentation without CSUM, ECN segmentation without a
  /// matching TSO feature, or guest TCP/UDP segmentation without GUEST_CSUM,
  /// even when a malformed device offers the dependent bit alone.
  public static func deviceBits(offered: UInt64) -> UInt64 {
    var bits = deviceBits
    if offered & virtioNetChecksumFeature == 0 {
      bits &= ~(virtioNetHostTso4Feature | virtioNetHostTso6Feature | virtioNetHostEcnFeature
        | virtioNetHostUsoFeature)
    }
    if offered & (virtioNetHostTso4Feature | virtioNetHostTso6Feature) == 0 {
      bits &= ~virtioNetHostEcnFeature
    }
    if offered & virtioNetGuestChecksumFeature == 0 {
      bits &= ~(virtioNetGuestTso4Feature | virtioNetGuestTso6Feature | virtioNetGuestEcnFeature
        | virtioNetGuestUso4Feature | virtioNetGuestUso6Feature)
    }
    if offered & (virtioNetGuestTso4Feature | virtioNetGuestTso6Feature) == 0 {
      bits &= ~virtioNetGuestEcnFeature
    }
    // Multi-queue, RSS and receive filtering all depend on the control
    // virtqueue: a device offering them without CTRL_VQ is offering nothing
    // the driver may take.
    if offered & virtioNetCtrlVqFeature == 0 {
      bits &= ~(virtioNetMqFeature | virtioNetRssFeature | virtioNetCtrlRxFeature)
    }
    return bits
  }

  /// Re-snapshot on configuration change. An unnegotiated field is unknown,
  /// not evidence of carrier or authorization to send jumbo frames.
  public static func snapshot(
    features: UInt64, configBytes: UInt64, generation: () -> UInt32, read: (Int) -> UInt8
  ) -> Self? {
    let status = features & (1 << 16) != 0
    let hasMTU = features & 8 != 0
    let multiQueue = features & (virtioNetMqFeature | virtioNetRssFeature) != 0
    let rssFeature = features & virtioNetRssFeature != 0
    // max_virtqueue_pairs exists for either MQ or RSS. The RSS capability
    // fields occupy the fixed configuration-layout bytes 17...23.
    guard features & 32 != 0,
      configBytes >= (rssFeature ? 24 : hasMTU ? 12 : multiQueue ? 10 : status ? 8 : 6)
    else { return nil }
    for _ in 0..<8 {
      let before = generation()
      let mac = (0..<6).map(read)
      let link: Bool? = status ? read(6) & 1 != 0 : nil
      let pairs: UInt32 = multiQueue ? UInt32(read(8)) | UInt32(read(9)) << 8 : 1
      let mtu: UInt16? = hasMTU ? UInt16(read(10)) | UInt16(read(11)) << 8 : nil
      let rss: NetRssCapabilities? =
        if rssFeature {
          NetRssCapabilities(
            keyBytes: read(17),
            indirectionEntries: UInt16(read(18)) | UInt16(read(19)) << 8,
            hashTypes: UInt32(read(20)) | UInt32(read(21)) << 8 | UInt32(read(22)) << 16
              | UInt32(read(23)) << 24)
        } else {
          nil
        }
      guard before == generation() else { continue }
      // A device offering multi-queue or RSS must report between 1 and
      // 0x8000 pairs. RSS itself requires at least the specification's
      // forty-byte key and 128-entry indirection table capacity.
      guard mac[0] & 1 == 0, mac.contains(where: { $0 != 0 }), mtu.map({ $0 >= 68 }) != false,
        pairs >= 1, pairs <= 0x8000,
        rss.map({ $0.keyBytes >= 40 && $0.indirectionEntries >= 128 }) != false
      else { return nil }
      return Self(
        mac: mac, linkUp: link, mtu: mtu, queuePairs: pairs, rss: rss,
        receiveFiltering: features & virtioNetCtrlRxFeature != 0)
    }
    return nil
  }
}

/// Segmentation features this driver can use on transmit. They are a subset
/// of the negotiated virtio feature word; ECN is usable only when the
/// corresponding host TSO feature and HOST_ECN were negotiated. Virtio has
/// one HOST_USO feature for UDP segmentation in both IP families.
public struct NetSegmentationCapabilities: Equatable, Sendable {
  public let tcp4: Bool
  public let tcp6: Bool
  public let ecn: Bool
  public let udp: Bool

  public init(tcp4: Bool = false, tcp6: Bool = false, ecn: Bool = false, udp: Bool = false) {
    self.tcp4 = tcp4
    self.tcp6 = tcp6
    self.ecn = ecn
    self.udp = udp
  }

  public init(features: UInt64) {
    let checksum = features & virtioNetChecksumFeature != 0
    tcp4 = checksum && features & virtioNetHostTso4Feature != 0
    tcp6 = checksum && features & virtioNetHostTso6Feature != 0
    ecn = (tcp4 || tcp6) && features & virtioNetHostEcnFeature != 0
    udp = checksum && features & virtioNetHostUsoFeature != 0
  }
}

/// Exact TCP or UDP segmentation metadata for one transmit packet. `gsoType`
/// is the virtio VIRTIO_NET_HDR_GSO_* byte including its ECN bit when required,
/// `headerBytes` the exact frame bytes through the transport header, and
/// `segmentBytes` the requested MSS.
public struct NetSegmentation: Equatable, Sendable {
  public let gsoType: UInt8
  public let headerBytes: UInt16
  public let segmentBytes: UInt16

  public init(gsoType: UInt8, headerBytes: UInt16, segmentBytes: UInt16) {
    self.gsoType = gsoType
    self.headerBytes = headerBytes
    self.segmentBytes = segmentBytes
  }
}


/// TCP and UDP receive-segmentation features this driver can accept. They are
/// the input-direction counterpart of `NetSegmentationCapabilities`: guest
/// TSO and USO features require GUEST_CSUM, and guest ECN requires a guest
/// TSO bit. USO has one virtio GSO type, so its IP family is proved from the
/// completed frame rather than from the metadata byte.
public struct NetReceiveSegmentationCapabilities: Equatable, Sendable {
  public let tcp4: Bool
  public let tcp6: Bool
  public let ecn: Bool
  public let udp4: Bool
  public let udp6: Bool

  public init(
    tcp4: Bool = false, tcp6: Bool = false, ecn: Bool = false, udp4: Bool = false,
    udp6: Bool = false
  ) {
    self.tcp4 = tcp4
    self.tcp6 = tcp6
    self.ecn = ecn
    self.udp4 = udp4
    self.udp6 = udp6
  }

  public init(features: UInt64) {
    let checksum = features & virtioNetGuestChecksumFeature != 0
    tcp4 = checksum && features & virtioNetGuestTso4Feature != 0
    tcp6 = checksum && features & virtioNetGuestTso6Feature != 0
    ecn = (tcp4 || tcp6) && features & virtioNetGuestEcnFeature != 0
    udp4 = checksum && features & virtioNetGuestUso4Feature != 0
    udp6 = checksum && features & virtioNetGuestUso6Feature != 0
  }

  /// Whether any negotiated large-receive feature requires the virtio maximum
  /// posting rather than an MTU-sized posting.
  public var receivesLargeFrames: Bool { tcp4 || tcp6 || udp4 || udp6 }
}

/// The fields of a modern twelve-byte virtio-net receive header that decide
/// buffer completion. `headerBytes` is carried as evidence but never trusted
/// as layout: virtio explicitly forbids relying on it, so Tarwin's network
/// stack parses the frame itself.
public struct NetReceiveHeader: Equatable, Sendable {
  public let flags: UInt8
  public let gsoType: UInt8
  public let headerBytes: UInt16
  public let segmentBytes: UInt16
  public let bufferCount: UInt16

  public init(
    flags: UInt8, gsoType: UInt8, headerBytes: UInt16 = 0, segmentBytes: UInt16 = 0,
    bufferCount: UInt16 = 1
  ) {
    self.flags = flags
    self.gsoType = gsoType
    self.headerBytes = headerBytes
    self.segmentBytes = segmentBytes
    self.bufferCount = bufferCount
  }

  public init?(bytes: [UInt8]) {
    guard bytes.count >= 12 else { return nil }
    self.init(
      flags: bytes[0], gsoType: bytes[1],
      headerBytes: UInt16(bytes[2]) | UInt16(bytes[3]) << 8,
      segmentBytes: UInt16(bytes[4]) | UInt16(bytes[5]) << 8,
      bufferCount: UInt16(bytes[10]) | UInt16(bytes[11]) << 8)
  }
}

public struct NetPacket: Equatable {
  public let header: UInt64
  public let frame: UInt64
  public let bytes: UInt32
  /// Transport checksum placement in the frame for VIRTIO_NET_F_CSUM. Both
  /// fields are present together on transmit and both absent otherwise.
  public let checksumStart: UInt16?
  public let checksumOffset: UInt16?
  /// TCP segmentation metadata for the virtio header. Present only with
  /// checksum placement.
  public let segmentation: NetSegmentation?
  /// Exact transmit payload spans when the network ring supplied a
  /// scatter/gather vector list. Nil is the contiguous representation in
  /// `frame`; a non-nil value is authoritative and `frame` must be zero.
  /// Receive postings never use scatter/gather: the device needs one writable
  /// contiguous maximum-frame posting in this single-buffer negotiation.
  public let payloadSegments: [Segment]?

  public init(
    header: UInt64, frame: UInt64, bytes: UInt32, checksumStart: UInt16? = nil,
    checksumOffset: UInt16? = nil,
    segmentation: NetSegmentation? = nil,
    payloadSegments: [Segment]? = nil
  ) {
    self.header = header
    self.frame = frame
    self.bytes = bytes
    self.checksumStart = checksumStart
    self.checksumOffset = checksumOffset
    self.segmentation = segmentation
    self.payloadSegments = payloadSegments
  }
}

/// The exact transport layout of one Ethernet/IPv4/IPv6 frame that virtio
/// checksum or segmentation metadata may name. `checksumStart` is the first
/// transport byte (virtio's `csum_start`), `transportBytes` the upper-layer
/// byte count after it, and `transportHeaderBytes` the exact TCP or UDP
/// header length. `networkStart` is the first IP byte in the frame.
public struct NetTransportLayout: Equatable {
  public let checksumStart: UInt16
  public let checksumOffset: UInt16
  public let networkStart: UInt16
  public let transportBytes: UInt32
  public let ipVersion: UInt8
  public let transportProtocol: UInt8
  public let transportHeaderBytes: UInt16
}

/// Locate the transport checksum in an Ethernet/IPv4/IPv6 frame, including
/// 802.1Q provider tags and the length-determined IPv6 extension-header
/// chain. Fragmented, encrypted or otherwise indeterminate shapes return nil
/// rather than guessing a virtio csum_start. `byteAt` is the frame's logical
/// byte stream, so a caller with scatter/gather storage does not first copy
/// the packet into one contiguous array.
public func netTransportLayout(
  byteCount: Int, byteAt: (Int) -> UInt8?
) -> NetTransportLayout? {
  func byte(_ at: Int) -> UInt8? {
    guard at >= 0, at < byteCount else { return nil }
    return byteAt(at)
  }
  func word(_ at: Int) -> UInt16? {
    guard let high = byte(at), let low = byte(at + 1) else { return nil }
    return UInt16(high) << 8 | UInt16(low)
  }

  guard byteCount >= 14, let initialType = word(12) else { return nil }

  // Ethernet II. One or more VLAN/provider tags move the network header by
  // four bytes each; the encapsulated EtherType is inside the final tag.
  var type = initialType
  var network = 14
  while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
    guard let encapsulated = word(network + 2) else { return nil }
    type = encapsulated
    network += 4
  }

  let start: Int
  let proto: UInt8
  let version: UInt8
  if type == 0x0800 {
    guard network + 20 <= byteCount, let first = byte(network), first >> 4 == 4,
      let fragment = word(network + 6), let ipv4Proto = byte(network + 9)
    else { return nil }
    let ihl = Int(first & 15) * 4
    guard ihl >= 20, network + ihl <= byteCount, fragment & 0x3fff == 0 else { return nil }
    start = network + ihl
    proto = ipv4Proto
    version = 4
  } else if type == 0x86dd {
    guard network + 40 <= byteCount, let first = byte(network), first >> 4 == 6,
      let firstNext = byte(network + 6)
    else { return nil }
    var next = firstNext
    var cursor = network + 40

    // Hop-by-hop, routing, destination options, mobility, HIP and Shim6 all
    // carry their length in 8-byte units after the first 8 bytes. AH uses
    // 32-bit words minus two instead. Fragmentation means there is no one
    // datagram transport checksum placement the device may complete, while
    // ESP and unknown headers hide what follows; refuse rather than infer.
    while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
      || next == 135 || next == 139 || next == 140
    {
      if next == 44 { return nil }
      guard let following = byte(cursor), let encodedLength = byte(cursor + 1) else { return nil }
      let length: Int
      if next == 51 {
        length = (Int(encodedLength) + 2) * 4
      } else {
        length = (Int(encodedLength) + 1) * 8
      }
      guard length >= 8, cursor + length <= byteCount else { return nil }
      next = following
      cursor += length
    }
    start = cursor
    proto = next
    version = 6
  } else {
    return nil
  }

  let offset: Int
  let transportHeader: Int
  if proto == 6 {
    guard start + 20 <= byteCount, let dataOffset = byte(start + 12) else { return nil }
    transportHeader = Int(dataOffset >> 4) * 4
    guard transportHeader >= 20, start + transportHeader <= byteCount else { return nil }
    offset = 16
  } else if proto == 17 {
    guard start + 8 <= byteCount else { return nil }
    transportHeader = 8
    offset = 6
  } else {
    return nil
  }

  let transportBytes = byteCount - start
  guard start + offset + 1 < byteCount, network <= 65535, start <= 65535,
    transportBytes <= Int(UInt32.max), transportHeader <= 65535
  else { return nil }
  return NetTransportLayout(
    checksumStart: UInt16(start), checksumOffset: UInt16(offset),
    networkStart: UInt16(network), transportBytes: UInt32(transportBytes), ipVersion: version,
    transportProtocol: proto, transportHeaderBytes: UInt16(transportHeader))
}

/// Validate that `layout` is the transport layout of one exactly delimited
/// IPv4 or IPv6 datagram. Placement parsing is deliberately independent of
/// the packet length fields so it can report indeterminate shapes as nil;
/// this is the proof half a device boundary needs before believing offload
/// evidence. The Ethernet frame must end with the IP packet, IPv4's header
/// checksum and fragmentation discipline must hold, an IPv6 payload length
/// and extension chain must end exactly at the same transport header the
/// layout names, and TCP/UDP header shape must agree with the layout.
///
/// The check reads only fixed header and extension-chain bytes through
/// `byteAt`; payload bytes are never scanned.
public func netTransportDatagramValid(
  _ layout: NetTransportLayout, byteCount: Int, byteAt: (Int) -> UInt8?
) -> Bool {
  func byte(_ at: Int) -> UInt8? {
    guard at >= 0, at < byteCount else { return nil }
    return byteAt(at)
  }
  func word(_ at: Int) -> UInt16? {
    guard let high = byte(at), let low = byte(at + 1) else { return nil }
    return UInt16(high) << 8 | UInt16(low)
  }
  func fold(_ value: UInt64) -> UInt32 {
    var folded = value
    while folded >> 16 != 0 { folded = (folded & 0xffff) + (folded >> 16) }
    return UInt32(folded)
  }

  let network = Int(layout.networkStart)
  let start = Int(layout.checksumStart)
  let transportBytes = byteCount - start
  guard byteCount >= 14, network >= 14, network < start, start < byteCount,
    transportBytes > 0, UInt64(transportBytes) == UInt64(layout.transportBytes),
    start + Int(layout.transportHeaderBytes) <= byteCount
  else { return false }

  switch layout.transportProtocol {
  case 6:
    guard layout.checksumOffset == 16, layout.transportHeaderBytes >= 20,
      let dataOffset = byte(start + 12),
      Int(dataOffset >> 4) * 4 == Int(layout.transportHeaderBytes)
    else { return false }
  case 17:
    guard layout.checksumOffset == 6, layout.transportHeaderBytes == 8,
      transportBytes >= 8, let udpLength = word(start + 4),
      Int(udpLength) == transportBytes
    else { return false }
  default:
    return false
  }

  if layout.ipVersion == 4 {
    let headerBytes = start - network
    guard headerBytes >= 20, headerBytes <= 60, headerBytes & 3 == 0,
      let first = byte(network), first >> 4 == 4,
      Int(first & 15) * 4 == headerBytes,
      let total = word(network + 2), network + Int(total) == byteCount,
      Int(total) - headerBytes == transportBytes,
      let fragment = word(network + 6), fragment & 0x8000 == 0, fragment & 0x3fff == 0,
      byte(network + 9) == layout.transportProtocol
    else { return false }

    // The header length is a multiple of four, so there is no odd byte in
    // this one's-complement sum. The checksum field itself participates.
    var sum: UInt64 = 0
    var at = network
    while at < start {
      guard let part = word(at) else { return false }
      sum += UInt64(part)
      at += 2
    }
    guard fold(sum) == 0xffff else { return false }
  } else if layout.ipVersion == 6 {
    guard network + 40 <= start, let first = byte(network), first >> 4 == 6,
      let payload = word(network + 4), payload != 0,
      network + 40 + Int(payload) == byteCount,
      let firstNext = byte(network + 6)
    else { return false }

    // Walk the chain again rather than trusting a caller-constructed layout:
    // every length must stay inside the declared payload and the final upper
    // header must begin exactly where the layout says it does.
    var next = firstNext
    var cursor = network + 40
    var hopByHopSeen = false
    while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
      || next == 135 || next == 139 || next == 140
    {
      guard next != 44, cursor + 2 <= byteCount,
        let following = byte(cursor), let encodedLength = byte(cursor + 1)
      else { return false }
      if next == 0 {
        guard cursor == network + 40, !hopByHopSeen else { return false }
        hopByHopSeen = true
      }
      let length = next == 51 ? (Int(encodedLength) + 2) * 4 : (Int(encodedLength) + 1) * 8
      guard length > 0, cursor + length <= byteCount else { return false }
      next = following
      cursor += length
    }
    guard cursor == start, next == layout.transportProtocol else { return false }
  } else {
    return false
  }
  return true
}

/// Validate the partial-checksum contract a driver must prove before setting
/// virtio's NEEDS_CSUM: the frame has no bytes outside the IP packet, the
/// IPv4 header checksum (when present) verifies, a UDP length is exact, and
/// the transport checksum field is the folded but uncomplemented pseudo-header
/// seed the device finishes. The check reads only fixed header bytes through
/// the same logical-byte callback; it never scans payload.
public func netTransportChecksumSeedValid(
  _ layout: NetTransportLayout, byteCount: Int, byteAt: (Int) -> UInt8?
) -> Bool {
  func byte(_ at: Int) -> UInt8? {
    guard at >= 0, at < byteCount else { return nil }
    return byteAt(at)
  }
  func word(_ at: Int) -> UInt16? {
    guard let high = byte(at), let low = byte(at + 1) else { return nil }
    return UInt16(high) << 8 | UInt16(low)
  }
  func fold(_ value: UInt64) -> UInt32 {
    var folded = value
    while folded >> 16 != 0 { folded = (folded & 0xffff) + (folded >> 16) }
    return UInt32(folded)
  }

  guard netTransportDatagramValid(layout, byteCount: byteCount, byteAt: byteAt)
  else { return false }

  let network = Int(layout.networkStart)
  let start = Int(layout.checksumStart)
  let transportBytes = byteCount - start
  guard network < start, transportBytes > 0,
    UInt64(transportBytes) == UInt64(layout.transportBytes),
    start + Int(layout.transportHeaderBytes) <= byteCount
  else { return false }

  var pseudo: UInt64 = 0
  if layout.ipVersion == 4 {
    let ipHeader = start - network
    guard ipHeader >= 20, ipHeader <= 60, ipHeader & 3 == 0,
      let total = word(network + 2), network + Int(total) == byteCount,
      Int(total) - ipHeader == transportBytes
    else { return false }

    // IPv4's header checksum is one of the preceding checksums the virtio
    // driver must validate before asking the device to finish the transport
    // checksum. Its length is a multiple of four, so there is no odd byte.
    var headerSum: UInt64 = 0
    var at = network
    while at < start {
      guard let part = word(at) else { return false }
      headerSum += UInt64(part)
      at += 2
    }
    guard fold(headerSum) == 0xffff else { return false }

    // Source and destination addresses.
    for position in stride(from: network + 12, to: network + 20, by: 2) {
      guard let part = word(position) else { return false }
      pseudo += UInt64(part)
    }
  } else if layout.ipVersion == 6 {
    guard network + 40 <= start, let payload = word(network + 4),
      network + 40 + Int(payload) == byteCount
    else { return false }
    for position in stride(from: network + 8, to: network + 40, by: 2) {
      guard let part = word(position) else { return false }
      pseudo += UInt64(part)
    }
  } else {
    return false
  }

  if layout.transportProtocol == 17 {
    guard let udpLength = word(start + 4), Int(udpLength) == transportBytes else { return false }
  }
  pseudo += UInt64(transportBytes) + UInt64(layout.transportProtocol)
  guard let seed = word(start + Int(layout.checksumOffset)) else { return false }
  let expected = fold(pseudo)
  // Zero and all-ones are the two one's-complement representations of the
  // same additive seed. Unlike a complete UDP checksum, zero has no special
  // meaning here because virtio defines the field as the partial sum.
  return UInt32(seed) == expected || (seed == 0xffff && expected == 0)
    || (seed == 0 && expected == 0xffff)
}

/// Locate only the checksum placement of a frame. This is the placement half
/// of `netTransportLayout`; publishing that placement to virtio still requires
/// `netTransportChecksumSeedValid` to prove the partial-checksum contract.
public func netTransportChecksumOffsets(
  byteCount: Int, byteAt: (Int) -> UInt8?
) -> (start: UInt16, offset: UInt16)? {
  guard let layout = netTransportLayout(byteCount: byteCount, byteAt: byteAt) else { return nil }
  return (layout.checksumStart, layout.checksumOffset)
}

/// The contiguous-array form of `netTransportChecksumOffsets(byteCount:byteAt:)`.
public func netTransportChecksumOffsets(_ frame: [UInt8]) -> (start: UInt16, offset: UInt16)? {
  netTransportChecksumOffsets(byteCount: frame.count) { frame[$0] }
}

public func submitFrame(
  _ queue: inout SplitQueue, _ cookie: UInt64, _ packet: NetPacket, _ receive: Bool,
  _ maximumFrame: UInt32, _ writeHeader: (UInt64, [UInt8]) -> Void,
  _ descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
  _ putAvailable: (Int, UInt16) -> Void, _ releaseAvailable: (UInt16) -> Void
) -> Bool {
  let packetMaximum = packet.segmentation == nil || receive ? maximumFrame : 65553
  if packet.bytes < 14 || packet.bytes > packetMaximum || (receive && packet.bytes < maximumFrame)
    || maximumFrame > 65553 || !validArea(packet.header, 12, 1)
  {
    return false
  }

  let payload: [Segment]
  if let scatter = packet.payloadSegments {
    // Scatter/gather is a transmit encoding. Receive postings in this
    // single-buffer negotiation must remain one contiguous device-writable
    // span; accepting a scatter shape there would let the device write a
    // layout the network ring never authorized.
    guard !receive, packet.frame == 0, !scatter.isEmpty else { return false }
    var total: UInt64 = 0
    for segment in scatter {
      let length = UInt64(segment.length)
      guard !segment.deviceWrites, validArea(segment.iova, length, 1),
        distinctAreas(packet.header, 12, segment.iova, length)
      else { return false }
      total += length
      guard total <= UInt64(packet.bytes) else { return false }
    }
    guard total == UInt64(packet.bytes) else { return false }
    payload = scatter
  } else {
    guard validArea(packet.frame, UInt64(packet.bytes), 1),
      distinctAreas(packet.header, 12, packet.frame, UInt64(packet.bytes))
    else { return false }
    payload = [Segment(iova: packet.frame, length: packet.bytes, deviceWrites: receive)]
  }

  guard (packet.checksumStart == nil) == (packet.checksumOffset == nil),
    receive || packet.checksumStart == nil
      || UInt32(packet.checksumStart!) + UInt32(packet.checksumOffset!) + 1 < packet.bytes
  else { return false }
  if let segmentation = packet.segmentation {
    let base = segmentation.gsoType & 0x7f
    guard !receive, packet.checksumStart != nil, segmentation.segmentBytes != 0,
      segmentation.headerBytes < packet.bytes, base == 1 || base == 4 || base == 5
    else { return false }
  }
  var parts = [Segment(iova: packet.header, length: 12, deviceWrites: receive)]
  parts.append(contentsOf: payload)
  var bytes = [UInt8](repeating: 0, count: 12)
  if !receive, let start = packet.checksumStart, let offset = packet.checksumOffset {
    bytes[0] = 1  // VIRTIO_NET_HDR_F_NEEDS_CSUM
    bytes[6] = UInt8(truncatingIfNeeded: start)
    bytes[7] = UInt8(start >> 8)
    bytes[8] = UInt8(truncatingIfNeeded: offset)
    bytes[9] = UInt8(offset >> 8)
  }
  if !receive, let segmentation = packet.segmentation {
    bytes[1] = segmentation.gsoType
    bytes[2] = UInt8(truncatingIfNeeded: segmentation.headerBytes)
    bytes[3] = UInt8(segmentation.headerBytes >> 8)
    bytes[4] = UInt8(truncatingIfNeeded: segmentation.segmentBytes)
    bytes[5] = UInt8(segmentation.segmentBytes >> 8)
  }
  writeHeader(packet.header, bytes)
  return queue.submit(cookie, parts, descriptor, putAvailable, releaseAvailable)
}

public enum FrameResult: Equatable {
  case invalid
  case sent
  case received(UInt32, offloads: UInt32, segmentSize: UInt32)
}
/// Validate a virtio-net used completion and translate its receive report
/// into Tarwin ring offload bits. `checksumOffload` is true only when
/// VIRTIO_NET_F_GUEST_CSUM was negotiated; NEEDS_CSUM and DATA_VALID are
/// checksum evidence only under that negotiation. RSC_INFO is outside this
/// driver's non-RSC feature set. TCP segmentation is accepted only under the
/// exact negotiated GUEST_TSO/ECN capabilities, while undefined virtio flag
/// bits remain ignored as the specification requires.
public func frameResult(
  _ receive: Bool, _ capacity: UInt32, _ written: UInt32, _ flags: UInt8, _ gso: UInt8,
  checksumOffload: Bool = false,
  receiveSegmentation: NetReceiveSegmentationCapabilities = NetReceiveSegmentationCapabilities(),
  segmentBytes: UInt16 = 0, bufferCount: UInt16 = 1,
  receiveFrameByteAt: ((Int) -> UInt8?)? = nil
) -> FrameResult {
  if !receive { return written == 0 ? FrameResult.sent : FrameResult.invalid }
  if written < 26 || written - 12 > capacity { return .invalid }

  // Mergeable receive buffers are not negotiated, so every packet occupies
  // exactly one buffer and the count carries no additional layout authority.
  // QEMU's virtio-net model leaves that modern field zero with its software
  // Ethernet backends; zero is therefore absence of contradictory evidence for
  // real-device compatibility, while a count above one positively reports a
  // split packet outside this negotiation. RSC_INFO changes the checksum fields
  // and is valid only with RSC_EXT, which this single-buffer driver never
  // negotiates; bits outside the virtio-defined flag set remain ignored.
  guard bufferCount <= 1, flags & 4 == 0 else { return .invalid }

  var offloads: UInt32 = 0
  if checksumOffload {
    if flags & 3 != 0 { offloads = 1 }
  } else if flags & 3 != 0 {
    return .invalid
  }

  if gso == 0 {
    return .received(written - 12, offloads: offloads, segmentSize: 0)
  }

  // A guest-TSO completion is a coalesced TCP train in Tarwin's network
  // wire format. Virtio requires NEEDS_CSUM and a nonzero MSS with GSO; the
  // base type must be one of the negotiated IP families and the ECN bit only
  // appears when GUEST_ECN was negotiated.
  let base = gso & 0x7f
  if base == 5 {
    // UDP_L4 is one GSO type for both IP families. The metadata alone cannot
    // prove which of GUEST_USO4 or GUEST_USO6 authorizes this packet, so the
    // completion path must supply frame bytes. The network stack still
    // validates and re-heads the train; this parse proves only the transport
    // and family authority needed at the device boundary. Tarwin's train
    // expansion has no option or extension-header re-heading step, so only
    // the fixed IPv4/IPv6 header shape may enter it.
    guard checksumOffload, segmentBytes != 0, flags & 1 != 0, gso & 0x80 == 0,
      let receiveFrameByteAt,
      let layout = netTransportLayout(byteCount: Int(written - 12), byteAt: receiveFrameByteAt),
      netTransportDatagramValid(
        layout, byteCount: Int(written - 12), byteAt: receiveFrameByteAt),
      layout.transportProtocol == 17,
      Int(layout.checksumStart) - Int(layout.networkStart)
        == (layout.ipVersion == 4 ? 20 : 40),
      (layout.ipVersion == 4 && receiveSegmentation.udp4)
        || (layout.ipVersion == 6 && receiveSegmentation.udp6)
    else { return .invalid }
    return .received(
      written - 12, offloads: offloads | 4, segmentSize: UInt32(segmentBytes))
  }
  let familyAccepted = (base == 1 && receiveSegmentation.tcp4)
    || (base == 4 && receiveSegmentation.tcp6)
  guard checksumOffload, familyAccepted, segmentBytes != 0, flags & 1 != 0,
    gso & 0x80 == 0 || receiveSegmentation.ecn
  else { return .invalid }
  return .received(
    written - 12, offloads: offloads | 2 | 8, segmentSize: UInt32(segmentBytes))
}
