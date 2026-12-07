/// Software CCMP encryption and authentication for radios that expose a raw
/// 802.11 data plane but no hardware CCM engine.
///
/// The decision core's `WiFiHardware` contract deliberately says nothing
/// about where CCMP runs. Most station chipsets offload it, but the security
/// boundary is the driver's either way: a raw-radio binding can therefore be
/// completed without weakening the MLME or network interface. This file
/// implements AES-CCM-128 with the 13-byte nonce, masked-header AAD, packet
/// number endianness, key identifier and replay-window discipline of IEEE
/// 802.11 CCMP. It is not a general-purpose encryption API: the accepted
/// frame forms are exactly those `WiFiFrames` implements.

/// AES-CCM with a 13-byte nonce and an eight-octet authentication tag, the
/// parameterisation IEEE 802.11 selects for CCMP.
///
/// The construction is RFC 3610 exactly. With a thirteen-octet nonce the
/// payload-length field is two octets, the CBC-MAC B0 flags are 0x59 when
/// associated data is present (0x19 when it is not), and counter blocks use
/// flags 0x01 with a big-endian sixteen-bit counter beginning at one. The
/// implementation expands the AES key once per operation rather than once
/// per block. Inputs are bounded by the two-octet payload-length field; the
/// driver never approaches that bound because one plaintext MSDU is at most
/// 2,304 bytes.
public enum WiFiAESCCM {
  public static let nonceBytes = 13
  public static let micBytes = 8

  private static func encryptedRoundKeys(_ key: [UInt8]) -> [UInt8]? {
    WiFiCrypto.aes128FlatRoundKeys(key)
  }

  private static func xorBlock(_ state: inout [UInt8], _ block: ArraySlice<UInt8>) {
    for index in 0..<16 { state[index] ^= block[block.startIndex + index] }
  }

  private static func counterBlock(nonce: [UInt8], counter: UInt16) -> [UInt8] {
    var block = [UInt8](repeating: 0, count: 16)
    block[0] = 1  // L - 1, with L = 2 for CCMP's thirteen-octet nonce.
    block.replaceSubrange(1...13, with: nonce)
    block[14] = UInt8(truncatingIfNeeded: counter >> 8)
    block[15] = UInt8(truncatingIfNeeded: counter)
    return block
  }

  private static func encryptionStream(
    flat: [UInt8], nonce: [UInt8], bytes: Int
  ) -> [UInt8] {
    var stream: [UInt8] = []
    stream.reserveCapacity(bytes)
    var counter: UInt16 = 1
    while stream.count < bytes {
      stream.append(
        contentsOf: WiFiCrypto.aesEncryptBlock(counterBlock(nonce: nonce, counter: counter), flat: flat))
      counter &+= 1
    }
    return stream
  }

  private static func encodedAuthenticatedData(_ data: [UInt8]) -> [UInt8]? {
    guard data.count <= 0xfeff else { return nil }
    guard !data.isEmpty else { return [] }
    var encoded: [UInt8] = [
      UInt8(truncatingIfNeeded: data.count >> 8), UInt8(truncatingIfNeeded: data.count),
    ]
    encoded.append(contentsOf: data)
    return encoded
  }

  private static func authenticationTag(
    flat: [UInt8], nonce: [UInt8], authenticatedData: [UInt8], plaintext: [UInt8]
  ) -> [UInt8]? {
    guard plaintext.count <= 65_535, let aad = encodedAuthenticatedData(authenticatedData)
    else { return nil }
    var first = [UInt8](repeating: 0, count: 16)
    // Adata, M = 8 encoded as (M - 2) / 2 = 3, and L = 2 encoded as L - 1.
    first[0] = authenticatedData.isEmpty ? 0x19 : 0x59
    first.replaceSubrange(1...13, with: nonce)
    first[14] = UInt8(truncatingIfNeeded: plaintext.count >> 8)
    first[15] = UInt8(truncatingIfNeeded: plaintext.count)
    var state = WiFiCrypto.aesEncryptBlock(first, flat: flat)

    var authenticate = aad
    if !authenticatedData.isEmpty {
      while authenticate.count % 16 != 0 { authenticate.append(0) }
    }
    authenticate.append(contentsOf: plaintext)
    var position = 0
    while position < authenticate.count {
      let end = min(position + 16, authenticate.count)
      var block = [UInt8](repeating: 0, count: 16)
      block.replaceSubrange(0..<(end - position), with: authenticate[position..<end])
      xorBlock(&state, block[...])
      state = WiFiCrypto.aesEncryptBlock(state, flat: flat)
      position = end
    }
    return state
  }

