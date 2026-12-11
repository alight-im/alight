/// Automatic receive steering state (virtio 1.3 section 5.1.6.5.6).
/// A flow is steered to the pair the guest last transmitted it on. The
/// fixed table is indexed by a direction-neutral hash: collisions cost
/// spreading, never ordering within a flow.
struct VirtioNetworkAutomaticSteering: Equatable, Sendable {
  static let slots = 1024
  private var pairs = [UInt8](repeating: 0, count: VirtioNetworkAutomaticSteering.slots)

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
      guard header >= 20,
        (UInt16(frame[at + 6]) << 8 | UInt16(frame[at + 7])) & 0x3fff == 0
      else { return nil }
      proto = frame[at + 9]
      for index in 0..<4 {
        mixed ^= UInt32(frame[at + 12 + index] ^ frame[at + 16 + index])
          << (UInt32(index) * 8)
      }
      ports = at + header
    case 0x86dd:
      guard frame.count >= at + 40 else { return nil }
      proto = frame[at + 6]
      for index in 0..<16 {
        mixed ^= UInt32(frame[at + 8 + index] ^ frame[at + 24 + index])
          << (UInt32(index % 4) * 8)
      }
      ports = at + 40
    default:
      return nil
    }
    guard proto == 6 || proto == 17, frame.count >= ports + 4 else { return nil }
    let port = UInt32(frame[ports] ^ frame[ports + 2]) << 8
      | UInt32(frame[ports + 1] ^ frame[ports + 3])
    var hash = (mixed ^ port ^ UInt32(proto) << 16) &* 0x9e37_79b1
    hash ^= hash >> 15
    return Int(hash % UInt32(slots))
  }

  mutating func sent(_ frame: [UInt8], pair: Int) {
    guard let slot = Self.slot(of: frame) else { return }
    pairs[slot] = UInt8(truncatingIfNeeded: pair + 1)
  }

  /// The pair to receive on among the first `active`; pair zero for a flow
  /// the guest has not sent on or whose remembered pair is not active.
  func pair(for frame: [UInt8], active: Int) -> Int {
    guard let slot = Self.slot(of: frame), pairs[slot] != 0 else { return 0 }
    let pair = Int(pairs[slot]) - 1
    return pair < active ? pair : 0
  }

  mutating func clear() {
    pairs = [UInt8](repeating: 0, count: VirtioNetworkAutomaticSteering.slots)
  }
}

/// The calculated hash and virtio hash-report type of one frame before
/// queue indirection.
struct VirtioNetworkRssHash: Equatable, Sendable {
  var value: UInt32
  var report: UInt16
}

