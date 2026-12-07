import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private func wireMeasurement(_ seed: UInt64) -> Measurement256 {
  Measurement256(w0: seed, w1: seed &+ 0x10, w2: seed &+ 0x20, w3: seed &+ 0x30)
}

private func wireBootMeasurements(_ seed: UInt64 = 1) -> BootMeasurements {
  BootMeasurements(
    bootSet: wireMeasurement(seed),
    bootConfiguration: wireMeasurement(seed &+ 1),
    earlyProcesses: wireMeasurement(seed &+ 2),
    systemSnapshot: wireMeasurement(seed &+ 3),
    softRebootBootSet: wireMeasurement(seed &+ 4))
}

private func wireNonce(_ seed: UInt8 = 1) -> [UInt8] {
  (0..<attestationNonceMinimumBytes).map { seed &+ UInt8($0) }
}

private func wireStatement() -> AttestationStatement {
  AttestationStatement(
    bootMeasurements: wireBootMeasurements(),
    nonce: wireNonce(7),
    identityCertificate: [0x30, 0x31, 0x32, 0x33],
    quote: [0x90, 0x91, 0x92],
    mode: InstallationMode(kind: .standard, developerMode: true, debugImage: false))
}

private func encodeWireStatement(_ statement: AttestationStatement = wireStatement()) -> [UInt8] {
  let count = attestationStatementWireByteCount(
    nonceBytes: statement.nonce.count,
    identityCertificateBytes: statement.identityCertificate.count,
    quoteBytes: statement.quote.count)!
  var output = [UInt8](repeating: 0, count: count)
  let written = output.withUnsafeMutableBytes { bytes in
    writeAttestationStatementWire(statement, into: bytes)
  }
  XCTAssertEqual(written, count)
  return output
}

private func canonicalTranscriptBytes(
  of statement: AttestationStatement
) -> [UInt8] {
  let count = attestationTranscriptByteCount(
    nonceBytes: statement.nonce.count,
    identityCertificateBytes: statement.identityCertificate.count)!
  var output = [UInt8](repeating: 0, count: count)
  let written = output.withUnsafeMutableBytes { storage in
    statement.nonce.withUnsafeBytes { nonce in
      statement.identityCertificate.withUnsafeBytes { certificate in
        writeAttestationTranscript(
          measurements: statement.bootMeasurements,
          nonce: nonce,
          identityCertificate: certificate,
          mode: statement.mode,
          into: storage)
      }
    }
  }
  XCTAssertEqual(written, count)
  return output
}

