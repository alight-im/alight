import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private func tpmCommandMeasurement(_ seed: UInt64) -> Measurement256 {
  Measurement256(
    w0: seed, w1: seed &+ 0x1111, w2: seed &+ 0x2222, w3: seed &+ 0x3333)
}

private func tpmBootMeasurements(_ seed: UInt64 = 7) -> BootMeasurements {
  BootMeasurements(
    bootSet: tpmCommandMeasurement(seed),
    bootConfiguration: tpmCommandMeasurement(seed &+ 1),
    earlyProcesses: tpmCommandMeasurement(seed &+ 2),
    systemSnapshot: tpmCommandMeasurement(seed &+ 3),
    softRebootBootSet: tpmCommandMeasurement(seed &+ 4))
}

private func tpmQuoteTestRSASignature(_ signature: [UInt8]) -> [UInt8] {
  var result: [UInt8] = []
  appendBE16(0x0014, to: &result)
  appendBE16(0x000b, to: &result)
  appendBE16(signature.count, to: &result)
  result.append(contentsOf: signature)
  return result
}

private func tpmQuoteTestECDSASignature(r: [UInt8], s: [UInt8]) -> [UInt8] {
  var result: [UInt8] = []
  appendBE16(0x0018, to: &result)
  appendBE16(0x000b, to: &result)
  appendBE16(r.count, to: &result)
  result.append(contentsOf: r)
  appendBE16(s.count, to: &result)
  result.append(contentsOf: s)
  return result
}

private func tpmQuoteTestResponse(attestation: [UInt8], signature: [UInt8]) -> [UInt8] {
  var parameters: [UInt8] = []
  appendBE16(attestation.count, to: &parameters)
  parameters.append(contentsOf: attestation)
  parameters.append(contentsOf: signature)

  var response: [UInt8] = []
  appendBE16(0x8002, to: &response)
  appendBE32(UInt32(10 + 4 + parameters.count + 5), to: &response)
  appendBE32(0, to: &response)
  appendBE32(UInt32(parameters.count), to: &response)
  response.append(contentsOf: parameters)
  response.append(contentsOf: [0, 0, 0, 0, 0])
  return response
}

private func tpmQuoteTestBlob(attestation: [UInt8], signature: [UInt8]) -> [UInt8] {
  var blob: [UInt8] = []
  appendBE16(attestation.count, to: &blob)
  blob.append(contentsOf: attestation)
  appendBE16(signature.count, to: &blob)
  blob.append(contentsOf: signature)
  return blob
}

private func tpmQuoteDecode(
  _ response: [UInt8], outputCount: Int
) -> (count: Int?, output: [UInt8]) {
  var output = [UInt8](repeating: 0xa5, count: outputCount)
  let count = response.withUnsafeBytes { responseBytes in
    output.withUnsafeMutableBytes { outputBytes in
      decodeTarwinTpmQuoteResponse(responseBytes, into: outputBytes)
    }
  }
  return (count, output)
}

final class TpmQuoteCommandTests: XCTestCase {
  func testQuoteCommandIsCanonicalTranscriptBoundCommand() {
    let transcript = Array("canonical attestation transcript".utf8)
    let digest = sha256Bytes(transcript)
    var expected: [UInt8] = []
    appendBE16(0x8002, to: &expected)
    appendBE32(74, to: &expected)
    appendBE32(0x0000_0158, to: &expected)
    appendBE32(0x8100_0042, to: &expected)
    appendBE32(9, to: &expected)
    appendBE32(0x4000_0009, to: &expected)
    appendBE16(0, to: &expected)
    expected.append(0)
    appendBE16(0, to: &expected)
    appendBE16(32, to: &expected)
    expected.append(contentsOf: digest)
    appendBE16(0x0016, to: &expected)
    appendBE16(0x000b, to: &expected)
    appendBE32(1, to: &expected)
    appendBE16(0x000b, to: &expected)
    expected.append(contentsOf: [2, 0, 0x1f])

    var output = [UInt8](repeating: 0, count: 96)
    let count = transcript.withUnsafeBytes { transcriptBytes in
      output.withUnsafeMutableBytes { outputBytes in
        encodeTarwinTpmQuoteCommand(
          signerHandle: 0x8100_0042, transcript: transcriptBytes,
          scheme: .rsaPSS(.sha256), into: outputBytes)
      }
    }
    XCTAssertEqual(count, tarwinTpmQuoteCommandByteCount())
    XCTAssertEqual(Array(output[0..<expected.count]), expected)
    XCTAssertTrue(output[expected.count...].allSatisfy { $0 == 0 })
  }

