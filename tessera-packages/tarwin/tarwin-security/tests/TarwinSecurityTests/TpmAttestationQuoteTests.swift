import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private func tpmMeasurement(_ seed: UInt64) -> Measurement256 {
  Measurement256(
    w0: seed, w1: seed &+ 0x1111, w2: seed &+ 0x2222, w3: seed &+ 0x3333)
}

private func tpmBootMeasurements(_ seed: UInt64 = 7) -> BootMeasurements {
  BootMeasurements(
    bootSet: tpmMeasurement(seed), bootConfiguration: tpmMeasurement(seed &+ 1),
    earlyProcesses: tpmMeasurement(seed &+ 2), systemSnapshot: tpmMeasurement(seed &+ 3),
    softRebootBootSet: tpmMeasurement(seed &+ 4))
}

final class TpmAttestationQuoteTests: XCTestCase {
  func testSHA256KnownAnswersAndStreaming() {
    XCTAssertEqual(sha256Bytes([]).map { String(format: "%02x", $0) }.joined(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(
      sha256Bytes(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined(),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let long = [UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000)
    XCTAssertEqual(
      sha256Bytes(long).map { String(format: "%02x", $0) }.joined(),
      "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")

    let message = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
    var streaming = SHA256()
    message.withUnsafeBytes { whole in
      streaming.update(UnsafeRawBufferPointer(rebasing: whole[0..<17]))
      streaming.update(UnsafeRawBufferPointer(rebasing: whole[17..<whole.count]))
    }
    var digest = [UInt8](repeating: 0, count: 32)
    digest.withUnsafeMutableBytes { streaming.finalize(into: $0) }
    XCTAssertEqual(
      digest.map { String(format: "%02x", $0) }.joined(),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
  }

  func testWellFormedQuoteBindsExactTranscriptMeasurementsAndSignatureBytes() {
    let measurements = tpmBootMeasurements()
    let transcript = Array("challenge transcript".utf8)
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    var seenAttestation: [UInt8] = []
    var seenSignature: [UInt8] = []
    XCTAssertTrue(
      tpmQuoteAccepted(fixture.quote, transcript: transcript, measurements: measurements) { attestation, signature in
        seenAttestation = Array(attestation)
        seenSignature = Array(signature)
        return true
      })
    XCTAssertEqual(seenAttestation, fixture.attestation)
    XCTAssertEqual(seenSignature, fixture.signature)
  }

  func testMalformedQuoteNeverReachesSignatureBackend() {
    let measurements = tpmBootMeasurements()
    let transcript: [UInt8] = [1, 2, 3]
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    var backendCalls = 0
    func rejected(_ quote: [UInt8], transcript mutatedTranscript: [UInt8]? = nil, measurements mutatedMeasurements: BootMeasurements? = nil) -> Bool {
      tpmQuoteAccepted(
        quote, transcript: mutatedTranscript ?? transcript,
        measurements: mutatedMeasurements ?? measurements) { _, _ in
          backendCalls += 1
          return true
        }
    }

    XCTAssertFalse(rejected(Array(fixture.quote.dropLast())))
    XCTAssertFalse(rejected(fixture.quote + [0]))
    XCTAssertFalse(rejected(Array(fixture.quote.dropFirst(2))))
    var emptySignature = fixture.quote
    emptySignature.removeLast(fixture.signature.count)
    XCTAssertFalse(rejected(emptySignature))
    XCTAssertFalse(rejected(fixture.quote, transcript: [1, 2, 4]))
    XCTAssertFalse(rejected(fixture.quote, measurements: tpmBootMeasurements(88)))

    for offset in [0, 4, 6] {
      var bad = fixture.quote
      bad[2 + offset] ^= 1
      XCTAssertFalse(rejected(bad), "structural byte at attestation offset \(offset) must reject")
    }

    // PCR selection is exactly SHA-256 PCRs 8 through 12: no extra PCR, no
    // omitted PCR and no other bank is accepted even when the signature is
    // otherwise valid.
    let selectionOffset = 2 + (4 + 2 + 2 + 34 + 2 + 32 + 17 + 8) + 4 + 2 + 1
    var badSelection = fixture.quote
    badSelection[selectionOffset + 1] = 0x3f
    XCTAssertFalse(rejected(badSelection))
    badSelection = fixture.quote
    badSelection[selectionOffset + 1] = 0x1e
    XCTAssertFalse(rejected(badSelection))
    badSelection = fixture.quote
    badSelection[selectionOffset - 3] = 0x0c
    XCTAssertFalse(rejected(badSelection))
    XCTAssertEqual(backendCalls, 0)
  }

  func testSignatureBackendFailureRejectsAfterCompleteQuoteValidation() {
    let measurements = tpmBootMeasurements()
    let transcript: [UInt8] = [9, 8, 7]
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    var backendCalls = 0
    XCTAssertFalse(
      tpmQuoteAccepted(fixture.quote, transcript: transcript, measurements: measurements) { attestation, signature in
        backendCalls += 1
        XCTAssertEqual(Array(attestation), fixture.attestation)
        XCTAssertEqual(Array(signature), fixture.signature)
        return false
      })
    XCTAssertEqual(backendCalls, 1)
  }

  func testTpmBoundAttestationComposesGenericPolicyAndExactQuote() throws {
    let measurements = tpmBootMeasurements()
    let nonce: [UInt8] = (0..<attestationNonceMinimumBytes).map { UInt8(9 + $0) }
    let certificate: [UInt8] = [1, 2, 3, 4]
    let mode = InstallationMode(kind: .standard, developerMode: true, debugImage: false)
    let transcriptBytes = try XCTUnwrap(
      attestationTranscriptByteCount(nonceBytes: nonce.count, identityCertificateBytes: certificate.count))
    var transcriptStorage = [UInt8](repeating: 0, count: transcriptBytes)
    let transcriptCount = try XCTUnwrap(
      transcriptStorage.withUnsafeMutableBytes { output in
        nonce.withUnsafeBytes { nonceBytes in
          certificate.withUnsafeBytes { certificateBytes in
            writeAttestationTranscript(
              measurements: measurements, nonce: nonceBytes,
              identityCertificate: certificateBytes, mode: mode, into: output)
          }
        }
      })
    let transcript = Array(transcriptStorage[0..<transcriptCount])
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    let statement = AttestationStatement(
      bootMeasurements: measurements, nonce: nonce, identityCertificate: certificate,
      quote: fixture.quote, mode: mode)
    let catalog = try XCTUnwrap(AttestationMeasurementCatalog([measurements]))
    var quoteBackendCalls = 0
    let accepted = transcriptStorage.withUnsafeMutableBytes { scratch in
      validTpmBoundAttestation(
        statement, expectedNonce: nonce, trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        transcriptStorage: scratch,
        quoteSignatureValid: { identity, attestation, signature in
          quoteBackendCalls += 1
          return identity == certificate && Array(attestation) == fixture.attestation
            && Array(signature) == fixture.signature
        },
        identityChainValid: { $0 == certificate })
    }
    XCTAssertTrue(accepted)
    XCTAssertEqual(quoteBackendCalls, 1)

    let wrongModeStatement = AttestationStatement(
      bootMeasurements: measurements, nonce: nonce, identityCertificate: certificate,
      quote: fixture.quote, mode: InstallationMode(kind: .standard, developerMode: false, debugImage: false))
    quoteBackendCalls = 0
    let rejected = transcriptStorage.withUnsafeMutableBytes { scratch in
      validTpmBoundAttestation(
        wrongModeStatement, expectedNonce: nonce, trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        transcriptStorage: scratch,
        quoteSignatureValid: { _, _, _ in
          quoteBackendCalls += 1
          return true
        },
        identityChainValid: { _ in true })
    }
    XCTAssertFalse(rejected)
    XCTAssertEqual(quoteBackendCalls, 0)
  }
}
