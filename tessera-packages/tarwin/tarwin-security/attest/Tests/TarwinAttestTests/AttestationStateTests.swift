import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func stateInline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func stateBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func stateLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func stateEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>, type: UInt32 = 13
) -> [UInt8] {
  stateLE(pcr) + stateLE(type) + stateLE(1) + [11, 0] + stateBytes(digest)
    + stateLE(UInt32(label.utf8.count)) + Array(label.utf8)
}

private func stateLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + stateLE(0) + [0, 2, 0, 2] + stateLE(1)
    + [11, 0, 32, 0, 0]
  return stateLE(0) + stateLE(3) + [UInt8](repeating: 0, count: 20)
    + stateLE(UInt32(spec.count)) + spec + records
}

private func stateChain(
  _ previous: InlineArray<32, UInt8>, _ event: InlineArray<32, UInt8>
) -> InlineArray<32, UInt8> {
  extendSHA256PCR(previous: previous, event: event)
}

private func handoffLog(developerMode: Bool = false) throws -> ([UInt8], InlineArray<32, UInt8>, InlineArray<32, UInt8>) {
  let bootSet = stateInline32(1)
  let configuration = stateInline32(2)
  var records = stateEvent(8, "Tarwin boot set", digest: bootSet)
    + stateEvent(9, "Tarwin boot configuration", digest: configuration)
  if developerMode {
    records += stateEvent(
      9, "Tarwin developer mode", digest: try XCTUnwrap(tarwinDeveloperModeDigest()))
  }
  return (stateLog(records), bootSet, configuration)
}

private func security(developerMode: Bool = false, softReboot: Bool = false) -> BootSecurityState {
  BootSecurityState(
    secureBoot: true, debugImage: false, developerMode: developerMode,
    installationKind: .certified, softReboot: softReboot)
}