  func testQuoteCommandRefusesBadHandleShortOutputAndOverlapBeforeWriting() {
    let transcript = Array("input".utf8)
    for handle in [UInt32(0), 0x0000_0008, 0x0100_0000, 0x4000_0009, 0x8200_0000] {
      var output = [UInt8](repeating: 0x5c, count: tarwinTpmQuoteCommandByteCount())
      let count = transcript.withUnsafeBytes { input in
        output.withUnsafeMutableBytes { outputBytes in
          encodeTarwinTpmQuoteCommand(
            signerHandle: handle, transcript: input,
            scheme: .ecdsa(.sha256), into: outputBytes)
        }
      }
      XCTAssertNil(count)
      XCTAssertTrue(output.allSatisfy { $0 == 0x5c })
    }

    var short = [UInt8](repeating: 0x5c, count: tarwinTpmQuoteCommandByteCount() - 1)
    let shortCount = transcript.withUnsafeBytes { input in
      short.withUnsafeMutableBytes { output in
        encodeTarwinTpmQuoteCommand(
          signerHandle: 0x8000_0000, transcript: input,
          scheme: .rsassa(.sha256), into: output)
      }
    }
    XCTAssertNil(shortCount)
    XCTAssertTrue(short.allSatisfy { $0 == 0x5c })

    var backing = [UInt8](repeating: 0x31, count: 128)
    let overlapped = backing.withUnsafeMutableBytes { whole in
      guard let base = whole.baseAddress else { return Int?.none }
      let input = UnsafeRawBufferPointer(start: base, count: 20)
      let output = UnsafeMutableRawBufferPointer(start: base + 10, count: 74)
      return encodeTarwinTpmQuoteCommand(
        signerHandle: 0x8100_0001, transcript: input,
        scheme: .rsassa(.sha384), into: output)
    }
    XCTAssertNil(overlapped)
    XCTAssertTrue(backing.allSatisfy { $0 == 0x31 })

    let adjacent = backing.withUnsafeMutableBytes { whole in
      guard let base = whole.baseAddress else { return Int?.none }
      let input = UnsafeRawBufferPointer(start: base, count: 20)
      let output = UnsafeMutableRawBufferPointer(start: base + 20, count: 74)
      return encodeTarwinTpmQuoteCommand(
        signerHandle: 0x8100_0001, transcript: input,
        scheme: .rsassa(.sha384), into: output)
    }
    XCTAssertEqual(adjacent, 74)
  }

  func testQuoteCommandEncodesAdmittedSchemeAndHashSelectors() {
    let transcript: [UInt8] = [1, 2, 3]
    let cases: [(TarwinTpmSignatureScheme, [UInt8])] = [
      (.rsassa(.sha384), [0, 0x14, 0, 0x0c]),
      (.rsaPSS(.sha512), [0, 0x16, 0, 0x0d]),
      (.ecdsa(.sha256), [0, 0x18, 0, 0x0b]),
    ]
    for (scheme, expectedScheme) in cases {
      var output = [UInt8](repeating: 0, count: tarwinTpmQuoteCommandByteCount())
      let count = transcript.withUnsafeBytes { input in
        output.withUnsafeMutableBytes { outputBytes in
          encodeTarwinTpmQuoteCommand(
            signerHandle: 0x8000_0001, transcript: input, scheme: scheme, into: outputBytes)
        }
      }
      XCTAssertEqual(count, tarwinTpmQuoteCommandByteCount())
      XCTAssertEqual(Array(output[61..<65]), expectedScheme)
    }
  }

  func testQuoteResponseDecodesToCanonicalBlobAndQuoteParts() throws {
    let measurements = tpmBootMeasurements(19)
    let transcript = Array("response transcript".utf8)
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    let signature = tpmQuoteTestRSASignature([0xaa, 0xbb, 0xcc, 0xdd])
    let response = tpmQuoteTestResponse(
      attestation: fixture.attestation, signature: signature)
    let decoded = tpmQuoteDecode(response, outputCount: 256)
    let count = try XCTUnwrap(decoded.count)
    let expected = tpmQuoteTestBlob(
      attestation: fixture.attestation, signature: signature)
    XCTAssertEqual(Array(decoded.output[0..<count]), expected)
    XCTAssertTrue(decoded.output[count...].allSatisfy { $0 == 0xa5 })

    let parts = try expected.withUnsafeBytes { bytes in
      try XCTUnwrap(tarwinTpmQuoteParts(bytes))
    }
    XCTAssertEqual(Array(expected[parts.attestation]), fixture.attestation)
    XCTAssertEqual(Array(expected[parts.signature]), signature)
  }