  /// Encrypts and authenticates one message. The result is ciphertext and
  /// the eight-octet MIC concatenated in transmission order. Nil means a key,
  /// nonce or length is outside the exact CCMP parameterisation.
  public static func encrypt(
    key: [UInt8], nonce: [UInt8], authenticatedData: [UInt8], plaintext: [UInt8]
  ) -> [UInt8]? {
    guard nonce.count == nonceBytes, let flat = encryptedRoundKeys(key) else { return nil }
    guard let tag = authenticationTag(
      flat: flat, nonce: nonce, authenticatedData: authenticatedData, plaintext: plaintext)
    else { return nil }
    let stream = encryptionStream(flat: flat, nonce: nonce, bytes: plaintext.count)
    var result: [UInt8] = []
    result.reserveCapacity(plaintext.count + micBytes)
    for index in plaintext.indices {
      result.append(plaintext[index] ^ stream[index])
    }
    let s0 = WiFiCrypto.aesEncryptBlock(counterBlock(nonce: nonce, counter: 0), flat: flat)
    for index in 0..<micBytes { result.append(tag[index] ^ s0[index]) }
    return result
  }

  /// Authenticates and decrypts one ciphertext-plus-MIC value. Nil means
  /// malformed shape or failed authentication; the caller receives no partial
  /// plaintext and no distinction that could become an oracle.
  public static func decrypt(
    key: [UInt8], nonce: [UInt8], authenticatedData: [UInt8], ciphertextAndMIC: [UInt8]
  ) -> [UInt8]? {
    guard nonce.count == nonceBytes, ciphertextAndMIC.count >= micBytes,
      let flat = encryptedRoundKeys(key)
    else { return nil }
    let ciphertextBytes = ciphertextAndMIC.count - micBytes
    let stream = encryptionStream(flat: flat, nonce: nonce, bytes: ciphertextBytes)
    var plaintext: [UInt8] = []
    plaintext.reserveCapacity(ciphertextBytes)
    for index in 0..<ciphertextBytes {
      plaintext.append(ciphertextAndMIC[index] ^ stream[index])
    }
    guard let tag = authenticationTag(
      flat: flat, nonce: nonce, authenticatedData: authenticatedData, plaintext: plaintext)
    else { return nil }
    let s0 = WiFiCrypto.aesEncryptBlock(counterBlock(nonce: nonce, counter: 0), flat: flat)
    var difference: UInt8 = 0
    for index in 0..<micBytes {
      difference |= ciphertextAndMIC[ciphertextBytes + index] ^ tag[index] ^ s0[index]
    }
    return difference == 0 ? plaintext : nil
  }
}

/// The 802.11 CCMP encapsulation above AES-CCM: masked-header AAD, packet
/// numbers and the eight-octet CCMP parameter header. Packet numbers are
/// carried inside this implementation as the canonical unsigned 48-bit
/// integer; conversion to the wire's split little-endian form happens only
/// at the header boundary.
public enum WiFiCCMPEncapsulation {
  public static let parameterBytes = 8
  public static let micBytes = WiFiAESCCM.micBytes
  public static let encapsulationOverhead = parameterBytes + micBytes

  /// The CCMP packet number carried by one protected frame, key identifier
  /// and strict wire-shape evidence of its parameter header.
  public struct Parameters: Equatable, Sendable {
    public let packetNumber: UInt64
    public let keyIdentifier: UInt8

    public init(packetNumber: UInt64, keyIdentifier: UInt8) {
      self.packetNumber = packetNumber
      self.keyIdentifier = keyIdentifier
    }
  }

  private static func headerLength(of frame: WiFiFrames.Frame) -> Int {
    frame.kind == .qosData || frame.kind == .qosNullData ? 26 : 24
  }

