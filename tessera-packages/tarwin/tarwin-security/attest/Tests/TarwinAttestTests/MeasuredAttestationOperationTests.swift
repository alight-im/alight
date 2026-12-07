import TarwinBoot
import TarwinSecurity
import TarwinSecurityService
import XCTest
@testable import TarwinAttest
import TarwinAttestService

private func operationDigest(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func operationLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func operationBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func operationEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>
) -> [UInt8] {
  operationLE(pcr) + operationLE(13) + operationLE(1) + [11, 0] + operationBytes(digest)
    + operationLE(UInt32(label.utf8.count)) + Array(label.utf8)
}

private func operationLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + operationLE(0) + [0, 2, 0, 2]
    + operationLE(1) + [11, 0, 32, 0, 0]
  return operationLE(0) + operationLE(3) + [UInt8](repeating: 0, count: 20)
    + operationLE(UInt32(spec.count)) + spec + records
}

private func operationState(ready: Bool = true) -> TarwinAttestationState? {
  let bootSet = operationDigest(1)
  let configuration = operationDigest(2)
  let records = operationEvent(8, "Tarwin boot set", digest: bootSet)
    + operationEvent(9, "Tarwin boot configuration", digest: configuration)
  let proof = operationLog(records).withUnsafeBytes {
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
  if ready {
    guard state.measureSystemSnapshot(rootDigest: operationDigest(3), extendAndVerify: { _ in true })
    else { return nil }
  }
  return state
}

private struct OperationHarness {
  var nonce = [UInt8](repeating: 7, count: 16)
  var certificate: [UInt8] = [1, 2, 3, 4]
  var transcript = [UInt8](repeating: 0, count: 512)
  var quote = [UInt8](repeating: 0, count: 64)
  var output = [UInt8](repeating: 0xaa, count: 512)
}

private func runAttestationOperation(
  state: TarwinAttestationState,
  harness: inout OperationHarness,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  backend: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int?
) -> Result<Int, MeasuredAttestationOperationFailure> {
  harness.nonce.withUnsafeBytes { nonce in
    harness.certificate.withUnsafeBytes { certificate in
      harness.transcript.withUnsafeMutableBytes { transcript in
        harness.quote.withUnsafeMutableBytes { quote in
          harness.output.withUnsafeMutableBytes { output in
            performMeasuredSecurityServiceAttestation(
              state: state,
              securityResourceAuthorized: securityResourceAuthorized,
              caller: caller,
              challengerNonce: nonce,
              deviceIdentityCertificate: certificate,
              transcriptStorage: transcript,
              quoteStorage: quote,
              into: output,
              quoteBackend: backend)
          }
        }
      }
    }
  }
}

final class MeasuredAttestationOperationTests: XCTestCase {
  func testSuccessfulOperationWritesExactlyOneCanonicalEnvelope() throws {
    let state = try XCTUnwrap(operationState())
    var harness = OperationHarness()
    var backendCalls = 0
    var backendTranscript: [UInt8] = []
    let result = runAttestationOperation(state: state, harness: &harness) { transcript, quote in
      backendCalls += 1
      backendTranscript = Array(transcript)
      quote[0] = 9
      quote[1] = 8
      quote[2] = 7
      return 3
    }

    guard case .success(let written) = result else {
      XCTFail("canonical operation was refused")
      return
    }
    let envelope = Array(harness.output[..<written])
    let parsed = envelope.withUnsafeBytes { parseAttestationStatementWire($0) }
    let measurements = try XCTUnwrap(state.attestationMeasurements)
    var expectedTranscript = [UInt8](repeating: 0, count: 512)
    let expectedCount = harness.nonce.withUnsafeBytes { nonce in
      harness.certificate.withUnsafeBytes { certificate in
        expectedTranscript.withUnsafeMutableBytes { output in
          writeAttestationTranscript(
            measurements: measurements,
            nonce: nonce,
            identityCertificate: certificate,
            mode: InstallationMode(kind: .certified, developerMode: false, debugImage: false),
            into: output)
        }
      }
    }
    let transcriptMatches = expectedCount.map {
      backendTranscript == Array(expectedTranscript[..<$0])
    } ?? false
    XCTAssertEqual(
      backendCalls == 1 && transcriptMatches
        && parsed?.nonce == harness.nonce
        && parsed?.identityCertificate == harness.certificate
        && parsed?.quote == [9, 8, 7]
        && parsed?.bootMeasurements == state.attestationMeasurements
        && harness.output[written] == 0xaa,
      true)
  }

  func testAuthorityRefusalsRunBeforeBackendAndWriteNoEnvelope() throws {
    let state = try XCTUnwrap(operationState())
    var refused: [MeasuredAttestationOperationFailure] = []
    var backendCalls = 0
    var outputsUnwritten = true
    for (authorized, caller, expected) in [
      (false, SecurityOperationCaller.securityService, MeasuredAttestationOperationFailure.missingSecurityResource),
      (true, SecurityOperationCaller.application, MeasuredAttestationOperationFailure.applicationCaller),
      (true, SecurityOperationCaller.otherSystemService, MeasuredAttestationOperationFailure.wrongService),
    ] {
      var harness = OperationHarness()
      let result = runAttestationOperation(
        state: state,
        harness: &harness,
        securityResourceAuthorized: authorized,
        caller: caller) { _, output in
          backendCalls += 1
          output[0] = 1
          return 1
        }
      if case .failure(let failure) = result, failure == expected {
        refused.append(failure)
      }
      outputsUnwritten = outputsUnwritten && harness.output.allSatisfy { $0 == 0xaa }
    }
    XCTAssertEqual(refused.count == 3 && backendCalls == 0 && outputsUnwritten, true)
  }

  func testMalformedShapeIsRefusedBeforeMeasurementReadiness() throws {
    let state = try XCTUnwrap(operationState(ready: false))
    var harness = OperationHarness()
    harness.nonce = [1, 2, 3]
    var backendCalls = 0
    let result = runAttestationOperation(state: state, harness: &harness) { _, output in
      backendCalls += 1
      output[0] = 1
      return 1
    }
    XCTAssertEqual(
      {
        if case .failure(.malformedRequest) = result {
          return backendCalls == 0 && harness.output.allSatisfy { $0 == 0xaa }
        }
        return false
      }(), true)
  }

  func testUnreadyMeasuredStateIsDistinctAndRunsNoBackend() throws {
    let state = try XCTUnwrap(operationState(ready: false))
    var harness = OperationHarness()
    var backendCalls = 0
    let result = runAttestationOperation(state: state, harness: &harness) { _, output in
      backendCalls += 1
      output[0] = 1
      return 1
    }
    XCTAssertEqual(
      {
        if case .failure(.attestationNotReady) = result {
          return backendCalls == 0 && harness.output.allSatisfy { $0 == 0xaa }
        }
        return false
      }(), true)
  }

  func testOverlappingQuoteAndEnvelopeStorageIsMalformedBeforeBackend() throws {
    let state = try XCTUnwrap(operationState())
    let nonce = [UInt8](repeating: 7, count: 16)
    let certificate: [UInt8] = [1, 2, 3, 4]
    var transcript = [UInt8](repeating: 0, count: 512)
    var shared = [UInt8](repeating: 0xaa, count: 512)
    var backendCalls = 0
    let result = nonce.withUnsafeBytes { nonceBytes in
      certificate.withUnsafeBytes { certificateBytes in
        transcript.withUnsafeMutableBytes { transcriptBytes in
          shared.withUnsafeMutableBytes { sharedBytes in
            let quote = UnsafeMutableRawBufferPointer(
              start: sharedBytes.baseAddress, count: 64)
            return performMeasuredSecurityServiceAttestation(
              state: state,
              securityResourceAuthorized: true,
              caller: .securityService,
              challengerNonce: nonceBytes,
              deviceIdentityCertificate: certificateBytes,
              transcriptStorage: transcriptBytes,
              quoteStorage: quote,
              into: sharedBytes) { _, output in
                backendCalls += 1
                output[0] = 1
                return 1
              }
          }
        }
      }
    }
    XCTAssertEqual(
      {
        if case .failure(.malformedRequest) = result {
          return backendCalls == 0 && shared.allSatisfy { $0 == 0xaa }
        }
        return false
      }(), true)
  }

  func testBackendFailureReturnsNoEnvelopeBytes() throws {
    let state = try XCTUnwrap(operationState())
    var harness = OperationHarness()
    var backendCalls = 0
    let result = runAttestationOperation(state: state, harness: &harness) { _, output in
      backendCalls += 1
      output[0] = 1
      return nil
    }
    XCTAssertEqual(
      {
        if case .failure(.quoteFailed) = result {
          return backendCalls == 1 && harness.output.allSatisfy { $0 == 0xaa }
        }
        return false
      }(), true)
  }

  func testNoncanonicalBackendAnswersReturnNoEnvelopeBytes() throws {
    let state = try XCTUnwrap(operationState())
    var failures = 0
    for answer in [0, 65] {
      var harness = OperationHarness()
      let result = runAttestationOperation(state: state, harness: &harness) { _, output in
        output[0] = 1
        return answer
      }
      if case .failure(.quoteFailed) = result,
        harness.output.allSatisfy({ $0 == 0xaa })
      {
        failures += 1
      }
    }
    XCTAssertEqual(failures, 2)
  }
}
