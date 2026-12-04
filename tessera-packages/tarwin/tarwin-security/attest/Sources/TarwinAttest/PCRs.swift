import TarwinSecurity

/// The five PCRs Tarwin's measured boot uses (Tarwin.md section 6.4).
public enum AttestationPCR: UInt8, Equatable, Sendable {
  case bootSet = 8
  case bootConfiguration = 9
  case earlyProcesses = 10
  case systemSnapshot = 11
  case softRebootBootSet = 12

  var storageIndex: Int {
    switch self {
    case .bootSet: return 0
    case .bootConfiguration: return 1
    case .earlyProcesses: return 2
    case .systemSnapshot: return 3
    case .softRebootBootSet: return 4
    }
  }
}

/// A complete SHA-256 PCR 8-through-12 snapshot.
///
/// The value is fixed storage. It is evidence, not authority: authority comes
/// from validating it against the protected event log and, on a TPM platform,
/// with one complete read of the live registers.
public struct AttestationPCRState: Equatable, Sendable {
  private var storage: InlineArray<160, UInt8>

  public init() {
    storage = InlineArray<160, UInt8>(repeating: 0)
  }

  public init(
    bootSet: InlineArray<32, UInt8>,
    bootConfiguration: InlineArray<32, UInt8>,
    earlyProcesses: InlineArray<32, UInt8>,
    systemSnapshot: InlineArray<32, UInt8>,
    softRebootBootSet: InlineArray<32, UInt8>
  ) {
    self.init()
    replace(.bootSet, with: bootSet)
    replace(.bootConfiguration, with: bootConfiguration)
    replace(.earlyProcesses, with: earlyProcesses)
    replace(.systemSnapshot, with: systemSnapshot)
    replace(.softRebootBootSet, with: softRebootBootSet)
  }

  public static func == (left: AttestationPCRState, right: AttestationPCRState) -> Bool {
    for index in 0..<160 where left.storage[index] != right.storage[index] { return false }
    return true
  }

  public func digest(_ pcr: AttestationPCR) -> InlineArray<32, UInt8> {
    var result = InlineArray<32, UInt8>(repeating: 0)
    let base = pcr.storageIndex * 32
    for index in 0..<32 { result[index] = storage[base + index] }
    return result
  }

  mutating func replace(_ pcr: AttestationPCR, with digest: InlineArray<32, UInt8>) {
    let base = pcr.storageIndex * 32
    for index in 0..<32 { storage[base + index] = digest[index] }
  }

  /// PCR extend semantics for the SHA-256 bank:
  /// `SHA-256(previous PCR bytes || event digest bytes)`.
  mutating func extend(_ pcr: AttestationPCR, with event: InlineArray<32, UInt8>) {
    var input = InlineArray<64, UInt8>(repeating: 0)
    let old = digest(pcr)
    for index in 0..<32 {
      input[index] = old[index]
      input[32 + index] = event[index]
    }
    var next = InlineArray<32, UInt8>(repeating: 0)
    withUnsafeBytes(of: &input) { inputBytes in
      withUnsafeMutableBytes(of: &next) { outputBytes in
        sha256(inputBytes, into: outputBytes)
      }
    }
    replace(pcr, with: next)
  }

  /// The canonical five measurements of an attestation statement. PCR byte
  /// strings are represented as Measurement256 words least-significant byte
  /// first, the same byte spelling the canonical transcript uses.
  public var bootMeasurements: BootMeasurements {
    BootMeasurements(
      bootSet: measurement256(fromPCRDigest: digest(.bootSet)),
      bootConfiguration: measurement256(fromPCRDigest: digest(.bootConfiguration)),
      earlyProcesses: measurement256(fromPCRDigest: digest(.earlyProcesses)),
      systemSnapshot: measurement256(fromPCRDigest: digest(.systemSnapshot)),
      softRebootBootSet: measurement256(fromPCRDigest: digest(.softRebootBootSet)))
  }
}

public func measurement256(fromPCRDigest digest: InlineArray<32, UInt8>) -> Measurement256 {
  var words = InlineArray<4, UInt64>(repeating: 0)
  for word in 0..<4 {
    var value: UInt64 = 0
    for byte in 0..<8 {
      value |= UInt64(digest[word * 8 + byte]) << UInt64(byte * 8)
    }
    words[word] = value
  }
  return Measurement256(w0: words[0], w1: words[1], w2: words[2], w3: words[3])
}

public func pcrDigestBytes(of measurement: Measurement256) -> InlineArray<32, UInt8> {
  var result = InlineArray<32, UInt8>(repeating: 0)
  let words: InlineArray<4, UInt64> = [
    measurement.w0, measurement.w1, measurement.w2, measurement.w3,
  ]
  for word in 0..<4 {
    for byte in 0..<8 {
      result[word * 8 + byte] = UInt8(truncatingIfNeeded: words[word] >> UInt64(byte * 8))
    }
  }
  return result
}

public func pcrDigestIsZero(_ digest: InlineArray<32, UInt8>) -> Bool {
  var nonzero: UInt8 = 0
  for index in 0..<32 { nonzero |= digest[index] }
  return nonzero == 0
}

/// The one TPMS_PCR_SELECTION Tarwin attestation accepts: the SHA-256 bank,
/// two selection bytes, PCRs 8 through 12 and no others.
public func validTarwinPCRSelection(_ selection: UnsafeRawBufferPointer) -> Bool {
  selection.count == 5
    && selection[0] == 0x00 && selection[1] == 0x0b
    && selection[2] == 0x02
    && selection[3] == 0x00 && selection[4] == 0x1f
}

/// Validate a complete PCR 8-through-12 snapshot against independently
/// replayed measurements. Partial snapshots are not evidence: equality of one
/// register says nothing about the other four.
public func validAttestationPCRs(
  live: AttestationPCRState, replayed: AttestationPCRState
) -> Bool {
  live == replayed
}
