import KCore
import TarwinBoot
import TarwinSecurity

// DICE measured-boot backend composition (Tarwin.md section 6.4 rules 2 and
// 3). A TPM platform can read back the register a transition extended; a DICE
// secure element instead exposes the public measurement chain and derivation
// count. These adapters prove the chain state before one derivation, derive
// the canonical kernel-measurement input, append the same TCG event and prove
// that the chain advanced by exactly that input before the attestation state
// is allowed to commit.

/// Byte count of the one secure-element derivation input a kernel PCR 10-12
/// measurement uses: the fixed domain, one register number and the event digest.
public let diceKernelMeasurementInputBytes = 65

/// Write the canonical DICE derivation input of one kernel measurement.
///
/// The input is `Tarwin DICE kernel measurement 1`, the register number and
/// the 32-byte event digest. It is deliberately not the digest alone: a
/// kernel runtime measurement can never collide with tarboot's composite boot
/// derivation, a developer-mode statement or a measurement of another PCR,
/// even when two event digests are equal. False writes nothing.
public func diceKernelMeasurementInput(
  pcr: AttestationPCR,
  eventDigest: borrowing InlineArray<32, UInt8>,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  let domain: StaticString = "Tarwin DICE kernel measurement 1"
  let digestCopy = copy eventDigest
  guard domain.utf8CodeUnitCount == 32, (10...12).contains(pcr.rawValue),
    output.count == diceKernelMeasurementInputBytes
  else { return false }
  for index in 0..<32 { output[index] = domain.utf8Start[index] }
  output[32] = pcr.rawValue
  for index in 0..<32 { output[33 + index] = digestCopy[index] }
  return true
}

/// Extend the public DICE measurement chain by one input, or nil when the
/// input is outside the secure element's derivation bounds. The chain rule is
/// `SHA-256(previous chain || SHA-256(input))`; it is public evidence rather
/// than the secret compound device identifier.
public func diceExtendedMeasurementChain(
  before: borrowing InlineArray<32, UInt8>, input: UnsafeRawBufferPointer
) -> InlineArray<32, UInt8>? {
  guard input.count >= 1, input.count <= diceSecureElementMaximumDerivationBytes
  else { return nil }
  var inputDigest = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &inputDigest) { digest in
    sha256(input, into: digest)
  }
  var beforeCopy = copy before
  var output = InlineArray<32, UInt8>(repeating: 0)
  var chain = SHA256()
  withUnsafeBytes(of: &beforeCopy) { chain.update($0) }
  withUnsafeBytes(of: &inputDigest) { chain.update($0) }
  withUnsafeMutableBytes(of: &output) { chain.finalize(into: $0) }
  return output
}

/// The fixed interface-version-1 derivation bound. `SecureElementMailbox`
/// exposes the same value per register type; keeping it here lets the chain
/// helper remain a value operation independent of any one mailbox instance.
private let diceSecureElementMaximumDerivationBytes = 128

private struct DicePCRDigestByteSource: ByteSource {
  let digest: InlineArray<32, UInt8>

  func byteCount() -> UInt64 { 32 }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < 32)
    return digest[Int(offset)]
  }
}

private struct DiceStaticEventByteSource: ByteSource {
  let event: StaticString

  func byteCount() -> UInt64 { UInt64(event.utf8CodeUnitCount) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(event.utf8CodeUnitCount))
    return event.utf8Start[Int(offset)]
  }
}

private func stateIsExactlyAdvanced(
  _ state: SecureElementState,
  from before: SecureElementState,
  to expectedChain: InlineArray<32, UInt8>
) -> Bool {
  guard !state.derivationLocked, before.derivations != .max,
    state.derivations == before.derivations + 1
  else { return false }
  return sameDigest(state.chain, expectedChain)
}

/// Commit one attestation-state transition through a DICE secure element and
/// its protected TCG event log.
///
/// The operation first reads the element's public state and refuses before
/// deriving when derivation is locked or the count cannot advance exactly once.
/// It then derives the canonical input of the transition, records the same PCR
/// and digest in the TCG log and reads the state again. Success requires the
/// derivation count to have advanced by one and the public chain to equal the
/// independently recomputed extension. False after a possibly accepted derive
/// means the caller cannot prove measurement/software correspondence, so the
/// attestation state must enter `measurementFailed` rather than retry.
public func commitPCRTransitionToSecureElement<R: SecureElementRegisters, LogStorage: ByteBuffer>(
  _ transition: PCRTransition,
  event: StaticString,
  secureElement: inout SecureElementMailbox<R>,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard (10...12).contains(transition.pcr.rawValue), !measurementLog.stopped
  else { return false }

  var input = InlineArray<65, UInt8>(repeating: 0)
  let inputWritten = withUnsafeMutableBytes(of: &input) { bytes in
    diceKernelMeasurementInput(
      pcr: transition.pcr, eventDigest: transition.eventDigest, into: bytes)
  }
  guard inputWritten,
    let before = secureElement.state(), !before.derivationLocked, before.derivations != .max,
    let expectedChain = withUnsafeBytes(of: &input, {
      diceExtendedMeasurementChain(before: before.chain, input: $0)
    })
  else { return false }

  guard withUnsafeBytes(of: &input, { secureElement.derive($0) }) else {
    // The mailbox contract does not distinguish a refused command from a
    // derivation whose answer was lost. Treat the log as unable to represent
    // measurement state from here on.
    measurementLog.stop()
    return false
  }

  let recorded = recordMeasurement(
    state: &measurementLog,
    log: &eventLog,
    pcr: UInt32(transition.pcr.rawValue),
    digest: DicePCRDigestByteSource(digest: transition.eventDigest),
    event: DiceStaticEventByteSource(event: event))
  guard recorded,
    let after = secureElement.state(),
    stateIsExactlyAdvanced(after, from: before, to: expectedChain)
  else { return false }
  return true
}

/// Commit a PCR 10 early-process measurement through a DICE secure element.
public func commitEarlyProcessTransitionToSecureElement<
  R: SecureElementRegisters, LogStorage: ByteBuffer
>(
  _ transition: PCRTransition,
  processEvent event: StaticString,
  secureElement: inout SecureElementMailbox<R>,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard transition.pcr == .earlyProcesses else { return false }
  return commitPCRTransitionToSecureElement(
    transition, event: event, secureElement: &secureElement,
    measurementLog: &measurementLog, eventLog: &eventLog)
}

/// Commit the PCR 11 measurement of a system-image snapshot root through a
/// DICE secure element.
public func commitSystemSnapshotTransitionToSecureElement<
  R: SecureElementRegisters, LogStorage: ByteBuffer
>(
  _ transition: PCRTransition,
  secureElement: inout SecureElementMailbox<R>,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard transition.pcr == .systemSnapshot else { return false }
  return commitPCRTransitionToSecureElement(
    transition, event: "Tarwin system snapshot", secureElement: &secureElement,
    measurementLog: &measurementLog, eventLog: &eventLog)
}

/// Commit the PCR 12 measurement of the boot set selected for a soft reboot
/// through a DICE secure element.
public func commitSoftRebootTransitionToSecureElement<
  R: SecureElementRegisters, LogStorage: ByteBuffer
>(
  _ transition: PCRTransition,
  secureElement: inout SecureElementMailbox<R>,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard transition.pcr == .softRebootBootSet else { return false }
  return commitPCRTransitionToSecureElement(
    transition, event: "Tarwin soft reboot boot set", secureElement: &secureElement,
    measurementLog: &measurementLog, eventLog: &eventLog)
}