/// Toeplitz hashing and packet classification for virtio RSS. The canonical
/// input is source then destination address, followed by source then
/// destination port for transport hashes. Key bytes beyond the supplied
/// length are zero, matching a short key written into a capability-sized
/// hardware key register.
enum VirtioNetworkToeplitz {
  /// Flattened byte contributions for the largest tuple this model hashes
  /// (36 bytes): row `byteIndex`, column `byteValue`. Toeplitz compression
  /// is linear, so the table is built once from the key's bit windows and
  /// the packet path is one lookup and xor per input byte.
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
  /// table lookup per byte; the bit loop remains the reference oracle.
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
  ) -> VirtioNetworkRssHash {
    VirtioNetworkRssHash(
      value: hash(input, keyBits: keyBits, hashTable: hashTable), report: report)
  }

  /// Locate the IP tuple of one Ethernet frame. VLAN and provider tags move
  /// the network header. Length-encoded IPv6 extension headers are skipped;
  /// fragmented or opaque packets can still use the address-only hash but
  /// never invent transport ports. Ethernet padding is outside the IP packet
  /// for tuple purposes.
  static func classify(
    _ frame: [UInt8], enabled: UInt32, keyBits: [UInt8], hashTable: [UInt32]? = nil
  ) -> VirtioNetworkRssHash? {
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

/// One accepted configurable-RSS steering state. Queue numbers are the
/// zero-based receive pairs encoded by virtio's `rss_rq_id` (bits 1...16 of
/// the receive virtqueue index). `keyBits` is the key expanded once to 320
/// zero-padded MSB-first bits, so every packet hash is linear in tuple bytes.
struct VirtioNetworkRssState: Equatable, Sendable {
  static let keyByteLimit = 40
  static let indirectionLimit = 128
  /// IPv4, TCPv4, UDPv4, IPv6, TCPv6 and UDPv6. The extension-header forms
  /// that need home-address or type-2 routing evidence are outside the model.
  static let supportedHashTypes: UInt32 = 0x3f

  var hashTypes: UInt32
  var key: [UInt8]
  var keyBits: [UInt8]
  var hashTable: [UInt32]
  var unclassifiedPair: Int
  var indirection: [UInt16]
  var maximumTransmitPairs: Int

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
    maximumTransmitPairs: Int, pairLimit: Int
  ) {
    guard hashTypes & ~Self.supportedHashTypes == 0,
      key.count <= Self.keyByteLimit,
      hashTypes == 0 || !key.isEmpty,
      !indirection.isEmpty, indirection.count & (indirection.count - 1) == 0,
      indirection.count <= Self.indirectionLimit,
      unclassifiedPair >= 0, unclassifiedPair < pairLimit,
      indirection.allSatisfy({ Int($0) < pairLimit }),
      maximumTransmitPairs >= 1, maximumTransmitPairs <= pairLimit
    else { return nil }
    self.hashTypes = hashTypes
    self.key = key
    keyBits = Self.keyBits(key)
    hashTable = VirtioNetworkToeplitz.byteTable(keyBits)
    self.unclassifiedPair = unclassifiedPair
    self.indirection = indirection
    self.maximumTransmitPairs = maximumTransmitPairs
  }

  /// The pair selected for one frame: the classified hash through the
  /// indirection table, or the unclassified queue when no enabled hash type
  /// applies. This is the queue-selection half of virtio section
  /// 5.1.6.5.7.3.
  func pair(for frame: [UInt8]) -> Int {
    guard let result = VirtioNetworkToeplitz.classify(
      frame, enabled: hashTypes, keyBits: keyBits, hashTable: hashTable)
    else { return unclassifiedPair }
    return Int(indirection[Int(result.value & mask)])
  }
}

/// Accepted hash-calculation parameters for HASH_REPORT without RSS (the
/// VIRTIO_NET_CTRL_MQ_HASH_CONFIG command). The initial virtio state is
/// represented by absence of this value: every hash type is disabled and the
/// report field is NONE. A nonzero enabled mask requires a key, because a
/// zero-length Toeplitz key would silently turn every classified flow into
/// the same all-zero-key hash rather than being the driver's explicit
/// configuration.
struct VirtioNetworkHashParameters: Equatable, Sendable {
  var hashTypes: UInt32
  var key: [UInt8]
  var keyBits: [UInt8]
  var hashTable: [UInt32]

  init?(hashTypes: UInt32, key: [UInt8]) {
    guard hashTypes & ~VirtioNetworkRssState.supportedHashTypes == 0,
      key.count <= VirtioNetworkRssState.keyByteLimit,
      hashTypes == 0 || !key.isEmpty
    else { return nil }
    self.hashTypes = hashTypes
    self.key = key
    keyBits = VirtioNetworkRssState.keyBits(key)
    hashTable = VirtioNetworkToeplitz.byteTable(keyBits)
  }

  /// The calculated hash of one frame, nil when no enabled type applies.
  func hash(for frame: [UInt8]) -> VirtioNetworkRssHash? {
    VirtioNetworkToeplitz.classify(frame, enabled: hashTypes, keyBits: keyBits, hashTable: hashTable)
  }
}