  private static func priority(of frame: WiFiFrames.Frame) -> UInt8 {
    UInt8((frame.qosControl ?? 0) & 0xf)
  }

  private static func isManagement(_ frame: WiFiFrames.Frame) -> Bool {
    switch frame.kind {
    case .data, .nullData, .qosData, .qosNullData: return false
    default: return true
    }
  }

  /// The canonical six-octet big-endian packet-number form used inside the
  /// CCM nonce. The CCMP parameter header itself uses the split little-endian
  /// order encoded and decoded below.
  static func noncePacketNumber(_ packetNumber: UInt64) -> [UInt8]? {
    guard packetNumber < (1 << 48) else { return nil }
    return (0..<6).reversed().map { octets in
      UInt8(truncatingIfNeeded: packetNumber >> (octets * 8))
    }
  }

  /// The thirteen-octet CCM nonce of one frame: priority and management
  /// evidence, transmitter address and big-endian packet number. The nonce
  /// is a wire construction, not a random value, and must never repeat under
  /// one key; the transmitter-side packet-number counter provides that
  /// discipline.
  public static func nonce(frame bytes: [UInt8], packetNumber: UInt64) -> [UInt8]? {
    guard let decoded = try? WiFiFrames.decode(bytes),
      let number = noncePacketNumber(packetNumber)
    else { return nil }
    var nonce: [UInt8] = [priority(of: decoded) | (isManagement(decoded) ? 0x10 : 0)]
    nonce.append(contentsOf: decoded.transmitter)
    nonce.append(contentsOf: number)
    return nonce.count == WiFiAESCCM.nonceBytes ? nonce : nil
  }

  /// The masked 802.11 header authenticated but not encrypted by CCMP.
  ///
  /// The masks are the specification's exact evidence rules: Retry, Power
  /// Management and More Data may legitimately change on retransmission and
  /// are zeroed; the Protected bit is forced present; sequence number bits
  /// are zeroed while fragment number bits remain authenticated; and only
  /// the traffic identifier of QoS control participates. For non-management
  /// frames subtype bits four through six are zeroed while the QoS bit is
  /// retained, exactly as the independent Linux mac80211 implementation
  /// constructs the same AAD.
  public static func authenticatedData(frame bytes: [UInt8]) -> [UInt8]? {
    guard let decoded = try? WiFiFrames.decode(bytes) else { return nil }
    var control = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    control &= ~(1 << 11 | 1 << 12 | 1 << 13)  // Retry, power management, more data.
    if !isManagement(decoded) { control &= ~0x0070 }
    control |= 1 << 14  // Protected frame evidence.

    var aad: [UInt8] = [
      UInt8(truncatingIfNeeded: control), UInt8(truncatingIfNeeded: control >> 8),
    ]
    aad.append(contentsOf: decoded.receiver)
    aad.append(contentsOf: decoded.transmitter)
    aad.append(contentsOf: decoded.bssid)
    aad.append(bytes[22] & 0x0f)
    aad.append(0)
    if decoded.kind == .qosData || decoded.kind == .qosNullData {
      aad.append(priority(of: decoded))
      aad.append(0)
    }
    return aad.count == headerLength(of: decoded) - 2 ? aad : nil
  }

  static func parameterHeader(packetNumber: UInt64, keyIdentifier: UInt8) -> [UInt8]? {
    guard packetNumber < (1 << 48), keyIdentifier < 4 else { return nil }
    return [
      UInt8(truncatingIfNeeded: packetNumber),
      UInt8(truncatingIfNeeded: packetNumber >> 8),
      0,
      0x20 | (keyIdentifier << 6),
      UInt8(truncatingIfNeeded: packetNumber >> 16),
      UInt8(truncatingIfNeeded: packetNumber >> 24),
      UInt8(truncatingIfNeeded: packetNumber >> 32),
      UInt8(truncatingIfNeeded: packetNumber >> 40),
    ]
  }

