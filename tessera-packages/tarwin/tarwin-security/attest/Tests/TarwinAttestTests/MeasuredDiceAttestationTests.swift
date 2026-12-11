import TarwinBoot
import TarwinSecurity
import TarwinSecurityService
import XCTest
@testable import TarwinAttest
import TarwinAttestService

private func diceServiceDigest(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func diceServiceLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func diceServiceBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func diceServiceEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>
) -> [UInt8] {
  diceServiceLE(pcr) + diceServiceLE(13) + diceServiceLE(1) + [11, 0]
    + diceServiceBytes(digest) + diceServiceLE(UInt32(label.utf8.count)) + Array(label.utf8)
}

private func diceServiceLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + diceServiceLE(0) + [0, 2, 0, 2]
    + diceServiceLE(1) + [11, 0, 32, 0, 0]
  return diceServiceLE(0) + diceServiceLE(3) + [UInt8](repeating: 0, count: 20)
    + diceServiceLE(UInt32(spec.count)) + spec + records
}

private func readyDiceServiceState() -> TarwinAttestationState? {
  let bootSet = diceServiceDigest(1)
  let configuration = diceServiceDigest(2)
  let records = diceServiceEvent(8, "Tarwin boot set", digest: bootSet)
    + diceServiceEvent(9, "Tarwin boot configuration", digest: configuration)
  let proof = diceServiceLog(records).withUnsafeBytes {
    verifyTarbootMeasurementHandoff(
      $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
      expectDeveloperMode: false)
  }
  guard case .success(let handoff) = proof,
    var state = TarwinAttestationState(
      handoff: handoff,
      bootSecurity: BootSecurityState(
        secureBoot: true, debugImage: false, developerMode: false,
        installationKind: .standard, softReboot: false),
      earlyProcessCount: 0),
    state.measureSystemSnapshot(rootDigest: diceServiceDigest(3), extendAndVerify: { _ in true })
  else { return nil }
  return state
}

private func diceServiceCDI(_ seed: UInt8) -> [UInt8] {
  (0..<32).map { seed &+ UInt8($0) }
}

private func diceServicePublicKey(_ cdi: [UInt8]) -> [UInt8] {
  var key = [UInt8](repeating: 0, count: 32)
  let written = cdi.withUnsafeBytes { cdi in
    key.withUnsafeMutableBytes { diceLayerPublicKey(cdi: cdi, into: $0) }
  }
  XCTAssertTrue(written)
  return key
}

private func diceServiceCertificate(
  measurements: BootMeasurements, issuerCDI: [UInt8], subjectPublicKey: [UInt8]
) -> [UInt8] {
  var certificate = [UInt8](repeating: 0, count: diceLayerCertificateBytes)
  let issued = issuerCDI.withUnsafeBytes { issuer in
    subjectPublicKey.withUnsafeBytes { subject in
      certificate.withUnsafeMutableBytes {
        issueDiceLayerCertificate(
          issuerCDI: issuer, layer: 0, first: 0, count: 5,
          measurements: measurements, subjectPublicKey: subject, into: $0)
      }
    }
  }
  XCTAssertTrue(issued)
  return certificate
}

private final class MeasuredDiceKeyring {
  let backing: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 4) {
    backing = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: backing)!
  }

  deinit { backing.deallocate() }

  func install(_ cdi: [UInt8]) -> UInt64? {
    var copy = cdi
    return copy.withUnsafeMutableBytes { keyring.installDiceLayerKey(cdi: $0) }
  }
}

private final class MeasuredDiceObjectCustody {
  let backing: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var objects: KernelKeyObjectTable

