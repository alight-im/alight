import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private func diceMeasurement(_ seed: UInt64) -> Measurement256 {
  Measurement256(w0: seed, w1: seed &* 3 &+ 1, w2: ~seed, w3: seed << 32 | 5)
}

private func diceMeasurements(_ seed: UInt64 = 40) -> BootMeasurements {
  BootMeasurements(
    bootSet: diceMeasurement(seed), bootConfiguration: diceMeasurement(seed &+ 1),
    earlyProcesses: diceMeasurement(seed &+ 2), systemSnapshot: diceMeasurement(seed &+ 3),
    softRebootBootSet: diceMeasurement(seed &+ 4))
}

private func cdi(_ value: UInt8) -> [UInt8] { (0..<32).map { value &+ UInt8($0) } }

private func publicKey(_ cdi: [UInt8]) -> [UInt8] {
  var key = [UInt8](repeating: 0, count: 32)
  let derived = cdi.withUnsafeBytes { cdi in
    key.withUnsafeMutableBytes { diceLayerPublicKey(cdi: cdi, into: $0) }
  }
  XCTAssertTrue(derived)
  return key
}

/// A device whose layers hold `cdis`: the first is the identity layer, the
/// last signs quotes. `spans[i]` is how many measurements layer i's
/// certificate (issued by cdis[i] for cdis[i + 1]) covers.
private struct DiceDevice {
  var cdis: [[UInt8]]
  var spans: [Int]
  var measurements: BootMeasurements

  var rootKey: [UInt8] { publicKey(cdis[0]) }

  func certificates() -> [UInt8] {
    var out: [UInt8] = []
    var first = 0
    for layer in 0..<spans.count {
      var certificate = [UInt8](repeating: 0, count: diceLayerCertificateBytes)
      let subject = publicKey(cdis[layer + 1])
      let issued = cdis[layer].withUnsafeBytes { issuer in
        subject.withUnsafeBytes { subject in
          certificate.withUnsafeMutableBytes {
            issueDiceLayerCertificate(
              issuerCDI: issuer, layer: layer, first: first, count: spans[layer],
              measurements: measurements, subjectPublicKey: subject, into: $0)
          }
        }
      }
      XCTAssertTrue(issued)
      out += certificate
      first += spans[layer]
    }
    return out
  }

  func evidence(transcript: [UInt8], certificates: [UInt8]? = nil) -> [UInt8]? {
    let chain = certificates ?? self.certificates()
    var out = [UInt8](repeating: 0, count: 5 + chain.count + 64)
    let count = cdis[cdis.count - 1].withUnsafeBytes { leaf in
      chain.withUnsafeBytes { chain in
        transcript.withUnsafeBytes { transcript in
          out.withUnsafeMutableBytes {
            writeDiceEvidence(cdi: leaf, certificates: chain, transcript: transcript, into: $0)
          }
        }
      }
    }
    guard let count else { return nil }
    return Array(out[0..<count])
  }
}

private func accepted(
  _ evidence: [UInt8], transcript: [UInt8], measurements: BootMeasurements, root: [UInt8]
) -> Bool {
  evidence.withUnsafeBytes { evidence in
    transcript.withUnsafeBytes { transcript in
      root.withUnsafeBytes { root in
        validDiceEvidence(
          evidence, transcript: transcript, measurements: measurements, rootPublicKey: root)
      }
    }
  }
}

/// A keyring over backing owned for exactly the fixture's life.
private final class DiceKeyringFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }

  func installDiceKey(_ secret: [UInt8]) -> UInt64? {
    var copy = secret
    return copy.withUnsafeMutableBytes { keyring.installDiceLayerKey(cdi: $0) }
  }

  func publicKey(of key: UInt64) -> [UInt8]? {
    var output = [UInt8](repeating: 0, count: 32)
    let written = output.withUnsafeMutableBytes { keyring.copyPublicKey(of: key, into: $0) }
    return written ? output : nil
  }

  func backingBytes() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(storage.baseAddress!),
      count: storage.count * MemoryLayout<KeyringSlot>.stride)
  }
}

