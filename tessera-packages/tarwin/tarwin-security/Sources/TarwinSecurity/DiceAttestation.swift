// DICE attestation evidence (Tarwin.md sections 6.4 and 25.6): "a TPM quote
// or DICE certificate chain over the boot measurements". On a DICE platform
// each boot layer holds a compound device identifier (CDI) derived from the
// measurements of the layer it runs. This file turns that secret into
// evidence a verifier can check with public keys only:
//
//   - a layer's signing key is derived from its CDI and never leaves the
//     kernel; only signatures and public keys do (section 25.7);
//   - before handing control on, a layer certifies the next layer's public
//     key together with the measurements it took of that layer;
//   - the running layer signs the attestation transcript with its key.
//
// A verifier that trusts the device identity key walks the certificates to
// the quoting key. Every certificate names the measurements it covers, so
// the chain is valid only for exactly the five section 6.4 measurements in
// the statement, in their canonical order.
//
// Evidence layout (all sizes fixed, no allocation to produce or verify):
//
//   "TDC1"  layer count (1...5)
//   per layer: subject public key (32)  measurements covered (1)  signature (64)
//   quote signature (64)
//
// A layer certificate signs: "Tarwin DICE layer 1" NUL, layer index, index of
// the first measurement covered, count covered, those measurements (32 bytes
// each, as in the attestation transcript), subject public key. The quote
// signs "Tarwin DICE quote 1" NUL followed by SHA-256 of the transcript.

public let diceLayerCertificateBytes = 97
public let diceMaximumLayers = 5

/// Whether one evidence input remains disjoint from the whole output the
/// operation may write. Secret inputs are checked even when the present
/// construction reads them before the first output byte: the operation's
/// contract is independent of that pass order.
private func diceInputDisjoint(
  _ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  memoryRegionsDisjoint(
    input.baseAddress, input.count,
    UnsafeRawPointer(output.baseAddress), output.count)
}

/// Bytes of evidence holding `layers` certificates, or nil when the count is
/// not one a chain can have.
public func diceEvidenceByteCount(layers: Int) -> Int? {
  guard layers >= 1, layers <= diceMaximumLayers else { return nil }
  return 5 + layers * diceLayerCertificateBytes + 64
}

private func storeMeasurement(
  _ measurement: Measurement256, into output: inout InlineArray<256, UInt8>, at position: inout Int
) {
  let words: InlineArray<4, UInt64> = [measurement.w0, measurement.w1, measurement.w2, measurement.w3]
  for word in 0..<4 {
    for byte in 0..<8 {
      output[position] = UInt8(truncatingIfNeeded: words[word] >> UInt64(byte * 8))
      position += 1
    }
  }
}

private func measurement(_ all: BootMeasurements, _ index: Int) -> Measurement256 {
  switch index {
  case 0: return all.bootSet
  case 1: return all.bootConfiguration
  case 2: return all.earlyProcesses
  case 3: return all.systemSnapshot
  default: return all.softRebootBootSet
  }
}

private func storeDomain(
  _ domain: StaticString, into output: inout InlineArray<256, UInt8>, at position: inout Int
) {
  for index in 0..<domain.utf8CodeUnitCount {
    output[position] = domain.utf8Start[index]
    position += 1
  }
  output[position] = 0
  position += 1
}

/// The exact bytes a layer certificate signs. Returns their count.
private func layerMessage(
  layer: Int, first: Int, count: Int, measurements: BootMeasurements,
  subjectKey: UnsafeRawBufferPointer, into output: inout InlineArray<256, UInt8>
) -> Int {
  var position = 0
  storeDomain("Tarwin DICE layer 1", into: &output, at: &position)
  output[position] = UInt8(truncatingIfNeeded: layer)
  output[position + 1] = UInt8(truncatingIfNeeded: first)
  output[position + 2] = UInt8(truncatingIfNeeded: count)
  position += 3
  for index in first..<(first + count) {
    storeMeasurement(measurement(measurements, index), into: &output, at: &position)
  }
  for index in 0..<32 {
    output[position] = subjectKey[index]
    position += 1
  }
  return position
}

/// The exact bytes the quote signs. Returns their count.
private func quoteMessage(
  transcript: UnsafeRawBufferPointer, into output: inout InlineArray<256, UInt8>
) -> Int {
  var position = 0
  storeDomain("Tarwin DICE quote 1", into: &output, at: &position)
  var digest = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &digest) { sha256(transcript, into: $0) }
  for index in 0..<32 {
    output[position] = digest[index]
    position += 1
  }
  return position
}