  init(capacity: Int = 4) {
    backing = .allocate(capacity: capacity + 1)
    referenceStorage = .allocate(capacity: capacity + 1)
    objectStorage = .allocate(capacity: capacity + 1)
    ownerStorage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: backing)!
    objects = KernelKeyObjectTable(
      referenceStorage: referenceStorage, objectStorage: objectStorage,
      backendOwnerStorage: ownerStorage, keyringCapacity: capacity)!
  }

  deinit {
    backing.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  func install(
    _ cdi: [UInt8],
    maximumTypeRights: UInt64 = KernelKeyRights.sign | KernelKeyRights.publicKey
  ) -> (backend: UInt64, object: UInt64)? {
    var copy = cdi
    guard let backend = copy.withUnsafeMutableBytes({
      keyring.installDiceLayerKey(cdi: $0)
    }) else { return nil }
    guard let object = objects.install(
      kind: .hardwareRoot, backendReference: backend,
      maximumTypeRights: maximumTypeRights, keyring: keyring)
    else {
      _ = keyring.destroy(backend)
      return nil
    }
    return (backend, object)
  }
}

private struct MeasuredDiceFixture {
  var state: TarwinAttestationState
  var measurements: BootMeasurements
  var rootCDI: [UInt8]
  var leafCDI: [UInt8]
  var rootPublicKey: [UInt8]
  var leafPublicKey: [UInt8]
  var certificates: [UInt8]
  var identityCertificate: [UInt8]
  var keyringOwner: MeasuredDiceKeyring
  var leafKey: UInt64
}

private func makeMeasuredDiceFixture() throws -> MeasuredDiceFixture {
  let state = try XCTUnwrap(readyDiceServiceState())
  let measurements = try XCTUnwrap(state.attestationMeasurements)
  let rootCDI = diceServiceCDI(1)
  let leafCDI = diceServiceCDI(70)
  let rootPublicKey = diceServicePublicKey(rootCDI)
  let leafPublicKey = diceServicePublicKey(leafCDI)
  let certificates = diceServiceCertificate(
    measurements: measurements, issuerCDI: rootCDI, subjectPublicKey: leafPublicKey)
  let owner = MeasuredDiceKeyring()
  let leafKey = try XCTUnwrap(owner.install(leafCDI))
  return MeasuredDiceFixture(
    state: state, measurements: measurements, rootCDI: rootCDI, leafCDI: leafCDI,
    rootPublicKey: rootPublicKey, leafPublicKey: leafPublicKey,
    certificates: certificates, identityCertificate: [0xC0, 0xDE] + rootPublicKey,
    keyringOwner: owner, leafKey: leafKey)
}

private func issueMeasuredDice(
  _ fixture: inout MeasuredDiceFixture,
  transcript: UnsafeMutableRawBufferPointer,
  quote: UnsafeMutableRawBufferPointer,
  certificates: UnsafeRawBufferPointer? = nil,
  leafKey: UInt64? = nil
) -> AttestationStatement? {
  let state = fixture.state
  let identityCertificate = fixture.identityCertificate
  let key = leafKey ?? fixture.leafKey
  let owner = fixture.keyringOwner
  return fixture.certificates.withUnsafeBytes { defaultCertificates in
    issueMeasuredDiceAttestationStatement(
      state: state,
      challengerNonce: [UInt8](repeating: 7, count: 16),
      deviceIdentityCertificate: identityCertificate,
      leafKey: key,
      certificates: certificates ?? defaultCertificates,
      keyring: &owner.keyring,
      transcriptStorage: transcript,
      quoteStorage: quote)
  }
}

private func issueMeasuredDiceObject(
  _ fixture: MeasuredDiceFixture,
  custody: MeasuredDiceObjectCustody,
  object: UInt64,
  rights: UInt64,
  transcript: UnsafeMutableRawBufferPointer,
  quote: UnsafeMutableRawBufferPointer,
  certificates: UnsafeRawBufferPointer? = nil
) -> AttestationStatement? {
  fixture.certificates.withUnsafeBytes { defaultCertificates in
    issueMeasuredDiceAttestationObjectStatement(
      state: fixture.state,
      challengerNonce: [UInt8](repeating: 7, count: 16),
      deviceIdentityCertificate: fixture.identityCertificate,
      objectReference: object,
      rights: rights,
      certificates: certificates ?? defaultCertificates,
      objects: custody.objects,
      keyring: custody.keyring,
      transcriptStorage: transcript,
      quoteStorage: quote)
  }
}