  static func parseParameterHeader(_ bytes: ArraySlice<UInt8>) -> Parameters? {
    guard bytes.count == parameterBytes, bytes[bytes.startIndex + 2] == 0,
      bytes[bytes.startIndex + 3] & 0x20 != 0,
      bytes[bytes.startIndex + 3] & 0x1f == 0
    else { return nil }
    let base = bytes.startIndex
    var packetNumber: UInt64 = 0
    packetNumber |= UInt64(bytes[base])
    packetNumber |= UInt64(bytes[base + 1]) << 8
    packetNumber |= UInt64(bytes[base + 4]) << 16
    packetNumber |= UInt64(bytes[base + 5]) << 24
    packetNumber |= UInt64(bytes[base + 6]) << 32
    packetNumber |= UInt64(bytes[base + 7]) << 40
    return Parameters(
      packetNumber: packetNumber,
      keyIdentifier: bytes[base + 3] >> 6)
  }

  /// Encapsulates one plaintext frame. The input header must already carry
  /// the Protected Frame bit because header evidence belongs to the caller;
  /// this function supplies exactly the CCMP parameter header, ciphertext
  /// and MIC. Nil means the frame form, key or packet number is outside the
  /// contract.
  public static func encrypt(
    frame bytes: [UInt8], key: [UInt8], keyIdentifier: UInt8, packetNumber: UInt64
  ) -> [UInt8]? {
    guard let decoded = try? WiFiFrames.decode(bytes), decoded.protectedFrame,
      let aad = authenticatedData(frame: bytes),
      let nonce = nonce(frame: bytes, packetNumber: packetNumber),
      let parameter = parameterHeader(packetNumber: packetNumber, keyIdentifier: keyIdentifier)
    else { return nil }
    let headerBytes = headerLength(of: decoded)
    let plaintext = Array(bytes[headerBytes...])
    guard let encrypted = WiFiAESCCM.encrypt(
      key: key, nonce: nonce, authenticatedData: aad, plaintext: plaintext)
    else { return nil }
    var protectedHeader = Array(bytes[..<headerBytes])
    protectedHeader[1] |= 0x40
    return protectedHeader + parameter + encrypted
  }

  /// Authenticates, decrypts and decapsulates one protected frame under
  /// `key`. The returned frame preserves the Protected Frame bit while the
  /// parameter header, ciphertext expansion and MIC are removed, which is
  /// exactly the plaintext shape the `WiFiHardware` contract delivers. The
  /// packet number is returned separately as replay evidence; it is never
  /// trusted before the MIC validates.
  public static func decrypt(
    frame bytes: [UInt8], key: [UInt8]
  ) -> (frame: [UInt8], parameters: Parameters)? {
    guard let decoded = try? WiFiFrames.decode(bytes), decoded.protectedFrame else { return nil }
    let headerBytes = headerLength(of: decoded)
    guard bytes.count >= headerBytes + encapsulationOverhead else { return nil }
    let parameterStart = headerBytes
    let parameterEnd = parameterStart + parameterBytes
    guard let parameters = parseParameterHeader(bytes[parameterStart..<parameterEnd])
    else { return nil }
    let ciphertext = Array(bytes[parameterEnd...])
    guard let aad = authenticatedData(frame: bytes),
      let nonce = nonce(frame: bytes, packetNumber: parameters.packetNumber),
      let plaintext = WiFiAESCCM.decrypt(
        key: key, nonce: nonce, authenticatedData: aad, ciphertextAndMIC: ciphertext)
    else { return nil }
    return (Array(bytes[..<headerBytes]) + plaintext, parameters)
  }
}

/// A fixed-width CCMP replay window. The window tracks the greatest packet
/// number accepted and a bitmap of the preceding 64 positions. Reordered
/// frames inside the window remain valid once, while a repeat, a number
/// behind the window or a reused number is noise. There is no allocation or
/// scan per frame: admission is one shift, mask and comparison.
public struct WiFiCCMPReplayWindow: Equatable, Sendable {
  public private(set) var highest: UInt64 = 0
  public private(set) var bitmap: UInt64 = 0
  public private(set) var initialized = false

  public init() {}