final class AttestationStateTests: XCTestCase {
  func testHandoffRequiresExactTarbootMeasurementsAndNoKernelMeasurement() throws {
    let (log, bootSet, configuration) = try handoffLog()
    let verified = log.withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false)
    }
    guard case .success(let handoff) = verified else {
      XCTFail("valid handoff rejected: \(verified)")
      return
    }
    let zero = stateInline32(0)
    XCTAssertEqual(
      stateBytes(handoff.pcrs.digest(.bootSet)),
      stateBytes(stateChain(zero, bootSet)))
    XCTAssertEqual(
      stateBytes(handoff.pcrs.digest(.bootConfiguration)),
      stateBytes(stateChain(zero, configuration)))
    XCTAssertEqual(stateBytes(handoff.pcrs.digest(.earlyProcesses)), stateBytes(zero))

    let withKernelEvent = stateLog(
      stateEvent(8, "Tarwin boot set", digest: bootSet)
        + stateEvent(9, "Tarwin boot configuration", digest: configuration)
        + stateEvent(10, "early", digest: stateInline32(3)))
    let rejected = withKernelEvent.withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false)
    }
    switch rejected {
    case .failure(let error): XCTAssertEqual(error, .unexpectedMeasuredEvent)
    case .success: XCTFail("a kernel measurement in the tarboot handoff was accepted")
    }
  }

  func testAttestationStateFollowsTheSection64SoftwareTransitions() throws {
    let (log, bootSet, configuration) = try handoffLog()
    let handoff = log.withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false)
    }
    guard case .success(let proof) = handoff else {
      XCTFail("valid handoff rejected")
      return
    }
    var state = try XCTUnwrap(
      TarwinAttestationState(handoff: proof, bootSecurity: security(), earlyProcessCount: 2))
    XCTAssertNil(state.attestationMeasurements)
    XCTAssertNil(state.systemSnapshotTransition(rootDigest: stateInline32(5)))

    let process0 = stateInline32(3)
    let process1 = stateInline32(4)
    var backendCalls = 0
    XCTAssertTrue(
      state.measureEarlyProcess(imageDigest: process0) { transition in
        backendCalls += 1
        XCTAssertEqual(transition.pcr, .earlyProcesses)
        XCTAssertEqual(stateBytes(transition.eventDigest), stateBytes(process0))
        return true
      })
    XCTAssertNil(state.attestationMeasurements)
    XCTAssertTrue(state.measureEarlyProcess(imageDigest: process1) { _ in true })
    XCTAssertEqual(backendCalls, 1)
    XCTAssertFalse(state.measureEarlyProcess(imageDigest: stateInline32(99)) { _ in true })

    let snapshot = stateInline32(5)
    XCTAssertTrue(state.measureSystemSnapshot(rootDigest: snapshot) { _ in true })
    XCTAssertEqual(state.readiness, .ready)
    XCTAssertNotNil(state.attestationMeasurements)
    XCTAssertEqual(
      state.attestationFacts?.kind, .certified)
    XCTAssertEqual(state.attestationFacts?.developerMode, false)
    XCTAssertEqual(state.attestationFacts?.debugImage, false)

    let zero = stateInline32(0)
    var expectedPCR10 = stateChain(zero, process0)
    expectedPCR10 = stateChain(expectedPCR10, process1)
    XCTAssertEqual(stateBytes(state.pcrs.digest(.earlyProcesses)), stateBytes(expectedPCR10))
    XCTAssertEqual(stateBytes(state.pcrs.digest(.systemSnapshot)), stateBytes(stateChain(zero, snapshot)))

    XCTAssertTrue(state.measureSoftRebootBootSet(bootSetDigest: stateInline32(6)) { _ in true })
    XCTAssertEqual(state.readiness, .handingOff)
    XCTAssertNil(state.attestationMeasurements)
    state.noteSoftRebootDidNotTransfer()
    XCTAssertEqual(state.readiness, .measurementFailed)
    XCTAssertNil(state.attestationMeasurements)
  }

  func testBackendFailureIsTerminalBecauseAnExtensionMayHaveCommitted() throws {
    let (log, bootSet, configuration) = try handoffLog()
    let verified = log.withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false)
    }
    guard case .success(let proof) = verified else {
      XCTFail("valid handoff rejected")
      return
    }
    var state = try XCTUnwrap(
      TarwinAttestationState(handoff: proof, bootSecurity: security(), earlyProcessCount: 1))
    XCTAssertFalse(state.measureEarlyProcess(imageDigest: stateInline32(3)) { _ in false })
    XCTAssertEqual(state.readiness, .measurementFailed)
    XCTAssertNil(state.attestationMeasurements)
    XCTAssertFalse(state.measureSystemSnapshot(rootDigest: stateInline32(5)) { _ in true })
  }

  func testBootSecurityMustAgreeWithMeasuredDeveloperMode() throws {
    let (log, bootSet, configuration) = try handoffLog(developerMode: true)
    let verified = log.withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: true)
    }
    guard case .success(let proof) = verified else {
      XCTFail("valid developer handoff rejected")
      return
    }
    XCTAssertNil(
      TarwinAttestationState(handoff: proof, bootSecurity: security(), earlyProcessCount: 0))
    XCTAssertNotNil(
      TarwinAttestationState(
        handoff: proof, bootSecurity: security(developerMode: true), earlyProcessCount: 0))
  }

  func testSoftRebootSecurityBitMustAgreeWithMeasurementEpoch() throws {
    let (log, bootSet, configuration) = try handoffLog()
    let handoff = log.withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false)
    }
    guard case .success(let proof) = handoff else {
      XCTFail("valid handoff rejected")
      return
    }
    XCTAssertNil(
      TarwinAttestationState(
        handoff: proof, bootSecurity: security(softReboot: true), earlyProcessCount: 0))

    let process0 = stateInline32(3)
    let snapshot0 = stateInline32(4)
    let nextBootSet = stateInline32(5)
    let process1 = stateInline32(6)
    let snapshot1 = stateInline32(7)
    let records = stateEvent(8, "Tarwin boot set", digest: bootSet)
      + stateEvent(9, "Tarwin boot configuration", digest: configuration)
      + stateEvent(10, "epoch0", digest: process0)
      + stateEvent(11, "Tarwin system snapshot", digest: snapshot0)
      + stateEvent(12, "Tarwin soft reboot boot set", digest: nextBootSet)
      + stateEvent(10, "epoch1", digest: process1)
      + stateEvent(11, "Tarwin system snapshot", digest: snapshot1)
    let verificationResult = stateLog(records).withUnsafeBytes {
      verifyMeasuredBootLog(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false,
        earlyProcessCount: { _ in 1 },
        earlyProcessDigest: { epoch, index in
          guard index == 0 else { return nil }
          return epoch == 0 ? process0 : process1
        },
        systemSnapshotDigest: { index in index == 0 ? snapshot0 : snapshot1 },
        softRebootBootSetDigest: { index in index == 0 ? nextBootSet : nil })
    }
    guard case .success(let verification) = verificationResult else {
      XCTFail("soft-reboot verification rejected")
      return
    }
    XCTAssertNotNil(TarwinAttestationState(
      verification: verification, bootSecurity: security(softReboot: true)))
    XCTAssertNil(TarwinAttestationState(
      verification: verification, bootSecurity: security()))
  }

  func testMeasurementWordEncodingRoundTripsPCRBytes() {
    let bytesValue = InlineArray<32, UInt8>(repeating: 0xa5)
    let measurement = measurement256(fromPCRDigest: bytesValue)
    XCTAssertEqual(stateBytes(pcrDigestBytes(of: measurement)), stateBytes(bytesValue))
    XCTAssertFalse(pcrDigestIsZero(bytesValue))
    XCTAssertTrue(pcrDigestIsZero(stateInline32(0)))
  }
}