  func testQuoteResponseVerifierAcceptsDecodedEvidence() {
    let measurements = tpmBootMeasurements(23)
    let transcript = Array("round trip transcript".utf8)
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    let signature = tpmQuoteTestECDSASignature(r: [1, 2, 3], s: [4, 5])
    let decoded = tpmQuoteDecode(
      tpmQuoteTestResponse(attestation: fixture.attestation, signature: signature),
      outputCount: 256)
    guard let count = decoded.count else {
      XCTFail("well-formed quote response refused")
      return
    }
    let quote = Array(decoded.output[0..<count])
    XCTAssertTrue(
      tpmQuoteAccepted(quote, transcript: transcript, measurements: measurements) { attestation, receivedSignature in
        Array(attestation) == fixture.attestation && Array(receivedSignature) == signature
      })
  }

  func testMalformedQuoteResponsesWriteNothing() {
    let measurements = tpmBootMeasurements()
    let fixture = makeTpmQuoteFixture(transcript: [1, 2, 3], measurements: measurements)
    let signature = tpmQuoteTestRSASignature([9, 8, 7])
    let valid = tpmQuoteTestResponse(attestation: fixture.attestation, signature: signature)
    var invalidResponses: [[UInt8]] = []
    invalidResponses.append(Array(valid.dropLast()))
    invalidResponses.append(valid + [0])
    invalidResponses.append(valid.enumerated().map { index, byte in
      index == 0 ? UInt8(0x81) : byte
    })
    invalidResponses.append(valid.enumerated().map { index, byte in
      index == 9 ? UInt8(1) : byte
    })
    invalidResponses.append(valid.enumerated().map { index, byte in
      index == valid.count - 3 ? UInt8(1) : byte
    })
    var badAttestationLength = valid
    badAttestationLength[14] = 0xff
    badAttestationLength[15] = 0xff
    invalidResponses.append(badAttestationLength)
    var badScheme = valid
    let signatureStart = 14 + 2 + fixture.attestation.count
    badScheme[signatureStart] = 0
    badScheme[signatureStart + 1] = 0x15
    invalidResponses.append(badScheme)
    var sha1Signature = valid
    sha1Signature[signatureStart + 2] = 0
    sha1Signature[signatureStart + 3] = 4
    invalidResponses.append(sha1Signature)
    var truncatedSignature = valid
    truncatedSignature[signatureStart + 4] = 0xff
    truncatedSignature[signatureStart + 5] = 0xff
    invalidResponses.append(truncatedSignature)
    var wrongParameterSize = valid
    wrongParameterSize[13] ^= 1
    invalidResponses.append(wrongParameterSize)
    invalidResponses.append(tpmQuoteTestResponse(
      attestation: fixture.attestation, signature: tpmQuoteTestRSASignature([])))
    var missingS: [UInt8] = []
    appendBE16(0x0018, to: &missingS)
    appendBE16(0x000b, to: &missingS)
    appendBE16(1, to: &missingS)
    missingS.append(7)
    invalidResponses.append(tpmQuoteTestResponse(
      attestation: fixture.attestation, signature: missingS))

    for invalid in invalidResponses {
      let decoded = tpmQuoteDecode(invalid, outputCount: 256)
      XCTAssertNil(decoded.count)
      XCTAssertTrue(decoded.output.allSatisfy { $0 == 0xa5 })
    }

    let short = tpmQuoteDecode(valid, outputCount: 8)
    XCTAssertNil(short.count)
    XCTAssertTrue(short.output.allSatisfy { $0 == 0xa5 })
  }

  func testQuoteResponseDecodeRefusesOverlappingResponseAndOutputBeforeWriting() {
    let measurements = tpmBootMeasurements()
    let fixture = makeTpmQuoteFixture(transcript: [4, 5, 6], measurements: measurements)
    let signature = tpmQuoteTestRSASignature([1])
    let response = tpmQuoteTestResponse(attestation: fixture.attestation, signature: signature)
    var backing = response + [UInt8](repeating: 0x77, count: 256)
    let decoded = backing.withUnsafeMutableBytes { whole in
      guard let base = whole.baseAddress else { return Int?.none }
      let input = UnsafeRawBufferPointer(start: base, count: response.count)
      let output = UnsafeMutableRawBufferPointer(start: base + 20, count: 200)
      return decodeTarwinTpmQuoteResponse(input, into: output)
    }
    XCTAssertNil(decoded)
    XCTAssertEqual(Array(backing[0..<response.count]), response)
    XCTAssertTrue(backing[response.count...].allSatisfy { $0 == 0x77 })
  }
}
