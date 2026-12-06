import TarwinProbe
import TarwinProbeVerified
import TarwinSecurity
import Testing

private func appendLe32(_ value: UInt32, into bytes: inout [UInt8]) {
  var shift = 0
  while shift < 32 {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
    shift += 8
  }
}

func probeIdentifierBytes(_ identifier: ProbeBuildIdentifier) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 32)
  var index = 0
  while index < 32 {
    bytes[index] = identifier.byte(UInt64(index))
    index += 1
  }
  return bytes
}

/// Encode the canonical TRV1 member this test needs. Inputs are already in
/// canonical order; the test varies membership, not the wire parser.
private func probeRevocationWire(
  identifiers: [[UInt8]], deviceSerials: [[UInt8]]
) -> [UInt8] {
  var bytes: [UInt8] = [
    0x54, 0x52, 0x56, 0x31, verifiedTestTrain.year, verifiedTestTrain.month,
    verifiedTestTrain.week, 0,
  ]
  appendLe32(UInt32(identifiers.count), into: &bytes)
  appendLe32(UInt32(deviceSerials.count), into: &bytes)
  appendLe32(0, into: &bytes)
  for identifier in identifiers { bytes.append(contentsOf: identifier) }
  for serial in deviceSerials {
    bytes.append(1)
    bytes.append(UInt8(serial.count))
    bytes.append(0)
    bytes.append(0)
    bytes.append(contentsOf: serial)
    bytes.append(contentsOf: [UInt8](repeating: 0, count: 20 - serial.count))
  }
  return bytes
}

final class ProbeRevocationTrustFixture {
  private var wireMemory: UnsafeMutableRawBufferPointer?
  private var edMemory: UnsafeMutableRawBufferPointer?
  private var mlMemory: UnsafeMutableRawBufferPointer?
  private var serialMemory: UnsafeMutableRawBufferPointer?
  private var scratchMemory: UnsafeMutableRawBufferPointer?
  private var workMemory: UnsafeMutableBufferPointer<Int32>?
  let trust: ProbeRevocationVerificationTrust?

  var scratch: UnsafeMutableRawBufferPointer { scratchMemory! }
  var work: UnsafeMutableBufferPointer<Int32> { workMemory! }

  init?(
    keys: VerifiedDeviceKeyFixture,
    identifiers: [[UInt8]],
    deviceSerials: [[UInt8]],
    deviceSerial: [UInt8],
    thisDevice: Bool = true,
    maximumImageBytes: UInt64 = 8192
  ) {
    let wireBytes = probeRevocationWire(identifiers: identifiers, deviceSerials: deviceSerials)
    let wireMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: wireBytes.count, alignment: 1)
    wireBytes.withUnsafeBytes { wireMemory.copyMemory(from: $0) }
    let edMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: keys.edPublic.count, alignment: 1)
    keys.edPublic.withUnsafeBytes { edMemory.copyMemory(from: $0) }
    let mlMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: keys.mlPublic.count, alignment: 1)
    keys.mlPublic.withUnsafeBytes { mlMemory.copyMemory(from: $0) }
    let serialMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: deviceSerial.count, alignment: 1)
    deviceSerial.withUnsafeBytes { serialMemory.copyMemory(from: $0) }
    guard
      let scratchBytes = ProbeSignatureVerifier<ProbeRevocationVerificationTrust>.scratchBytes(
        imageBytes: maximumImageBytes),
      scratchBytes <= UInt64(Int.max)
    else {
      wireMemory.deallocate()
      edMemory.deallocate()
      mlMemory.deallocate()
      serialMemory.deallocate()
      return nil
    }
    let scratchMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(scratchBytes), alignment: 16)
    let workMemory = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)

    self.wireMemory = wireMemory
    self.edMemory = edMemory
    self.mlMemory = mlMemory
    self.serialMemory = serialMemory
    self.scratchMemory = scratchMemory
    self.workMemory = workMemory
    guard let list = RevocationWireList(UnsafeRawBufferPointer(wireMemory)) else {
      trust = nil
      return
    }
    trust = ProbeRevocationVerificationTrust(
      ed25519Key: UnsafeRawBufferPointer(edMemory),
      mldsa65Key: UnsafeRawBufferPointer(mlMemory),
      revocationWire: list,
      deviceKeySerial: UnsafeRawBufferPointer(serialMemory),
      thisDevice: thisDevice)
  }

  deinit {
    wireMemory?.deallocate()
    edMemory?.deallocate()
    mlMemory?.deallocate()
    serialMemory?.deallocate()
    scratchMemory?.deallocate()
    workMemory?.deallocate()
  }
}

