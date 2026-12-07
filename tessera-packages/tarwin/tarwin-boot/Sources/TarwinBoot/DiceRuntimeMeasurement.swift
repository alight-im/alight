import KCore

/// Byte count of the canonical secure-element derivation input of one kernel
/// runtime measurement: the fixed domain, one PCR number and the event digest.
public let tarwinDiceKernelMeasurementInputBytes = 65

/// Byte-source view of one fixed SHA-256 digest. Measurement events and DICE
/// inputs use the digest as evidence bytes without copying it into temporary
/// heap storage.
struct BootMeasurementDigestBytes: ByteSource {
  let digest: InlineArray<32, UInt8>

  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { 32 }

  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < 32)
    return digest[Int(offset)]
  }
}

/// Write the canonical DICE derivation input of one kernel runtime
/// measurement.
///
/// The input is exactly the 32-byte domain string
/// `Tarwin DICE kernel measurement 1`, the one-byte PCR number and the
/// 32-byte TCG event digest. Only PCRs 10 through 12 are kernel runtime
/// measurements. Domain separation keeps the same event digest from
/// colliding with tarboot's boot composite, a developer-mode statement or a
/// measurement of another register. False writes nothing.
@available(macOS 26, *)
public func tarwinDiceKernelMeasurementInput(
  pcr: UInt8,
  eventDigest: borrowing InlineArray<32, UInt8>,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  let domain: StaticString = "Tarwin DICE kernel measurement 1"
  let digestCopy = copy eventDigest
  guard domain.utf8CodeUnitCount == 32, (10...12).contains(pcr),
    output.count == tarwinDiceKernelMeasurementInputBytes, output.baseAddress != nil
  else { return false }
  for index in 0..<32 { output[index] = domain.utf8Start[index] }
  output[32] = pcr
  for index in 0..<32 { output[33 + index] = digestCopy[index] }
  return true
}

/// Extend the public DICE measurement chain by one input, or nil when the
/// input is outside the secure element's derivation bounds.
///
/// The public chain rule is `SHA-256(previous chain || SHA-256(input))`. It
/// is verifier evidence rather than the secret compound device identifier:
/// after a successful derivation the secure element's public state must have
/// advanced exactly once to this value.
@available(macOS 26, *)
public func tarwinDiceExtendedMeasurementChain(
  before: borrowing InlineArray<32, UInt8>, input: UnsafeRawBufferPointer
) -> InlineArray<32, UInt8>? {
  guard input.count >= 1,
    input.count <= SecureElementMailbox<NeverSecureElementRegisters>.maximumDerivationBytes,
    validMeasurementInput(input)
  else { return nil }
  let inputDigest = firmwareSHA256(input)
  let beforeCopy = copy before
  var combined = InlineArray<64, UInt8>(repeating: 0)
  for index in 0..<32 {
    combined[index] = beforeCopy[index]
    combined[32 + index] = inputDigest[index]
  }
  return withUnsafeBytes(of: &combined) { firmwareSHA256($0) }
}

/// Register type used only to name the protocol-independent secure-element
/// interface bound in a generic context. It is never instantiated.
private enum NeverSecureElementRegisters: SecureElementRegisters {
  mutating func load(_ offset: UInt32) -> UInt32 { 0 }
  mutating func store(_ offset: UInt32, _ value: UInt32) {}
  mutating func pause() {}
}