  /// Records one packet number if it is fresh. False is replay evidence;
  /// true means the caller may expose the frame once.
  public mutating func accept(_ packetNumber: UInt64) -> Bool {
    guard packetNumber < (1 << 48) else { return false }
    if !initialized {
      initialized = true
      highest = packetNumber
      bitmap = 0
      return true
    }
    if packetNumber > highest {
      let distance = packetNumber - highest
      if distance > 64 {
        bitmap = 0
      } else if distance == 64 {
        bitmap = UInt64(1) << 63
      } else {
        bitmap = (bitmap << UInt8(distance)) | UInt64(1) << UInt8(distance - 1)
      }
      highest = packetNumber
      return true
    }
    guard packetNumber != highest else { return false }
    let distance = highest - packetNumber
    guard distance <= 64 else { return false }
    let bit = UInt64(1) << UInt8(distance - 1)
    guard bitmap & bit == 0 else { return false }
    bitmap |= bit
    return true
  }

  public mutating func reset() {
    highest = 0
    bitmap = 0
    initialized = false
  }
}

/// The raw-radio half of a software-CCMP binding. The radio performs exactly
/// the physical work named by `WiFiHardware` except encryption: tune, emit
/// one complete frame after contention and deliver FCS-validated frames.
/// Protected frames cross this protocol in their on-air encapsulated form.
public protocol WiFiRawRadioHardware {
  /// Tune the radio as in `WiFiHardware.tune`.
  func tune(channel: WiFiChannel, maximumTransmitPowerdBm: Int?, scanAddress: [UInt8]?) throws
  /// Transmit one complete on-air frame. Unlike `WiFiHardware.transmit`,
  /// a frame whose Protected bit is set already carries its CCMP parameter
  /// header, ciphertext and MIC; the radio may add FCS and perform airtime
  /// access but may not rewrite one supplied byte.
  func transmit(_ frame: [UInt8]) throws
}

/// A frame received by a raw radio before software CCMP decapsulation.
public struct WiFiRawIndication: Equatable {
  public let frame: [UInt8]
  public let signal: Int
  public let channel: WiFiChannel

  public init(frame: [UInt8], signal: Int, channel: WiFiChannel) {
    self.frame = frame
    self.signal = signal
    self.channel = channel
  }
}

/// A `WiFiHardware` adapter implementing CCMP in software over a raw radio.
///
/// The adapter is deliberately below the MLME rather than inside it. Scan,
/// association, handshake, filtering, teardown and network translation are
/// unchanged whether encryption happens here or in silicon. Key installation
/// is local and total: the raw radio is never told a key it cannot use, a
/// protected frame is never emitted before key installation, and a received
/// protected frame reaches the MLME only after MIC proof and replay admission.
/// Unprotected scan and handshake traffic continues to pass because those
/// phases are cryptographically unprotected by protocol; once management
/// protection is installed, plaintext unicast robust teardown is filtered
/// here as the hardware contract requires and group-addressed robust
/// teardown must carry a valid BIP MMIE before the MLME repeats the proof
/// as defence in depth.
public final class WiFiSoftwareCCMPRadio: WiFiHardware {
  private let raw: any WiFiRawRadioHardware
  private var pairwiseKey: [UInt8]?
  private var groupKey: [UInt8]?
  private var groupIdentifier: UInt8 = 0
  private var managementProtection = false
  private var integrityKey: WiFiKeys.IntegrityKey?
  private var bipLastPacketNumber: UInt64 = 0
  private var pairwiseTransmitPN: UInt64 = 0
  private var groupTransmitPN: UInt64 = 0
  private var pairwiseWindows = [WiFiCCMPReplayWindow](repeating: WiFiCCMPReplayWindow(), count: 16)
  private var groupWindows = [WiFiCCMPReplayWindow](repeating: WiFiCCMPReplayWindow(), count: 16)
  private var managementWindow = WiFiCCMPReplayWindow()

  public init(raw: any WiFiRawRadioHardware) {
    self.raw = raw
  }

  public func tune(channel: WiFiChannel, maximumTransmitPowerdBm: Int?, scanAddress: [UInt8]?) throws {
    try raw.tune(
      channel: channel, maximumTransmitPowerdBm: maximumTransmitPowerdBm, scanAddress: scanAddress)
  }

