import KCore
import TarwinAttest
import TarwinBoot
import TarwinSecurity
import TarwinSecurityService
import XCTest
@testable import TarwinAttestService

private func quoteIssueBE16(_ value: Int, into bytes: inout [UInt8]) {
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  bytes.append(UInt8(truncatingIfNeeded: value))
}

private func quoteIssueBE32(_ value: UInt32, into bytes: inout [UInt8]) {
  for shift in stride(from: 24, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}

private func quoteIssueSHA256(_ bytes: [UInt8]) -> [UInt8] {
  bytes.withUnsafeBytes { input in
    var output = [UInt8](repeating: 0, count: 32)
    output.withUnsafeMutableBytes { sha256(input, into: $0) }
    return output
  }
}

private func quoteIssueSignature(_ signature: [UInt8]) -> [UInt8] {
  var result: [UInt8] = []
  quoteIssueBE16(0x0014, into: &result)
  quoteIssueBE16(0x000b, into: &result)
  quoteIssueBE16(signature.count, into: &result)
  result.append(contentsOf: signature)
  return result
}

private func quoteIssueResponse(attestation: [UInt8], signature: [UInt8]) -> [UInt8] {
  var parameters: [UInt8] = []
  quoteIssueBE16(attestation.count, into: &parameters)
  parameters.append(contentsOf: attestation)
  parameters.append(contentsOf: signature)
  var response: [UInt8] = []
  quoteIssueBE16(0x8002, into: &response)
  quoteIssueBE32(UInt32(10 + 4 + parameters.count + 5), into: &response)
  quoteIssueBE32(0, into: &response)
  quoteIssueBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  response.append(contentsOf: [0, 0, 0, 0, 0])
  return response
}

private struct QuoteIssuanceTestPort: TpmPort {
  var bytes: [UInt8]
  var response: [UInt8]
  var failTransport = false
  var submissions = 0
  var capturedCommand: [UInt8] = []

  init(byteCount: Int = 512, response: [UInt8]) {
    bytes = [UInt8](repeating: 0, count: byteCount)
    self.response = response
  }

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ commandSize: UInt64) -> UInt64 {
    submissions += 1
    capturedCommand = Array(bytes[0..<Int(commandSize)])
    guard !failTransport, response.count <= bytes.count else { return 0 }
    bytes.replaceSubrange(0..<response.count, with: response)
    return UInt64(response.count)
  }
}

private func quoteIssueOutput(
  port: inout QuoteIssuanceTestPort,
  transcript: [UInt8],
  scratchCount: Int = 512,
  outputCount: Int = 512
) -> (count: Int?, output: [UInt8]) {
  var scratch = [UInt8](repeating: 0, count: scratchCount)
  var output = [UInt8](repeating: 0x6d, count: outputCount)
  let count = transcript.withUnsafeBytes { transcriptBytes in
    scratch.withUnsafeMutableBytes { scratchBytes in
      output.withUnsafeMutableBytes { outputBytes in
        issueTarwinTpmQuote(
          port: &port, signerHandle: 0x8100_0042, transcript: transcriptBytes,
          scheme: .rsassa(.sha256), responseScratch: scratchBytes,
          into: outputBytes)
      }
    }
  }
  return (count, output)
}

final class TpmQuoteIssuanceTests: XCTestCase {
  func testIssueTarwinTpmQuotePerformsOneCanonicalTransactionAndDecodesQuote() throws {
    let transcript = Array("measured transcript".utf8)
    let attestation = [UInt8](repeating: 0x44, count: 80)
    let signature = quoteIssueSignature([0xaa, 0xbb, 0xcc])
    var port = QuoteIssuanceTestPort(
      response: quoteIssueResponse(attestation: attestation, signature: signature))

    let issued = quoteIssueOutput(port: &port, transcript: transcript)
    let count = try XCTUnwrap(issued.count)
    XCTAssertEqual(port.submissions, 1)
    XCTAssertEqual(port.capturedCommand.count, 74)
    XCTAssertEqual(Array(port.capturedCommand[6..<10]), [0, 0, 1, 0x58])
    XCTAssertEqual(Array(port.capturedCommand[29..<61]), quoteIssueSHA256(transcript))
    XCTAssertEqual(Array(port.capturedCommand[69..<74]), [0, 0x0b, 2, 0, 0x1f])

    var expected: [UInt8] = []
    quoteIssueBE16(attestation.count, into: &expected)
    expected.append(contentsOf: attestation)
    quoteIssueBE16(signature.count, into: &expected)
    expected.append(contentsOf: signature)
    XCTAssertEqual(Array(issued.output[0..<count]), expected)
    XCTAssertTrue(issued.output[count...].allSatisfy { $0 == 0x6d })
  }

