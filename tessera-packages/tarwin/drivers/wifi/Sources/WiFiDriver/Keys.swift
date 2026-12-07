/// WPA2 (RSN) key hierarchy and EAPOL-Key frame processing for the
/// four-way handshake.
///
/// The handshake is the station's proof that both sides hold the pairwise
/// master key. Every rule here is a security rule: the replay counter is
/// strictly monotonic evidence, the MIC is computed over the byte-exact
/// EAPOL frame with its MIC field zeroed, key data is accepted only inside
/// its AES key wrap, and no key is installed before the message that
/// proves it. A failure at any step is definitive handshake failure, not
/// a retry with relaxed checks.
public enum WiFiKeys {
  /// The pairwise transient key split for CCMP: key confirmation key,
  /// key encryption key and temporal key.
  public struct PairwiseKeys: Equatable {
    public let kck: [UInt8]
    public let kek: [UInt8]
    public let temporal: [UInt8]
  }

  /// Derive the 512-bit pairwise transient key and split it for CCMP.
  /// The expansion input concatenates the numerically smaller and larger
  /// of the two addresses and of the two nonces, exactly as the
  /// specification orders them; either side computing the same input is
  /// the point of the construction.
  public static func derivePairwise(
    pmk: [UInt8], authenticator: [UInt8], supplicant: [UInt8],
    anonce: [UInt8], snonce: [UInt8]
  ) -> PairwiseKeys? {
    guard pmk.count == 32, authenticator.count == 6, supplicant.count == 6,
      anonce.count == 32, snonce.count == 32
    else { return nil }
    func smaller(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { lexicographicallyLess(a, b) ? a : b }
    func larger(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { lexicographicallyLess(a, b) ? b : a }
    var data = smaller(authenticator, supplicant)
    data.append(contentsOf: larger(authenticator, supplicant))
    data.append(contentsOf: smaller(anonce, snonce))
    data.append(contentsOf: larger(anonce, snonce))
    guard
      let ptk = WiFiCrypto.prf(
        key: pmk, label: Array("Pairwise key expansion".utf8), data: data, bits: 512)
    else { return nil }
    return PairwiseKeys(
      kck: Array(ptk[0..<16]), kek: Array(ptk[16..<32]), temporal: Array(ptk[32..<48]))
  }

  private static func lexicographicallyLess(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    for i in 0..<min(a.count, b.count) {
      if a[i] != b[i] { return a[i] < b[i] }
    }
    return a.count < b.count
  }

  // MARK: - EAPOL-Key frames

  /// One parsed EAPOL-Key frame of the RSN descriptor form. Numeric fields
  /// are big-endian exactly as transmitted.
  public struct KeyFrame: Equatable {
    /// Key descriptor version bits 0...2 of the key information field.
    public let descriptorVersion: UInt16
    /// True for the pairwise key type, false for group.
    public let pairwise: Bool
    public let install: Bool
    public let acknowledge: Bool
    public let micPresent: Bool
    public let secure: Bool
    public let encryptedKeyData: Bool
    public let keyLength: UInt16
    public let replayCounter: UInt64
    public let nonce: [UInt8]
    public let mic: [UInt8]
    public let keyData: [UInt8]
    /// The complete EAPOL frame bytes with the MIC field zeroed, the exact
    /// input MIC verification covers.
    public let micInput: [UInt8]
  }

  /// Parse and structurally validate one EAPOL-Key frame carried as the
  /// EAPOL payload of a data frame. Requirements beyond the raw layout:
  /// EAPOL type 3, RSN descriptor type 2, descriptor version 2 (AES-128
  /// CMAC), a zero key index in the roles the station implements, no error
  /// or request bits, reserved key-information bits clear, and the EAPOL
  /// length covering exactly the key frame bytes. Key data is still
  /// encrypted at this layer; MIC verification is a separate step because
  /// it needs the derived KCK.
  public static func parseKeyFrame(_ eapol: [UInt8]) -> KeyFrame? {
    guard eapol.count >= 4 + 95 else { return nil }
    let eapolLength = Int(eapol[2]) << 8 | Int(eapol[3])
    // The EAPOL header is version, type and length; type 3 is the key
    // packet. The declared length must cover exactly the bytes present
    // after the header: padding hides nothing from a MIC computed over
    // the exact frame.
    guard eapol[1] == 3, eapolLength == eapol.count - 4 else { return nil }
    let body = Array(eapol[4...])
    guard body[0] == 2 else { return nil }  // RSN key descriptor.
    let info = UInt16(body[1]) << 8 | UInt16(body[2])
    let descriptorVersion = info & 7
    let keyIndex = (info >> 4) & 3
    let error = info & (1 << 10) != 0
    let request = info & (1 << 11) != 0
    // Bits 13...15 are the SMK-message flag and reserved bits of the
    // descriptor the station implements; reserved set bits are malformed.
    guard descriptorVersion == 2, keyIndex == 0, !error, !request, info & 0xe000 == 0
    else { return nil }
    let keyDataLength = Int(body[93]) << 8 | Int(body[94])
    guard body.count == 95 + keyDataLength else { return nil }
    var replay: UInt64 = 0
    for i in 0..<8 { replay |= UInt64(body[5 + i]) << (8 * (7 - i)) }
    var micInput = eapol
    for i in 0..<16 { micInput[4 + 77 + i] = 0 }
    return KeyFrame(
      descriptorVersion: descriptorVersion,
      pairwise: info & (1 << 3) != 0,
      install: info & (1 << 6) != 0,
      acknowledge: info & (1 << 7) != 0,
      micPresent: info & (1 << 8) != 0,
      secure: info & (1 << 9) != 0,
      encryptedKeyData: info & (1 << 12) != 0,
      keyLength: UInt16(body[3]) << 8 | UInt16(body[4]),
      replayCounter: replay,
      nonce: Array(body[13..<45]),
      mic: Array(body[77..<93]),
      keyData: Array(body[95...]),
      micInput: micInput)
  }

  /// Verify the AES-CMAC MIC of a parsed key frame under the key
  /// confirmation key. Only the first sixteen bytes of CMAC output are the
  /// MIC; a frame without its MIC bit never verifies, so the check is a
  /// single total function.
  public static func verifyMIC(_ frame: KeyFrame, kck: [UInt8]) -> Bool {
    guard frame.micPresent, let cmac = WiFiCrypto.aesCMAC(key: kck, frame.micInput) else {
      return false
    }
    return Array(cmac.prefix(16)) == frame.mic
  }

  /// Compose an EAPOL-Key frame of the supplicant's roles (messages 2 and
  /// 4). The frame is built with its MIC field zeroed, the MIC computed
  /// over those exact bytes and written back: there is no path emitting a
  /// frame whose MIC does not cover the bytes sent. Key data is the
  /// caller's already-wrapped or plaintext form; message 2 carries the
  /// station's RSN element unencrypted, exactly as the handshake requires.
  public static func composeKeyFrame(
    pairwise: Bool, install: Bool, acknowledge: Bool, micKCK: [UInt8]?, secure: Bool,
    encryptedKeyData: Bool, keyLength: UInt16, replayCounter: UInt64, nonce: [UInt8],
    keyData: [UInt8]
  ) -> [UInt8]? {
    guard nonce.count == 32, keyData.count < 65536 else { return nil }
    var info: UInt16 = 2  // Descriptor version 2: AES-128-CMAC.
    if pairwise { info |= 1 << 3 }
    if install { info |= 1 << 6 }
    if acknowledge { info |= 1 << 7 }
    if micKCK != nil { info |= 1 << 8 }
    if secure { info |= 1 << 9 }
    if encryptedKeyData { info |= 1 << 12 }
    var body: [UInt8] = [2]
    body.append(UInt8(truncatingIfNeeded: info >> 8))
    body.append(UInt8(truncatingIfNeeded: info))
    body.append(UInt8(truncatingIfNeeded: keyLength >> 8))
    body.append(UInt8(truncatingIfNeeded: keyLength))
    for i in 0..<8 { body.append(UInt8(truncatingIfNeeded: replayCounter >> (8 * (7 - i)))) }
    body.append(contentsOf: nonce)
    body.append(contentsOf: [UInt8](repeating: 0, count: 16))  // Key IV, unused in RSN.
    body.append(contentsOf: [UInt8](repeating: 0, count: 8))  // Key RSC.
    body.append(contentsOf: [UInt8](repeating: 0, count: 8))  // Key ID.
    body.append(contentsOf: [UInt8](repeating: 0, count: 16))  // MIC, zeroed.
    body.append(UInt8(truncatingIfNeeded: keyData.count >> 8))
    body.append(UInt8(truncatingIfNeeded: keyData.count))
    body.append(contentsOf: keyData)
    var eapol: [UInt8] = [1, 3]
    eapol.append(UInt8(truncatingIfNeeded: body.count >> 8))
    eapol.append(UInt8(truncatingIfNeeded: body.count))
    eapol.append(contentsOf: body)
    if let kck = micKCK {
      guard let cmac = WiFiCrypto.aesCMAC(key: kck, eapol) else { return nil }
      for i in 0..<16 { eapol[4 + 77 + i] = cmac[i] }
    }
    return eapol
  }

  /// One management integrity key and its initial packet number. The
  /// packet number is the wire-format 48-bit little-endian IPN of the
  /// IGTK KDE represented as an integer; replay validation admits only
  /// strictly greater packet numbers.
  public struct IntegrityKey: Equatable {
    public let key: [UInt8]
    public let identifier: UInt16
    public let initialPacketNumber: UInt64

    public init(key: [UInt8], identifier: UInt16, initialPacketNumber: UInt64) {
      self.key = key
      self.identifier = identifier
      self.initialPacketNumber = initialPacketNumber
    }
  }

  /// The group-addressed key material of a validated key-data plaintext:
  /// always the GTK, and the IGTK when management frame protection is
  /// negotiated. Unknown key-data elements are skipped exactly as the
  /// element grammar permits; duplicate or malformed implemented elements
  /// fail the whole plaintext.
  public struct UnwrappedGroupKeys: Equatable {
    public let key: [UInt8]
    public let identifier: UInt8
    public let integrity: IntegrityKey?
  }

  /// Extract group key material from message 3's encrypted key data.
  /// The plaintext must be the key data element list. The GTK KDE has
  /// vendor type 00-0f-ac:1; the IGTK KDE has 00-0f-ac:9 and carries its
  /// little-endian key identifier and initial packet number before the
  /// key. BIP-CMAC-128 uses exactly a 128-bit IGTK in key identifier slot
  /// 4 or 5.
  public static func unwrapGroupKeys(kek: [UInt8], encryptedKeyData: [UInt8])
    -> UnwrappedGroupKeys?
  {
    guard let plaintext = WiFiCrypto.aesKeyUnwrap(kek: kek, wrapped: encryptedKeyData)
    else { return nil }
    var gtk: (key: [UInt8], identifier: UInt8)?
    var igtk: IntegrityKey?
    var position = 0
    while position + 2 <= plaintext.count {
      let id = plaintext[position]
      let length = Int(plaintext[position + 1])
      guard position + 2 + length <= plaintext.count else { return nil }
      let body = Array(plaintext[position + 2..<position + 2 + length])
      if id == 0xdd, body.count >= 4, body[0] == 0x00, body[1] == 0x0f, body[2] == 0xac {
        switch body[3] {
        case 1:
          // GTK KDE layout: vendor OUI 00-0f-ac, data type 1, then key
          // identifier bits in the low bits of byte 4 with byte 5
          // reserved, then the key.
          guard gtk == nil, body.count == 6 + 16 || body.count == 6 + 32 else { return nil }
          gtk = (Array(body[6...]), body[4] & 3)
        case 9:
          // IGTK KDE layout after the vendor type: little-endian key
          // identifier (2), little-endian initial packet number (6), then
          // the 128-bit BIP-CMAC key.
          guard igtk == nil, body.count == 4 + 2 + 6 + 16 else { return nil }
          let identifier = UInt16(body[4]) | UInt16(body[5]) << 8
          guard identifier == 4 || identifier == 5 else { return nil }
          var packetNumber: UInt64 = 0
          for i in 0..<6 { packetNumber |= UInt64(body[6 + i]) << (8 * i) }
          igtk = IntegrityKey(
            key: Array(body[12..<28]), identifier: identifier,
            initialPacketNumber: packetNumber)
        default:
          break
        }
      }
      position += 2 + length
    }
    guard let group = gtk else { return nil }
    return UnwrappedGroupKeys(key: group.key, identifier: group.identifier, integrity: igtk)
  }

  /// Extract only the group temporal key from encrypted key data. This
  /// compatibility surface is used by tests and compositions that do not
  /// negotiate management frame protection; the MLME calls
  /// `unwrapGroupKeys` so the IGTK is never silently dropped.
  public static func unwrapGroupKey(kek: [UInt8], encryptedKeyData: [UInt8]) -> (
    key: [UInt8], identifier: UInt8
  )? {
    guard let keys = unwrapGroupKeys(kek: kek, encryptedKeyData: encryptedKeyData) else {
      return nil
    }
    return (keys.key, keys.identifier)
  }

  /// Compose the GTK KDE an authenticator wraps into message 3. Exposed
  /// for the scripted access point of the tests; the driver itself never
  /// emits group keys.
  public static func composeGTKKDE(key: [UInt8], identifier: UInt8) -> [UInt8]? {
    guard [16, 32].contains(key.count), identifier < 4 else { return nil }
    var body: [UInt8] = [0x00, 0x0f, 0xac, 1, identifier, 0]
    body.append(contentsOf: key)
    return [0xdd, UInt8(body.count)] + body
  }

  /// Compose the IGTK KDE an authenticator wraps beside the GTK when
  /// management frame protection is negotiated. Test access points use
  /// this to prove byte-exact wire shape; stations only consume it.
  public static func composeIGTKKDE(key: [UInt8], identifier: UInt16, packetNumber: UInt64)
    -> [UInt8]?
  {
    guard key.count == 16, identifier == 4 || identifier == 5,
      packetNumber < (1 << 48)
    else { return nil }
    var body: [UInt8] = [
      0x00, 0x0f, 0xac, 9, UInt8(truncatingIfNeeded: identifier),
      UInt8(truncatingIfNeeded: identifier >> 8),
    ]
    for i in 0..<6 { body.append(UInt8(truncatingIfNeeded: packetNumber >> (8 * i))) }
    body.append(contentsOf: key)
    return [0xdd, UInt8(body.count)] + body
  }
}