final class DiceAttestationTests: XCTestCase {
  private let transcript = Array("canonical attestation transcript".utf8)

  private func standardDevice() -> DiceDevice {
    // tarboot's layer measures the boot set and its configuration together
    // (BO-013); the kernel layer covers the remaining three.
    DiceDevice(cdis: [cdi(1), cdi(60), cdi(120)], spans: [2, 3], measurements: diceMeasurements())
  }

  func testChainFromIdentityKeyToQuoteIsAcceptedForExactMeasurementsAndTranscript() throws {
    let device = standardDevice()
    let evidence = try XCTUnwrap(device.evidence(transcript: transcript))
    XCTAssertEqual(evidence.count, diceEvidenceByteCount(layers: 2))
    XCTAssertTrue(
      accepted(evidence, transcript: transcript, measurements: device.measurements, root: device.rootKey))

    // Another transcript, another device's identity key, or any one changed
    // measurement breaks it.
    XCTAssertFalse(
      accepted(
        evidence, transcript: transcript + [0], measurements: device.measurements,
        root: device.rootKey))
    XCTAssertFalse(
      accepted(
        evidence, transcript: transcript, measurements: device.measurements, root: publicKey(cdi(2))))
    let base = device.measurements
    let changed = diceMeasurement(999)
    let variants = [
      BootMeasurements(
        bootSet: changed, bootConfiguration: base.bootConfiguration,
        earlyProcesses: base.earlyProcesses, systemSnapshot: base.systemSnapshot,
        softRebootBootSet: base.softRebootBootSet),
      BootMeasurements(
        bootSet: base.bootSet, bootConfiguration: changed, earlyProcesses: base.earlyProcesses,
        systemSnapshot: base.systemSnapshot, softRebootBootSet: base.softRebootBootSet),
      BootMeasurements(
        bootSet: base.bootSet, bootConfiguration: base.bootConfiguration, earlyProcesses: changed,
        systemSnapshot: base.systemSnapshot, softRebootBootSet: base.softRebootBootSet),
      BootMeasurements(
        bootSet: base.bootSet, bootConfiguration: base.bootConfiguration,
        earlyProcesses: base.earlyProcesses, systemSnapshot: changed,
        softRebootBootSet: base.softRebootBootSet),
      BootMeasurements(
        bootSet: base.bootSet, bootConfiguration: base.bootConfiguration,
        earlyProcesses: base.earlyProcesses, systemSnapshot: base.systemSnapshot,
        softRebootBootSet: changed),
      // Two measurements exchanged: order is part of what is certified.
      BootMeasurements(
        bootSet: base.bootConfiguration, bootConfiguration: base.bootSet,
        earlyProcesses: base.earlyProcesses, systemSnapshot: base.systemSnapshot,
        softRebootBootSet: base.softRebootBootSet),
    ]
    for variant in variants {
      XCTAssertFalse(
        accepted(evidence, transcript: transcript, measurements: variant, root: device.rootKey))
    }
  }

  func testEveryEvidenceByteIsBound() throws {
    let device = standardDevice()
    let evidence = try XCTUnwrap(device.evidence(transcript: transcript))
    let root = device.rootKey
    // One flipped bit in each region: header, each subject key, each count,
    // each certificate signature, the quote.
    for index in [0, 4, 5, 20, 37, 38, 100, 102, 134, 135, 198, 199, evidence.count - 1] {
      var altered = evidence
      altered[index] ^= 1
      XCTAssertFalse(
        accepted(altered, transcript: transcript, measurements: device.measurements, root: root),
        "byte \(index)")
    }
    XCTAssertFalse(
      accepted(
        evidence + [0], transcript: transcript, measurements: device.measurements, root: root))
    XCTAssertFalse(
      accepted(
        Array(evidence.dropLast()), transcript: transcript, measurements: device.measurements,
        root: root))
    XCTAssertFalse(accepted([], transcript: transcript, measurements: device.measurements, root: root))
  }

