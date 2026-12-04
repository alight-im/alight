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
/// The value is fixed storage: twenty 64-bit words, four per register, each
/// packing its register's byte string least-significant byte first. That is
/// the byte spelling the canonical attestation transcript already uses, so a
/// whole-snapshot comparison is twenty word comparisons rather than 160 byte
/// operations, and the canonical measurements are a direct word copy. The
/// state is evidence, not authority: authority comes from validating it
/// against the protected event log and, on a TPM platform, with one complete
/// read of the live registers.
public struct AttestationPCRState: Equatable, Sendable {
  private var storage: InlineArray<20, UInt64>

  public init() {
    storage = InlineArray<20, UInt64>(repeating: 0)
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
    var difference: UInt64 = 0
    for index in 0..<20 { difference |= left.storage[index] ^ right.storage[index] }
    return difference == 0
  }

  public func digest(_ pcr: AttestationPCR) -> InlineArray<32, UInt8> {
    var result = InlineArray<32, UInt8>(repeating: 0)
    let base = pcr.storageIndex * 4
    for index in 0..<32 {
      result[index] = UInt8(
        truncatingIfNeeded: storage[base + index / 8] >> UInt64((index % 8) * 8))
    }
    return result
  }

  mutating func replace(_ pcr: AttestationPCR, with digest: InlineArray<32, UInt8>) {
    let base = pcr.storageIndex * 4
    for word in 0..<4 {
      var value: UInt64 = 0
      for byte in 0..<8 {
        value |= UInt64(digest[word * 8 + byte]) << UInt64(byte * 8)
      }
      storage[base + word] = value
    }
  }

  /// One register's canonical measurement: the four words of its byte
  /// string, least-significant byte first, exactly as the register is stored.
  func measurement(_ pcr: AttestationPCR) -> Measurement256 {
    let base = pcr.storageIndex * 4
    return Measurement256(
      w0: storage[base], w1: storage[base + 1],
      w2: storage[base + 2], w3: storage[base + 3])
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
  /// first, the same byte spelling the canonical transcript uses, which is
  /// exactly how the registers are stored.
  public var bootMeasurements: BootMeasurements {
    BootMeasurements(
      bootSet: measurement(.bootSet),
      bootConfiguration: measurement(.bootConfiguration),
      earlyProcesses: measurement(.earlyProcesses),
      systemSnapshot: measurement(.systemSnapshot),
      softRebootBootSet: measurement(.softRebootBootSet))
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
/// PCRs 8 through 12 and no others.
///
/// The input is the selection's exact wire representation: big-endian hash
/// algorithm, `sizeofSelect`, then that many selection bytes. PCR 12 needs
/// only two selection bytes, but TPMs may represent the same selection with
/// zero padding bytes. Padding is representation, not policy; every padding
/// bit must be clear and the byte string must end exactly at `sizeofSelect`.
public func validTarwinPCRSelection(_ selection: UnsafeRawBufferPointer) -> Bool {
  guard selection.count >= 5,
    selection[0] == 0x00 && selection[1] == 0x0b
  else { return false }
  let selectionBytes = Int(selection[2])
  guard selectionBytes >= 2, selection.count == 3 + selectionBytes,
    selection[3] == 0x00 && selection[4] == 0x1f
  else { return false }
  for index in 2..<selectionBytes where selection[3 + index] != 0 {
    return false
  }
  return true
}

/// Validate a complete PCR 8-through-12 snapshot against independently
/// replayed measurements. Partial snapshots are not evidence: equality of one
/// register says nothing about the other four.
public func validAttestationPCRs(
  live: AttestationPCRState, replayed: AttestationPCRState
) -> Bool {
  live == replayed
}
