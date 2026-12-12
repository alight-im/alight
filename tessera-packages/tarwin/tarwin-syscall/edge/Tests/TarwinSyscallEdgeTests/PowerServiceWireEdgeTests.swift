import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class PowerServiceWireEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x2000

  private func patternRecord(
    version: UInt64 = 1, offset: UInt64 = 0, count: UInt64 = 1,
    reserved: UInt64 = 0, maskByte: UInt8 = 1
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 288)
    func put(_ value: UInt64, at offset: Int) {
      for index in 0..<8 {
        bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
      }
    }
    put(version, at: 0)
    put(offset, at: 8)
    put(count, at: 16)
    put(reserved, at: 24)
    bytes[32] = 0xa5
    bytes[160] = maskByte
    return bytes
  }

  private func assessRegistration(
    owner: UInt64 = 7, device: UInt64 = 9, kind: UInt64 = 2,
    patternAddress: UInt64 = 0x1000, pattern: [UInt8]? = nil
  ) -> PowerWakeSourceWireAssessment {
    let record = pattern ?? patternRecord()
    return record.withUnsafeBytes { raw in
      assessPowerRegisterWakeSourceWire(
        owner: owner, device: device, kindWord: kind, patternAddress: patternAddress,
        copiedPattern: raw, userRange: userRange)
    }
  }

  func testPagedListingWireVersionSpanAndCapacityOrdering() {
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .wakeLocks, version: 1, address: 0x1000, byteCount: 112, userRange: userRange),
      .valid(recordBytes: 112, byteCount: 112))
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .wakeSources, version: 1, address: 0x1000, byteCount: 48, userRange: userRange),
      .valid(recordBytes: 48, byteCount: 48))
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .energyAccounts, version: 1, address: 0x1000, byteCount: 72, userRange: userRange),
      .valid(recordBytes: 72, byteCount: 72))
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .wakeLocks, version: 2, address: 0x1000, byteCount: 112, userRange: userRange),
      .refused(.invalidVersion(2)))
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .wakeLocks, version: 1, address: 0xffff, byteCount: 0, userRange: userRange),
      .bufferTooSmall(required: 112))
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .wakeLocks, version: 1, address: 0x1000, byteCount: 111, userRange: userRange),
      .bufferTooSmall(required: 112))
    XCTAssertEqual(
      assessPowerPagedListingWire(
        .wakeLocks, version: 1, address: 0x1fff, byteCount: 2, userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testRevokeWakeLockWireRequiresNonzeroIdentifier() {
    XCTAssertEqual(assessPowerRevokeWakeLockWire(1), .valid)
    XCTAssertEqual(assessPowerRevokeWakeLockWire(0), .refusedZeroIdentifier)
  }

  func testThermalZoneWireRoleTemperatureOrderingAndWindow() {
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 1, fairWord: 1_000, seriousWord: 2_000, criticalWord: 3_000,
        staleAfter: 10),
      .validRole(1))
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 2, fairWord: 1, seriousWord: 2, criticalWord: 3, staleAfter: 10),
      .refused(.unknownRole(2)))
    let outsideInt32 = UInt64(Int64(Int32.max)) + 1
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 0, fairWord: outsideInt32, seriousWord: 2, criticalWord: 3,
        staleAfter: 10),
      .refused(.temperatureNotInt32(.fair)))
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 0, fairWord: 1, seriousWord: outsideInt32, criticalWord: 3,
        staleAfter: 10),
      .refused(.temperatureNotInt32(.serious)))
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 0, fairWord: 1, seriousWord: 2, criticalWord: outsideInt32,
        staleAfter: 10),
      .refused(.temperatureNotInt32(.critical)))
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 0, fairWord: 2_000, seriousWord: 2_000, criticalWord: 3_000,
        staleAfter: 10),
      .refused(.thresholdsNotStrictlyRising))
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 0, fairWord: 1, seriousWord: 2, criticalWord: 3, staleAfter: 0),
      .refused(.zeroStaleAfter))
    XCTAssertEqual(
      assessPowerRegisterThermalZoneWire(
        roleWord: 0, fairWord: 1, seriousWord: 2, criticalWord: 3, staleAfter: .max),
      .refused(.maximumStaleAfter))
  }

  func testThermalSampleAndRemovalWire() {
    XCTAssertEqual(
      assessPowerRecordThermalSampleWire(zone: 4, millidegreesWord: UInt64(bitPattern: -25_000)),
      .validSample(millidegrees: -25_000))
    XCTAssertEqual(
      assessPowerRecordThermalSampleWire(zone: 0, millidegreesWord: 0),
      .refused(.zeroZone))
    XCTAssertEqual(
      assessPowerRecordThermalSampleWire(zone: 4, millidegreesWord: UInt64(Int64(Int32.max)) + 1),
      .refused(.temperatureNotInt32(.sample)))
    XCTAssertEqual(assessPowerRemoveThermalZoneWire(4), .valid)
    XCTAssertEqual(assessPowerRemoveThermalZoneWire(0), .refused(.zeroZone))
  }

  func testPollingAndFrequencyWireWidthBoundaries() {
    XCTAssertEqual(assessPowerAllowPollingWire(process: 8, cpuWord: 3), .valid(cpu: 3))
    XCTAssertEqual(
      assessPowerAllowPollingWire(process: 0, cpuWord: 3), .refused(.zeroProcess))
    let wideCPU = UInt64(UInt32.max) + 1
    XCTAssertEqual(
      assessPowerAllowPollingWire(process: 8, cpuWord: wideCPU),
      .refused(.cpuNotUInt32(wideCPU)))
    XCTAssertEqual(assessPowerWithdrawPollingWire(8), .valid)
    XCTAssertEqual(assessPowerWithdrawPollingWire(0), .refusedZeroIdentifier)
    XCTAssertEqual(
      assessPowerSetFrequencyCeilingWire(clusterWord: 2, hertz: 1_000_000),
      .valid(cluster: 2, hertz: 1_000_000))
    XCTAssertEqual(
      assessPowerSetFrequencyCeilingWire(clusterWord: wideCPU, hertz: 0),
      .clusterNotUInt32(wideCPU))
  }

  func testWakeSourceRegistrationWireKindsDevicesAndPatternSpan() {
    XCTAssertEqual(assessRegistration(), .valid(kind: .networkPattern))
    XCTAssertEqual(
      assessRegistration(kind: 0, patternAddress: 0), .valid(kind: .interrupt))
    XCTAssertEqual(
      assessRegistration(device: 0, kind: 1, patternAddress: 0), .valid(kind: .timer))
    XCTAssertEqual(assessRegistration(owner: 0), .refused(.zeroOwner))
    XCTAssertEqual(assessRegistration(kind: 3), .refused(.unknownKind(3)))
    XCTAssertEqual(assessRegistration(device: 0, kind: 0, patternAddress: 0), .refused(.missingDevice))
    XCTAssertEqual(
      assessRegistration(device: 0, kind: 2), .refused(.missingDevice))
    XCTAssertEqual(
      assessRegistration(patternAddress: 0), .refused(.pattern(.missingPatternAddress)))
    XCTAssertEqual(
      assessRegistration(device: 0, kind: 1, patternAddress: 0x1000),
      .refused(.pattern(.unexpectedPatternAddress)))
    XCTAssertEqual(
      assessRegistration(patternAddress: 0x1fff),
      .refused(.pattern(.invalidPatternSpan(.extendsBeyondUserEnd))))
  }

  func testWakePatternRecordContentsAreValidatedAfterCopy() {
    XCTAssertNil(patternRecord().withUnsafeBytes { assessPowerWakePatternRecord($0) })
    XCTAssertEqual(
      patternRecord(version: 2).withUnsafeBytes { assessPowerWakePatternRecord($0) },
      .invalidPatternVersion(2))
    XCTAssertEqual(
      patternRecord(reserved: 1).withUnsafeBytes { assessPowerWakePatternRecord($0) },
      .nonzeroReservedWord(1))
    XCTAssertEqual(
      patternRecord(offset: UInt64(Int.max) + 1).withUnsafeBytes {
        assessPowerWakePatternRecord($0)
      },
      .offsetNotRepresentable(UInt64(Int.max) + 1))
    XCTAssertEqual(
      patternRecord(count: 0).withUnsafeBytes { assessPowerWakePatternRecord($0) },
      .invalidByteCount(0))
    XCTAssertEqual(
      patternRecord(count: 129).withUnsafeBytes { assessPowerWakePatternRecord($0) },
      .invalidByteCount(129))
    XCTAssertEqual(
      patternRecord(maskByte: 0).withUnsafeBytes { assessPowerWakePatternRecord($0) },
      .maskHasNoSignificantByte)
    XCTAssertEqual(assessPowerWakePatternRecord(nil), .copyFailed)
  }

  func testWakeControlWireIdentifiersBooleansAndPatternOutputSpan() {
    XCTAssertEqual(assessPowerUnregisterWakeSourceWire(owner: 1, source: 2), .valid)
    XCTAssertEqual(
      assessPowerUnregisterWakeSourceWire(owner: 0, source: 2), .refused(.zeroOwner))
    XCTAssertEqual(
      assessPowerUnregisterWakeSourceWire(owner: 1, source: 0), .refused(.zeroSource))
    XCTAssertEqual(
      assessPowerSetWakeSourceEnabledWire(owner: 1, source: 2, enabledWord: 1),
      .validBoolean(enabled: true))
    XCTAssertEqual(
      assessPowerSetWakeSourceEnabledWire(owner: 1, source: 2, enabledWord: 2),
      .refused(.booleanNotZeroOrOne(2)))
    XCTAssertEqual(
      assessPowerSelectWakeSourceWire(source: 2, selectedWord: 0),
      .validBoolean(enabled: false))
    XCTAssertEqual(
      assessPowerSelectWakeSourceWire(source: 0, selectedWord: 0), .refused(.zeroSource))
    XCTAssertEqual(
      assessPowerSelectWakeSourceWire(source: 2, selectedWord: 3),
      .refused(.booleanNotZeroOrOne(3)))
    XCTAssertEqual(
      assessPowerReadWakeSourcePatternWire(source: 2, address: 0x1000, userRange: userRange),
      .valid)
    XCTAssertEqual(
      assessPowerReadWakeSourcePatternWire(source: 0, address: 0x1000, userRange: userRange),
      .refused(.zeroSource))
    XCTAssertEqual(
      assessPowerReadWakeSourcePatternWire(source: 2, address: 0x1fff, userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testTransitionWireClosedSelectors() {
    XCTAssertEqual(assessPowerShutdownWire(0), .valid(selector: 0))
    XCTAssertEqual(assessPowerShutdownWire(1), .valid(selector: 1))
    XCTAssertEqual(assessPowerShutdownWire(2), .unknownSelector(2))
    XCTAssertEqual(assessPowerSleepWire(0), .valid(selector: 0))
    XCTAssertEqual(assessPowerSleepWire(1), .valid(selector: 1))
    XCTAssertEqual(assessPowerSleepWire(2), .unknownSelector(2))
  }

  func testPublishInfoWireUnpacksAndValidatesExactFields() {
    let valid = assessPowerPublishInfoWire(
      packedPercentState: 87 | (UInt64(3) << 32),
      packedExternalLowPower: 2 | (UInt64(1) << 32),
      timeToEmpty: 10, timeToFull: 20,
      packedDrawGPU: 450 | (UInt64(75) << 32))
    XCTAssertEqual(
      valid,
      .valid(
        percent: 87, state: 3, external: 2, lowPower: true,
        timeToEmpty: 10, timeToFull: 20, drawMilliwatts: 450, gpuThrottle: 75))
    XCTAssertEqual(
      assessPowerPublishInfoWire(
        packedPercentState: UInt64(UInt32.max), packedExternalLowPower: 0,
        timeToEmpty: 0, timeToFull: 0, packedDrawGPU: 0),
      .valid(
        percent: UInt32.max, state: 0, external: 0, lowPower: false,
        timeToEmpty: 0, timeToFull: 0, drawMilliwatts: 0, gpuThrottle: 0))
    XCTAssertEqual(
      assessPowerPublishInfoWire(
        packedPercentState: 101, packedExternalLowPower: 0,
        timeToEmpty: 0, timeToFull: 0, packedDrawGPU: 0),
      .refused(.invalidPercent(101)))
    XCTAssertEqual(
      assessPowerPublishInfoWire(
        packedPercentState: UInt64(5) << 32, packedExternalLowPower: 0,
        timeToEmpty: 0, timeToFull: 0, packedDrawGPU: 0),
      .refused(.invalidPowerState(5)))
    XCTAssertEqual(
      assessPowerPublishInfoWire(
        packedPercentState: 0, packedExternalLowPower: 5,
        timeToEmpty: 0, timeToFull: 0, packedDrawGPU: 0),
      .refused(.invalidExternalSupply(5)))
    XCTAssertEqual(
      assessPowerPublishInfoWire(
        packedPercentState: 0, packedExternalLowPower: UInt64(2) << 32,
        timeToEmpty: 0, timeToFull: 0, packedDrawGPU: 0),
      .refused(.invalidLowPower(2)))
    XCTAssertEqual(
      assessPowerPublishInfoWire(
        packedPercentState: 0, packedExternalLowPower: 0,
        timeToEmpty: 0, timeToFull: 0, packedDrawGPU: UInt64(101) << 32),
      .refused(.invalidGPUThrottle(101)))
  }
}