  func testChainsThatDoNotCoverAllFiveMeasurementsExactlyAreRefused() throws {
    let measurements = diceMeasurements()
    // Covers only the first two measurements.
    let short = DiceDevice(cdis: [cdi(1), cdi(60)], spans: [2], measurements: measurements)
    let shortEvidence = try XCTUnwrap(short.evidence(transcript: transcript))
    XCTAssertFalse(
      accepted(shortEvidence, transcript: transcript, measurements: measurements, root: short.rootKey))

    // A single layer covering all five, and five layers of one each, are
    // both complete chains.
    let single = DiceDevice(cdis: [cdi(1), cdi(60)], spans: [5], measurements: measurements)
    XCTAssertTrue(
      accepted(
        try XCTUnwrap(single.evidence(transcript: transcript)), transcript: transcript,
        measurements: measurements, root: single.rootKey))
    let fine = DiceDevice(
      cdis: [cdi(1), cdi(20), cdi(40), cdi(60), cdi(80), cdi(100)], spans: [1, 1, 1, 1, 1],
      measurements: measurements)
    XCTAssertTrue(
      accepted(
        try XCTUnwrap(fine.evidence(transcript: transcript)), transcript: transcript,
        measurements: measurements, root: fine.rootKey))
  }

  func testQuoteByAKeyOutsideTheChainAndReorderedCertificatesAreRefused() throws {
    let device = standardDevice()
    let chain = device.certificates()
    // A layer that was never certified signs the quote over the real chain.
    var intruder = device
    intruder.cdis[2] = cdi(200)
    let forged = try XCTUnwrap(intruder.evidence(transcript: transcript, certificates: chain))
    XCTAssertFalse(
      accepted(forged, transcript: transcript, measurements: device.measurements, root: device.rootKey))

    // The genuine certificates in the wrong order.
    let swapped = Array(chain[97..<194]) + Array(chain[0..<97])
    let reordered = try XCTUnwrap(device.evidence(transcript: transcript, certificates: swapped))
    XCTAssertFalse(
      accepted(
        reordered, transcript: transcript, measurements: device.measurements, root: device.rootKey))
  }

  func testIssuanceRefusesMalformedRequests() {
    let measurements = diceMeasurements()
    let subject = publicKey(cdi(9))
    func issue(
      cdiBytes: Int = 32, layer: Int = 0, first: Int = 0, count: Int = 2, subjectBytes: Int = 32,
      outputBytes: Int = diceLayerCertificateBytes
    ) -> Bool {
      var output = [UInt8](repeating: 0, count: outputBytes)
      let issuer = [UInt8](repeating: 3, count: cdiBytes)
      let key = Array(subject.prefix(subjectBytes)) + [UInt8](repeating: 0, count: max(0, subjectBytes - 32))
      return issuer.withUnsafeBytes { issuer in
        key.withUnsafeBytes { key in
          output.withUnsafeMutableBytes {
            issueDiceLayerCertificate(
              issuerCDI: issuer, layer: layer, first: first, count: count,
              measurements: measurements, subjectPublicKey: key, into: $0)
          }
        }
      }
    }
    XCTAssertTrue(issue())
    XCTAssertFalse(issue(cdiBytes: 31))
    XCTAssertFalse(issue(layer: -1))
    XCTAssertFalse(issue(layer: diceMaximumLayers))
    XCTAssertFalse(issue(first: -1))
    XCTAssertFalse(issue(first: Int.max))
    XCTAssertFalse(issue(count: 0))
    XCTAssertFalse(issue(first: 4, count: 2))
    XCTAssertFalse(issue(subjectBytes: 31))
    XCTAssertFalse(issue(outputBytes: diceLayerCertificateBytes - 1))
    XCTAssertNil(diceEvidenceByteCount(layers: 0))
    XCTAssertNil(diceEvidenceByteCount(layers: diceMaximumLayers + 1))
  }

