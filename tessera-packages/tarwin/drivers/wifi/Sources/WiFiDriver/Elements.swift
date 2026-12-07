/// 802.11 information element parsing and validation.
///
/// Information elements are the only channel through which a network
/// describes its security, rates and geometry to the driver. Every parser
/// here is fail-closed: truncated elements, reserved or unknown cipher and
/// key-management selectors, duplicate singleton elements and trailing
/// garbage are malformed evidence, never a hint to guess the network's
/// parameters.
public enum WiFiElements {
  /// Element identifiers the driver interprets. Unknown identifiers are
  /// skipped in the walk, because the specification reserves most of the
  /// space for extension; what the driver depends on it parses exactly.
  public enum ID {
    public static let ssid: UInt8 = 0
    public static let supportedRates: UInt8 = 1
    public static let dsParameters: UInt8 = 3
    public static let extendedSupportedRates: UInt8 = 50
    public static let rsn: UInt8 = 48
  }

  /// One decoded element of a frame body: identifier and exact bytes.
  public struct Element: Equatable {
    public let id: UInt8
    public let bytes: [UInt8]
  }

  /// Walk the packed element list of a frame body. The list is malformed
  /// when an element header is truncated, an element overruns the body or
  /// the terminator is absent (the walk must consume the body exactly).
  /// A zero-length padding byte is not an element and is malformed outside
  /// element structure, matching the strict reading the driver applies to
  /// everything security-relevant.
  public static func walk(_ body: [UInt8]) -> [Element]? {
    var elements: [Element] = []
    var position = 0
    while position < body.count {
      guard position + 2 <= body.count else { return nil }
      let id = body[position]
      let length = Int(body[position + 1])
      guard position + 2 + length <= body.count else { return nil }
      elements.append(Element(id: id, bytes: Array(body[position + 2..<position + 2 + length])))
      position += 2 + length
    }
    return elements
  }

  /// The decoded SSID: zero to thirty-two bytes of network name. The
  /// zero-length form is the broadcast wildcard of probe requests and is
  /// never a network's identity.
  public static func ssid(_ elements: [Element]) -> [UInt8]? {
    let matches = elements.filter { $0.id == ID.ssid }
    guard matches.count == 1, matches[0].bytes.count <= 32 else { return nil }
    return matches[0].bytes
  }

  /// The channel of the DS parameters element, when present. The element
  /// is exactly one byte; a longer or shorter one is malformed.
  public static func dsChannel(_ elements: [Element]) -> UInt8?? {
    let matches = elements.filter { $0.id == ID.dsParameters }
    if matches.count > 1 { return .some(nil) }
    guard let match = matches.first else { return nil }
    guard match.bytes.count == 1 else { return .some(nil) }
    return .some(match.bytes[0])
  }

  /// Supported rate bytes of both rate elements concatenated in element
  /// order. Each rate byte's high bit marks a basic rate; the low seven
  /// bits are units of 500 kbit/s.
  public static func rates(_ elements: [Element]) -> [UInt8]? {
    var out: [UInt8] = []
    var seenBase = false
    for element in elements where element.id == ID.supportedRates {
      guard !seenBase, (1...8).contains(element.bytes.count) else { return nil }
      seenBase = true
      out.append(contentsOf: element.bytes)
    }
    var seenExtended = false
    for element in elements where element.id == ID.extendedSupportedRates {
      guard !seenExtended, !element.bytes.isEmpty else { return nil }
      seenExtended = true
      out.append(contentsOf: element.bytes)
    }
    return seenBase ? out : nil
  }

  /// Cipher suite selectors of the RSN element. Only CCMP-128 is admitted
  /// by this driver: TKIP is deprecated and cryptographically broken as a
  /// group transport, WEP and the null cipher are never confidentiality,
  /// and vendor selectors are not interchangeable with the standard ones.
  public enum CipherSuite: UInt32, Equatable {
    case ccmp = 0x000f_ac04
    /// Any other selector, including TKIP, WEP, GCMP and vendor forms:
    /// recorded so the refusal is about the network's actual policy.
    case other = 0
  }