/// HMAC-SHA256(key: cdi, "Tarwin DICE key 1"): the layer's Ed25519 seed.
private func layerSeed(cdi: UnsafeRawBufferPointer, into seed: inout InlineArray<32, UInt8>) {
  var pad = InlineArray<64, UInt8>(repeating: 0x36)
  for index in 0..<32 { pad[index] ^= cdi[index] }
  var inner = SHA256()
  withUnsafeBytes(of: &pad) { inner.update($0) }
  let label: StaticString = "Tarwin DICE key 1"
  inner.update(UnsafeRawBufferPointer(start: label.utf8Start, count: label.utf8CodeUnitCount))
  var innerDigest = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &innerDigest) { inner.finalize(into: $0) }
  for index in 0..<64 { pad[index] ^= 0x36 ^ 0x5c }
  var outer = SHA256()
  withUnsafeBytes(of: &pad) { outer.update($0) }
  withUnsafeBytes(of: &innerDigest) { outer.update($0) }
  withUnsafeMutableBytes(of: &seed) { outer.finalize(into: $0) }
  withUnsafeMutableBytes(of: &pad) { eraseSecretBytes($0) }
  withUnsafeMutableBytes(of: &innerDigest) { eraseSecretBytes($0) }
}

/// Lend the signing key of the layer that holds `cdi` (32 bytes). The key is
/// derived, used and erased inside the call; neither it nor the CDI is
/// written anywhere else.
private func withLayerKey<Result>(
  cdi: UnsafeRawBufferPointer, _ body: (borrowing Ed25519SigningKey) -> Result
) -> Result? {
  guard cdi.count == 32 else { return nil }
  var seed = InlineArray<32, UInt8>(repeating: 0)
  layerSeed(cdi: cdi, into: &seed)
  let result = withUnsafeBytes(of: &seed) { withEd25519SigningKey(seed: $0, body) }
  withUnsafeMutableBytes(of: &seed) { eraseSecretBytes($0) }
  return result
}

/// Write the public key of the layer that holds `cdi`. This is the key the
/// previous layer certifies and, for the first layer, the key the device
/// identity certificate must carry.
public func diceLayerPublicKey(
  cdi: UnsafeRawBufferPointer, into publicKey: UnsafeMutableRawBufferPointer
) -> Bool {
  guard diceInputDisjoint(cdi, into: publicKey) else { return false }
  return withLayerKey(cdi: cdi) { $0.copyPublicKey(into: publicKey) } ?? false
}

extension KernelKeyring {
  /// Move one DICE layer's signing seed into the keyring from its compound
  /// device identifier.
  ///
  /// The CDI is the boot chain's secret input to the fixed `Tarwin DICE key
  /// 1` derivation; the keyring receives only the derived Ed25519 seed as a
  /// `.signing` key. `cdi` is erased whether or not installation succeeds,
  /// exactly like keyring installation of caller-held key material, so after
  /// this call no CDI or seed copy remains in caller storage. Storage
  /// overlapping the keyring's pinned backing is refused before the erasing
  /// boundary is entered, because such storage is keyring state rather than a
  /// caller copy. Nil means no key was installed.
  public mutating func installDiceLayerKey(cdi: UnsafeMutableRawBufferPointer) -> UInt64? {
    guard storageIsDisjoint(from: UnsafeRawBufferPointer(cdi)) else { return nil }
    defer { eraseSecretBytes(cdi) }
    guard cdi.count == 32 else { return nil }
    var seed = InlineArray<32, UInt8>(repeating: 0)
    layerSeed(cdi: UnsafeRawBufferPointer(cdi), into: &seed)
    return withUnsafeMutableBytes(of: &seed) { install(material: $0, as: .signing) }
  }

  /// As the layer whose Ed25519 seed is `issuerKey`, certify the next layer.
  ///
  /// This is the keyring-custodied form of
  /// `issueDiceLayerCertificate(issuerCDI:...)`: the signing seed never leaves
  /// the keyring and the operation produces exactly the same canonical
  /// certificate bytes for the same key. `subjectPublicKey` and `certificate`
  /// must each be disjoint from the keyring's pinned backing, and the subject
  /// input must be disjoint from the whole output. The signature is produced
  /// in its canonical trailing position before the infallible subject/count
  /// copies, so a wrong-class, locked, destroyed or otherwise unusable key
  /// writes nothing.
  public func issueDiceLayerCertificate(
    issuerKey: UInt64, layer: Int, first: Int, count: Int,
    measurements: BootMeasurements, subjectPublicKey: UnsafeRawBufferPointer,
    into certificate: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard layer >= 0, layer < diceMaximumLayers, first >= 0, first <= 5, count >= 1, count <= 5
    else { return false }
    guard count <= 5 - first,
      subjectPublicKey.count == 32, certificate.count == diceLayerCertificateBytes,
      diceInputDisjoint(subjectPublicKey, into: certificate),
      storageIsDisjoint(from: subjectPublicKey),
      storageIsDisjoint(from: UnsafeRawBufferPointer(certificate))
    else { return false }
    var message = InlineArray<256, UInt8>(repeating: 0)
    let messageBytes = layerMessage(
      layer: layer, first: first, count: count, measurements: measurements,
      subjectKey: subjectPublicKey, into: &message)
    let signature = UnsafeMutableRawBufferPointer(rebasing: certificate[33..<97])
    let signed = withUnsafeBytes(of: &message) { bytes in
      sign(
        UnsafeRawBufferPointer(rebasing: bytes[0..<messageBytes]), with: issuerKey,
        into: signature)
    }
    guard signed else { return false }
    for index in 0..<32 { certificate[index] = subjectPublicKey[index] }
    certificate[32] = UInt8(truncatingIfNeeded: count)
    return true
  }

