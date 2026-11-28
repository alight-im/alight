import TarwinBoot
import TarwinSecurity
import TarwinSecurityService
import XCTest
@testable import TarwinAttest
import TarwinAttestService

private func serviceDigest(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func serviceLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func serviceBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func serviceEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>
) -> [UInt8] {
  serviceLE(pcr) + serviceLE(13) + serviceLE(1) + [11, 0] + serviceBytes(digest)
    + serviceLE(UInt32(label.utf8.count)) + Array(label.utf8)
}

private func serviceLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + serviceLE(0) + [0, 2, 0, 2]
    + serviceLE(1) + [11, 0, 32, 0, 0]
  return serviceLE(0) + serviceLE(3) + [UInt8](repeating: 0, count: 20)
    + serviceLE(UInt32(spec.count)) + spec + records
}

private func readyServiceState(
  installationKind: InstallationKind = .certified,
  developerMode: Bool = false,
  debugImage: Bool = false
) -> TarwinAttestationState? {
  let bootSet = serviceDigest(1)
  let configuration = serviceDigest(2)
  let records = serviceEvent(8, "Tarwin boot set", digest: bootSet)
    + serviceEvent(9, "Tarwin boot configuration", digest: configuration)
  let proof = serviceLog(records).withUnsafeBytes {
    verifyTarbootMeasurementHandoff(
      $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
      expectDeveloperMode: developerMode)
  }
  guard case .success(let handoff) = proof,
    var state = TarwinAttestationState(
      handoff: handoff,
      bootSecurity: BootSecurityState(
        secureBoot: true, debugImage: debugImage, developerMode: developerMode,
        installationKind: installationKind, softReboot: false),
      earlyProcessCount: 0)
  else { return nil }
  guard state.measureSystemSnapshot(rootDigest: serviceDigest(3), extendAndVerify: { _ in true })
  else { return nil }
  return state
}

final class MeasuredAttestationServiceTests: XCTestCase {
  func testStatementUsesOnlyReadyVerifiedMeasurementsAndInstallationFacts() throws {
    var state = try XCTUnwrap(
      readyServiceState(installationKind: .standard, developerMode: false, debugImage: true))
    let nonce = [UInt8](repeating: 7, count: 16)
    let certificate: [UInt8] = [1, 2, 3, 4]
    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0, count: 64)
    var backendCalls = 0
    var transcriptBytes = 0

    let statement = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueMeasuredAttestationStatement(
          state: state,
          challengerNonce: nonce,
          deviceIdentityCertificate: certificate,
          transcriptStorage: transcript,
          quoteStorage: quote) { input, output in
            backendCalls += 1
            transcriptBytes = input.count
            output[0] = 9
            output[1] = 8
            output[2] = 7
            return 3
          }
      }
    }

    let produced = try XCTUnwrap(statement)
    XCTAssertEqual(backendCalls, 1)
    XCTAssertGreaterThan(transcriptBytes, 0)
    XCTAssertEqual(produced.bootMeasurements, try XCTUnwrap(state.attestationMeasurements))
    XCTAssertEqual(produced.mode, InstallationMode(kind: .standard, developerMode: false, debugImage: true))
    XCTAssertEqual(produced.nonce, nonce)
    XCTAssertEqual(produced.identityCertificate, certificate)
    XCTAssertEqual(produced.quote, [9, 8, 7])

    XCTAssertTrue(state.measureSoftRebootBootSet(bootSetDigest: serviceDigest(9)) { _ in true })
    var secondBackendCalls = 0
    let refused = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueMeasuredAttestationStatement(
          state: state,
          challengerNonce: nonce,
          deviceIdentityCertificate: certificate,
          transcriptStorage: transcript,
          quoteStorage: quote) { _, _ in
            secondBackendCalls += 1
            return 3
          }
      }
    }
    XCTAssertNil(refused)
    XCTAssertEqual(secondBackendCalls, 0)
  }

  func testVerifiedBootCatalogIsBuiltOnlyFromVerificationResults() throws {
    guard let state = readyServiceState() else {
      XCTFail("ready state rejected")
      return
    }
    // Construct two verification values through the public result type. The
    // catalog adapter's contract is that it consumes verification results and
    // canonicalizes exactly their measurements; duplicate rejection is the
    // catalog's behavioral proof that no ambiguous policy input was created.
    let first = MeasuredBootVerification(
      pcrs: state.pcrs,
      earlyProcessCount: 0,
      systemSnapshotCount: 1,
      softRebootCount: 0,
      developerModeMeasured: false,
      currentEpochEarlyProcessCount: 0,
      currentEpochEarlyProcessesMeasured: 0)
    var secondPCRs = state.pcrs
    secondPCRs.replace(.systemSnapshot, with: serviceDigest(44))
    let second = MeasuredBootVerification(
      pcrs: secondPCRs,
      earlyProcessCount: 0,
      systemSnapshotCount: 1,
      softRebootCount: 0,
      developerModeMeasured: false,
      currentEpochEarlyProcessCount: 0,
      currentEpochEarlyProcessesMeasured: 0)

    let catalog = try XCTUnwrap(attestationMeasurementCatalog(verifiedBoots: [first, second]))
    XCTAssertTrue(catalog.contains(first.measurements))
    XCTAssertTrue(catalog.contains(second.measurements))
    XCTAssertNil(attestationMeasurementCatalog(verifiedBoots: [first, first]))
  }
}