final class AttestationStatementWireTests: XCTestCase {
  func testRoundTripPreservesEvidenceAndUsesOneCanonicalLayout() throws {
    let statement = wireStatement()
    let wire = encodeWireStatement(statement)
    XCTAssertEqual(wire.count, attestationStatementWireFixedBytes + 16 + 4 + 3)
    XCTAssertEqual(Array(wire[0..<4]), Array("TAS1".utf8))
    XCTAssertEqual(wire[4], 1, "standard installation kind")
    XCTAssertEqual(wire[5], 1, "developer mode without debug image")
    XCTAssertEqual(Array(wire[6..<8]), [0, 0])
    XCTAssertEqual(Array(wire[8..<20]), [16, 0, 0, 0, 4, 0, 0, 0, 3, 0, 0, 0])
    XCTAssertEqual(Array(wire[20..<24]), [0, 0, 0, 0])

    // Measurements use the same little-endian u64 word order as the signed
    // transcript. These bytes are the envelope contract, not implementation
    // tuning.
    XCTAssertEqual(Array(wire[24..<32]), [1, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(wire[32..<40]), [17, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(wire[184..<200]), statement.nonce)
    XCTAssertEqual(Array(wire[200..<204]), statement.identityCertificate)
    XCTAssertEqual(Array(wire[204..<207]), statement.quote)

    let parsed = try XCTUnwrap(parseAttestationStatementWire(wire.withUnsafeBytes { $0 }))
    XCTAssertEqual(parsed.bootMeasurements, statement.bootMeasurements)
    XCTAssertEqual(parsed.nonce, statement.nonce)
    XCTAssertEqual(parsed.identityCertificate, statement.identityCertificate)
    XCTAssertEqual(parsed.quote, statement.quote)
    XCTAssertEqual(parsed.mode, statement.mode)
  }

  func testParsedStatementReconstructsTheSameSignedTranscript() throws {
    let statement = wireStatement()
    let wire = encodeWireStatement(statement)
    let parsed = try XCTUnwrap(parseAttestationStatementWire(wire.withUnsafeBytes { $0 }))
    XCTAssertEqual(canonicalTranscriptBytes(of: parsed), canonicalTranscriptBytes(of: statement))
  }

  func testParserOwnsImmutableEvidenceCopies() throws {
    var wire = encodeWireStatement()
    let parsed = try XCTUnwrap(parseAttestationStatementWire(wire.withUnsafeBytes { $0 }))
    wire[184] ^= 0xff
    wire[200] ^= 0xff
    wire[204] ^= 0xff
    XCTAssertEqual(parsed.nonce, wireNonce(7))
    XCTAssertEqual(parsed.identityCertificate, [0x30, 0x31, 0x32, 0x33])
    XCTAssertEqual(parsed.quote, [0x90, 0x91, 0x92])
  }

  func testParserRejectsNoncanonicalShapeWithoutPartialEvidence() {
    let valid = encodeWireStatement()
    func rejected(_ mutate: (inout [UInt8]) -> Void, file: StaticString = #filePath, line: UInt = #line) {
      var mutated = valid
      mutate(&mutated)
      XCTAssertNil(
        parseAttestationStatementWire(mutated.withUnsafeBytes { $0 }),
        file: file, line: line)
    }

    rejected { $0[0] = 0 }
    rejected { $0[3] = 0x32 }
    rejected { $0[4] = 2 }
    rejected { $0[5] |= 4 }
    rejected { $0[6] = 1 }
    rejected { $0[7] = 1 }
    rejected { $0[20] = 1 }
    rejected { $0[8] = 15 }  // nonce below transcript policy
    rejected { $0[12] = 0 }  // empty identity certificate is not evidence
    rejected { $0[16] = 0 }  // empty quote is not evidence
    rejected { $0[8] = 17 }  // length arithmetic no longer matches the bytes
    rejected { _ = $0.removeLast() }
    rejected { $0.append(0) }
  }

  func testWriterRefusesShortOrInvalidOutputBeforeWriting() {
    let statement = wireStatement()
    let count = attestationStatementWireByteCount(
      nonceBytes: statement.nonce.count,
      identityCertificateBytes: statement.identityCertificate.count,
      quoteBytes: statement.quote.count)!
    var short = [UInt8](repeating: 0xa5, count: count - 1)
    let shortWrite = short.withUnsafeMutableBytes { output in
      writeAttestationStatementWire(statement, into: output)
    }
    XCTAssertNil(shortWrite)
    XCTAssertEqual(short, [UInt8](repeating: 0xa5, count: count - 1))

    var invalidNonceStatement = statement
    invalidNonceStatement = AttestationStatement(
      bootMeasurements: statement.bootMeasurements,
      nonce: Array(statement.nonce.dropFirst()),
      identityCertificate: statement.identityCertificate,
      quote: statement.quote,
      mode: statement.mode)
    var output = [UInt8](repeating: 0xa5, count: count)
    let invalidWrite = output.withUnsafeMutableBytes { bytes in
      writeAttestationStatementWire(invalidNonceStatement, into: bytes)
    }
    XCTAssertNil(invalidWrite)
    XCTAssertEqual(output, [UInt8](repeating: 0xa5, count: count))
  }

  func testWriterProvesInputOutputDisjointnessBeforeWriting() throws {
    let measurements = wireBootMeasurements()
    let mode = InstallationMode(kind: .certified, developerMode: false, debugImage: false)
    let certificate: [UInt8] = [1, 2, 3]
    let quote: [UInt8] = [4, 5]
    let count = try XCTUnwrap(
      attestationStatementWireByteCount(
        nonceBytes: attestationNonceMinimumBytes,
        identityCertificateBytes: certificate.count,
        quoteBytes: quote.count))

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: count + 32, alignment: 8)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0xa5)
    for index in 0..<attestationNonceMinimumBytes { backing[index] = UInt8(index + 1) }
    let nonce = UnsafeRawBufferPointer(rebasing: backing[0..<attestationNonceMinimumBytes])
    let overlappingOutput = UnsafeMutableRawBufferPointer(
      start: backing.baseAddress!.advanced(by: 8), count: count)
    let overlappingWrite = certificate.withUnsafeBytes { certificateBytes in
      quote.withUnsafeBytes { quoteBytes in
        writeAttestationStatementWire(
          measurements: measurements,
          nonce: nonce,
          identityCertificate: certificateBytes,
          quote: quoteBytes,
          mode: mode,
          into: overlappingOutput)
      }
    }
    XCTAssertNil(overlappingWrite)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: backing[16..<64])), [UInt8](repeating: 0xa5, count: 48))
  }

  func testWriterAdmitsEndToStartInputAndOutput() throws {
    let measurements = wireBootMeasurements()
    let mode = InstallationMode(kind: .certified, developerMode: false, debugImage: false)
    let certificate: [UInt8] = [1, 2, 3]
    let quote: [UInt8] = [4, 5]
    let count = try XCTUnwrap(
      attestationStatementWireByteCount(
        nonceBytes: attestationNonceMinimumBytes,
        identityCertificateBytes: certificate.count,
        quoteBytes: quote.count))

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: count + 16, alignment: 8)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<attestationNonceMinimumBytes { backing[index] = UInt8(index + 1) }
    let nonce = UnsafeRawBufferPointer(rebasing: backing[0..<attestationNonceMinimumBytes])
    let output = UnsafeMutableRawBufferPointer(
      start: backing.baseAddress!.advanced(by: attestationNonceMinimumBytes), count: count)
    let written = certificate.withUnsafeBytes { certificateBytes in
      quote.withUnsafeBytes { quoteBytes in
        writeAttestationStatementWire(
          measurements: measurements,
          nonce: nonce,
          identityCertificate: certificateBytes,
          quote: quoteBytes,
          mode: mode,
          into: output)
      }
    }
    XCTAssertEqual(written, count)
    let wire = UnsafeRawBufferPointer(start: output.baseAddress, count: count)
    let parsed = try XCTUnwrap(parseAttestationStatementWire(wire))
    XCTAssertEqual(parsed.nonce, Array(1...UInt8(attestationNonceMinimumBytes)))
  }

  func testIssueAttestationStatementWireProducesVerifiableEnvelope() throws {
    let measurements = wireBootMeasurements(31)
    let nonce = wireNonce(21)
    let certificate: [UInt8] = [0x30, 0x31, 0x32, 0x33]
    let mode = InstallationMode(kind: .standard, developerMode: true, debugImage: false)
    let transcriptCount = try XCTUnwrap(
      attestationTranscriptByteCount(
        nonceBytes: nonce.count, identityCertificateBytes: certificate.count))
    var transcriptStorage = [UInt8](repeating: 0, count: transcriptCount)
    var quoteStorage = [UInt8](repeating: 0, count: 512)
    let outputCount = try XCTUnwrap(
      attestationStatementWireByteCount(
        nonceBytes: nonce.count, identityCertificateBytes: certificate.count,
        quoteBytes: quoteStorage.count))
    var output = [UInt8](repeating: 0xa5, count: outputCount)
    var backendCalls = 0
    var backendSawCanonicalTranscript = false
    var fixtureQuote: [UInt8] = []

    let written = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        output.withUnsafeMutableBytes { envelope in
          issueAttestationStatementWire(
            currentMeasurements: measurements,
            challengerNonce: nonce,
            deviceIdentityCertificate: certificate,
            installation: mode,
            transcriptStorage: transcript,
            quoteStorage: quote,
            into: envelope) { transcriptBytes, quoteOutput in
              backendCalls += 1
              let expected = canonicalTranscriptBytes(of: AttestationStatement(
                bootMeasurements: measurements,
                nonce: nonce,
                identityCertificate: certificate,
                quote: [1],
                mode: mode))
              backendSawCanonicalTranscript = Array(transcriptBytes) == expected
              let fixture = makeTpmQuoteFixture(
                transcript: Array(transcriptBytes), measurements: measurements)
              fixtureQuote = fixture.quote
              guard fixture.quote.count <= quoteOutput.count else { return nil }
              for index in 0..<fixture.quote.count { quoteOutput[index] = fixture.quote[index] }
              return fixture.quote.count
            }
        }
      }
    }

    let count = try XCTUnwrap(written)
    XCTAssertEqual(backendCalls, 1)
    XCTAssertTrue(backendSawCanonicalTranscript)
    XCTAssertEqual(count, attestationStatementWireFixedBytes + nonce.count + certificate.count + fixtureQuote.count)
    let wire = Array(output[0..<count])
    let parsed = try XCTUnwrap(parseAttestationStatementWire(wire.withUnsafeBytes { $0 }))
    XCTAssertEqual(parsed.bootMeasurements, measurements)
    XCTAssertEqual(parsed.nonce, nonce)
    XCTAssertEqual(parsed.identityCertificate, certificate)
    XCTAssertEqual(parsed.quote, fixtureQuote)
    XCTAssertEqual(parsed.mode, mode)

    let catalog = try XCTUnwrap(AttestationMeasurementCatalog([measurements]))
    var signatureCalls = 0
    var identityCalls = 0
    let accepted = transcriptStorage.withUnsafeMutableBytes { scratch in
      validTpmAttestationStatementWire(
        wire.withUnsafeBytes { $0 },
        expectedNonce: nonce,
        trustedMeasurements: catalog,
        certifiedReleaseRoot: false,
        enrolledUserRoot: true,
        measuredDeveloperMode: true,
        measuredDebugImage: false,
        transcriptStorage: scratch,
        quoteSignatureValid: { identity, _, _ in
          signatureCalls += 1
          return identity == certificate
        },
        identityChainValid: { identity in
          identityCalls += 1
          return identity == certificate
        })
    }
    XCTAssertTrue(accepted)
    XCTAssertEqual(signatureCalls, 1)
    XCTAssertEqual(identityCalls, 1)
  }

  func testIssueWirePreflightFailureWritesNoOutputAndNeverInvokesBackend() throws {
    let measurements = wireBootMeasurements(32)
    let nonce = wireNonce(22)
    let certificate: [UInt8] = [1, 2, 3]
    let mode = InstallationMode(kind: .certified, developerMode: false, debugImage: false)
    var transcriptStorage = [UInt8](repeating: 0, count: 256)
    var quoteStorage = [UInt8](repeating: 0, count: 128)
    let maximumCount = try XCTUnwrap(
      attestationStatementWireByteCount(
        nonceBytes: nonce.count, identityCertificateBytes: certificate.count,
        quoteBytes: quoteStorage.count))
    var output = [UInt8](repeating: 0xa5, count: maximumCount - 1)
    var backendCalls = 0
    let written = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        output.withUnsafeMutableBytes { envelope in
          issueAttestationStatementWire(
            currentMeasurements: measurements,
            challengerNonce: nonce,
            deviceIdentityCertificate: certificate,
            installation: mode,
            transcriptStorage: transcript,
            quoteStorage: quote,
            into: envelope) { _, _ in
              backendCalls += 1
              return 1
            }
        }
      }
    }
    XCTAssertNil(written)
    XCTAssertEqual(backendCalls, 0)
    XCTAssertEqual(output, [UInt8](repeating: 0xa5, count: maximumCount - 1))
  }

  func testIssueWireOverlapRefusalWritesNoOutputAndNeverInvokesBackend() throws {
    let measurements = wireBootMeasurements(33)
    let nonce = wireNonce(23)
    let certificate: [UInt8] = [1, 2, 3]
    let mode = InstallationMode(kind: .certified, developerMode: false, debugImage: false)
    var transcriptStorage = [UInt8](repeating: 0, count: 256)
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0xa5)
    let quoteStorage = UnsafeMutableRawBufferPointer(rebasing: backing[0..<128])
    let output = UnsafeMutableRawBufferPointer(rebasing: backing[64..<768])
    var backendCalls = 0
    let written = transcriptStorage.withUnsafeMutableBytes { transcript in
      issueAttestationStatementWire(
        currentMeasurements: measurements,
        challengerNonce: nonce,
        deviceIdentityCertificate: certificate,
        installation: mode,
        transcriptStorage: transcript,
        quoteStorage: quoteStorage,
        into: output) { _, _ in
          backendCalls += 1
          return 1
        }
    }
    XCTAssertNil(written)
    XCTAssertEqual(backendCalls, 0)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: backing[0..<1024])), [UInt8](repeating: 0xa5, count: 1024))
  }

  func testMalformedWireReachesNoVerificationCallback() throws {
    var wire = encodeWireStatement()
    wire[5] |= 0x80
    let measurements = wireBootMeasurements()
    let catalog = try XCTUnwrap(AttestationMeasurementCatalog([measurements]))
    var transcriptStorage = [UInt8](repeating: 0, count: 256)
    var calls = 0
    let accepted = transcriptStorage.withUnsafeMutableBytes { scratch in
      validAttestationStatementWire(
        wire.withUnsafeBytes { $0 },
        expectedNonce: wireNonce(7),
        trustedMeasurements: catalog,
        certifiedReleaseRoot: false,
        enrolledUserRoot: true,
        measuredDeveloperMode: true,
        measuredDebugImage: false,
        transcriptStorage: scratch,
        quoteValid: { _, _ in
          calls += 1
          return true
        },
        identityChainValid: { _ in
          calls += 1
          return true
        })
    }
    XCTAssertFalse(accepted)
    XCTAssertEqual(calls, 0)
  }
}