private func admissionWithRevocationTrust(
  _ fixture: ProbeRevocationTrustFixture, wire: [UInt8]
) -> ProbeWireAdmission {
  guard let trust = fixture.trust,
    let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: 8192, scratch: fixture.scratch, work: fixture.work)
  else { return .malformedWire }
  return wire.withUnsafeBytes {
    admitVerifiedProbeAttachWire(
      $0, verifier: verifier, architecture: .x64,
      hardening: verifiedTestHardening, train: verifiedTestTrain)
  }
}

@Test func canonicalTrainRevocationWireControlsExactProbeAdmission() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let signed = try #require(keys.signedWire(image: image))
  var digestScratch = ProbeBlake3Scratch()
  let identifier = try #require(image.withUnsafeBytes { probeBlake3($0, scratch: &digestScratch) })
  let identifierBytes = probeIdentifierBytes(identifier)

  let revoked = try #require(
    ProbeRevocationTrustFixture(
      keys: keys, identifiers: [identifierBytes], deviceSerials: [],
      deviceSerial: [1, 2, 3]))
  let revokedTrust = try #require(revoked.trust)
  #expect(revokedTrust.probeImageRevoked(identifier))
  #expect(!revokedTrust.probeImageRevoked(
    ProbeBuildIdentifier(
      w0: identifier.w0 ^ 1, w1: identifier.w1, w2: identifier.w2, w3: identifier.w3)))
  #expect(!revokedTrust.probeDeviceKeyRevoked())
  guard case .imageRevoked(let found) = admissionWithRevocationTrust(revoked, wire: signed) else {
    Issue.record("an exact revoked canonical-wire build was admitted")
    return
  }
  #expect(found == identifier)

  let unrevoked = try #require(
    ProbeRevocationTrustFixture(
      keys: keys, identifiers: [], deviceSerials: [], deviceSerial: [1, 2, 3]))
  guard case .admitted = admissionWithRevocationTrust(unrevoked, wire: signed) else {
    Issue.record("an unrevoked authentic probe was refused")
    return
  }
}

@Test func deviceCertificateSerialRevocationAndLocalEvidenceStayIndependent() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let signed = try #require(keys.signedWire(image: image))

  let revokedKey = try #require(
    ProbeRevocationTrustFixture(
      keys: keys, identifiers: [], deviceSerials: [[4, 5, 6]], deviceSerial: [4, 5, 6]))
  let revokedTrust = try #require(revokedKey.trust)
  #expect(revokedTrust.probeDeviceKeyRevoked())
  #expect(admissionWithRevocationTrust(revokedKey, wire: signed) == .signerRevoked)

  let foreign = try #require(
    ProbeRevocationTrustFixture(
      keys: keys, identifiers: [], deviceSerials: [], deviceSerial: [4, 5, 6],
      thisDevice: false))
  #expect(admissionWithRevocationTrust(foreign, wire: signed) == .foreignDevice)

  let differentSerial = try #require(
    ProbeRevocationTrustFixture(
      keys: keys, identifiers: [], deviceSerials: [[4, 5, 6]], deviceSerial: [4, 5, 7]))
  guard case .admitted = admissionWithRevocationTrust(differentSerial, wire: signed) else {
    Issue.record("a different device-key serial was treated as revoked")
    return
  }
}
