/// 802.11 management and data frame encoding and decoding for the
/// station's own MLME.
///
/// The driver implements exactly the frame forms a WPA2 personal station
/// emits and consumes: open-system authentication, association, probe,
/// deauthentication and disassociation management frames, plus the
/// non-QoS and best-effort QoS data frame shapes that carry EAPOL key
/// material and network payload and their empty null-function power-save
/// forms. Frame control bit layouts, sequence
/// control and addressing follow the specification exactly; a
/// frame whose type, flags or length contradict the implemented form is
/// malformed input, never interpreted by proximity.
public enum WiFiFrames {
  /// A hardware address. Addresses are compared as bytes; the driver
  /// never arithmeticises them.
  public typealias Address = [UInt8]

  /// Validate an address candidate: exactly six bytes.
  public static func isAddress(_ bytes: [UInt8]) -> Bool { bytes.count == 6 }

  public static let broadcast: Address = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff]

  /// Frame type and subtype of an implemented management or data form.
  public enum Kind: Equatable {
    case associationRequest
    case associationResponse
    case probeRequest
    case probeResponse
    case beacon
    case authentication
    case deauthentication
    case disassociation
    /// Non-QoS data carrying a payload such as an EAPOL exchange.
    case data
    /// Null-function data: the empty non-QoS frame whose power-management
    /// bit changes the access point's power-save state for this station.
    case nullData
    /// QoS data with best-effort or other TID evidence in its two-byte
    /// QoS control field. The implementation emits only TID zero but must
    /// decode the form because WMM associations carry ordinary traffic in it.
    case qosData
    /// Null-function QoS data, the WMM form of the empty power-management
    /// transition frame. It carries QoS control but no payload.
    case qosNullData

    /// Type bits (2 bits) and subtype bits (4 bits) as transmitted in the
    /// frame control field, type in bits 2...3 and subtype in bits 4...7.
    var typeSubtype: (type: UInt8, subtype: UInt8)? {
      switch self {
      case .associationRequest: return (0, 0)
      case .associationResponse: return (0, 1)
      case .probeRequest: return (0, 4)
      case .probeResponse: return (0, 5)
      case .beacon: return (0, 8)
      case .authentication: return (0, 11)
      case .deauthentication: return (0, 12)
      case .disassociation: return (0, 10)
      case .data: return (2, 0)
      case .nullData: return (2, 4)
      case .qosData: return (2, 8)
      case .qosNullData: return (2, 12)
      }
    }
  }

  /// One decoded frame: everything the driver needs and nothing it
  /// synthesises. The frame body is retained byte-exact because element
  /// parsing is a separate, equally strict step.
  public struct Frame: Equatable {
    public let kind: Kind
    public let receiver: Address
    public let transmitter: Address
    public let bssid: Address
    public let sequence: UInt16
    /// The fragment number of sequence control. Every frame the station
    /// implements is unfragmented, but the evidence is retained exactly
    /// rather than normalised away.
    public let fragment: UInt8
    /// The duration field, retained as exact evidence. The MLME's
    /// decisions never depend on it, but a frame differing in it is
    /// different evidence.
    public let duration: UInt16
    public let toDS: Bool
    public let fromDS: Bool
    /// The retry, power-management and more-data flags, retained exactly
    /// for the same reason.
    public let retry: Bool
    public let powerManagement: Bool
    public let moreData: Bool
    public let moreFragments: Bool
    public let protectedFrame: Bool
    public let order: Bool
    /// The two-byte QoS control field of QoS data, little-endian as on the
    /// wire; nil for every other implemented frame form. The MLME preserves
    /// it as evidence but does not implement admission control or UAPSD.
    public let qosControl: UInt16?
    public let body: [UInt8]
  }

  /// Errors of frame processing. `malformed` covers every byte-level
  /// contradiction; `unimplemented` covers well-formed frames outside the
  /// driver's implemented forms, which are dropped rather than answered.
  public enum FrameError: Error, Equatable {
    case malformed
    case unimplemented
  }

  /// Decode a management, non-QoS/QoS data or null-function data frame
  /// without FCS bytes. The hardware contract strips and validates the
  /// frame check sequence; a
  /// frame reaching this codec is already byte-complete. Protection bits
  /// are carried as exact evidence rather than interpreted here: CCMP
  /// validation of unicast protected frames is the hardware boundary,
  /// while broadcast BIP evidence is validated after decoding.
  public static func decode(_ bytes: [UInt8]) throws -> Frame {
    guard bytes.count >= 24 else { throw FrameError.malformed }
    let control = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    // Protocol version must be zero. Retry, power-management, more-data,
    // protected-frame and order flags are carried through for the caller's
    // policy but never change the parse here except where noted.
    guard control & 3 == 0 else { throw FrameError.malformed }
    let type = UInt8(truncatingIfNeeded: control >> 2) & 3
    let subtype = UInt8(truncatingIfNeeded: control >> 4) & 15
    let toDS = control & (1 << 8) != 0
    let fromDS = control & (1 << 9) != 0
    let receiver = Array(bytes[4..<10])
    let transmitter = Array(bytes[10..<16])
    let bssid = Array(bytes[16..<22])
    let sequence = UInt16(bytes[22]) >> 4 | UInt16(bytes[23]) << 4
    let fragment = bytes[22] & 0xf
    let duration = UInt16(bytes[2]) | UInt16(bytes[3]) << 8
    let isQoSData = type == 2 && (subtype == 8 || subtype == 12)
    // A QoS data frame carries its two-byte control field after sequence
    // control. If Order is set there is also an HT-control field whose
    // length changes header layout; that form is outside this legacy data
    // path and is rejected rather than misaligned into payload bytes.
    if isQoSData && control & (1 << 15) != 0 { throw FrameError.unimplemented }
    let headerBytes = isQoSData ? 26 : 24
    guard bytes.count >= headerBytes else { throw FrameError.malformed }
    let qosControl: UInt16? = isQoSData
      ? UInt16(bytes[24]) | UInt16(bytes[25]) << 8 : nil
    let body = Array(bytes[headerBytes...])
    let kind: Kind
    switch (type, subtype) {
    case (0, 0): kind = .associationRequest
    case (0, 1): kind = .associationResponse
    case (0, 4): kind = .probeRequest
    case (0, 5): kind = .probeResponse
    case (0, 8): kind = .beacon
    case (0, 11): kind = .authentication
    case (0, 12): kind = .deauthentication
    case (0, 10): kind = .disassociation
    case (2, 0): kind = .data
    case (2, 4): kind = .nullData
    case (2, 8): kind = .qosData
    case (2, 12): kind = .qosNullData
    default: throw FrameError.unimplemented
    }
    // A station never receives a frame with both distribution-system bits
    // set, and management frames always have both clear. Data frames of
    // the implemented forms are either to or from the distribution system,
    // never both.
    if toDS && fromDS { throw FrameError.malformed }
    if type == 0 && (toDS || fromDS) { throw FrameError.malformed }
    // Null-function frames are exact empty traffic: payload bytes would
    // make them a different data subtype and cannot be tolerated by
    // proximity when the power-management bit is the whole meaning.
    if (kind == .nullData || kind == .qosNullData), !body.isEmpty { throw FrameError.malformed }
    return Frame(
      kind: kind, receiver: receiver, transmitter: transmitter, bssid: bssid,
      sequence: sequence, fragment: fragment, duration: duration, toDS: toDS, fromDS: fromDS,
      retry: control & (1 << 11) != 0, powerManagement: control & (1 << 12) != 0,
      moreData: control & (1 << 13) != 0, moreFragments: control & (1 << 10) != 0,
      protectedFrame: control & (1 << 14) != 0, order: control & (1 << 15) != 0,
      qosControl: qosControl, body: body)
  }

  /// True when the protected-frame bit of the raw frame control field is
  /// set. Checked before decoding so protected management frames are
  /// never silently coerced into unprotected ones.
  public static func isProtected(_ bytes: [UInt8]) -> Bool {
    guard bytes.count >= 2 else { return false }
    return bytes[1] & 0x40 != 0
  }

  /// Encode a frame with the given three-address header. Sequence control
  /// is the caller's hardware-contract value; the driver never invents
  /// fragment numbers because every frame it emits is unfragmented.
  /// `protected` is the exact Protected Frame bit of the emitted header:
  /// hardware encryption may encapsulate the body, but it may not rewrite
  /// header evidence, so a connected data frame must be encoded with this
  /// bit already set.
  public static func encode(
    kind: Kind, receiver: Address, transmitter: Address, bssid: Address,
    sequence: UInt16, toDS: Bool = false, fromDS: Bool = false,
    powerManagement: Bool = false, protected: Bool = false, body: [UInt8]
  ) -> [UInt8]? {
    guard let typeSubtype = kind.typeSubtype, isAddress(receiver), isAddress(transmitter),
      isAddress(bssid), isAddress(receiver), sequence < 4096
    else { return nil }
    if (kind != .data && kind != .nullData && kind != .qosData && kind != .qosNullData)
      && (toDS || fromDS)
    { return nil }
    if (kind == .nullData || kind == .qosNullData), !body.isEmpty { return nil }
    var control: UInt16 = UInt16(typeSubtype.type) << 2 | UInt16(typeSubtype.subtype) << 4
    if toDS { control |= 1 << 8 }
    if fromDS { control |= 1 << 9 }
    if powerManagement { control |= 1 << 12 }
    if protected { control |= 1 << 14 }
    var out: [UInt8] = [
      UInt8(truncatingIfNeeded: control), UInt8(truncatingIfNeeded: control >> 8), 0, 0,
    ]
    out.append(contentsOf: receiver)
    out.append(contentsOf: transmitter)
    out.append(contentsOf: bssid)
    out.append(UInt8(truncatingIfNeeded: (sequence & 0xf) << 4))
    out.append(UInt8(truncatingIfNeeded: sequence >> 4))
    if kind == .qosData || kind == .qosNullData {
      // Best-effort TID zero, normal acknowledgement policy and no mesh,
      // UAPSD or admission-control state. Reserved bits remain zero rather
      // than being guessed by the network data path.
      out.append(contentsOf: [0, 0])
    }
    out.append(contentsOf: body)
    return out
  }

  // MARK: - Management frame bodies

  /// One authentication frame's decoded fixed fields. Only open system
  /// (algorithm zero) is implemented; shared-key authentication is a WEP
  /// mechanism and is never attempted.
  public struct Authentication: Equatable {
    public let algorithm: UInt16
    public let sequence: UInt16
    public let status: UInt16
  }

  public static func decodeAuthentication(_ body: [UInt8]) -> Authentication? {
    guard body.count >= 6 else { return nil }
    return Authentication(
      algorithm: UInt16(body[0]) | UInt16(body[1]) << 8,
      sequence: UInt16(body[2]) | UInt16(body[3]) << 8,
      status: UInt16(body[4]) | UInt16(body[5]) << 8)
  }

  public static func encodeAuthentication(algorithm: UInt16, sequence: UInt16, status: UInt16)
    -> [UInt8]
  {
    [
      UInt8(truncatingIfNeeded: algorithm), UInt8(truncatingIfNeeded: algorithm >> 8),
      UInt8(truncatingIfNeeded: sequence), UInt8(truncatingIfNeeded: sequence >> 8),
      UInt8(truncatingIfNeeded: status), UInt8(truncatingIfNeeded: status >> 8),
    ]
  }

  /// The fixed fields and exact element list of an association response
  /// or reassociation response: capability, status code and the semantic
  /// fourteen-bit association identifier, then the elements. Trailing
  /// elements are part of the security boundary because rate and RSN
  /// evidence in them can contradict the scan evidence that made the
  /// network a candidate. On the wire the identifier field carries both
  /// association marker bits set; they are validated and removed here so
  /// power-save protocol users never mistake wire markers for an AID.
  public struct AssociationResponseFields: Equatable {
    public let capability: UInt16
    public let status: UInt16
    public let associationID: UInt16
    public let elements: [WiFiElements.Element]
  }

  public static func decodeAssociationResponse(_ body: [UInt8]) -> AssociationResponseFields? {
    guard body.count >= 6, let elements = WiFiElements.walk(Array(body[6...]))
    else { return nil }
    let associationField = UInt16(body[4]) | UInt16(body[5]) << 8
    guard associationField & 0xc000 == 0xc000 else { return nil }
    return AssociationResponseFields(
      capability: UInt16(body[0]) | UInt16(body[1]) << 8,
      status: UInt16(body[2]) | UInt16(body[3]) << 8,
      associationID: associationField & 0x3fff,
      elements: elements)
  }

  /// The fixed fields of a beacon or probe response: the eight-byte
  /// timestamp and two-byte beacon interval precede capability, and the
  /// element list follows.
  public struct NetworkAnnouncement: Equatable {
    public let timestamp: UInt64
    public let beaconInterval: UInt16
    public let capability: UInt16
    public let elements: [WiFiElements.Element]
  }

  public static func decodeAnnouncement(_ body: [UInt8]) -> NetworkAnnouncement? {
    guard body.count >= 12, let elements = WiFiElements.walk(Array(body[12...])) else { return nil }
    var timestamp: UInt64 = 0
    for i in 0..<8 { timestamp |= UInt64(body[i]) << (8 * i) }
    return NetworkAnnouncement(
      timestamp: timestamp,
      beaconInterval: UInt16(body[8]) | UInt16(body[9]) << 8,
      capability: UInt16(body[10]) | UInt16(body[11]) << 8,
      elements: elements)
  }

  /// The two-byte reason of a deauthentication or disassociation frame.
  /// Absent or truncated reason fields are malformed; the status is exact
  /// evidence for the MLME's decision.
  public static func decodeReason(_ body: [UInt8]) -> UInt16? {
    guard body.count >= 2 else { return nil }
    return UInt16(body[0]) | UInt16(body[1]) << 8
  }

  public static func encodeReason(_ reason: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: reason), UInt8(truncatingIfNeeded: reason >> 8)]
  }

  /// Compose a probe request body: broadcast or directed SSID followed by
  /// the station's supported rates. The rate set is the exact 802.11b/g
  /// baseline of the driver's initial implementation: 1, 2, 5.5 and 11
  /// Mbit/s basic and 6, 9, 12, 18, 24, 36, 48, 54 extended, in units of
  /// 500 kbit/s.
  public static func probeRequestBody(ssid: [UInt8]?) -> [UInt8]? {
    guard let rates = stationRatesBody() else { return nil }
    let name = ssid ?? []
    guard name.count <= 32 else { return nil }
    return [WiFiElements.ID.ssid, UInt8(name.count)] + name + rates
  }

  /// The station's rate elements, shared by probe requests and
  /// association requests so the two can never disagree.
  public static func stationRatesBody() -> [UInt8]? {
    // The first element carries the high-bit basic-rate form; the
    // extended element carries OFDM rates without the bit. Both lists are
    // the same rate evidence scan admission uses, so a network cannot be
    // admitted on a mandatory rate the station does not itself advertise.
    let base = WiFiElements.stationBasicRateUnits.map { $0 | 0x80 }
    let extended = WiFiElements.stationExtendedRateUnits
    guard base.count <= 8 else { return nil }
    return [WiFiElements.ID.supportedRates, UInt8(base.count)] + base
      + [WiFiElements.ID.extendedSupportedRates, UInt8(extended.count)] + extended
  }

  /// Compose an association request body: capability information, listen
  /// interval, then the SSID, rates and RSN elements. Capability advertises
  /// ESS operation with no power saving beyond the hardware contract. The
  /// RSN element carries the association's own key management and, for
  /// an association following SAE, the exchange's PMKID, which the
  /// specification requires so the access point can bind the association
  /// to the exact protocol instance that proved the password.
  public static func associationRequestBody(
    ssid: [UInt8], keyManagement: WiFiElements.KeyManagement = .psk, pmkid: [UInt8]? = nil,
    wmm: Bool = false, dhParameter: [UInt8]? = nil
  ) -> [UInt8]? {
    guard (1...32).contains(ssid.count), let rates = stationRatesBody() else { return nil }
    var body: [UInt8] = [0x01, 0x00]  // ESS capability.
    body.append(contentsOf: [10, 0])  // Listen interval in beacon intervals.
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    body.append(contentsOf: rates)
    // The driver implements BIP-CMAC-128, so it always advertises
    // management-frame-protection capability. It never requires PMF of
    // the network because WPA2 personal networks without it remain in
    // the driver's compatibility contract.
    body.append(
      contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: true, keyManagement: keyManagement, pmkid: pmkid))
    // An SAE association carries the station's extended RSN capabilities.
    // They are not part of the authentication frame's derivation choice —
    // scan evidence decided that before association — but they publish the
    // implementation's exact hash-to-element capability in the security
    // negotiation. WPA2 associations omit the element because they never
    // use a nonzero extended RSN capability.
    if keyManagement == .sae { body.append(contentsOf: WiFiElements.composeRSNX()) }
    // The OWE Diffie-Hellman share is one complete element composed by
    // the caller; its place after the RSN element is the order an access
    // point parses linearly, and element order is not semantic here.
    if let dhParameter { body.append(contentsOf: dhParameter) }
    if wmm { body.append(contentsOf: WiFiElements.composeWMMInformation()) }
    return body
  }

  // MARK: - EAPOL transport

  /// The LLC/SNAP header demultiplexing EAPOL exchanges inside unprotected
  /// data frames: AA AA 03, zero organisation code, Ethertype 0x888e.
  public static let eapolSNAP: [UInt8] = [0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x88, 0x8e]

  /// Extract the EAPOL payload of a data frame body, or nil when the body
  /// is not exactly the EAPOL demultiplexing form. Anything else in a data
  /// frame before keys are installed is not the station's business: the
  /// network interface is not up, so no other traffic may exist.
  public static func eapolPayload(of body: [UInt8]) -> [UInt8]? {
    guard body.count > eapolSNAP.count, Array(body.prefix(eapolSNAP.count)) == eapolSNAP
    else { return nil }
    return Array(body.dropFirst(eapolSNAP.count))
  }

  /// Wrap an EAPOL payload into the data-frame body for transmission.
  public static func dataBody(eapol payload: [UInt8]) -> [UInt8] {
    eapolSNAP + payload
  }
}