  func testLayerPublicKeyRefusesOverlappingSecretAndOutputBeforeWriting() {
    let secret = cdi(3)
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 48, alignment: 1)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<32 { storage[index] = secret[index] }
    let expected = (0..<storage.count).map { storage[$0] }
    let secretBytes = UnsafeRawBufferPointer(rebasing: storage[0..<32])
    let output = UnsafeMutableRawBufferPointer(rebasing: storage[16..<48])
    let written = diceLayerPublicKey(cdi: secretBytes, into: output)
    let unchanged = (0..<storage.count).map { storage[$0] } == expected
    XCTAssertTrue(!written && unchanged)
  }

  func testCertificateIssuanceRefusesOverlappingSecretAndOutputBeforeWriting() {
    let issuer = cdi(3)
    let subject = publicKey(cdi(9))
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: 16 + diceLayerCertificateBytes, alignment: 1)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<32 { storage[index] = issuer[index] }
    let expected = (0..<storage.count).map { storage[$0] }
    let issuerBytes = UnsafeRawBufferPointer(rebasing: storage[0..<32])
    let output = UnsafeMutableRawBufferPointer(
      rebasing: storage[16..<(16 + diceLayerCertificateBytes)])
    let issued = subject.withUnsafeBytes { subject in
      issueDiceLayerCertificate(
        issuerCDI: issuerBytes, layer: 0, first: 0, count: 2,
        measurements: diceMeasurements(), subjectPublicKey: subject, into: output)
    }
    let unchanged = (0..<storage.count).map { storage[$0] } == expected
    XCTAssertTrue(!issued && unchanged)
  }

  func testCertificateIssuanceAcceptsInputEndingExactlyWhereOutputStarts() {
    let issuer = cdi(3)
    let subject = publicKey(cdi(9))
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: 32 + diceLayerCertificateBytes, alignment: 1)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<32 { storage[index] = issuer[index] }
    let issuerBytes = UnsafeRawBufferPointer(rebasing: storage[0..<32])
    let output = UnsafeMutableRawBufferPointer(
      rebasing: storage[32..<(32 + diceLayerCertificateBytes)])
    let issued = subject.withUnsafeBytes { subject in
      issueDiceLayerCertificate(
        issuerCDI: issuerBytes, layer: 0, first: 0, count: 2,
        measurements: diceMeasurements(), subjectPublicKey: subject, into: output)
    }
    XCTAssertTrue(issued)
  }

  func testEvidenceIssuanceRefusesOverlappingSecretAndOutputBeforeWriting() throws {
    let device = standardDevice()
    let chain = device.certificates()
    let evidenceBytes = try XCTUnwrap(diceEvidenceByteCount(layers: 2))
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 + evidenceBytes, alignment: 1)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    let leaf = device.cdis[2]
    for index in 0..<32 { storage[index] = leaf[index] }
    let expected = (0..<storage.count).map { storage[$0] }
    let leafBytes = UnsafeRawBufferPointer(rebasing: storage[0..<32])
    let output = UnsafeMutableRawBufferPointer(rebasing: storage[16..<(16 + evidenceBytes)])
    let written = chain.withUnsafeBytes { chain in
      transcript.withUnsafeBytes { transcript in
        writeDiceEvidence(cdi: leafBytes, certificates: chain, transcript: transcript, into: output)
      }
    }
    let unchanged = (0..<storage.count).map { storage[$0] } == expected
    XCTAssertTrue(written == nil && unchanged)
  }

  func testEvidenceIssuanceRefusesOverlappingCertificateInputAndOutputBeforeWriting() throws {
    let device = standardDevice()
    let chain = device.certificates()
    let evidenceBytes = try XCTUnwrap(diceEvidenceByteCount(layers: 2))
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: 16 + chain.count + evidenceBytes, alignment: 1)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<chain.count { storage[index] = chain[index] }
    let expected = (0..<storage.count).map { storage[$0] }
    let chainBytes = UnsafeRawBufferPointer(rebasing: storage[0..<chain.count])
    let output = UnsafeMutableRawBufferPointer(
      rebasing: storage[16..<(16 + evidenceBytes)])
    let written = device.cdis[2].withUnsafeBytes { leaf in
      transcript.withUnsafeBytes { transcript in
        writeDiceEvidence(cdi: leaf, certificates: chainBytes, transcript: transcript, into: output)
      }
    }
    let unchanged = (0..<storage.count).map { storage[$0] } == expected
    XCTAssertTrue(written == nil && unchanged)
  }

  func testCertificateIssuanceWithUnusableIssuerCDIWritesNothing() {
    // A short issuer CDI passes the shape guard but cannot derive a signing
    // key: the refusal must leave every output byte unchanged.
    let shortIssuer = Array(cdi(3)[0..<16])
    let subject = publicKey(cdi(9))
    var output = [UInt8](repeating: 0xAB, count: diceLayerCertificateBytes)
    let expected = output
    let issued = shortIssuer.withUnsafeBytes { issuer in
      subject.withUnsafeBytes { subject in
        output.withUnsafeMutableBytes {
          issueDiceLayerCertificate(
            issuerCDI: issuer, layer: 0, first: 0, count: 2,
            measurements: diceMeasurements(), subjectPublicKey: subject, into: $0)
        }
      }
    }
    XCTAssertTrue(!issued && output == expected)
  }

  func testEvidenceIssuanceWithUnusableCDIWritesNothing() throws {
    let device = standardDevice()
    let chain = device.certificates()
    let evidenceBytes = try XCTUnwrap(diceEvidenceByteCount(layers: 2))
    let shortLeaf = Array(device.cdis[2][0..<8])
    var output = [UInt8](repeating: 0xAB, count: evidenceBytes)
    let expected = output
    let written = shortLeaf.withUnsafeBytes { leaf in
      chain.withUnsafeBytes { chain in
        transcript.withUnsafeBytes { transcript in
          output.withUnsafeMutableBytes {
            writeDiceEvidence(cdi: leaf, certificates: chain, transcript: transcript, into: $0)
          }
        }
      }
    }
    XCTAssertTrue(written == nil && output == expected)
  }

  func testStatementWithDiceEvidenceVerifiesEndToEndAndBindsTheIdentityKey() throws {
    let device = standardDevice()
    let nonce: [UInt8] = (0..<attestationNonceMinimumBytes).map { UInt8(3 &+ $0) }
    // The identity certificate is opaque here; its key is what the identity
    // chain validator vouches for.
    let certificate = [0xC0, 0xDE] + device.rootKey
    let mode = InstallationMode(kind: .standard, developerMode: false, debugImage: false)
    let transcriptBytes = try XCTUnwrap(
      attestationTranscriptByteCount(
        nonceBytes: nonce.count, identityCertificateBytes: certificate.count))
    var transcriptStorage = [UInt8](repeating: 0, count: transcriptBytes)
    var quoteStorage = [UInt8](repeating: 0, count: try XCTUnwrap(diceEvidenceByteCount(layers: 2)))
    let chain = device.certificates()
    let statement = try XCTUnwrap(
      transcriptStorage.withUnsafeMutableBytes { transcriptStorage in
        quoteStorage.withUnsafeMutableBytes { quoteStorage in
          issueAttestationStatement(
            currentMeasurements: device.measurements, challengerNonce: nonce,
            deviceIdentityCertificate: certificate, installation: mode,
            transcriptStorage: transcriptStorage, quoteStorage: quoteStorage
          ) { transcript, output in
            device.cdis[2].withUnsafeBytes { leaf in
              chain.withUnsafeBytes { chain in
                writeDiceEvidence(cdi: leaf, certificates: chain, transcript: transcript, into: output)
              }
            }
          }
        }
      })
    let catalog = try XCTUnwrap(AttestationMeasurementCatalog([device.measurements]))
    func verified(
      _ statement: AttestationStatement, nonce expected: [UInt8], keyOffset: Int = 2,
      chainValid: Bool = true
    ) -> Bool {
      var storage = [UInt8](repeating: 0, count: transcriptBytes + 64)
      return storage.withUnsafeMutableBytes { storage in
        validDiceBoundAttestation(
          statement, expectedNonce: expected, trustedMeasurements: catalog,
          certifiedReleaseRoot: false, enrolledUserRoot: true,
          measuredDeveloperMode: false, measuredDebugImage: false,
          transcriptStorage: storage,
          identityPublicKey: { certificate, output in
            guard certificate.count >= keyOffset + 32, output.count == 32 else { return false }
            for index in 0..<32 { output[index] = certificate[keyOffset + index] }
            return true
          },
          identityChainValid: { _ in chainValid })
      }
    }
    XCTAssertTrue(verified(statement, nonce: nonce))
    XCTAssertFalse(verified(statement, nonce: nonce.reversed()))
    XCTAssertFalse(verified(statement, nonce: nonce, chainValid: false))
    // A different key read from the certificate is a different root.
    XCTAssertFalse(verified(statement, nonce: nonce, keyOffset: 1))

    // Replaying the evidence under another mode or another device's
    // certificate changes the transcript and is refused.
    let otherMode = AttestationStatement(
      bootMeasurements: statement.bootMeasurements, nonce: statement.nonce,
      identityCertificate: statement.identityCertificate, quote: statement.quote,
      mode: InstallationMode(kind: .standard, developerMode: false, debugImage: true))
    XCTAssertFalse(verified(otherMode, nonce: nonce))
  }

  func testInstallingDiceLayerKeyDerivesIntoKeyringAndErasesCallerCDI() throws {
    let fixture = DiceKeyringFixture()
    var secret = cdi(60)
    let expectedPublicKey = publicKey(secret)
    let key = try XCTUnwrap(
      secret.withUnsafeMutableBytes { fixture.keyring.installDiceLayerKey(cdi: $0) })
    XCTAssertEqual(secret, [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(fixture.publicKey(of: key), expectedPublicKey)
    XCTAssertEqual(fixture.keyring.keyClass(of: key), .signing)
    XCTAssertTrue(fixture.keyring.destroy(key))

    var wrongLength = [UInt8](repeating: 7, count: 31)
    XCTAssertNil(
      wrongLength.withUnsafeMutableBytes { fixture.keyring.installDiceLayerKey(cdi: $0) })
    XCTAssertEqual(wrongLength, [UInt8](repeating: 0, count: 31))
  }

  func testKeyringCustodiedCertificatesAndEvidenceMatchRawCDIReferenceByteForByte() throws {
    let device = standardDevice()
    let fixture = DiceKeyringFixture()
    var keys: [UInt64] = []
    for secret in device.cdis {
      keys.append(try XCTUnwrap(fixture.installDiceKey(secret)))
    }

    var keyringCertificates: [UInt8] = []
    var first = 0
    for layer in 0..<device.spans.count {
      let subject = try XCTUnwrap(fixture.publicKey(of: keys[layer + 1]))
      var certificate = [UInt8](repeating: 0, count: diceLayerCertificateBytes)
      let issued = subject.withUnsafeBytes { subject in
        certificate.withUnsafeMutableBytes {
          fixture.keyring.issueDiceLayerCertificate(
            issuerKey: keys[layer], layer: layer, first: first, count: device.spans[layer],
            measurements: device.measurements, subjectPublicKey: subject, into: $0)
        }
      }
      XCTAssertTrue(issued)
      keyringCertificates += certificate
      first += device.spans[layer]
    }
    XCTAssertEqual(keyringCertificates, device.certificates())

    let evidenceBytes = try XCTUnwrap(diceEvidenceByteCount(layers: 2))
    var keyringEvidence = [UInt8](repeating: 0, count: evidenceBytes)
    let written = keyringCertificates.withUnsafeBytes { certificates in
      transcript.withUnsafeBytes { transcript in
        keyringEvidence.withUnsafeMutableBytes {
          fixture.keyring.writeDiceEvidence(
            key: keys[2], certificates: certificates, transcript: transcript, into: $0)
        }
      }
    }
    XCTAssertEqual(written, evidenceBytes)
    XCTAssertEqual(keyringEvidence, try XCTUnwrap(device.evidence(transcript: transcript)))
    XCTAssertTrue(
      accepted(
        keyringEvidence, transcript: transcript, measurements: device.measurements,
        root: device.rootKey))
  }

  func testKeyringIssuanceFailureWritesNoCertificateOrEvidenceBytes() throws {
    let device = standardDevice()
    let fixture = DiceKeyringFixture()
    let issuer = try XCTUnwrap(fixture.installDiceKey(device.cdis[0]))
    let leaf = try XCTUnwrap(fixture.installDiceKey(device.cdis[2]))
    let subjectBeforeDestroy = publicKey(device.cdis[1])
    var hugeFirstCertificate = [UInt8](repeating: 0xA5, count: diceLayerCertificateBytes)
    XCTAssertFalse(
      subjectBeforeDestroy.withUnsafeBytes { subject in
        hugeFirstCertificate.withUnsafeMutableBytes {
          fixture.keyring.issueDiceLayerCertificate(
            issuerKey: issuer, layer: 0, first: Int.max, count: 1,
            measurements: device.measurements, subjectPublicKey: subject, into: $0)
        }
      })
    XCTAssertEqual(hugeFirstCertificate, [UInt8](repeating: 0xA5, count: diceLayerCertificateBytes))
    XCTAssertTrue(fixture.keyring.destroy(issuer))
    XCTAssertTrue(fixture.keyring.destroy(leaf))

    let subject = publicKey(device.cdis[1])
    var certificate = [UInt8](repeating: 0xA5, count: diceLayerCertificateBytes)
    let certificateBefore = certificate
    let issued = subject.withUnsafeBytes { subject in
      certificate.withUnsafeMutableBytes {
        fixture.keyring.issueDiceLayerCertificate(
          issuerKey: issuer, layer: 0, first: 0, count: 2,
          measurements: device.measurements, subjectPublicKey: subject, into: $0)
      }
    }
    XCTAssertFalse(issued)
    XCTAssertEqual(certificate, certificateBefore)

    let chain = device.certificates()
    let evidenceBytes = try XCTUnwrap(diceEvidenceByteCount(layers: 2))
    var evidence = [UInt8](repeating: 0xA5, count: evidenceBytes)
    let evidenceBefore = evidence
    let written = chain.withUnsafeBytes { chain in
      transcript.withUnsafeBytes { transcript in
        evidence.withUnsafeMutableBytes {
          fixture.keyring.writeDiceEvidence(
            key: leaf, certificates: chain, transcript: transcript, into: $0)
        }
      }
    }
    XCTAssertNil(written)
    XCTAssertEqual(evidence, evidenceBefore)

    let backingLeaf = try XCTUnwrap(fixture.installDiceKey(device.cdis[2]))
    let backing = fixture.backingBytes()
    let backingBefore = Array(backing)
    let backingWrite = chain.withUnsafeBytes { chain in
      transcript.withUnsafeBytes { transcript in
        fixture.keyring.writeDiceEvidence(
          key: backingLeaf, certificates: chain, transcript: transcript, into: backing)
      }
    }
    XCTAssertNil(backingWrite)
    XCTAssertEqual(Array(backing), backingBefore)
  }

  func testVerificationCostIsBoundedByTheLayerLimitNotByHistory() throws {
    // Performance rule: one verification is at most six signature checks,
    // whatever was verified before it.
    let device = standardDevice()
    let evidence = try XCTUnwrap(device.evidence(transcript: transcript))
    let root = device.rootKey
    func best(_ rounds: Int) -> Double {
      var best = UInt64.max
      for _ in 0..<3 {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds {
          XCTAssertTrue(
            accepted(evidence, transcript: transcript, measurements: device.measurements, root: root))
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      return Double(best) / Double(rounds)
    }
    let first = best(2)
    let later = best(8)
    print("DICE evidence verification: \(first) ns each over 2, \(later) ns each over 8")
    XCTAssertLessThan(later, first * 1.5)
  }
}