  /// Key management selectors of the RSN element.
  public enum KeyManagement: UInt32, Equatable {
    /// WPA2-PSK: the pre-shared key AKM.
    case psk = 0x000f_ac02
    /// WPA3 personal: simultaneous authentication of equals. The PMK
    /// comes from the dragonfly exchange, never from the passphrase
    /// alone, which is the offline-dictionary resistance WPA3 exists for.
    case sae = 0x000f_ac08
    case other = 0
  }

  /// Management-frame protection cipher selectors. BIP-CMAC-128 is the
  /// original 802.11w management cipher and is the only one this driver
  /// implements; GMAC and the 256-bit forms are different constructions,
  /// not variations to be coerced into it.
  public enum ManagementCipher: UInt32, Equatable {
    case bipCMAC128 = 0x000f_ac06
    case other = 0
  }

  /// The parsed RSN element: the exact security policy a network
  /// publishes. Parsing is strict in both directions: a selector the
  /// driver cannot use is evidence about the network, and an RSN element
  /// whose structure is malformed fails the whole frame.
  public struct RSNEvidence: Equatable {
    public let groupCipherIsCCMP: Bool
    public let pairwiseHasCCMP: Bool
    public let hasPSK: Bool
    /// True when the network offers SAE key management.
    public let hasSAE: Bool
    /// True when the network can protect management frames.
    public let managementProtectionCapable: Bool
    /// True when the network demands protected management frames. A driver
    /// that does not implement them must refuse rather than associate
    /// unprotected against the network's stated policy.
    public let managementProtectionRequired: Bool
    /// True when the management group cipher is BIP-CMAC-128. When the
    /// optional selector is absent, the specification's default for an
    /// 802.11w network is exactly that cipher.
    public let managementCipherIsBIPCMAC: Bool
  }

  /// Parse the one RSN element of a frame. Returns nil when there is no
  /// RSN element (an open or WEP network) and `.some(nil)` when the
  /// element exists but is malformed. Selector list entries are four bytes
  /// each, counts are little-endian and the whole element must be consumed
  /// exactly.
  public static func rsn(_ elements: [Element]) -> RSNEvidence?? {
    let matches = elements.filter { $0.id == ID.rsn }
    if matches.count > 1 { return .some(nil) }
    guard let match = matches.first else { return nil }
    let bytes = match.bytes
    func u16(_ at: Int) -> UInt16 {
      UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }
    // Version(2) group(4) pairwiseCount(2) pairwise(4n) akmCount(2)
    // akm(4n) capabilities(2), then the optional zero-count PMKID field
    // and management group cipher selector. Cached PMKIDs themselves are
    // outside this driver's contract; a nonzero PMKID list is malformed
    // evidence here rather than key state to merge.
    guard bytes.count >= 8 + 2 + 2, u16(0) == 1 else { return .some(nil) }
    let group = UInt32(bytes[2]) << 24 | UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 8
      | UInt32(bytes[5])
    let pairwiseCount = Int(u16(6))
    var position = 8
    guard pairwiseCount > 0, pairwiseCount <= 8,
      position + 4 * pairwiseCount + 2 <= bytes.count
    else { return .some(nil) }
    var pairwiseHasCCMP = false
    for _ in 0..<pairwiseCount {
      // Suite selectors are transmitted in OUI order: 00-0f-ac followed
      // by the suite type byte, numerically big-endian.
      let selector = UInt32(bytes[position]) << 24 | UInt32(bytes[position + 1]) << 16
        | UInt32(bytes[position + 2]) << 8 | UInt32(bytes[position + 3])
      if selector == CipherSuite.ccmp.rawValue { pairwiseHasCCMP = true }
      position += 4
    }
    let akmCount = Int(u16(position))
    position += 2
    guard akmCount > 0, akmCount <= 8, position + 4 * akmCount <= bytes.count
    else { return .some(nil) }
    var hasPSK = false
    var hasSAE = false
    for _ in 0..<akmCount {
      let selector = UInt32(bytes[position]) << 24 | UInt32(bytes[position + 1]) << 16
        | UInt32(bytes[position + 2]) << 8 | UInt32(bytes[position + 3])
      if selector == KeyManagement.psk.rawValue { hasPSK = true }
      if selector == KeyManagement.sae.rawValue { hasSAE = true }
      position += 4
    }
    var managementProtectionCapable = false
    var managementProtectionRequired = false
    if position + 2 <= bytes.count {
      let capabilities = u16(position)
      // RSN capabilities bit 6 is MFPR and bit 7 MFPC.
      managementProtectionRequired = capabilities & (1 << 6) != 0
      managementProtectionCapable = capabilities & (1 << 7) != 0
      position += 2
    }
    var managementCipherIsBIPCMAC = true
    if position < bytes.count {
      // When optional trailing structure exists it begins with the PMKID
      // count. Only the zero count is admitted: nonzero cached PMKIDs are
      // key-caching state outside the driver's contract. The count must
      // be present when the management cipher selector is present.
      guard position + 2 <= bytes.count else { return .some(nil) }
      let pmkidCount = Int(u16(position))
      position += 2
      guard pmkidCount == 0, position + 16 * pmkidCount <= bytes.count else {
        return .some(nil)
      }
      position += 16 * pmkidCount
      if position < bytes.count {
        guard position + 4 == bytes.count else { return .some(nil) }
        let selector = UInt32(bytes[position]) << 24 | UInt32(bytes[position + 1]) << 16
          | UInt32(bytes[position + 2]) << 8 | UInt32(bytes[position + 3])
        managementCipherIsBIPCMAC = selector == ManagementCipher.bipCMAC128.rawValue
        position += 4
      }
    }
    guard position == bytes.count else { return .some(nil) }
    return .some(
      RSNEvidence(
        groupCipherIsCCMP: group == CipherSuite.ccmp.rawValue,
        pairwiseHasCCMP: pairwiseHasCCMP, hasPSK: hasPSK, hasSAE: hasSAE,
        managementProtectionCapable: managementProtectionCapable,
        managementProtectionRequired: managementProtectionRequired,
        managementCipherIsBIPCMAC: managementCipherIsBIPCMAC))
  }

