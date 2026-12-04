import KCore
import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func backendInline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func backendBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func backendInline32(from bytes: ArraySlice<UInt8>) -> InlineArray<32, UInt8> {
  var result = InlineArray<32, UInt8>(repeating: 0)
  for index in 0..<32 { result[index] = bytes[bytes.startIndex + index] }
  return result
}

private func backendLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func backendLogPrefix() -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + backendLE(0) + [0, 2, 0, 2]
    + backendLE(1) + [11, 0, 32, 0, 0]
  return backendLE(0) + backendLE(3) + [UInt8](repeating: 0, count: 20)
    + backendLE(UInt32(spec.count)) + spec
}

private struct BackendHostBytes: ByteBuffer {
  var bytes: [UInt8]

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

private struct BackendTestTPMPort: TpmPort {
  var bytes = [UInt8](repeating: 0, count: 256)
  var pcrs: [UInt8: [UInt8]] = [
    8: [UInt8](repeating: 0, count: 32),
    9: [UInt8](repeating: 0, count: 32),
    10: [UInt8](repeating: 0, count: 32),
    11: [UInt8](repeating: 0, count: 32),
    12: [UInt8](repeating: 0, count: 32),
  ]
  var readCount = 0
  var extendCount = 0
  var corruptSecondRead = false
  var failExtend = false

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  private func commandCode() -> UInt32 {
    UInt32(bytes[6]) << 24 | UInt32(bytes[7]) << 16
      | UInt32(bytes[8]) << 8 | UInt32(bytes[9])
  }

  private mutating func reply(_ response: [UInt8]) -> UInt64 {
    bytes.replaceSubrange(0..<response.count, with: response)
    return UInt64(response.count)
  }

  private mutating func readPCR(_ commandSize: UInt64) -> UInt64 {
    readCount += 1
    guard commandSize == 20, bytes[18] != 0 else { return 0 }
    let mask = bytes[18]
    let pcr: UInt8
    switch mask {
    case 1: pcr = 8
    case 2: pcr = 9
    case 4: pcr = 10
    case 8: pcr = 11
    case 16: pcr = 12
    default: return 0
    }
    guard var value = pcrs[pcr] else { return 0 }
    if readCount == 2 && corruptSecondRead { value[0] ^= 1 }
    let response: [UInt8] = [128, 1, 0, 0, 0, 62, 0, 0, 0, 0]
      + [0, 0, 0, 0]       // update counter
      + [0, 0, 0, 1]       // one selection
      + [0, 11, 3, 0, mask, 0]
      + [0, 0, 0, 1]       // one digest
      + [0, 32] + value
    return reply(response)
  }

  private mutating func extendPCR(_ commandSize: UInt64) -> UInt64 {
    extendCount += 1
    guard commandSize == 65, !failExtend else { return 0 }
    let pcr = UInt8(bytes[13])
    guard var oldValue = pcrs[pcr] else { return 0 }
    let event = backendInline32(from: bytes[33..<65])
    let oldInline = backendInline32(from: oldValue[...])
    let next = extendSHA256PCR(previous: oldInline, event: event)
    oldValue = backendBytes(next)
    pcrs[pcr] = oldValue
    return reply([128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0])
  }

  mutating func submit(_ commandSize: UInt64) -> UInt64 {
    switch commandCode() {
    case 0x17e: return readPCR(commandSize)
    case 0x182: return extendPCR(commandSize)
    default: return 0
    }
  }
}

private func backendSecurity() -> BootSecurityState {
  BootSecurityState(
    secureBoot: true, debugImage: false, developerMode: false,
    installationKind: .certified, softReboot: false)
}

private func backendState(earlyProcessCount: Int = 1) -> TarwinAttestationState? {
  let handoff = TarbootMeasurementHandoff(
    pcrs: AttestationPCRState(), bootSetDigest: backendInline32(1),
    bootConfigurationDigest: backendInline32(2), developerModeMeasured: false)
  return TarwinAttestationState(
    handoff: handoff, bootSecurity: backendSecurity(), earlyProcessCount: earlyProcessCount)
}

final class TPMMeasurementBackendTests: XCTestCase {
  func testBackendCommitsEarlyProcessAfterBeforeAndAfterLiveReadbacks() throws {
    var state = try XCTUnwrap(backendState())
    var port = BackendTestTPMPort()
    let prefix = backendLogPrefix()
    var eventLog = BackendHostBytes(prefix + [UInt8](repeating: 0, count: 256))
    var measurementLog = MeasurementLog(used: UInt64(prefix.count), stopped: false)
    let image = backendInline32(3)

    XCTAssertTrue(
      state.measureEarlyProcess(imageDigest: image) { transition in
        commitEarlyProcessTransitionToTPM(
          transition, processEvent: "tessera.init", port: &port,
          measurementLog: &measurementLog, eventLog: &eventLog)
      })
    XCTAssertEqual(state.earlyProcessesMeasured, 1)
    XCTAssertEqual(port.extendCount, 1)
    XCTAssertEqual(port.readCount, 2)
    XCTAssertEqual(port.pcrs[10], backendBytes(state.pcrs.digest(.earlyProcesses)))

    let used = Int(measurementLog.used)
    let meaningfulLog = Array(eventLog.bytes[..<used])
    try meaningfulLog.withUnsafeBytes { bytes in
      let format = try XCTUnwrap(EventLogFormat(bytes))
      let event = try XCTUnwrap(format.event(bytes, at: prefix.count))
      XCTAssertEqual(event.pcr, 10)
      XCTAssertEqual(event.type, 13)
      XCTAssertEqual(event.payload.upperBound, used)
      XCTAssertEqual(Array(bytes[event.sha256..<(event.sha256 + 32)]), backendBytes(image))
      XCTAssertEqual(String(decoding: bytes[event.payload], as: UTF8.self), "tessera.init")
    }
  }