  private static func replayIndex(for frame: WiFiFrames.Frame) -> Int {
    Int((frame.qosControl ?? 0) & 0xf)
  }

  private static func nextPacketNumber(_ current: inout UInt64) -> UInt64? {
    guard current < (1 << 48) - 1 else { return nil }
    current += 1
    return current
  }

  /// Transmit one MLME frame. Unprotected frames are protocol traffic and go
  /// to the radio unchanged. Protected frames are encapsulated under the
  /// pairwise key unless they are group-addressed management traffic, which
  /// this station never originates as part of the implemented MLME but which
  /// is nevertheless keyed honestly rather than silently downgraded. The
  /// packet number is allocated before transmission; a failed radio write is
  /// a hole in sequence space, never reuse.
  public func transmit(_ frame: [UInt8]) throws {
    guard WiFiFrames.isProtected(frame) else {
      try raw.transmit(frame)
      return
    }
    guard let decoded = try? WiFiFrames.decode(frame) else { throw WiFiSoftwareCCMPError.malformedFrame }
    let groupAddressed = decoded.receiver.first.map { $0 & 1 != 0 } ?? false
    let key: [UInt8]?
    let identifier: UInt8
    let packetNumber: UInt64
    if groupAddressed {
      key = groupKey
      identifier = groupIdentifier
      guard let allocated = Self.nextPacketNumber(&groupTransmitPN) else {
        throw WiFiSoftwareCCMPError.packetNumberExhausted
      }
      packetNumber = allocated
    } else {
      key = pairwiseKey
      identifier = 0
      guard let allocated = Self.nextPacketNumber(&pairwiseTransmitPN) else {
        throw WiFiSoftwareCCMPError.packetNumberExhausted
      }
      packetNumber = allocated
    }
    guard let key,
      let encrypted = WiFiCCMPEncapsulation.encrypt(
        frame: frame, key: key, keyIdentifier: identifier, packetNumber: packetNumber)
    else { throw WiFiSoftwareCCMPError.keyUnavailable }
    try raw.transmit(encrypted)
  }

  /// Decapsulates one raw indication. Nil is noise: malformed, unauthenticated,
  /// replayed, keyed for another key identifier or filtered by management
  /// protection. Nil never reaches the MLME as a failure event because radio
  /// input is hostile noise until proven.
  public func receive(_ indication: WiFiRawIndication) -> WiFiIndication? {
    guard let decoded = try? WiFiFrames.decode(indication.frame) else { return nil }
    if !decoded.protectedFrame {
      // After pairwise keys exist, plaintext data is outside the RSNA data
      // plane. Scan and pre-key handshake traffic is unchanged because this
      // filter becomes active only with key installation.
      if pairwiseKey != nil, (decoded.kind == .data || decoded.kind == .qosData) {
        return nil
      }
      // Once management protection is installed, unicast robust teardown is
      // not merely stale evidence: it is outside the negotiated security
      // contract. Group-addressed teardown instead carries a BIP MMIE and
      // is proven here before the MLME repeats the proof as defence in
      // depth. Both sides begin at the key's initial packet number and see
      // the same accepted sequence because this adapter is the only input
      // path.
      if managementProtection,
        WiFiManagementProtection.isGroupAddressedRobustTeardown(decoded)
      {
        guard let integrityKey,
          let packetNumber = WiFiManagementProtection.validate(
            frame: indication.frame, integrityKey: integrityKey,
            lastPacketNumber: bipLastPacketNumber)
        else { return nil }
        bipLastPacketNumber = packetNumber
      } else if managementProtection, decoded.receiver.first.map({ $0 & 1 == 0 }) == true,
        decoded.kind == .deauthentication || decoded.kind == .disassociation
      {
        return nil
      }
      return WiFiIndication(
        frame: indication.frame, signal: indication.signal, channel: indication.channel)
    }

    let groupAddressed = decoded.receiver.first.map { $0 & 1 != 0 } ?? false
    let key: [UInt8]?
    if groupAddressed {
      key = groupKey
    } else {
      key = pairwiseKey
    }
    guard let key,
      let decrypted = WiFiCCMPEncapsulation.decrypt(frame: indication.frame, key: key)
    else { return nil }
    if groupAddressed {
      guard decrypted.parameters.keyIdentifier == groupIdentifier else { return nil }
    } else {
      guard decrypted.parameters.keyIdentifier == 0 else { return nil }
    }
    guard let plaintext = try? WiFiFrames.decode(decrypted.frame) else { return nil }

    let management = WiFiCCMPEncapsulation.nonceManagementKind(plaintext)
    var window: WiFiCCMPReplayWindow
    if management {
      window = managementWindow
    } else {
      let index = Self.replayIndex(for: plaintext)
      window = groupAddressed ? groupWindows[index] : pairwiseWindows[index]
    }
    guard window.accept(decrypted.parameters.packetNumber) else { return nil }
    if management {
      managementWindow = window
    } else {
      let index = Self.replayIndex(for: plaintext)
      if groupAddressed {
        groupWindows[index] = window
      } else {
        pairwiseWindows[index] = window
      }
    }
    return WiFiIndication(
      frame: decrypted.frame, signal: indication.signal, channel: indication.channel)
  }