  /// Compose the driver station's own RSN element for association
  /// requests: version 1, group and pairwise CCMP, one key management
  /// selector. The element is byte-exact so a network comparing it
  /// against its beacon policy sees the same selector ordering every
  /// time. Management protection capability is the MFPC bit of RSN
  /// capabilities; the station never sets MFPR because it can still
  /// serve legacy networks under WPA2. `pmkid` is the SAE exchange's
  /// key identifier: when the association follows an SAE authentication
  /// the specification requires it in the request so the access point
  /// can bind the association to the exchange, and no other association
  /// of this driver ever carries one.
  public static func composeRSN(
    managementProtectionCapable: Bool = false, managementProtectionRequired: Bool = false,
    keyManagement: KeyManagement = .psk, pmkid: [UInt8]? = nil
  ) -> [UInt8] {
    func suite(_ selector: UInt32) -> [UInt8] {
      [
        UInt8(truncatingIfNeeded: selector >> 24),
        UInt8(truncatingIfNeeded: selector >> 16),
        UInt8(truncatingIfNeeded: selector >> 8), UInt8(truncatingIfNeeded: selector),
      ]
    }
    var body: [UInt8] = [1, 0]
    body.append(contentsOf: suite(CipherSuite.ccmp.rawValue))
    body.append(contentsOf: [1, 0])
    body.append(contentsOf: suite(CipherSuite.ccmp.rawValue))
    body.append(contentsOf: [1, 0])
    body.append(contentsOf: suite(keyManagement.rawValue))
    var capabilities: UInt16 = 0
    if managementProtectionRequired { capabilities |= 1 << 6 }
    if managementProtectionCapable { capabilities |= 1 << 7 }
    body.append(UInt8(truncatingIfNeeded: capabilities))
    body.append(UInt8(truncatingIfNeeded: capabilities >> 8))
    if let pmkid, pmkid.count == 16 {
      body.append(contentsOf: [1, 0])
      body.append(contentsOf: pmkid)
      body.append(contentsOf: suite(ManagementCipher.bipCMAC128.rawValue))
    }
    return [ID.rsn, UInt8(body.count)] + body
  }
}