  func testBackendRefusesWhenLivePCRDoesNotStartAtTransitionBeforeValue() throws {
    var state = try XCTUnwrap(backendState())
    var port = BackendTestTPMPort()
    port.pcrs[10]?[0] = 99
    let prefix = backendLogPrefix()
    var eventLog = BackendHostBytes(prefix + [UInt8](repeating: 0, count: 256))
    var measurementLog = MeasurementLog(used: UInt64(prefix.count), stopped: false)

    XCTAssertFalse(
      state.measureEarlyProcess(imageDigest: backendInline32(3)) { transition in
        commitEarlyProcessTransitionToTPM(
          transition, processEvent: "tessera.init", port: &port,
          measurementLog: &measurementLog, eventLog: &eventLog)
      })
    XCTAssertEqual(port.extendCount, 0)
    XCTAssertEqual(Int(measurementLog.used), prefix.count)
    XCTAssertEqual(state.readiness, .measurementFailed)
  }

  func testBackendFailureAfterExtendIsTerminalEvenWhenLogAppendSucceeded() throws {
    var state = try XCTUnwrap(backendState())
    var port = BackendTestTPMPort()
    port.corruptSecondRead = true
    let prefix = backendLogPrefix()
    var eventLog = BackendHostBytes(prefix + [UInt8](repeating: 0, count: 256))
    var measurementLog = MeasurementLog(used: UInt64(prefix.count), stopped: false)

    XCTAssertFalse(
      state.measureEarlyProcess(imageDigest: backendInline32(3)) { transition in
        commitEarlyProcessTransitionToTPM(
          transition, processEvent: "tessera.init", port: &port,
          measurementLog: &measurementLog, eventLog: &eventLog)
      })
    XCTAssertEqual(port.extendCount, 1)
    XCTAssertEqual(state.readiness, .measurementFailed)
    XCTAssertNil(state.attestationMeasurements)
  }

  func testSnapshotAndSoftRebootAdaptersUseTheirFixedMeasurementEvents() throws {
    var state = try XCTUnwrap(backendState(earlyProcessCount: 0))
    var port = BackendTestTPMPort()
    let prefix = backendLogPrefix()
    var eventLog = BackendHostBytes(prefix + [UInt8](repeating: 0, count: 512))
    var measurementLog = MeasurementLog(used: UInt64(prefix.count), stopped: false)

    XCTAssertTrue(
      state.measureSystemSnapshot(rootDigest: backendInline32(4)) { transition in
        commitSystemSnapshotTransitionToTPM(
          transition, port: &port, measurementLog: &measurementLog, eventLog: &eventLog)
      })
    XCTAssertEqual(state.readiness, .ready)
    XCTAssertTrue(
      state.measureSoftRebootBootSet(bootSetDigest: backendInline32(5)) { transition in
        commitSoftRebootTransitionToTPM(
          transition, port: &port, measurementLog: &measurementLog, eventLog: &eventLog)
      })
    XCTAssertEqual(state.readiness, .handingOff)

    let used = Int(measurementLog.used)
    let meaningfulLog = Array(eventLog.bytes[..<used])
    try meaningfulLog.withUnsafeBytes { bytes in
      let format = try XCTUnwrap(EventLogFormat(bytes))
      var position = prefix.count
      let snapshot = try XCTUnwrap(format.event(bytes, at: position))
      XCTAssertEqual(snapshot.pcr, 11)
      XCTAssertEqual(String(decoding: bytes[snapshot.payload], as: UTF8.self), "Tarwin system snapshot")
      position = snapshot.payload.upperBound
      let reboot = try XCTUnwrap(format.event(bytes, at: position))
      XCTAssertEqual(reboot.pcr, 12)
      XCTAssertEqual(String(decoding: bytes[reboot.payload], as: UTF8.self), "Tarwin soft reboot boot set")
      XCTAssertEqual(reboot.payload.upperBound, used)
    }
  }

  func testAdapterRejectsATransitionForTheWrongPCRWithoutTouchingTheTPM() throws {
    let state = try XCTUnwrap(backendState())
    var port = BackendTestTPMPort()
    let prefix = backendLogPrefix()
    var eventLog = BackendHostBytes(prefix + [UInt8](repeating: 0, count: 256))
    var measurementLog = MeasurementLog(used: UInt64(prefix.count), stopped: false)
    let transition = try XCTUnwrap(state.earlyProcessTransition(imageDigest: backendInline32(3)))

    XCTAssertFalse(
      commitSystemSnapshotTransitionToTPM(
        transition, port: &port, measurementLog: &measurementLog, eventLog: &eventLog))
    XCTAssertEqual(port.readCount, 0)
    XCTAssertEqual(port.extendCount, 0)
    XCTAssertEqual(Int(measurementLog.used), prefix.count)
  }
}