  func testIssueTarwinTpmQuoteFailureWritesNoQuote() {
    let transcript: [UInt8] = [1, 2, 3]
    let signature = quoteIssueSignature([9])
    let malformedResponse: [UInt8] = [0x80, 2, 0, 0, 0, 10, 0, 0, 0, 1]
    var badTrailer = quoteIssueResponse(attestation: [1], signature: signature)
    badTrailer[badTrailer.count - 3] = 1
    for response in [malformedResponse, badTrailer] {
      var port = QuoteIssuanceTestPort(response: response)
      if response.count == 10 { port.failTransport = true }
      let issued = quoteIssueOutput(port: &port, transcript: transcript)
      XCTAssertNil(issued.count)
      XCTAssertTrue(issued.output.allSatisfy { $0 == 0x6d })
    }

    var shortPort = QuoteIssuanceTestPort(
      byteCount: 73,
      response: quoteIssueResponse(attestation: [1], signature: signature))
    let shortPortIssue = quoteIssueOutput(port: &shortPort, transcript: transcript)
    XCTAssertNil(shortPortIssue.count)
    XCTAssertEqual(shortPort.submissions, 0)
    XCTAssertTrue(shortPort.bytes.allSatisfy { $0 == 0 })

    var validPort = QuoteIssuanceTestPort(
      response: quoteIssueResponse(attestation: [1], signature: signature))
    let shortScratch = quoteIssueOutput(
      port: &validPort, transcript: transcript, scratchCount: 4)
    XCTAssertNil(shortScratch.count)
  }

  func testIssueTarwinTpmQuoteRefusesOverlappingCallerStorageBeforeSubmitting() {
    let signature = quoteIssueSignature([2])
    var port = QuoteIssuanceTestPort(
      response: quoteIssueResponse(attestation: [1], signature: signature))
    var backing = [UInt8](repeating: 0x24, count: 512)
    backing[0] = 7
    let count = backing.withUnsafeMutableBytes { whole in
      guard let base = whole.baseAddress else { return Int?.none }
      let transcript = UnsafeRawBufferPointer(start: base, count: 16)
      let scratch = UnsafeMutableRawBufferPointer(start: base + 8, count: 128)
      let output = UnsafeMutableRawBufferPointer(start: base + 256, count: 128)
      return issueTarwinTpmQuote(
        port: &port, signerHandle: 0x8100_0042, transcript: transcript,
        scheme: .ecdsa(.sha256), responseScratch: scratch, into: output)
    }
    XCTAssertNil(count)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertEqual(Array(backing[1...]), [UInt8](repeating: 0x24, count: 511))
  }
}

private func quoteIssueDigestInline(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func quoteIssueLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func quoteIssueInlineBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func quoteIssueEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>
) -> [UInt8] {
  quoteIssueLE(pcr) + quoteIssueLE(13) + quoteIssueLE(1) + [11, 0]
    + quoteIssueInlineBytes(digest) + quoteIssueLE(UInt32(label.utf8.count))
    + Array(label.utf8)
}

private func quoteIssueLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + quoteIssueLE(0) + [0, 2, 0, 2]
    + quoteIssueLE(1) + [11, 0, 32, 0, 0]
  return quoteIssueLE(0) + quoteIssueLE(3) + [UInt8](repeating: 0, count: 20)
    + quoteIssueLE(UInt32(spec.count)) + spec + records
}