  public func installKeys(
    pairwise: [UInt8], group: [UInt8], groupIdentifier: UInt8,
    integrity: WiFiKeys.IntegrityKey?
  ) throws {
    guard pairwise.count == 16, group.count == 16, groupIdentifier < 4,
      integrity.map({ $0.key.count == 16 && ($0.identifier == 4 || $0.identifier == 5) }) ?? true
    else {
      throw WiFiSoftwareCCMPError.invalidKey
    }
    pairwiseKey = pairwise
    groupKey = group
    self.groupIdentifier = groupIdentifier
    managementProtection = integrity != nil
    integrityKey = integrity
    bipLastPacketNumber = integrity?.initialPacketNumber ?? 0
    pairwiseTransmitPN = 0
    groupTransmitPN = 0
    for index in pairwiseWindows.indices { pairwiseWindows[index].reset() }
    for index in groupWindows.indices { groupWindows[index].reset() }
    managementWindow.reset()
  }

  public func installGroupKey(
    key: [UInt8], identifier: UInt8, integrity: WiFiKeys.IntegrityKey?
  ) throws {
    guard key.count == 16, identifier < 4, pairwiseKey != nil,
      integrity.map({ $0.key.count == 16 && ($0.identifier == 4 || $0.identifier == 5) }) ?? true
    else {
      throw WiFiSoftwareCCMPError.invalidKey
    }
    groupKey = key
    groupIdentifier = identifier
    // Rotation may omit an unchanged IGTK; it never disables the management
    // protection negotiated for the association.
    if let integrity {
      managementProtection = true
      integrityKey = integrity
      bipLastPacketNumber = integrity.initialPacketNumber
    }
    groupTransmitPN = 0
    for index in groupWindows.indices { groupWindows[index].reset() }
  }

  public func clearKeys() throws {
    pairwiseKey = nil
    groupKey = nil
    groupIdentifier = 0
    managementProtection = false
    integrityKey = nil
    bipLastPacketNumber = 0
    pairwiseTransmitPN = 0
    groupTransmitPN = 0
    for index in pairwiseWindows.indices { pairwiseWindows[index].reset() }
    for index in groupWindows.indices { groupWindows[index].reset() }
    managementWindow.reset()
  }
}

/// Failure evidence of the software-CCMP radio adapter. Cryptographic input
/// failures on receive are noise and intentionally do not use this error
/// type; these errors mean the station tried to emit or install state that
/// cannot satisfy the contract.
public enum WiFiSoftwareCCMPError: Error, Equatable {
  case malformedFrame
  case invalidKey
  case keyUnavailable
  case packetNumberExhausted
}

extension WiFiCCMPEncapsulation {
  /// Whether this plaintext frame uses the management bit of the CCMP nonce.
  /// Exposed inside the module so transmit, receive and tests cannot diverge
  /// on the classification.
  static func nonceManagementKind(_ frame: WiFiFrames.Frame) -> Bool {
    switch frame.kind {
    case .data, .nullData, .qosData, .qosNullData: return false
    default: return true
    }
  }
}