final class MeasuredDiceAttestationTests: XCTestCase {
  func testMeasuredDiceStatementIsKeyringParityAndVerifiesEndToEnd() throws {
    let fixture = try makeMeasuredDiceFixture()
    let nonce = [UInt8](repeating: 7, count: 16)
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0xA5, count: 256)

    let state = fixture.state
    let identityCertificate = fixture.identityCertificate
    let leafKey = fixture.leafKey
    let owner = fixture.keyringOwner
    let statement = try XCTUnwrap(
      transcriptStorage.withUnsafeMutableBytes { transcript in
        quoteStorage.withUnsafeMutableBytes { quote in
          fixture.certificates.withUnsafeBytes { certificates in
            issueMeasuredDiceAttestationStatement(
              state: state,
              challengerNonce: nonce,
              deviceIdentityCertificate: identityCertificate,
              leafKey: leafKey,
              certificates: certificates,
              keyring: &owner.keyring,
              transcriptStorage: transcript,
              quoteStorage: quote)
          }
        }
      })

    XCTAssertEqual(statement.bootMeasurements, fixture.measurements)
    XCTAssertEqual(statement.mode, InstallationMode(kind: .standard, developerMode: false, debugImage: false))
    XCTAssertEqual(statement.nonce, nonce)
    XCTAssertEqual(statement.identityCertificate, fixture.identityCertificate)
    XCTAssertEqual(statement.quote.count, try XCTUnwrap(diceEvidenceByteCount(layers: 1)))

    // The keyring-custodied composition is byte-for-byte the raw CDI
    // reference construction over the same canonical transcript.
    var referenceTranscript = [UInt8](repeating: 0, count: 512)
    var referenceQuote = [UInt8](repeating: 0, count: 256)
    let reference = try XCTUnwrap(
      referenceTranscript.withUnsafeMutableBytes { transcript in
        referenceQuote.withUnsafeMutableBytes { quote in
          issueMeasuredAttestationStatement(
            state: fixture.state,
            challengerNonce: nonce,
            deviceIdentityCertificate: fixture.identityCertificate,
            transcriptStorage: transcript,
            quoteStorage: quote
          ) { transcriptBytes, quoteOutput in
            fixture.leafCDI.withUnsafeBytes { cdi in
              fixture.certificates.withUnsafeBytes { certificates in
                writeDiceEvidence(
                  cdi: cdi, certificates: certificates, transcript: transcriptBytes,
                  into: quoteOutput)
              }
            }
          }
        }
      })
    XCTAssertEqual(statement.quote, reference.quote)