  /// As the running layer whose Ed25519 seed is `key`, assemble complete
  /// canonical DICE evidence over `transcript`.
  ///
  /// This is the keyring-custodied form of
  /// `writeDiceEvidence(cdi:...)`: certificate-chain bytes and transcript
  /// bytes enter the operation, the signing seed stays in the keyring and the
  /// resulting evidence is byte-identical to the reference CDI construction
  /// for the same derived key. Every variable input and the output is proved
  /// disjoint from the keyring's pinned backing, and each input is proved
  /// disjoint from the whole output, before the first cryptographic or copy
  /// operation. The quote signature is the fallible operation and occupies
  /// its canonical trailing position first; a keyring refusal therefore
  /// leaves every output byte unchanged.
  public func writeDiceEvidence(
    key: UInt64, certificates: UnsafeRawBufferPointer,
    transcript: UnsafeRawBufferPointer, into evidence: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard certificates.count % diceLayerCertificateBytes == 0,
      let total = diceEvidenceByteCount(layers: certificates.count / diceLayerCertificateBytes),
      evidence.count >= total,
      diceInputDisjoint(certificates, into: evidence),
      diceInputDisjoint(transcript, into: evidence),
      storageIsDisjoint(from: certificates), storageIsDisjoint(from: transcript),
      storageIsDisjoint(from: UnsafeRawBufferPointer(evidence))
    else { return nil }
    var message = InlineArray<256, UInt8>(repeating: 0)
    let messageBytes = quoteMessage(transcript: transcript, into: &message)
    let signature = UnsafeMutableRawBufferPointer(rebasing: evidence[(total - 64)..<total])
    let signed = withUnsafeBytes(of: &message) { bytes in
      sign(
        UnsafeRawBufferPointer(rebasing: bytes[0..<messageBytes]), with: key,
        into: signature)
    }
    guard signed else { return nil }
    evidence[0] = 0x54
    evidence[1] = 0x44
    evidence[2] = 0x43
    evidence[3] = 0x31
    evidence[4] = UInt8(truncatingIfNeeded: certificates.count / diceLayerCertificateBytes)
    for index in 0..<certificates.count { evidence[5 + index] = certificates[index] }
    return total
  }
}

/// As the layer holding `issuerCDI`, certify the next layer: bind
/// `subjectPublicKey` to the `count` measurements starting at canonical index
/// `first` (boot set 0, boot configuration 1, early processes 2, system
/// snapshot 3, soft-reboot boot set 4). `layer` is this certificate's
/// position in the chain, from zero. Writes exactly
/// `diceLayerCertificateBytes`; false, with nothing written, for any
/// malformed argument. The signature is the fallible operation and occupies
/// its canonical trailing position first; the subject key and count copies
/// that follow cannot fail, so a refused or unusable issuer CDI leaves every
/// output byte unchanged.
public func issueDiceLayerCertificate(
  issuerCDI: UnsafeRawBufferPointer, layer: Int, first: Int, count: Int,
  measurements: BootMeasurements, subjectPublicKey: UnsafeRawBufferPointer,
  into certificate: UnsafeMutableRawBufferPointer
) -> Bool {
  guard layer >= 0, layer < diceMaximumLayers, first >= 0, first <= 5, count >= 1, count <= 5
  else { return false }
  guard count <= 5 - first,
    subjectPublicKey.count == 32, certificate.count == diceLayerCertificateBytes,
    diceInputDisjoint(issuerCDI, into: certificate),
    diceInputDisjoint(subjectPublicKey, into: certificate)
  else { return false }
  var message = InlineArray<256, UInt8>(repeating: 0)
  let messageBytes = layerMessage(
    layer: layer, first: first, count: count, measurements: measurements,
    subjectKey: subjectPublicKey, into: &message)
  let signature = UnsafeMutableRawBufferPointer(rebasing: certificate[33..<97])
  let signed = withUnsafeBytes(of: &message) { bytes in
    withLayerKey(cdi: issuerCDI) { key in
      key.sign(UnsafeRawBufferPointer(rebasing: bytes[0..<messageBytes]), into: signature)
    }
  } ?? false
  guard signed else { return false }
  for index in 0..<32 { certificate[index] = subjectPublicKey[index] }
  certificate[32] = UInt8(truncatingIfNeeded: count)
  return true
}

