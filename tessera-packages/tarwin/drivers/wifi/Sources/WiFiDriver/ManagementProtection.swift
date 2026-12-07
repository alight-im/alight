/// Protected management frame validation for BIP-CMAC-128.
///
/// Broadcast and multicast robust management frames cannot be encrypted
/// with the pairwise key, so 802.11w protects them with a Management MIC
/// Information Element (MMIE) instead. The MMIE is authenticated but not
/// encrypted: its element header, key identifier and packet number are
/// part of the MIC input and only its final eight MIC bytes are zeroed
/// for the computation. This file implements that exact construction.
/// Unicast protected management frames are CCMP-protected by the radio
/// before they reach the MLME; they are deliberately outside this layer.
public enum WiFiManagementProtection {
  /// The trailing Management MIC Information Element of a BIP-CMAC-128
  /// frame. The packet number is the wire's 48-bit little-endian IPN as
  /// an integer, and the MIC is the truncated first eight bytes of
  /// AES-CMAC-128 output.
  public struct MMIE: Equatable {
    public let keyIdentifier: UInt16
    public let packetNumber: UInt64
    public let mic: [UInt8]
  }

  /// Parse the MMIE that must be the final element of a BIP-CMAC-128
  /// management frame. The complete frame header is intentionally not
  /// revalidated here; frame-shape validation belongs to `WiFiFrames`.
  public static func parseMMIE(frame: [UInt8]) -> MMIE? {
    // Element header(2), key identifier(2), IPN(6), MIC(8).
    let mmieLength = 18
    guard frame.count >= 24 + mmieLength else { return nil }
    let start = frame.count - mmieLength
    guard frame[start] == 76, frame[start + 1] == 16 else { return nil }
    var packetNumber: UInt64 = 0
    for i in 0..<6 { packetNumber |= UInt64(frame[start + 4 + i]) << (8 * i) }
    return MMIE(
      keyIdentifier: UInt16(frame[start + 2]) | UInt16(frame[start + 3]) << 8,
      packetNumber: packetNumber, mic: Array(frame[start + 10..<start + 18]))
  }

  /// The 20-byte BIP additional authenticated data: frame control with
  /// Retry, Power Management and More Data masked to zero, followed by
  /// addresses one, two and three exactly as transmitted. Duration,
  /// sequence control and the body are not part of AAD.
  public static func authenticatedData(frame: [UInt8]) -> [UInt8]? {
    guard frame.count >= 24 else { return nil }
    var control = UInt16(frame[0]) | UInt16(frame[1]) << 8
    control &= ~(1 << 11)  // Retry.
    control &= ~(1 << 12)  // Power management.
    control &= ~(1 << 13)  // More data.
    var aad = [UInt8(truncatingIfNeeded: control), UInt8(truncatingIfNeeded: control >> 8)]
    aad.append(contentsOf: frame[4..<22])
    return aad
  }

  /// Compute the BIP-CMAC-128 MIC input of a complete frame carrying an
  /// MMIE. The body through the end of the MMIE packet number is covered;
  /// the eight MIC bytes are replaced by zero bytes. This is the exact
  /// construction used for deauthentication, disassociation and robust
  /// action frames; beacons have additional timestamp masking and are not
  /// part of this driver's implemented robust frame set.
  public static func micInput(frame: [UInt8]) -> [UInt8]? {
    guard let aad = authenticatedData(frame: frame), frame.count >= 24 + 18 else { return nil }
    let body = Array(frame[24...])
    var input = aad
    input.append(contentsOf: body.dropLast(8))
    input.append(contentsOf: [UInt8](repeating: 0, count: 8))
    return input
  }

  /// Validate one group-addressed robust management frame against an
  /// integrity key and the greatest packet number already accepted.
  /// Returns the frame's packet number only when the MMIE shape and key
  /// identifier are exact, the packet number strictly advances replay
  /// evidence and the truncated AES-CMAC verifies. Every failure is nil
  /// by design: callers must not branch hostile input into different
  /// observable behavior beyond discarding it.
  public static func validate(
    frame: [UInt8], integrityKey: WiFiKeys.IntegrityKey, lastPacketNumber: UInt64
  ) -> UInt64? {
    guard integrityKey.key.count == 16, let mmie = parseMMIE(frame: frame),
      mmie.keyIdentifier == integrityKey.identifier,
      mmie.packetNumber > lastPacketNumber,
      let input = micInput(frame: frame),
      let cmac = WiFiCrypto.aesCMAC(key: integrityKey.key, input),
      Array(cmac.prefix(8)) == mmie.mic
    else { return nil }
    return mmie.packetNumber
  }

  /// True when a decoded frame is a group-addressed deauthentication or
  /// disassociation, the robust teardown forms BIP protects. Group
  /// addressing is the receiver address's multicast bit; the transmitter
  /// remains the BSSID the MLME checks separately.
  public static func isGroupAddressedRobustTeardown(_ frame: WiFiFrames.Frame) -> Bool {
    [.deauthentication, .disassociation].contains(frame.kind)
      && !frame.receiver.isEmpty && frame.receiver[0] & 1 != 0
  }

  /// Append a valid MMIE to a management frame. This exists for scripted
  /// access points in tests and for parity fixtures; a station driver
  /// never originates group-addressed robust teardown frames.
  public static func appendMMIE(
    frame: [UInt8], integrityKey: WiFiKeys.IntegrityKey, packetNumber: UInt64
  ) -> [UInt8]? {
    guard frame.count >= 24, packetNumber < (1 << 48) else { return nil }
    var mmie: [UInt8] = [76, 16]
    mmie.append(UInt8(truncatingIfNeeded: integrityKey.identifier))
    mmie.append(UInt8(truncatingIfNeeded: integrityKey.identifier >> 8))
    for i in 0..<6 { mmie.append(UInt8(truncatingIfNeeded: packetNumber >> (8 * i))) }
    mmie.append(contentsOf: [UInt8](repeating: 0, count: 8))
    let complete = frame + mmie
    guard let input = micInput(frame: complete),
      let cmac = WiFiCrypto.aesCMAC(key: integrityKey.key, input)
    else { return nil }
    var out = complete
    for i in 0..<8 { out[out.count - 8 + i] = cmac[i] }
    return out
  }
}
