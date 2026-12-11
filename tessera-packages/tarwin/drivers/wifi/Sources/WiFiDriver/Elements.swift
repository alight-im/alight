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
    public static let tim: UInt8 = 5
    public static let country: UInt8 = 7
    public static let powerConstraint: UInt8 = 32
    public static let extendedSupportedRates: UInt8 = 50
    public static let rsn: UInt8 = 48
    public static let vendorSpecific: UInt8 = 221
    /// The extended RSN capabilities element, whose capability bitfield
    /// carries whether SAE hash-to-element is available in transition mode.
    public static let rsnx: UInt8 = 244
    /// The extension element wrapper: its first value byte is the real
    /// extension identifier and the remainder the extension's value.
    public static let extended: UInt8 = 255
  }

  /// Extension identifiers inside element 255.
  public enum ExtensionID {
    /// The Diffie-Hellman Parameter element of RFC 8110: a two-octet
    /// little-endian finite cyclic group followed by the public key.
    public static let dhParameter: UInt8 = 32
  }

  /// The one Diffie-Hellman Parameter element of a frame body's element
  /// list. Returns nil when none exists and `.some(nil)` when the
  /// evidence is ambiguous — duplicated parameters, a truncated
  /// extension wrapper or a value too short to hold a group and key —
  /// because ambiguous cryptographic evidence is worse than none. The
  /// group and key bytes themselves are returned uninterpreted; their
  /// cryptographic validity is the exchange object's decision.
  public static func dhParameter(_ elements: [Element]) -> (group: UInt16, publicKey: [UInt8])?? {
    var found: (group: UInt16, publicKey: [UInt8])?
    for element in elements where element.id == ID.extended {
      guard !element.bytes.isEmpty, element.bytes[0] == ExtensionID.dhParameter else { continue }
      guard found == nil else { return .some(nil) }
      guard let parsed = WiFiOWE.parseDHParameterValue(Array(element.bytes[1...]))
      else { return .some(nil) }
      found = parsed
    }
    guard let found else { return nil }
    return .some(found)
  }

  /// Compose one complete Diffie-Hellman Parameter element for an
  /// association request: identifier 255, the extension identifier 32,
  /// then the group and public key value bytes. The length is exact; no
  /// padding ever follows the key.
  public static func composeDHParameter(group: UInt16, publicKey: [UInt8]) -> [UInt8]? {
    let value = WiFiOWE.dhParameterValue(group: group, publicKey: publicKey)
    guard value.count + 1 <= 255 else { return nil }
    return [ID.extended, UInt8(value.count + 1), ExtensionID.dhParameter] + value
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

  /// The Country element of a network announcement. Returns nil when the
  /// element is absent and `.some(nil)` when present but malformed or
  /// duplicated. The element is a regulatory claim, not authority by
  /// itself; `WiFiCountryEvidence` preserves exactly what was claimed so
  /// composition policy can narrow an independently authoritative domain
  /// without ever widening it.
  public static func country(_ elements: [Element]) -> WiFiCountryEvidence?? {
    let matches = elements.filter { $0.id == ID.country }
    if matches.count > 1 { return .some(nil) }
    guard let match = matches.first else { return nil }
    return .some(WiFiCountryEvidence(bytes: match.bytes))
  }

  /// The one-byte Power Constraint element, in dB. It reduces the
  /// transmit-power ceilings carried by the Country element. Returns nil
  /// when absent and `.some(nil)` when present but malformed or duplicated.
  public static func powerConstraint(_ elements: [Element]) -> UInt8?? {
    let matches = elements.filter { $0.id == ID.powerConstraint }
    if matches.count > 1 { return .some(nil) }
    guard let match = matches.first else { return nil }
    guard match.bytes.count == 1 else { return .some(nil) }
    return .some(match.bytes[0])
  }

  /// Whether the exact WMM Parameter element is present. Returns nil when
  /// no WMM parameter exists and `.some(nil)` when duplicate or malformed
  /// parameter evidence makes the network's QoS capability ambiguous. The
  /// accepted form is the Microsoft OUI 00:50:f2, type 2, subtype 1,
  /// version 1 parameter element with its exact 24-byte body. WMM
  /// Information elements (subtype zero) are station evidence and are not
  /// access-point capability evidence here.
  public static func wmmParameter(_ elements: [Element]) -> Bool?? {
    var found = false
    for element in elements where element.id == ID.vendorSpecific {
      guard element.bytes.count >= 5,
        element.bytes[0...2] == [0x00, 0x50, 0xf2], element.bytes[3] == 2,
        element.bytes[4] == 1
      else { continue }
      guard !found, element.bytes.count == 24, element.bytes[5] == 1,
        element.bytes[7] == 0
      else { return .some(nil) }
      found = true
    }
    return found ? .some(true) : nil
  }

  /// The WMM Information element body the station places in an association
  /// request when the network advertises WMM. QoS Info zero means no UAPSD
  /// service periods and best-effort traffic only; the driver does not
  /// invent power-save or admission-control state it does not implement.
  public static func composeWMMInformation() -> [UInt8] {
    [ID.vendorSpecific, 7, 0x00, 0x50, 0xf2, 2, 0, 1, 0]
  }

  /// Whether the network's one extended RSN capabilities element offers
  /// SAE hash-to-element in transition mode. Returns nil when the element
  /// is absent and `.some(nil)` when duplicate or structurally ambiguous
  /// security evidence exists. In the wire bitfield bits 0...3 are the
  /// field length minus one; bit 5 is SAE hash-to-element capability.
  /// Bytes beyond the encoded capability-field length are forward-extension
  /// space, while a length beyond the element itself is contradictory
  /// evidence. Unknown capability bits do not weaken this exact evidence.
  public static func rsnxSAEHashToElementCapable(_ elements: [Element]) -> Bool?? {
    let matches = elements.filter { $0.id == ID.rsnx }
    if matches.count > 1 { return .some(nil) }
    guard let match = matches.first else { return nil }
    let bytes = match.bytes
    guard let first = bytes.first else { return .some(nil) }
    let fieldLength = Int(first & 0x0f) + 1
    guard fieldLength <= bytes.count else { return .some(nil) }
    let h2eBit = 5
    guard h2eBit / 8 < fieldLength else { return .some(false) }
    return .some(bytes[h2eBit / 8] & (1 << UInt8(h2eBit % 8)) != 0)
  }

  /// The station's extended RSN capabilities element for an SAE
  /// association. One octet suffices: bits 0...3 are the length encoding
  /// zero (one octet minus one), and bit 5 advertises hash-to-element.
  public static func composeRSNX() -> [UInt8] {
    [ID.rsnx, 1, 1 << 5]
  }

  /// Rate units of 500 kbit/s the station implementation supports. The
  /// first four are the 802.11b/g rates and the remaining eight the OFDM
  /// rates advertised by this driver's probe and association requests.
  public static let stationBasicRateUnits: [UInt8] = [2, 4, 11, 22]
  public static let stationExtendedRateUnits: [UInt8] = [12, 18, 24, 36, 48, 72, 96, 108]
  public static let stationSupportedRateUnits: Set<UInt8> = Set(
    stationBasicRateUnits + stationExtendedRateUnits)

  /// BSS membership selector values carried in the same wire bytes as
  /// supported rates. Values 120...127 are selectors, not rates; the high
  /// bit marks them as membership requirements. The driver implements none
  /// of the PHY or feature selectors. Selector 123 is the WPA3 SAE
  /// hash-to-element-only requirement; it does not constrain a WPA2-PSK
  /// association, and the driver implements hash-to-element, so it is no
  /// barrier to a WPA3 one either.
  public enum WiFiBSSMembershipSelector {
    public static let saeHashToElementOnly: UInt8 = 123
  }

  /// The rate evidence of one network announcement. `supportedUnits` is
  /// in transmitted order with the basic-rate bit stripped; duplicates are
  /// malformed because they make the advertised set ambiguous. `basicUnits`
  /// is the network's mandatory BSS basic-rate subset. A station may join
  /// only when it implements every mandatory unit; optional rates the
  /// network lacks do not prevent association because the station never
  /// has to use them. `membershipSelectors` is the exact set of encoded
  /// BSS membership requirements in the same elements.
  public struct WiFiRateEvidence: Equatable, Sendable {
    public let supportedUnits: [UInt8]
    public let basicUnits: Set<UInt8>
    public let membershipSelectors: Set<UInt8>

    /// Parses concatenated supported-rate payload bytes. Rate unit zero is
    /// reserved wire data, not a rate the station may interpret as free
    /// operation. Values 120...127 are membership-selector numbers rather
    /// than rates; they are malformed without the requirement bit and are
    /// never added to the rate set. Empty evidence is unusable because a
    /// beacon or probe response must carry at least one supported rate.
    public init?(wireBytes: [UInt8]) {
      guard !wireBytes.isEmpty else { return nil }
      var supported: [UInt8] = []
      var seenRates: Set<UInt8> = []
      var basic: Set<UInt8> = []
      var selectors: Set<UInt8> = []
      for byte in wireBytes {
        let units = byte & 0x7f
        guard units != 0 else { return nil }
        if (120...127).contains(units) {
          guard byte & 0x80 != 0, !selectors.contains(units) else { return nil }
          selectors.insert(units)
          continue
        }
        guard !seenRates.contains(units) else { return nil }
        seenRates.insert(units)
        supported.append(units)
        if byte & 0x80 != 0 { basic.insert(units) }
      }
      guard !supported.isEmpty else { return nil }
      supportedUnits = supported
      basicUnits = basic
      membershipSelectors = selectors
    }

    /// Whether this station implementation satisfies every mandatory BSS
    /// basic rate and membership requirement. An empty basic set is not
    /// admitted: it is not evidence of a rate at which every station in
    /// the BSS can exchange frames. PHY/feature membership selectors are
    /// refused because this implementation does not claim those features.
    /// The SAE H2E-only selector is admitted for every key management:
    /// it never constrained WPA2-PSK, and the driver implements the
    /// hash-to-element derivation it demands of SAE.
    public func admitsStation(supportedRateUnits: Set<UInt8>) -> Bool {
      guard !basicUnits.isEmpty, basicUnits.isSubset(of: supportedRateUnits)
      else { return false }
      for selector in membershipSelectors {
        if selector == WiFiBSSMembershipSelector.saeHashToElementOnly { continue }
        return false
      }
      return true
    }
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

  /// Strict rate evidence of the mandatory Supported Rates element and
  /// any Extended Supported Rates element. Both absence and malformed
  /// structure are nil here because a network announcement without exact
  /// rate evidence is unusable for admission either way.
  public static func rateEvidence(_ elements: [Element]) -> WiFiRateEvidence? {
    guard let wireBytes = rates(elements) else { return nil }
    return WiFiRateEvidence(wireBytes: wireBytes)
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
    /// Opportunistic wireless encryption of RFC 8110: an unauthenticated
    /// Diffie-Hellman exchange inside association itself, giving open
    /// networks confidentiality without any credential at all.
    case owe = 0x000f_ac12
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
    /// True when the network offers OWE key management.
    public let hasOWE: Bool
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
    var hasOWE = false
    for _ in 0..<akmCount {
      let selector = UInt32(bytes[position]) << 24 | UInt32(bytes[position + 1]) << 16
        | UInt32(bytes[position + 2]) << 8 | UInt32(bytes[position + 3])
      if selector == KeyManagement.psk.rawValue { hasPSK = true }
      if selector == KeyManagement.sae.rawValue { hasSAE = true }
      if selector == KeyManagement.owe.rawValue { hasOWE = true }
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
        pairwiseHasCCMP: pairwiseHasCCMP, hasPSK: hasPSK, hasSAE: hasSAE, hasOWE: hasOWE,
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