/// As the running layer holding `cdi`, assemble complete evidence over
/// `transcript`: the header, the `certificates` earlier layers handed down
/// (a whole number of certificates, in chain order) and this layer's quote
/// signature. Returns the evidence length, or nil, with nothing written,
/// when the inputs are malformed or `evidence` is too small. The quote
/// signature is the fallible operation and occupies its canonical trailing
/// position first; the header and certificate copies that follow cannot
/// fail, so a refused or unusable CDI leaves every output byte unchanged.
public func writeDiceEvidence(
  cdi: UnsafeRawBufferPointer, certificates: UnsafeRawBufferPointer,
  transcript: UnsafeRawBufferPointer, into evidence: UnsafeMutableRawBufferPointer
) -> Int? {
  guard certificates.count % diceLayerCertificateBytes == 0,
    let total = diceEvidenceByteCount(layers: certificates.count / diceLayerCertificateBytes),
    evidence.count >= total,
    diceInputDisjoint(cdi, into: evidence),
    diceInputDisjoint(certificates, into: evidence),
    diceInputDisjoint(transcript, into: evidence)
  else { return nil }
  var message = InlineArray<256, UInt8>(repeating: 0)
  let messageBytes = quoteMessage(transcript: transcript, into: &message)
  let signature = UnsafeMutableRawBufferPointer(rebasing: evidence[(total - 64)..<total])
  let signed = withUnsafeBytes(of: &message) { bytes in
    withLayerKey(cdi: cdi) { key in
      key.sign(UnsafeRawBufferPointer(rebasing: bytes[0..<messageBytes]), into: signature)
    }
  }
  guard signed == true else { return nil }
  evidence[0] = 0x54
  evidence[1] = 0x44
  evidence[2] = 0x43
  evidence[3] = 0x31
  evidence[4] = UInt8(truncatingIfNeeded: certificates.count / diceLayerCertificateBytes)
  for index in 0..<certificates.count { evidence[5 + index] = certificates[index] }
  return total
}

/// Verify complete DICE evidence. `rootPublicKey` is the device identity key
/// (32 bytes), established by the caller from the device's identity
/// certificate. True only when the evidence is exactly well formed, every
/// certificate is signed by the key before it, the certificates cover the
/// five measurements of `measurements` exactly once and in order, and the
/// last certified key signed `transcript`. Verification uses public values
/// only.
public func validDiceEvidence(
  _ evidence: UnsafeRawBufferPointer, transcript: UnsafeRawBufferPointer,
  measurements: BootMeasurements, rootPublicKey: UnsafeRawBufferPointer
) -> Bool {
  guard rootPublicKey.count == 32, evidence.count >= 5,
    evidence[0] == 0x54, evidence[1] == 0x44, evidence[2] == 0x43, evidence[3] == 0x31,
    let total = diceEvidenceByteCount(layers: Int(evidence[4])), evidence.count == total
  else { return false }
  let layers = Int(evidence[4])
  var message = InlineArray<256, UInt8>(repeating: 0)
  var issuer = rootPublicKey
  var covered = 0
  for layer in 0..<layers {
    let at = 5 + layer * diceLayerCertificateBytes
    let subject = UnsafeRawBufferPointer(rebasing: evidence[at..<(at + 32)])
    let count = Int(evidence[at + 32])
    guard count >= 1, count <= 5 - covered else { return false }
    let messageBytes = layerMessage(
      layer: layer, first: covered, count: count, measurements: measurements,
      subjectKey: subject, into: &message)
    let signature = UnsafeRawBufferPointer(rebasing: evidence[(at + 33)..<(at + 97)])
    let signed = withUnsafeBytes(of: &message) { bytes in
      ed25519Verify(
        publicKey: issuer, signature: signature,
        message: UnsafeRawBufferPointer(rebasing: bytes[0..<messageBytes]))
    }
    guard signed else { return false }
    covered += count
    issuer = subject
  }
  guard covered == 5 else { return false }
  let messageBytes = quoteMessage(transcript: transcript, into: &message)
  let quote = UnsafeRawBufferPointer(rebasing: evidence[(total - 64)..<total])
  return withUnsafeBytes(of: &message) { bytes in
    ed25519Verify(
      publicKey: issuer, signature: quote,
      message: UnsafeRawBufferPointer(rebasing: bytes[0..<messageBytes]))
  }
}