    // The produced statement passes the independent verifier when the
    // identity certificate is bound to the chain root and the measurements
    // are the verifier's known software set.
    let catalog = try XCTUnwrap(AttestationMeasurementCatalog([fixture.measurements]))
    var verificationTranscript = [UInt8](repeating: 0, count: 512)
    XCTAssertTrue(
      verificationTranscript.withUnsafeMutableBytes { storage in
        validDiceBoundAttestation(
          statement,
          expectedNonce: nonce,
          trustedMeasurements: catalog,
          certifiedReleaseRoot: false,
          enrolledUserRoot: true,
          measuredDeveloperMode: false,
          measuredDebugImage: false,
          transcriptStorage: storage,
          identityPublicKey: { certificate, output in
            guard certificate.count == fixture.identityCertificate.count, output.count == 32
            else { return false }
            for index in 0..<32 { output[index] = certificate[2 + index] }
            return true
          },
          identityChainValid: { $0 == fixture.identityCertificate })
      })
  }

  func testMeasuredDiceObjectStatementResolvesObjectAndMatchesRawParity() throws {
    var fixture = try makeMeasuredDiceFixture()
    let custody = MeasuredDiceObjectCustody()
    let installed = try XCTUnwrap(custody.install(fixture.leafCDI))
    let rights = KernelKeyRights.sign | KernelKeyRights.publicKey
    var objectTranscriptStorage = [UInt8](repeating: 0, count: 512)
    var objectQuoteStorage = [UInt8](repeating: 0xA5, count: 256)

    let objectStatement = try XCTUnwrap(
      objectTranscriptStorage.withUnsafeMutableBytes { transcript in
        objectQuoteStorage.withUnsafeMutableBytes { quote in
          issueMeasuredDiceObject(
            fixture, custody: custody, object: installed.object, rights: rights,
            transcript: transcript, quote: quote)
        }
      })

    var rawTranscriptStorage = [UInt8](repeating: 0, count: 512)
    var rawQuoteStorage = [UInt8](repeating: 0, count: 256)
    let rawStatement = try XCTUnwrap(
      rawTranscriptStorage.withUnsafeMutableBytes { transcript in
        rawQuoteStorage.withUnsafeMutableBytes { quote in
          issueMeasuredDice(&fixture, transcript: transcript, quote: quote)
        }
      })
    XCTAssertEqual(objectStatement.quote, rawStatement.quote)
    XCTAssertEqual(objectStatement.bootMeasurements, fixture.measurements)
    XCTAssertEqual(objectStatement.identityCertificate, fixture.identityCertificate)
    XCTAssertEqual(objectStatement.quote.count, try XCTUnwrap(diceEvidenceByteCount(layers: 1)))
  }

  func testMeasuredDiceObjectStatementRequiresRightsAndCertifiedLeaf() throws {
    let fixture = try makeMeasuredDiceFixture()
    let custody = MeasuredDiceObjectCustody()
    let installed = try XCTUnwrap(custody.install(fixture.leafCDI))
    let publicOnly = try XCTUnwrap(
      custody.install(
        diceServiceCDI(120), maximumTypeRights: KernelKeyRights.publicKey))
    let intruder = try XCTUnwrap(custody.install(diceServiceCDI(121)))
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0xA5, count: 256)
    let originalQuote = quoteStorage

    for (object, rights) in [
      (installed.object, KernelKeyRights.sign),
      (installed.object, KernelKeyRights.publicKey),
      (publicOnly.object, KernelKeyRights.publicKey),
      (intruder.object, KernelKeyRights.sign | KernelKeyRights.publicKey),
    ] {
      let produced = transcriptStorage.withUnsafeMutableBytes { transcript in
        quoteStorage.withUnsafeMutableBytes { quote in
          issueMeasuredDiceObject(
            fixture, custody: custody, object: object, rights: rights,
            transcript: transcript, quote: quote)
        }
      }
      XCTAssertNil(produced)
      XCTAssertEqual(quoteStorage, originalQuote)
    }
  }

  func testMeasuredDiceObjectRetirementEndsSigningCustody() throws {
    let fixture = try makeMeasuredDiceFixture()
    let custody = MeasuredDiceObjectCustody()
    let installed = try XCTUnwrap(custody.install(fixture.leafCDI))
    let rights = KernelKeyRights.sign | KernelKeyRights.publicKey
    XCTAssertTrue(
      custody.objects.retire(installed.object, keyring: &custody.keyring)?.complete == true)

    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0xA5, count: 256)
    let originalQuote = quoteStorage
    let produced = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueMeasuredDiceObject(
          fixture, custody: custody, object: installed.object, rights: rights,
          transcript: transcript, quote: quote)
      }
    }
    XCTAssertNil(produced)
    XCTAssertEqual(quoteStorage, originalQuote)
    XCTAssertNil(custody.keyring.keyClass(of: installed.backend))
  }

  func testChainKeyMismatchMalformedCoverageAndDestroyedKeyWriteNoQuote() throws {
    var fixture = try makeMeasuredDiceFixture()
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0xA5, count: 256)
    let originalQuote = quoteStorage

    // A live signing key that is not the final certified subject cannot mint
    // evidence, even though it is a valid keyring key.
    let intruder = try XCTUnwrap(fixture.keyringOwner.install(diceServiceCDI(120)))
    var produced = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueMeasuredDice(&fixture, transcript: transcript, quote: quote, leafKey: intruder)
      }
    }
    XCTAssertNil(produced)
    XCTAssertEqual(quoteStorage, originalQuote)

    // Coverage counts are chain evidence, not decoration: one certificate
    // claiming only two of the five measurements is refused before signing.
    var shortCoverage = fixture.certificates
    shortCoverage[32] = 2
    produced = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        shortCoverage.withUnsafeBytes { certificates in
          issueMeasuredDice(
            &fixture, transcript: transcript, quote: quote, certificates: certificates)
        }
      }
    }
    XCTAssertNil(produced)
    XCTAssertEqual(quoteStorage, originalQuote)

    XCTAssertTrue(fixture.keyringOwner.keyring.destroy(fixture.leafKey))
    produced = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueMeasuredDice(&fixture, transcript: transcript, quote: quote)
      }
    }
    XCTAssertNil(produced)
    XCTAssertEqual(quoteStorage, originalQuote)
    XCTAssertTrue(fixture.keyringOwner.keyring.destroy(intruder))
  }

  func testCertificateOverlappingTranscriptScratchIsRefusedBeforeWriting() throws {
    var fixture = try makeMeasuredDiceFixture()
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 1)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<fixture.certificates.count {
      backing[index] = fixture.certificates[index]
    }
    let certificates = UnsafeRawBufferPointer(
      rebasing: backing[0..<fixture.certificates.count])
    // The transcript output starts inside the certificate chain. Writing the
    // transcript there would mutate the evidence being signed, so the
    // composition refuses before either scratch object is written.
    let transcript = UnsafeMutableRawBufferPointer(rebasing: backing[32..<512])
    var quote = [UInt8](repeating: 0xA5, count: 256)
    let before = Array(backing)
    let produced = quote.withUnsafeMutableBytes { quote in
      issueMeasuredDice(
        &fixture, transcript: transcript, quote: quote, certificates: certificates)
    }
    XCTAssertNil(produced)
    XCTAssertEqual(Array(backing), before)
    XCTAssertEqual(quote, [UInt8](repeating: 0xA5, count: 256))
  }

  func testUnreadyMeasurementStateProducesNoDiceStatement() throws {
    var fixture = try makeMeasuredDiceFixture()
    XCTAssertTrue(fixture.state.measureSoftRebootBootSet(bootSetDigest: diceServiceDigest(9)) { _ in true })
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0xA5, count: 256)
    let originalQuote = quoteStorage
    let produced = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueMeasuredDice(&fixture, transcript: transcript, quote: quote)
      }
    }
    XCTAssertNil(produced)
    XCTAssertEqual(quoteStorage, originalQuote)
  }

  func testMeasuredDiceIssuanceCostDoesNotGrowWithRequestHistory() throws {
    var fixture = try makeMeasuredDiceFixture()
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0, count: 256)
    var issued = 0

    func batch(_ count: Int) {
      for _ in 0..<count {
        let statement = transcriptStorage.withUnsafeMutableBytes { transcript in
          quoteStorage.withUnsafeMutableBytes { quote in
            issueMeasuredDice(&fixture, transcript: transcript, quote: quote)
          }
        }
        if statement != nil { issued += 1 }
      }
    }
    func best(_ body: () -> Void) -> UInt64 {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      return DispatchTime.now().uptimeNanoseconds - start
    }

    // The adapter keeps no request history. Ed25519 evidence generation is
    // intentionally constant-cost and expensive enough that one operation is
    // a measurable batch; interleaving early and late operations proves no
    // history-dependent growth without depending on the host's absolute
    // speed. The loose factor absorbs shared-machine load.
    var early = UInt64.max
    var late = UInt64.max
    for round in 0..<8 {
      let cost = best { batch(1) }
      if round < 2 {
        early = min(early, cost)
      } else if round >= 6 {
        late = min(late, cost)
      }
    }
    XCTAssertEqual(issued, 8)
    XCTAssertLessThan(late, early * 4)
  }
}
