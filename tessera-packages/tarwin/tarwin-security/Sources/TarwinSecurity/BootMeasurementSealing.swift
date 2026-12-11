// Boot-measurement-bound sealed storage (Tarwin.md sections 9.4 and 25.7,
// decision SE-125). Section 25.7 names keys sealed to boot measurements as
// one of the kernel's key kinds, and SE-072 made the sealed-storage context
// equality check the binding mechanism, but left each service to assemble
// the measurement digest itself. One canonical derivation here keeps every
// consumer on the same byte spelling: a blob sealed against one boot state
// can never be opened in another, and no service can accidentally bind a
// differently ordered or differently encoded measurement set.

private let bootMeasurementSealingLabel: StaticString =
  "Tarwin boot measurement sealing 1"

private func staticLabelBytes(_ string: StaticString) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(
    start: string.utf8Start, count: string.utf8CodeUnitCount)
}

/// Write one measurement in the canonical transcript spelling: its four
/// words little-endian, lowest word first. This is the same byte spelling
/// the attestation transcript and the TPM PCR digest use, so the sealing
/// context of a boot state is a fact of that state's canonical evidence
/// rather than a second encoding a verifier would have to reimplement.
private func writeCanonicalWord(
  _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for byte in 0..<8 {
    output[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
  }
}

private func writeCanonicalMeasurement(
  _ measurement: Measurement256, into output: UnsafeMutableRawBufferPointer, at offset: Int
) {
  writeCanonicalWord(measurement.w0, into: output, at: offset)
  writeCanonicalWord(measurement.w1, into: output, at: offset + 8)
  writeCanonicalWord(measurement.w2, into: output, at: offset + 16)
  writeCanonicalWord(measurement.w3, into: output, at: offset + 24)
}

/// The exact byte count of the canonical boot-measurement sealing context.
public let bootMeasurementSealingContextBytes = 32

/// Derive the canonical sealing context of one measured boot state into
/// `output`, which is exactly 32 bytes.
///
/// The digest is SHA-256 over the domain label, then the five canonical
/// measurements in their canonical order — boot set, boot configuration,
/// early-process chain, system snapshot, soft-reboot boot set — each in the
/// transcript spelling. Two boot states that differ in any one measurement
/// derive unrelated contexts, so a blob sealed against either carries the
/// wrong stored context for the other and its proof fails before one
/// plaintext byte is written. The digest is public evidence, not key
/// material: it commits to measurements a verifier already reads in the
/// attestation transcript. False when `output` is not exactly 32 bytes; a
/// refusal writes nothing.
public func bootMeasurementSealingContext(
  _ measurements: BootMeasurements, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == bootMeasurementSealingContextBytes else { return false }
  var state = SHA256()
  state.update(staticLabelBytes(bootMeasurementSealingLabel))
  var spelling = InlineArray<160, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &spelling) { spelling in
    writeCanonicalMeasurement(measurements.bootSet, into: spelling, at: 0)
    writeCanonicalMeasurement(measurements.bootConfiguration, into: spelling, at: 32)
    writeCanonicalMeasurement(measurements.earlyProcesses, into: spelling, at: 64)
    writeCanonicalMeasurement(measurements.systemSnapshot, into: spelling, at: 96)
    writeCanonicalMeasurement(measurements.softRebootBootSet, into: spelling, at: 128)
    state.update(UnsafeRawBufferPointer(spelling))
  }
  state.finalize(into: output)
  return true
}

/// Seal `plaintext` into the canonical `TSD1` envelope with the context of
/// exactly the boot state `measurements` describes.
///
/// This is the production composition of section 25.7's keys sealed to boot
/// measurements: the caller never assembles a context byte string, so the
/// binding is the one canonical digest of the five measurements and nothing
/// else. `nonce` is 16 fresh random bytes drawn for this one blob from the
/// kernel's random source. The operation is exactly `sealStorage` over the
/// derived context: every refusal of that operation — an unusable key, a
/// wrong length, overlapping memory or keyring-backing aliasing — is a
/// refusal here and writes nothing.
public func sealStorageBoundToBootMeasurements(
  keyring: borrowing KernelKeyring, key: UInt64,
  measurements: BootMeasurements, plaintext: UnsafeRawBufferPointer,
  nonce: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  var context = InlineArray<32, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &context) { context in
    guard bootMeasurementSealingContext(measurements, into: context) else { return false }
    return sealStorage(
      keyring: keyring, key: key, context: UnsafeRawBufferPointer(context),
      plaintext: plaintext, nonce: nonce, into: output)
  }
}

/// Open a blob sealed by `sealStorageBoundToBootMeasurements` when the
/// running boot state is exactly `measurements`.
///
/// A boot state that differs in any measurement derives a different context
/// than the one stored in the blob, so the stored-context proof of
/// `unsealStorage` fails in constant time before one plaintext byte is
/// written; every other refusal of that operation is a refusal here and
/// writes nothing.
public func openStorageBoundToBootMeasurements(
  keyring: borrowing KernelKeyring, key: UInt64,
  measurements: BootMeasurements, sealed: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  var context = InlineArray<32, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &context) { context in
    guard bootMeasurementSealingContext(measurements, into: context) else { return false }
    return unsealStorage(
      keyring: keyring, key: key, context: UnsafeRawBufferPointer(context),
      sealed: sealed, into: output)
  }
}

/// Capability-checked measurement-bound sealing. The key handle must carry
/// `KernelKeyRights.seal` on a sealing key; after admission the measurement
/// context derivation, canonical envelope, nonce freshness requirement and
/// write-nothing failure behavior are exactly the raw-reference composition.
public func sealStorageBoundToBootMeasurements(
  keyring: borrowing KernelKeyring, key: KernelKeyObjectCapability,
  measurements: BootMeasurements, plaintext: UnsafeRawBufferPointer,
  nonce: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard kernelKeyUseAdmission(keyring: keyring, capability: key, use: .seal) == .admitted
  else { return false }
  return sealStorageBoundToBootMeasurements(
    keyring: keyring, key: key.reference, measurements: measurements,
    plaintext: plaintext, nonce: nonce, into: output)
}

/// Capability-checked measurement-bound opening. The key handle must carry
/// `KernelKeyRights.open` on a sealing key; after admission the exact boot
/// state's canonical context must match the stored context before the tag is
/// opened, and every refusal writes nothing.
public func openStorageBoundToBootMeasurements(
  keyring: borrowing KernelKeyring, key: KernelKeyObjectCapability,
  measurements: BootMeasurements, sealed: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard kernelKeyUseAdmission(keyring: keyring, capability: key, use: .open) == .admitted
  else { return false }
  return openStorageBoundToBootMeasurements(
    keyring: keyring, key: key.reference, measurements: measurements,
    sealed: sealed, into: output)
}
