/// The fixed memory shapes of the confidential-guest attestation contract
/// TVISA exposes to nested guests.
///
/// The report layout is deliberately the same 104-byte shape as the hosted
/// confidential-machine model: an eight-byte format tag, the guest's 32-byte
/// measurement, the guest-supplied 32-byte challenge and a 32-byte
/// authentication suffix produced by platform attestation hardware. Tarwin
/// does not invent the measurement or authentication itself. CCA, SEV-SNP,
/// TDX or the hosted hardware model supplies the authenticated report; the
/// nested engine only performs the guest-memory transfer exactly.
public enum TVISAAttestationFormat {
  public static let challengeByteCount = 32
  public static let measurementByteCount = 32
  public static let authenticationByteCount = 32
  public static let reportByteCount =
    8 + measurementByteCount + challengeByteCount + authenticationByteCount

  /// Offset of the challenge inside the report. The measurement occupies
  /// bytes 8...39 and the authentication suffix bytes 72...103.
  public static let challengeOffset = 8 + measurementByteCount
  public static let authenticationOffset = challengeOffset + challengeByteCount
}

/// Thirty-two challenge bytes read from private guest memory. The inline
/// representation keeps the attestation path allocation-free in the kernel
/// profile.
public struct TVISAAttestationChallenge: Sendable {
  public var bytes: InlineArray<32, UInt8>

  public init() {
    bytes = InlineArray(repeating: 0)
  }

  public subscript(index: Int) -> UInt8 {
    get { bytes[index] }
    set { bytes[index] = newValue }
  }
}

extension TVISAAttestationChallenge: Equatable {
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<TVISAAttestationFormat.challengeByteCount
      where left.bytes[index] != right.bytes[index]
    { return false }
    return true
  }
}

/// A complete platform-authenticated attestation report. The platform port
/// normally constructs this value from hardware evidence; tests can use the
/// exact component initializer to compose the same wire shape.
public struct TVISAAttestationReport: Sendable {
  public var bytes: InlineArray<104, UInt8>

  public init() {
    bytes = InlineArray(repeating: 0)
  }

  /// Compose the canonical wire layout from the measurement, challenge and
  /// platform authentication suffix. The magic identifies the versioned
  /// report shape; it is not authentication.
  public init(
    measurement: InlineArray<32, UInt8>,
    challenge: TVISAAttestationChallenge,
    authentication: InlineArray<32, UInt8>
  ) {
    self.init()
    // "TWHCGRPT", written explicitly so the kernel profile never allocates
    // a string or array merely to compose a fixed-format report.
    bytes[0] = 84
    bytes[1] = 87
    bytes[2] = 72
    bytes[3] = 67
    bytes[4] = 71
    bytes[5] = 82
    bytes[6] = 80
    bytes[7] = 84
    for index in 0..<32 {
      bytes[8 + index] = measurement[index]
      bytes[TVISAAttestationFormat.challengeOffset + index] = challenge.bytes[index]
      bytes[TVISAAttestationFormat.authenticationOffset + index] = authentication[index]
    }
  }

  public subscript(index: Int) -> UInt8 {
    get { bytes[index] }
    set { bytes[index] = newValue }
  }
}

extension TVISAAttestationReport: Equatable {
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<TVISAAttestationFormat.reportByteCount
      where left.bytes[index] != right.bytes[index]
    { return false }
    return true
  }
}