private func quoteIssueReadyState() -> TarwinAttestationState? {
  let bootSet = quoteIssueDigestInline(1)
  let configuration = quoteIssueDigestInline(2)
  let records = quoteIssueEvent(8, "Tarwin boot set", digest: bootSet)
    + quoteIssueEvent(9, "Tarwin boot configuration", digest: configuration)
  let proof = quoteIssueLog(records).withUnsafeBytes {
    verifyTarbootMeasurementHandoff(
      $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
      expectDeveloperMode: false)
  }
  guard case .success(let handoff) = proof,
    var state = TarwinAttestationState(
      handoff: handoff,
      bootSecurity: BootSecurityState(
        secureBoot: true, debugImage: false, developerMode: false,
        installationKind: .certified, softReboot: false),
      earlyProcessCount: 0)
  else { return nil }
  guard state.measureSystemSnapshot(
    rootDigest: quoteIssueDigestInline(3), extendAndVerify: { _ in true })
  else { return nil }
  return state
}

final class TpmQuoteMeasuredIssuanceTests: XCTestCase {
  func testMeasuredTpmStatementComposesCanonicalTranscriptAndOneHardwareQuote() throws {
    let state = try XCTUnwrap(quoteIssueReadyState())
    let nonce = [UInt8](repeating: 7, count: 16)
    let certificate: [UInt8] = [1, 2, 3, 4]
    let attestation = [UInt8](repeating: 0x31, count: 80)
    let signature = quoteIssueSignature([0x11, 0x22])
    var port = QuoteIssuanceTestPort(
      response: quoteIssueResponse(attestation: attestation, signature: signature))
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0, count: 512)
    var scratch = [UInt8](repeating: 0, count: 512)

    let statement = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        scratch.withUnsafeMutableBytes { scratchBytes in
          issueMeasuredTpmAttestationStatement(
            state: state, challengerNonce: nonce,
            deviceIdentityCertificate: certificate,
            signerHandle: 0x8100_0042, scheme: .rsassa(.sha256),
            port: &port, responseScratch: scratchBytes,
            transcriptStorage: transcript, quoteStorage: quote)
        }
      }
    }

    let produced = try XCTUnwrap(statement)
    let transcriptBytes = try XCTUnwrap(
      attestationTranscriptByteCount(
        nonceBytes: nonce.count, identityCertificateBytes: certificate.count))
    XCTAssertEqual(port.submissions, 1)
    XCTAssertEqual(
      Array(port.capturedCommand[29..<61]),
      quoteIssueSHA256(Array(transcriptStorage[0..<transcriptBytes])))
    XCTAssertEqual(produced.bootMeasurements, try XCTUnwrap(state.attestationMeasurements))
    XCTAssertEqual(produced.mode, InstallationMode(kind: .certified, developerMode: false, debugImage: false))
    XCTAssertEqual(produced.nonce, nonce)
    XCTAssertEqual(produced.identityCertificate, certificate)

    var expectedQuote: [UInt8] = []
    quoteIssueBE16(attestation.count, into: &expectedQuote)
    expectedQuote.append(contentsOf: attestation)
    quoteIssueBE16(signature.count, into: &expectedQuote)
    expectedQuote.append(contentsOf: signature)
    XCTAssertEqual(produced.quote, expectedQuote)
  }

  func testMeasuredTpmStatementRejectsScratchOverlapBeforeTranscriptOrSubmit() throws {
    let state = try XCTUnwrap(quoteIssueReadyState())
    let signature = quoteIssueSignature([1])
    var port = QuoteIssuanceTestPort(
      response: quoteIssueResponse(attestation: [1], signature: signature))
    var backing = [UInt8](repeating: 0x53, count: 768)
    var quoteStorage = [UInt8](repeating: 0, count: 512)

    let statement: AttestationStatement? = backing.withUnsafeMutableBytes { whole in
      quoteStorage.withUnsafeMutableBytes { quote -> AttestationStatement? in
        guard let base = whole.baseAddress else { return nil }
        return issueMeasuredTpmAttestationStatement(
          state: state, challengerNonce: [UInt8](repeating: 7, count: 16),
          deviceIdentityCertificate: [1, 2, 3, 4],
          signerHandle: 0x8100_0042, scheme: .rsassa(.sha256),
          port: &port,
          responseScratch: UnsafeMutableRawBufferPointer(start: base + 256, count: 128),
          transcriptStorage: UnsafeMutableRawBufferPointer(start: base, count: 512),
          quoteStorage: quote)
      }
    }

    XCTAssertNil(statement)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertTrue(backing.allSatisfy { $0 == 0x53 })
  }
}
