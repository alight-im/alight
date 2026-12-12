import TarwinArchX64
import TarwinPower
import TarwinPowerPorts
import XCTest

final class SystemPowerPortTests: XCTestCase {
  func testTerminalKindsNameTheArchitecturalOperation() {
    XCTAssertEqual(armSystemPowerRequest(.powerOff), .powerOff)
    XCTAssertEqual(armSystemPowerRequest(.restart), .systemReset)
    XCTAssertEqual(rvSystemPowerResetType(.powerOff), .shutdown)
    XCTAssertEqual(rvSystemPowerResetType(.restart), .coldReboot)
  }

  func testHardwareReducedSleepControlIsTheExactByte() {
    XCTAssertEqual(x64ACPIHardwareReducedSleepControl(0), 0x20)
    XCTAssertEqual(x64ACPIHardwareReducedSleepControl(5), 0x34)
    XCTAssertEqual(x64ACPIHardwareReducedSleepControl(7), 0x3c)
    XCTAssertNil(x64ACPIHardwareReducedSleepControl(8))
    XCTAssertNil(x64ACPIHardwareReducedSleepControl(.max))
  }

  func testHardwareReducedSleepControlRegisterValidation() {
    XCTAssertNotNil(
      X64ACPISleepControlRegister(
        space: 0, bitWidth: 8, bitOffset: 0, address: 0x8000_0000_0000))
    XCTAssertNotNil(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0xffff))
    XCTAssertNil(
      X64ACPISleepControlRegister(space: 0, bitWidth: 16, bitOffset: 0, address: 1))
    XCTAssertNil(
      X64ACPISleepControlRegister(space: 0, bitWidth: 8, bitOffset: 1, address: 1))
    XCTAssertNil(
      X64ACPISleepControlRegister(space: 0, bitWidth: 8, bitOffset: 0, address: 0))
    XCTAssertNil(
      X64ACPISleepControlRegister(space: 2, bitWidth: 8, bitOffset: 0, address: 1))
    XCTAssertNil(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x1_0000))
  }

  func testLegacySleepControlSetsTypeAndEnableAndKeepsOtherBits() throws {
    XCTAssertEqual(try XCTUnwrap(x64ACPILegacySleepControl(5, current: 0xffff)), 0xf7ff)
    XCTAssertEqual(try XCTUnwrap(x64ACPILegacySleepControl(0, current: 0x0207)), 0x2207)
    XCTAssertNil(x64ACPILegacySleepControl(8, current: 0))
  }

  func testLegacyPowerOffEvidenceValidation() {
    XCTAssertNotNil(
      X64ACPILegacyPowerOff(
        pm1aPort: 0x1004, pm1bPort: 0x1008, controlLength: 4, sleepTypeA: 7, sleepTypeB: 6))
    XCTAssertNotNil(
      X64ACPILegacyPowerOff(pm1aPort: 0xfffc, pm1bPort: nil, controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0, pm1bPort: nil, controlLength: 4, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0xffff, pm1bPort: nil, controlLength: 4, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0x1004, pm1bPort: 0xffff, controlLength: 4, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0x1004, pm1bPort: 0x1004, controlLength: 4, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0x1004, pm1bPort: nil, controlLength: 4, sleepTypeA: 8, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0x1004, pm1bPort: nil, controlLength: 4, sleepTypeA: 5, sleepTypeB: 8))
    XCTAssertNil(
      X64ACPILegacyPowerOff(pm1aPort: 0x1004, pm1bPort: nil, controlLength: 1, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNotNil(
      X64ACPILegacyPowerOff(
        pm1a: .memory(physical: 0xfed0_0000, mapped: 0xffff_8000_fed0_0000, accessBytes: 2),
        pm1b: nil, controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(
        pm1a: .memory(physical: 0, mapped: 0xffff_8000_fed0_0000, accessBytes: 2),
        pm1b: nil, controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(
        pm1a: .memory(physical: 0xfed0_0000, mapped: 0xffff_8000_fed0_0001, accessBytes: 2),
        pm1b: nil, controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(
        pm1a: .memory(physical: 0x1000, mapped: 0xffff_8000_0000_1004, accessBytes: 2),
        pm1b: nil, controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(
        pm1a: .port(0x1004, accessBytes: 1), pm1b: .port(0x1004, accessBytes: 2),
        controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
    XCTAssertNil(
      X64ACPILegacyPowerOff(
        pm1a: .memory(physical: 0xfed0_0000, mapped: 0xffff_8000_fed0_0000, accessBytes: 2),
        pm1b: .memory(physical: 0xfed0_1000, mapped: 0xffff_8000_fed0_0000, accessBytes: 2),
        controlLength: 2, sleepTypeA: 5, sleepTypeB: 5))
  }

  func testACPIRegisterMappingValidationRequiresTheSameInPageOffset() {
    XCTAssertTrue(
      x64ACPIRegisterMappingValid(
        physical: 0xfed0_0120, mapped: 0xffff_8000_1000_0120))
    XCTAssertFalse(
      x64ACPIRegisterMappingValid(
        physical: 0xfed0_0120, mapped: 0xffff_8000_1000_0124))
    XCTAssertFalse(x64ACPIRegisterMappingValid(physical: 0, mapped: 0xffff_8000_1000_0000))
    XCTAssertFalse(x64ACPIRegisterMappingValid(physical: 0xfed0_0120, mapped: 0))
  }

  func testLegacyControlAccessConversionAdmitsIOPortAndMemory() {
    XCTAssertEqual(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0xfffc, mappedAddress: 0),
      .port(0xfffc, accessBytes: 2))
    XCTAssertEqual(
      x64ACPILegacyControlAccess(
        space: 0, bitWidth: 32, bitOffset: 0, accessSize: 0, address: 0xfed0_0000,
        mappedAddress: 0xffff_8000_fed0_0000),
      .memory(physical: 0xfed0_0000, mapped: 0xffff_8000_fed0_0000, accessBytes: 2))
    XCTAssertEqual(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 0, accessSize: 1,
        address: 0xfffc, mappedAddress: 0),
      .port(0xfffc, accessBytes: 1))
    XCTAssertEqual(
      x64ACPILegacyControlAccess(
        space: 0, bitWidth: 16, bitOffset: 0, accessSize: 1, address: 0xfed0_0000,
        mappedAddress: 0xffff_8000_fed0_0000),
      .memory(physical: 0xfed0_0000, mapped: 0xffff_8000_fed0_0000, accessBytes: 1))
    XCTAssertEqual(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 0, accessSize: 2, address: 0x2004,
        mappedAddress: 0),
      .port(0x2004, accessBytes: 2))
    XCTAssertNil(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 8, bitOffset: 0, accessSize: 0, address: 0x1004, mappedAddress: 0))
    XCTAssertNil(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 1, accessSize: 0, address: 0x1004, mappedAddress: 0))
    XCTAssertNil(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0xffff, mappedAddress: 0))
    XCTAssertNil(
      x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 0, accessSize: 3,
        address: 0x1004, mappedAddress: 0))
    XCTAssertNil(
      x64ACPILegacyControlAccess(
        space: 2, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0x1004, mappedAddress: 0))
    XCTAssertNil(
      x64ACPILegacyControlAccess(
        space: 0, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0xfed0_0000,
        mappedAddress: 0xffff_8000_fed0_0002))
  }

  func testLegacyControlSelectionPrefersAUsableExtendedAddress() {
    XCTAssertEqual(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0x1004,
        extended: X64ACPIGenericControlAddress(
          space: 1, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0x2004),
        mappedAddress: 0),
      .port(0x2004, accessBytes: 2))
    XCTAssertEqual(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0x1004,
        extended: X64ACPIGenericControlAddress(
          space: 0, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0xfed0_0000),
        mappedAddress: 0xffff_8000_fed0_0000),
      .memory(physical: 0xfed0_0000, mapped: 0xffff_8000_fed0_0000, accessBytes: 2))
    XCTAssertEqual(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0x1004,
        extended: X64ACPIGenericControlAddress(
          space: 1, bitWidth: 16, bitOffset: 0, accessSize: 1, address: 0x2004),
        mappedAddress: 0),
      .port(0x2004, accessBytes: 1))
    XCTAssertEqual(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0x1004,
        extended: X64ACPIGenericControlAddress(
          space: 2, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0x2004),
        mappedAddress: 0),
      .port(0x1004, accessBytes: 2))
    XCTAssertEqual(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0x1004,
        extended: X64ACPIGenericControlAddress(
          space: 0, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0xfed0_0000),
        mappedAddress: 0),
      .port(0x1004, accessBytes: 2))
    XCTAssertEqual(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0x1004, extended: nil, mappedAddress: 0),
      .port(0x1004, accessBytes: 2))
    XCTAssertNil(
      x64SelectACPILegacyControlAccess(
        legacyPort: 0,
        extended: X64ACPIGenericControlAddress(
          space: 2, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0x2004),
        mappedAddress: 0))
  }

  func testComposeLegacyPowerOffRequiresEveryDescribedPartition() throws {
    let composed = try XCTUnwrap(
      x64ComposeACPILegacyPowerOff(
        pm1aLegacyPort: 0x1000,
        pm1aExtended: X64ACPIGenericControlAddress(
          space: 1, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0x2000),
        pm1aMappedAddress: 0,
        pm1bLegacyPort: 0x1004, pm1bExtended: nil, pm1bMappedAddress: 0,
        controlLength: 2, sleepTypeA: 5, sleepTypeB: 6))
    XCTAssertEqual(composed.pm1a, .port(0x2000, accessBytes: 2))
    XCTAssertEqual(composed.pm1b, .port(0x1004, accessBytes: 2))

    XCTAssertNil(
      x64ComposeACPILegacyPowerOff(
        pm1aLegacyPort: 0x1000, pm1aExtended: nil, pm1aMappedAddress: 0,
        pm1bLegacyPort: 0,
        pm1bExtended: X64ACPIGenericControlAddress(
          space: 0, bitWidth: 16, bitOffset: 0, accessSize: 0, address: 0xfed0_0000),
        pm1bMappedAddress: 0,
        controlLength: 2, sleepTypeA: 5, sleepTypeB: 6))
    XCTAssertNil(
      x64ComposeACPILegacyPowerOff(
        pm1aLegacyPort: 0x1000, pm1aExtended: nil, pm1aMappedAddress: 0,
        pm1bLegacyPort: 0x1000, pm1bExtended: nil, pm1bMappedAddress: 0,
        controlLength: 2, sleepTypeA: 5, sleepTypeB: 6))
  }

  func testLegacyPowerOffWritesEnabledPM1aBeforePM1b() throws {
    let method = try XCTUnwrap(
      X64ACPILegacyPowerOff(
        pm1aPort: 0x1004, pm1bPort: 0x1008, controlLength: 4, sleepTypeA: 5, sleepTypeB: 6))
    let values: [UInt16: UInt16] = [0x1004: 0x0001, 0x1008: 0x0200]
    var reads: [UInt16] = []
    var events: [UInt32] = []
    XCTAssertTrue(
      x64WriteACPILegacyPowerOff(
        method,
        read: { access in
          guard case .port(let port, _) = access else { return nil }
          reads.append(port)
          return values[port]
        },
        write: { access, value in
          guard case .port(let port, _) = access else { return }
          events.append(UInt32(port) << 16 | UInt32(value))
        }))
    XCTAssertEqual(reads, [0x1004, 0x1008])
    XCTAssertEqual(
      events,
      [
        0x1004_3601,
        0x1008_3a01,
      ])
  }

  func testLegacyMemoryEvidenceValidationIsPagingModeIndependent() {
    let pm1aPhysical: UInt64 = 0xfed0_0048
    let pm1bPhysical: UInt64 = 0xfed0_0088
    let fourLevelMapping = UInt64(0xffff_8000) << 32 | (pm1aPhysical & 0xfff)
    let fiveLevelOnlyMapping = UInt64(0xff80) << 48 | (pm1bPhysical & 0xfff)
    XCTAssertFalse(x64MMIOAccessValid(fiveLevelOnlyMapping, width: 2, la57: false))
    XCTAssertTrue(x64MMIOAccessValid(fiveLevelOnlyMapping, width: 2, la57: true))
    XCTAssertNotNil(
      X64ACPILegacyPowerOff(
        pm1a: .memory(physical: pm1aPhysical, mapped: fourLevelMapping, accessBytes: 2),
        pm1b: .memory(physical: pm1bPhysical, mapped: fiveLevelOnlyMapping, accessBytes: 2),
        controlLength: 2, sleepTypeA: 4, sleepTypeB: 4))
  }

  func testLegacyPowerOffMissingReadIsBeforeEveryWrite() throws {
    let method = try XCTUnwrap(
      X64ACPILegacyPowerOff(
        pm1aPort: 0x1004, pm1bPort: 0x1008, controlLength: 4, sleepTypeA: 5, sleepTypeB: 6))
    var writes = 0
    XCTAssertFalse(
      x64WriteACPILegacyPowerOff(
        method,
        read: { access in access == method.pm1a ? 0xffff : nil },
        write: { _, _ in writes += 1 }))
    XCTAssertEqual(writes, 0)
  }

  func testHardwareReducedPowerOffEvidenceValidation() throws {
    let register = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 0, bitWidth: 8, bitOffset: 0, address: 0x1000))
    XCTAssertNotNil(X64ACPIHardwareReducedPowerOff(register: register, sleepType: 5))
    XCTAssertNil(X64ACPIHardwareReducedPowerOff(register: register, sleepType: 8))
  }

  func testPM1StatusDecodeAndWriteOneToClearAreExact() {
    let raw = x64acpiPM1TimerStatusBit | x64acpiPM1BusMasterStatusBit
      | x64acpiPM1PowerButtonStatusBit | x64acpiPM1SleepButtonStatusBit
      | x64acpiPM1RTCStatusBit | x64acpiPM1IgnoredStatusBit
      | x64acpiPM1PCIExpressWakeStatusBit | x64acpiPM1WakeStatusBit | UInt16(1 << 1) | UInt16(1 << 12)
    let status = X64ACPIPM1Status(rawValue: raw)
    XCTAssertTrue(status.timerCarry)
    XCTAssertTrue(status.busMaster)
    XCTAssertFalse(status.global)
    XCTAssertTrue(status.powerButton)
    XCTAssertTrue(status.sleepButton)
    XCTAssertTrue(status.rtc)
    XCTAssertTrue(status.pciExpressWake)
    XCTAssertTrue(status.wake)
    XCTAssertEqual(status.ignoredBits, x64acpiPM1IgnoredStatusBit)
    XCTAssertEqual(status.reservedBits, UInt16(1 << 1) | UInt16(1 << 12))

    let write = x64acpiPM1PowerButtonStatusBit | x64acpiPM1IgnoredStatusBit | UInt16(1 << 1)
    XCTAssertEqual(
      x64ACPIPM1StatusAfterWrite(current: 0xffff, write: write),
      0xffff & ~x64acpiPM1PowerButtonStatusBit)
  }

  func testPM1EnableWriteSupportAndSCIAreExact() {
    XCTAssertEqual(
      x64ACPIPM1EnableWrite(
        requested: 0xffff, timer: true, global: true,
        fixedPowerButton: true, fixedSleepButton: true,
        rtcFixedStatus: true, pciExpressWake: true),
      x64acpiPM1KnownEnableMask)
    XCTAssertEqual(
      x64ACPIPM1EnableWrite(
        requested: 0xffff, timer: true, global: false,
        fixedPowerButton: false, fixedSleepButton: true,
        rtcFixedStatus: false, pciExpressWake: false),
      x64acpiPM1TimerEnableBit | x64acpiPM1SleepButtonEnableBit)

    XCTAssertTrue(
      x64ACPIPM1FixedEventSCI(
        status: x64acpiPM1PowerButtonStatusBit,
        enable: x64acpiPM1PowerButtonEnableBit))
    XCTAssertFalse(
      x64ACPIPM1FixedEventSCI(
        status: x64acpiPM1PowerButtonStatusBit, enable: 0))
    XCTAssertFalse(
      x64ACPIPM1FixedEventSCI(
        status: x64acpiPM1RTCStatusBit, enable: x64acpiPM1RTCEnableBit))
    XCTAssertFalse(
      x64ACPIPM1FixedEventSCI(
        status: x64acpiPM1PCIExpressWakeStatusBit,
        enable: x64acpiPM1PCIExpressWakeDisableBit))
  }

  func testPM1EventBlockLayoutUsesEqualHalves() {
    XCTAssertEqual(x64ACPIPM1EventBlockLayout(byteLength: 4)?.statusBytes, 2)
    XCTAssertEqual(x64ACPIPM1EventBlockLayout(byteLength: 4)?.enableByteOffset, 2)
    XCTAssertEqual(x64ACPIPM1EventBlockLayout(byteLength: 8)?.statusBytes, 4)
    XCTAssertEqual(x64ACPIPM1EventBlockLayout(byteLength: 8)?.enableByteOffset, 4)
    XCTAssertNil(x64ACPIPM1EventBlockLayout(byteLength: 2))
    XCTAssertNil(x64ACPIPM1EventBlockLayout(byteLength: 5))
  }

  func testPM1EventBlocksValidateEqualHalvesAndDistinctPartitions() throws {
    let events = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: 0x1004, byteLength: 4))
    XCTAssertEqual(events.halfByteLength, 2)
    XCTAssertEqual(events.enableByteOffset, 2)
    XCTAssertNil(X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: nil, byteLength: 2))
    XCTAssertNil(X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: nil, byteLength: 5))
    XCTAssertNil(X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: 0x1000, byteLength: 4))
    XCTAssertNil(X64ACPIPM1EventBlocks(pm1aPort: 0, pm1bPort: nil, byteLength: 4))
  }

  func testComposePM1EventsPrefersExtendedAndRequiresEveryPartition() throws {
    let composed = try XCTUnwrap(
      x64ComposeACPIPM1Events(
        pm1aLegacyPort: 0x1000,
        pm1aExtended: X64ACPIGenericControlAddress(
          space: 1, bitWidth: 32, bitOffset: 0, accessSize: 0, address: 0x2000),
        pm1aMappedAddress: 0,
        pm1bLegacyPort: 0x1004, pm1bExtended: nil, pm1bMappedAddress: 0,
        byteLength: 4))
    XCTAssertEqual(composed.pm1a, .port(0x2000, accessBytes: 2))
    XCTAssertEqual(composed.pm1b, .port(0x1004, accessBytes: 2))

    XCTAssertNil(
      x64ComposeACPIPM1Events(
        pm1aLegacyPort: 0x1000, pm1aExtended: nil, pm1aMappedAddress: 0,
        pm1bLegacyPort: 0,
        pm1bExtended: X64ACPIGenericControlAddress(
          space: 0, bitWidth: 32, bitOffset: 0, accessSize: 0, address: 0xfed0_0000),
        pm1bMappedAddress: 0,
        byteLength: 4))
    XCTAssertNil(
      x64ComposeACPIPM1Events(
        pm1aLegacyPort: 0x1000, pm1aExtended: nil, pm1aMappedAddress: 0,
        pm1bLegacyPort: 0x1000, pm1bExtended: nil, pm1bMappedAddress: 0,
        byteLength: 4))
  }

  func testPM1EventLogicalReadsORPartitionsAtExactHalfOffsets() throws {
    let events = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: 0x1004, byteLength: 4))
    var reads: [UInt32] = []
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { access, offset in
      guard case .port(let port, _) = access else { return nil }
      reads.append(UInt32(port) << 8 | UInt32(offset))
      switch (port, offset) {
      case (0x1000, 0): return x64acpiPM1PowerButtonStatusBit
      case (0x1004, 0): return x64acpiPM1RTCStatusBit
      case (0x1000, 2): return x64acpiPM1PowerButtonEnableBit
      case (0x1004, 2): return x64acpiPM1RTCEnableBit
      default: return 0
      }
    }
    XCTAssertEqual(
      x64ReadACPIPM1EventStatus(events, read: read),
      x64acpiPM1PowerButtonStatusBit | x64acpiPM1RTCStatusBit)
    XCTAssertEqual(
      x64ReadACPIPM1EventEnable(events, read: read),
      x64acpiPM1PowerButtonEnableBit | x64acpiPM1RTCEnableBit)
    XCTAssertEqual(reads, [0x1000_00, 0x1004_00, 0x1000_02, 0x1004_02])
  }

  func testPM1EventStatusClearWritesOnlyImplementedBitsToEveryPartition() throws {
    let events = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: 0x1004, byteLength: 4))
    var writes: [UInt32] = []
    let clear = x64ClearACPIPM1EventStatus(
      events,
      bits: x64acpiPM1PowerButtonStatusBit | x64acpiPM1IgnoredStatusBit | UInt16(1 << 1),
      write: { access, offset, value in
        guard case .port(let port, _) = access else { return }
        writes.append(UInt32(port) << 16 | UInt32(offset) << 8 | UInt32(value))
      })
    XCTAssertEqual(clear, x64acpiPM1PowerButtonStatusBit)
    XCTAssertEqual(
      writes,
      [
        UInt32(0x1000) << 16 | UInt32(x64acpiPM1PowerButtonStatusBit),
        UInt32(0x1004) << 16 | UInt32(x64acpiPM1PowerButtonStatusBit),
      ])

    writes.removeAll()
    XCTAssertEqual(
      x64ClearACPIPM1EventStatus(
        events, bits: x64acpiPM1IgnoredStatusBit | UInt16(1 << 1),
        write: { access, offset, value in
          guard case .port(let port, _) = access else { return }
          writes.append(UInt32(port) << 16 | UInt32(offset) << 8 | UInt32(value))
        }),
      0)
    XCTAssertEqual(writes, [])
  }

  func testPM1EventEnableProgramWritesMaskedValueAtEnableOffset() throws {
    let events = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1000, pm1bPort: 0x1004, byteLength: 4))
    var writes: [UInt32] = []
    let value = x64ProgramACPIPM1EventEnable(
      events,
      requested: 0xffff, timer: true, global: false,
      fixedPowerButton: false, fixedSleepButton: true,
      rtcFixedStatus: false, pciExpressWake: false,
      write: { access, offset, value in
        guard case .port(let port, _) = access else { return }
        writes.append(UInt32(port) << 16 | UInt32(offset) << 8 | UInt32(value))
      })
    let expected = x64acpiPM1TimerEnableBit | x64acpiPM1SleepButtonEnableBit
    XCTAssertEqual(value, expected)
    XCTAssertEqual(
      writes,
      [
        UInt32(0x1000) << 16 | UInt32(2) << 8 | UInt32(expected),
        UInt32(0x1004) << 16 | UInt32(2) << 8 | UInt32(expected),
      ])
  }

  func testGPEBlockLayoutUsesEqualHalves() {
    XCTAssertEqual(
      x64ACPICPEBlockLayout(byteLength: 2)?.statusBytes, 1)
    XCTAssertEqual(
      x64ACPICPEBlockLayout(byteLength: 16)?.enableByteOffset, 8)
    XCTAssertNil(x64ACPICPEBlockLayout(byteLength: 0))
    XCTAssertNil(x64ACPICPEBlockLayout(byteLength: 1))
    XCTAssertNil(x64ACPICPEBlockLayout(byteLength: 9))
  }

  func testGPELocationMapsExactEventNumbering() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 16))
    let gpe1 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe8, accessBytes: 1), byteLength: 8))
    // GPE0 numbers [0, 64); a base of exactly 64 is adjacent, not overlap.
    let adjacent = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x40))
    let first = try XCTUnwrap(adjacent.location(gpe: 0))
    XCTAssertEqual(first.block, .gpe0)
    XCTAssertEqual(first.byteIndex, 0)
    XCTAssertEqual(first.bit, 0)
    XCTAssertEqual(first.mask, 1)
    let last0 = try XCTUnwrap(adjacent.location(gpe: 63))
    XCTAssertEqual(last0.block, .gpe0)
    XCTAssertEqual(last0.byteIndex, 7)
    XCTAssertEqual(last0.bit, 7)
    XCTAssertEqual(last0.mask, 0x80)
    // A base inside GPE0's numbering makes bit numbers ambiguous; the
    // composition refuses it.
    XCTAssertNil(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x20))
    XCTAssertNil(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x3f))
    let separate = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x80))
    let g1 = try XCTUnwrap(separate.location(gpe: 0x80))
    XCTAssertEqual(g1.block, .gpe1)
    XCTAssertEqual(g1.byteIndex, 0)
    XCTAssertEqual(g1.bit, 0)
    let g1last = try XCTUnwrap(separate.location(gpe: 0x80 + 31))
    XCTAssertEqual(g1last.block, .gpe1)
    XCTAssertEqual(g1last.byteIndex, 3)
    XCTAssertEqual(g1last.bit, 7)
    XCTAssertNil(separate.location(gpe: 0x80 + 32))
    // The adjacent composition answers GPE1's first event at its base.
    let adjG1 = try XCTUnwrap(adjacent.location(gpe: 0x40))
    XCTAssertEqual(adjG1.block, .gpe1)
    XCTAssertEqual(adjG1.byteIndex, 0)
    // GPE0-only machines refuse nothing: numbers past the block are absent.
    let single = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    XCTAssertNil(single.location(gpe: 64))
    // Neither block is not a composition.
    XCTAssertNil(X64ACPICPEBlocks(gpe0: nil, gpe1: nil, gpe1Base: 0))
    // An absent GPE1 carries no base.
    XCTAssertNil(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 1))
  }

  func testGPEBlockValidationRefusesBadShapes() {
    XCTAssertNotNil(X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 2))
    XCTAssertNotNil(X64ACPICPEBlock(access: .port(0xafe1, accessBytes: 1), byteLength: 2))
    // Byte-wide registers need no alignment, but the access must exist.
    XCTAssertNil(X64ACPICPEBlock(access: .port(0, accessBytes: 1), byteLength: 2))
    XCTAssertNil(X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 3))
    XCTAssertNil(X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 0))
    XCTAssertNil(
      X64ACPICPEBlock(
        access: .memory(physical: 0, mapped: 0xffff_8000_fed0_0000, accessBytes: 1),
        byteLength: 2))
    XCTAssertNotNil(
      X64ACPICPEBlock(
        access: .memory(physical: 0xfed0_0001, mapped: 0xffff_8000_fed0_0001, accessBytes: 1),
        byteLength: 2))
  }

  func testComposeGPEBlocksPrefersExtendedAndRequiresUsableBlocks() throws {
    let memoryExtended = X64ACPIGenericControlAddress(
      space: 0, bitWidth: 64, bitOffset: 0, accessSize: 1, address: 0xfed0_0000)
    let blocks = try XCTUnwrap(
      x64ComposeACPICPEBlocks(
        gpe0LegacyPort: 0xafe0, gpe0Extended: memoryExtended,
        gpe0MappedAddress: 0xffff_8000_fed0_0000, gpe0ByteLength: 8,
        gpe1LegacyPort: 0, gpe1Extended: nil,
        gpe1MappedAddress: 0, gpe1ByteLength: 0,
        gpe1Base: 0))
    guard case .memory(let physical, let mapped, _) = blocks.gpe0?.access else {
      return XCTFail("extended memory form must win over the legacy port")
    }
    XCTAssertEqual(physical, 0xfed0_0000)
    XCTAssertEqual(mapped, 0xffff_8000_fed0_0000)
    XCTAssertNil(blocks.gpe1)

    // An unmapped memory extended form falls back to the legacy port.
    let legacy = try XCTUnwrap(
      x64ComposeACPICPEBlocks(
        gpe0LegacyPort: 0xafe0, gpe0Extended: memoryExtended,
        gpe0MappedAddress: 0, gpe0ByteLength: 8,
        gpe1LegacyPort: 0, gpe1Extended: nil,
        gpe1MappedAddress: 0, gpe1ByteLength: 0,
        gpe1Base: 0))
    guard case .port(let port, let accessBytes) = legacy.gpe0?.access else {
      return XCTFail("an unusable extended form falls back to the legacy port")
    }
    XCTAssertEqual(port, 0xafe0)
    XCTAssertEqual(accessBytes, 1)

    // A stated length with no usable address form refuses rather than
    // composing a block nobody can read.
    XCTAssertNil(
      x64ComposeACPICPEBlocks(
        gpe0LegacyPort: 0, gpe0Extended: nil,
        gpe0MappedAddress: 0, gpe0ByteLength: 8,
        gpe1LegacyPort: 0, gpe1Extended: nil,
        gpe1MappedAddress: 0, gpe1ByteLength: 0,
        gpe1Base: 0))
  }

  func testGPEStatusAndEnableByteAccessesUseExactHalfOffsets() throws {
    let block = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 16))
    var reads: [UInt32] = []
    var writes: [UInt32] = []
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { access, offset in
      guard case .port(let port, _) = access else { return nil }
      reads.append(UInt32(port) << 8 | UInt32(offset))
      return 0xa5
    }
    let write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void = { access, offset, value in
      guard case .port(let port, _) = access else { return }
      writes.append(UInt32(port) << 16 | UInt32(offset) << 8 | UInt32(value))
    }
    XCTAssertEqual(x64ReadACPICPEStatusByte(block, byteIndex: 0, read: read), 0xa5)
    XCTAssertEqual(x64ReadACPICPEStatusByte(block, byteIndex: 7, read: read), 0xa5)
    XCTAssertNil(x64ReadACPICPEStatusByte(block, byteIndex: 8, read: read))
    XCTAssertEqual(x64ReadACPICPEEnableByte(block, byteIndex: 0, read: read), 0xa5)
    XCTAssertEqual(x64ReadACPICPEEnableByte(block, byteIndex: 7, read: read), 0xa5)
    XCTAssertNil(x64ReadACPICPEEnableByte(block, byteIndex: 8, read: read))
    XCTAssertEqual(
      reads,
      [
        UInt32(0xafe0) << 8 | 0, UInt32(0xafe0) << 8 | 7,
        UInt32(0xafe0) << 8 | 8, UInt32(0xafe0) << 8 | 15,
      ])
    x64WriteACPICPEEnableByte(block, byteIndex: 2, value: 0x10, write: write)
    XCTAssertEqual(writes, [UInt32(0xafe0) << 16 | UInt32(10) << 8 | 0x10])

    writes.removeAll()
    XCTAssertEqual(x64ClearACPICPEStatusByte(block, byteIndex: 3, bits: 0x20, write: write), 0x20)
    XCTAssertEqual(writes, [UInt32(0xafe0) << 16 | UInt32(3) << 8 | 0x20])
    writes.removeAll()
    XCTAssertEqual(x64ClearACPICPEStatusByte(block, byteIndex: 3, bits: 0, write: write), 0)
    XCTAssertEqual(writes, [])
    XCTAssertEqual(x64ClearACPICPEStatusByte(block, byteIndex: 8, bits: 1, write: write), 0)

    XCTAssertEqual(x64ClearAllACPICPEStatus(block, write: write), 8)
    XCTAssertEqual(writes.count, 8)
    for index in 0..<8 {
      XCTAssertEqual(writes[index], UInt32(0xafe0) << 16 | UInt32(index) << 8 | 0xff)
    }
  }

  func testGPEStatusAndPendingArithmeticIsExact() {
    XCTAssertEqual(x64ACPICPEStatusByteAfterWrite(current: 0xff, write: 0x01), 0xfe)
    XCTAssertEqual(x64ACPICPEStatusByteAfterWrite(current: 0xff, write: 0x00), 0xff)
    XCTAssertEqual(x64ACPICPEStatusByteAfterWrite(current: 0x07, write: 0x02), 0x05)
    // A clear request for a bit that is not set changes nothing.
    XCTAssertEqual(x64ACPICPEStatusByteAfterWrite(current: 0x05, write: 0x02), 0x05)
    XCTAssertEqual(x64ACPICPEPendingMask(statusByte: 0xa5, enableByte: 0x0f), 0x05)
    XCTAssertEqual(x64ACPICPEPendingMask(statusByte: 0xa5, enableByte: 0x00), 0x00)
    XCTAssertEqual(x64ACPICPEEnableWrite(current: 0x01, mask: 0x10, armed: true), 0x11)
    XCTAssertEqual(x64ACPICPEEnableWrite(current: 0x11, mask: 0x10, armed: false), 0x01)
    XCTAssertEqual(x64ACPICPEEnableWrite(current: 0x01, mask: 0x10, armed: false), 0x01)
    XCTAssertTrue(x64ACPICPEEventSignaled(statusByte: 0x10, enableByte: 0x10, mask: 0x10))
    XCTAssertFalse(x64ACPICPEEventSignaled(statusByte: 0x10, enableByte: 0x01, mask: 0x10))
    XCTAssertFalse(x64ACPICPEEventSignaled(statusByte: 0x01, enableByte: 0x10, mask: 0x10))
  }

  func testGPEProgramEventRevisesOneBitAndKeepsSiblings() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 16))
    let gpe1 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe8, accessBytes: 1), byteLength: 8))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x40))
    var enableMemory = [UInt8](repeating: 0, count: 64)
    var writes: [UInt32] = []
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { access, offset in
      guard case .port(let port, _) = access else { return nil }
      return enableMemory[Int(offset) + (port == 0xafe8 ? 32 : 0)]
    }
    let write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void = { access, offset, value in
      guard case .port(let port, _) = access else { return }
      enableMemory[Int(offset) + (port == 0xafe8 ? 32 : 0)] = value
      writes.append(UInt32(port) << 16 | UInt32(offset) << 8 | UInt32(value))
    }
    // Sibling events already armed in the same byte must survive. GPE1's
    // enable byte zero lives at the half-length offset four of the block.
    enableMemory[36] = 0x05
    let location = try XCTUnwrap(blocks.location(gpe: 0x45))
    XCTAssertEqual(location.block, .gpe1)
    XCTAssertEqual(location.byteIndex, 0)
    XCTAssertEqual(location.bit, 5)
    XCTAssertTrue(x64ProgramACPICPEEvent(blocks, at: location, armed: true, read: read, write: write))
    XCTAssertEqual(writes, [UInt32(0xafe8) << 16 | UInt32(4) << 8 | UInt32(0x25)])
    writes.removeAll()
    XCTAssertTrue(x64ProgramACPICPEEvent(blocks, at: location, armed: false, read: read, write: write))
    XCTAssertEqual(writes, [UInt32(0xafe8) << 16 | UInt32(4) << 8 | UInt32(0x05)])
    // A GPE0 event programs in its own block, not the sibling's.
    writes.removeAll()
    let zero = try XCTUnwrap(blocks.location(gpe: 9))
    XCTAssertTrue(x64ProgramACPICPEEvent(blocks, at: zero, armed: true, read: read, write: write))
    XCTAssertEqual(writes, [UInt32(0xafe0) << 16 | UInt32(9) << 8 | UInt32(0x02)])
  }

  func testHardwareReducedSleepStatusArithmeticIsExact() {
    XCTAssertTrue(x64ACPIHardwareReducedWakeSignaled(status: 0x80))
    XCTAssertTrue(x64ACPIHardwareReducedWakeSignaled(status: 0xff))
    XCTAssertFalse(x64ACPIHardwareReducedWakeSignaled(status: 0x7f))
    XCTAssertFalse(x64ACPIHardwareReducedWakeSignaled(status: 0))
    // Write-one-to-clear drops exactly the written bits; a zero write is no
    // operation, and only bit seven is ever a correct clear request.
    XCTAssertEqual(x64ACPIHardwareReducedSleepStatusAfterWrite(current: 0x80, write: 0x80), 0)
    XCTAssertEqual(x64ACPIHardwareReducedSleepStatusAfterWrite(current: 0x80, write: 0), 0x80)
    XCTAssertEqual(x64acpiHardwareReducedWakeStatusBit, 0x80)
  }

  func testHardwareReducedSleepRegisterPairValidation() throws {
    let control = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x600))
    let status = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x601))
    XCTAssertNotNil(X64ACPIHardwareReducedSleepRegisters(control: control, status: status))
    // One register cannot be both the entry write and the wake readback.
    XCTAssertNil(X64ACPIHardwareReducedSleepRegisters(control: control, status: control))
    // Distinct spaces may coincide in address: a system-memory register
    // and a system-I/O port are different hardware.
    let memory601 = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 0, bitWidth: 8, bitOffset: 0, address: 0x1600))
    XCTAssertNotNil(
      X64ACPIHardwareReducedSleepRegisters(
        control: memory601, controlMappedAddress: 0xffff_8000_0000_1600, status: status))
    // System-memory forms require composition's exact in-page agreeing mapping.
    let memory = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 0, bitWidth: 8, bitOffset: 0, address: 0xfed0_0004))
    XCTAssertNotNil(
      X64ACPIHardwareReducedSleepRegisters(
        control: memory, controlMappedAddress: 0xffff_8000_fed0_0004, status: status))
    XCTAssertNil(
      X64ACPIHardwareReducedSleepRegisters(
        control: memory, controlMappedAddress: 0, status: status))
    XCTAssertNil(
      X64ACPIHardwareReducedSleepRegisters(
        control: memory, controlMappedAddress: 0xffff_8000_fed0_0005, status: status))
  }

  func testHardwareReducedSleepAccessValidationCarriesThePagingMode() throws {
    let port = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0xffff))
    XCTAssertTrue(
      x64ACPIHardwareReducedSleepAccessValid(
        port, mappedAddress: 0, la57: false))
    XCTAssertTrue(
      x64ACPIHardwareReducedSleepAccessValid(
        port, mappedAddress: 0, la57: true))

    let memory = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 0, bitWidth: 8, bitOffset: 0, address: 0xfed0_0004))
    let fourLevel = UInt64(0xffff_8000_fed0_0004)
    XCTAssertTrue(
      x64ACPIHardwareReducedSleepAccessValid(
        memory, mappedAddress: fourLevel, la57: false))
    XCTAssertTrue(
      x64ACPIHardwareReducedSleepAccessValid(
        memory, mappedAddress: fourLevel, la57: true))

    // The la57-only kernel-half address is canonical in five-level paging
    // and merely a noncanonical hole address in four-level paging, even
    // though its in-page offset agrees with the firmware physical address.
    let la57Only = (UInt64(0xff80) << 48) | (UInt64(0xfed0_0004) & 0xfff)
    XCTAssertFalse(
      x64ACPIHardwareReducedSleepAccessValid(
        memory, mappedAddress: la57Only, la57: false))
    XCTAssertTrue(
      x64ACPIHardwareReducedSleepAccessValid(
        memory, mappedAddress: la57Only, la57: true))
    // The narrower machine answer never repairs a mismatched in-page offset.
    XCTAssertFalse(
      x64ACPIHardwareReducedSleepAccessValid(
        memory, mappedAddress: fourLevel + 1, la57: false))
  }

  func testHardwareReducedSleepStatusAccessesAreExact() throws {
    let control = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x600))
    let status = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x601))
    let registers = try XCTUnwrap(
      X64ACPIHardwareReducedSleepRegisters(control: control, status: status))
    // The readback names the status register exactly; a missing answer is
    // absent evidence, not a zero byte.
    XCTAssertEqual(
      x64ReadACPIHardwareReducedSleepStatus(
        registers,
        read: { space, address in
          space == .systemIO && address == 0x601 ? 0x80 : nil
        }),
      0x80)
    XCTAssertNil(
      x64ReadACPIHardwareReducedSleepStatus(registers, read: { _, _ in nil }))
    // The clear writes exactly bit seven to the status register and nothing
    // to the control register.
    var writes: [UInt32] = []
    let cleared = x64ClearACPIHardwareReducedWakeStatus(
      registers,
      write: { space, address, value in
        writes.append(UInt32(address) << 8 | UInt32(value))
      })
    XCTAssertEqual(cleared, 0x80)
    XCTAssertEqual(writes, [UInt32(0x601) << 8 | UInt32(0x80)])
  }

  func testPM1SleepWakeEnableRequestIsExactAboutTheDisableInversion() {
    let all = x64ACPIPM1SleepWakeEnableRequest(
      X64ACPIPM1SleepWakeArming(
        rtcAlarm: true, powerButton: true, sleepButton: true, pciExpressWake: true))
    XCTAssertEqual(
      all,
      x64acpiPM1RTCEnableBit | x64acpiPM1PowerButtonEnableBit | x64acpiPM1SleepButtonEnableBit)
    // An unarmed PCI Express wake sets the disable bit rather than leaving
    // propagation unmasked.
    let masked = x64ACPIPM1SleepWakeEnableRequest(
      X64ACPIPM1SleepWakeArming(
        rtcAlarm: true, powerButton: false, sleepButton: false, pciExpressWake: false))
    XCTAssertEqual(masked, x64acpiPM1RTCEnableBit | x64acpiPM1PCIExpressWakeDisableBit)
    XCTAssertEqual(
      x64ACPIPM1SleepWakeEnableRequest(
        X64ACPIPM1SleepWakeArming(
          rtcAlarm: false, powerButton: false, sleepButton: false, pciExpressWake: false)),
      x64acpiPM1PCIExpressWakeDisableBit)
    // The wake timer counter's enable is not a sleep-wake source.
    XCTAssertEqual(all & x64acpiPM1TimerEnableBit, 0)
    // The support mask still applies: a machine without fixed buttons or
    // PCI Express wake never programs those bits.
    XCTAssertEqual(
      x64ACPIPM1EnableWrite(
        requested: all, timer: false, global: false,
        fixedPowerButton: false, fixedSleepButton: true,
        rtcFixedStatus: true, pciExpressWake: false),
      x64acpiPM1RTCEnableBit | x64acpiPM1SleepButtonEnableBit)
  }

  func testGPEProgramEventWithoutAReadWritesNothing() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 16))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    var writes = 0
    let location = try XCTUnwrap(blocks.location(gpe: 3))
    XCTAssertFalse(
      x64ProgramACPICPEEvent(
        blocks, at: location, armed: true,
        read: { _, _ in nil },
        write: { _, _, _ in writes += 1 }))
    XCTAssertEqual(writes, 0)
  }

  func testGPEWakeArmingByteIsExactPerEvent() {
    // Byte zero covers events 0-7 of its block's numbering.
    XCTAssertEqual(
      x64ACPICPEWakeArmingByte(eventBase: 0, byteIndex: 0, armed: { $0 == 3 || $0 == 0 }),
      0x09)
    // Byte one covers events 8-15; arming event 9 sets bit one of that byte.
    XCTAssertEqual(
      x64ACPICPEWakeArmingByte(eventBase: 0, byteIndex: 1, armed: { $0 == 9 }), 0x02)
    // A GPE1 block's numbering begins at its stated base.
    XCTAssertEqual(
      x64ACPICPEWakeArmingByte(eventBase: 0x40, byteIndex: 0, armed: { $0 == 0x40 }), 0x01)
    XCTAssertEqual(
      x64ACPICPEWakeArmingByte(eventBase: 0x40, byteIndex: 0, armed: { $0 == 0 }), 0x00)
    // A fully armed byte is all ones; a fully masked byte is zero.
    XCTAssertEqual(x64ACPICPEWakeArmingByte(eventBase: 0, byteIndex: 2, armed: { _ in true }), 0xff)
    XCTAssertEqual(x64ACPICPEWakeArmingByte(eventBase: 0, byteIndex: 2, armed: { _ in false }), 0x00)
  }

  func testGPEWakeArmingProgramsEveryEnableByteExactlyOnce() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 16))
    let gpe1 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe8, accessBytes: 1), byteLength: 8))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x40))
    var writes: [UInt32] = []
    let write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void = { access, offset, value in
      guard case .port(let port, _) = access else { return }
      writes.append(UInt32(port) << 16 | UInt32(offset) << 8 | UInt32(value))
    }
    // Arm only GPE0 event 3 and GPE1 event 0x45.
    let count = x64ProgramACPICPEWakeArming(
      blocks, armed: { $0 == 3 || $0 == 0x45 }, write: write)
    // GPE0 has eight enable bytes, GPE1 four; every byte written once.
    XCTAssertEqual(count, 12)
    XCTAssertEqual(writes.count, 12)
    // GPE0's enable half begins at offset eight; event 3 is bit three of
    // byte zero. Every other byte of the block is fully masked.
    XCTAssertEqual(writes[0], UInt32(0xafe0) << 16 | UInt32(8) << 8 | UInt32(0x08))
    for index in 1..<8 {
      XCTAssertEqual(writes[index], UInt32(0xafe0) << 16 | UInt32(8 + index) << 8 | UInt32(0))
    }
    // GPE1's enable half begins at offset four; event 0x45 is bit five of
    // byte zero at the stated base.
    XCTAssertEqual(writes[8], UInt32(0xafe8) << 16 | UInt32(4) << 8 | UInt32(0x20))
    for index in 9..<12 {
      XCTAssertEqual(writes[index], UInt32(0xafe8) << 16 | UInt32(4 + index - 8) << 8 | UInt32(0))
    }
  }

  func testGPEScanEnumeratesPendingEventsInAscendingOrder() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 16))
    let gpe1 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe8, accessBytes: 1), byteLength: 8))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: 0x40))
    // GPE0: 16 bytes over ports 0xafe0-0xafef, status halves first.
    // GPE1: 8 bytes over ports 0xafe8-0xafef distinct access values keyed
    // by port in the same flat memory for the test.
    var memory = [UInt8](repeating: 0, count: 64)
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { access, offset in
      guard case .port(let port, _) = access else { return nil }
      return memory[Int(offset) + (port == 0xafe8 ? 32 : 0)]
    }
    // GPE0 status byte 0 (offset 0) events 1 and 5 pending; enables in the
    // half at offset 8: event 1 enabled, event 5 masked.
    memory[0] = 0x22
    memory[8] = 0x02
    // GPE0 status byte 2 (offset 2) event 20 pending and enabled: bit four.
    memory[2] = 0x10
    memory[10] = 0x10
    // GPE1 status byte 1 (offset 32 + 1) event 0x4a pending and enabled:
    // bit two of byte one at base 0x40.
    memory[33] = 0x04
    memory[32 + 4 + 1] = 0x04
    // A masked pending event in GPE1 byte zero is not a cause.
    memory[32] = 0x01
    memory[32 + 4] = 0x00
    var events: [UInt16] = []
    let gaps = x64ScanACPICPEPendingEvents(blocks, read: read) { events.append($0) }
    XCTAssertEqual(gaps, 0)
    XCTAssertEqual(events, [1, 20, 0x4a])
  }

  func testGPEScanCountsUnreadableBytesAsGaps() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 4))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    // Byte zero reads, byte one's status half never answers.
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { _, offset in
      switch offset {
      case 0: return 0x01
      case 1: return nil
      case 2: return 0x01
      case 3: return 0xff
      default: return nil
      }
    }
    var events: [UInt16] = []
    let gaps = x64ScanACPICPEPendingEvents(blocks, read: read) { events.append($0) }
    XCTAssertEqual(gaps, 1)
    XCTAssertEqual(events, [0])
  }

  func testPM1WakeCauseDecodeIsExactPerBit() {
    let none = x64ACPIPM1WakeCauseDecode(status: 0)
    XCTAssertFalse(none.wake)
    XCTAssertFalse(none.rtcAlarm)
    XCTAssertFalse(none.powerButton)
    XCTAssertFalse(none.sleepButton)
    XCTAssertFalse(none.pciExpressWake)
    XCTAssertEqual(none.raw, 0)
    let rtc = x64ACPIPM1WakeCauseDecode(
      status: x64acpiPM1WakeStatusBit | x64acpiPM1RTCStatusBit)
    XCTAssertTrue(rtc.wake)
    XCTAssertTrue(rtc.rtcAlarm)
    XCTAssertFalse(rtc.powerButton)
    // PCI Express wake status bit fourteen carries no disable inversion.
    let pci = x64ACPIPM1WakeCauseDecode(status: x64acpiPM1PCIExpressWakeStatusBit)
    XCTAssertTrue(pci.pciExpressWake)
    XCTAssertFalse(pci.wake)
    // Timer, bus-master, global and the ignored bit are never causes.
    let noise = x64ACPIPM1WakeCauseDecode(
      status: x64acpiPM1TimerStatusBit | x64acpiPM1BusMasterStatusBit
        | x64acpiPM1GlobalStatusBit | x64acpiPM1IgnoredStatusBit)
    XCTAssertFalse(noise.wake)
    XCTAssertFalse(noise.rtcAlarm)
    XCTAssertFalse(noise.powerButton)
    XCTAssertFalse(noise.sleepButton)
    XCTAssertFalse(noise.pciExpressWake)
    XCTAssertEqual(
      noise.raw,
      x64acpiPM1TimerStatusBit | x64acpiPM1BusMasterStatusBit
        | x64acpiPM1GlobalStatusBit | x64acpiPM1IgnoredStatusBit)
    let buttons = x64ACPIPM1WakeCauseDecode(
      status: x64acpiPM1PowerButtonStatusBit | x64acpiPM1SleepButtonStatusBit)
    XCTAssertTrue(buttons.powerButton)
    XCTAssertTrue(buttons.sleepButton)
  }

  func testSleepWakePreparationRunsInACPIOrderWithExactValues() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: 0x1008, byteLength: 4))
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 4))
    let gpes = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    var log: [UInt32] = []
    let writePM1: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void = { access, offset, value in
      guard case .port(let port, _) = access else { return }
      log.append(UInt32(port) << 24 | UInt32(offset) << 16 | UInt32(value))
    }
    let writeGPE: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void = { access, offset, value in
      guard case .port(let port, _) = access else { return }
      log.append(UInt32(port) << 24 | 0x0080_0000 | UInt32(offset) << 8 | UInt32(value))
    }
    let preparation = x64PrepareACPISleepWakes(
      pm1: pm1,
      arming: X64ACPIPM1SleepWakeArming(
        rtcAlarm: true, powerButton: true, sleepButton: false, pciExpressWake: false),
      timerSupport: false, globalSupport: false,
      fixedPowerButtonSupport: true, fixedSleepButtonSupport: false,
      rtcFixedStatusSupport: true, pciExpressWakeSupport: true,
      gpes: gpes, armedGPE: { $0 == 2 },
      writePM1: writePM1, writeGPE: writeGPE)
    // Order: GPE status clears, GPE enable program, PM1 status clear on
    // both partitions, PM1 enable write on both partitions.
    // GPE0 is two bytes long per half: status bytes at offsets 0-1,
    // enable bytes at offsets 2-3. Event 2 is bit two of byte zero.
    XCTAssertEqual(log[0], UInt32(0xafe0) << 24 | 0x0080_0000 | UInt32(0) << 8 | UInt32(0xff))
    XCTAssertEqual(log[1], UInt32(0xafe0) << 24 | 0x0080_0000 | UInt32(1) << 8 | UInt32(0xff))
    XCTAssertEqual(log[2], UInt32(0xafe0) << 24 | 0x0080_0000 | UInt32(2) << 8 | UInt32(0x04))
    XCTAssertEqual(log[3], UInt32(0xafe0) << 24 | 0x0080_0000 | UInt32(3) << 8 | UInt32(0x00))
    // PM1 status clear writes the implemented sticky mask at offset zero
    // of PM1a before PM1b.
    XCTAssertEqual(log[4], UInt32(0x1004) << 24 | UInt32(0) << 16 | UInt32(x64acpiPM1WriteClearStatusMask))
    XCTAssertEqual(log[5], UInt32(0x1008) << 24 | UInt32(0) << 16 | UInt32(x64acpiPM1WriteClearStatusMask))
    // PM1 enable write at the half-length offset two: RTC and power-button
    // enables armed and supported; sleep button unsupported; PCI Express
    // unarmed so its disable bit is set and the machine supports it.
    let expectedEnable = x64acpiPM1RTCEnableBit | x64acpiPM1PowerButtonEnableBit
      | x64acpiPM1PCIExpressWakeDisableBit
    XCTAssertEqual(log[6], UInt32(0x1004) << 24 | UInt32(2) << 16 | UInt32(expectedEnable))
    XCTAssertEqual(log[7], UInt32(0x1008) << 24 | UInt32(2) << 16 | UInt32(expectedEnable))
    XCTAssertEqual(log.count, 8)
    XCTAssertEqual(preparation.pm1StatusClear, x64acpiPM1WriteClearStatusMask)
    XCTAssertEqual(preparation.pm1EnableWritten, expectedEnable)
    XCTAssertEqual(preparation.gpeStatusBytesCleared, 2)
    XCTAssertEqual(preparation.gpeEnableBytesWritten, 2)
  }

  func testWakeCauseReadbackCombinesPM1DecodeAndGPEScan() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: 0x1008, byteLength: 4))
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 4))
    let gpes = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    // PM1a carries the RTC bit, PM1b the wake bit; the logical answer is
    // their OR. GPE byte zero has event 1 pending and enabled.
    let readPM1: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { access, offset in
      guard case .port(let port, _) = access, offset == 0 else { return nil }
      return port == 0x1004 ? x64acpiPM1RTCStatusBit : x64acpiPM1WakeStatusBit
    }
    let readGPE: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { _, offset in
      switch offset {
      case 0: return 0x02
      case 2: return 0x02
      case 1: return 0x00
      case 3: return 0xff
      default: return nil
      }
    }
    var events: [UInt16] = []
    let readback = x64ReadACPIWakeCauses(
      pm1: pm1, gpes: gpes, readPM1: readPM1, readGPE: readGPE
    ) { events.append($0) }
    let cause = try XCTUnwrap(readback.pm1Cause)
    XCTAssertTrue(cause.wake)
    XCTAssertTrue(cause.rtcAlarm)
    XCTAssertFalse(cause.powerButton)
    XCTAssertEqual(readback.gpeScanGaps, 0)
    XCTAssertEqual(events, [1])
    // An unreadable PM1 partition is no cause at all, never zero evidence.
    let unreadable = x64ReadACPIWakeCauses(
      pm1: pm1, gpes: nil, readPM1: { _, _ in nil }, readGPE: readGPE
    ) { events.append($0) }
    XCTAssertNil(unreadable.pm1Cause)
    XCTAssertEqual(unreadable.gpeScanGaps, 0)
  }

  func testSleepWakePreparationWithoutGPEBlocksTouchesOnlyPM1() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: nil, byteLength: 4))
    var pm1Writes = 0
    var gpeWrites = 0
    let preparation = x64PrepareACPISleepWakes(
      pm1: pm1,
      arming: X64ACPIPM1SleepWakeArming(
        rtcAlarm: false, powerButton: false, sleepButton: false, pciExpressWake: true),
      timerSupport: false, globalSupport: false,
      fixedPowerButtonSupport: false, fixedSleepButtonSupport: false,
      rtcFixedStatusSupport: false, pciExpressWakeSupport: true,
      gpes: nil, armedGPE: { _ in false },
      writePM1: { _, _, _ in pm1Writes += 1 },
      writeGPE: { _, _, _ in gpeWrites += 1 })
    // One partition: one status clear, one enable write, no GPE accesses.
    XCTAssertEqual(pm1Writes, 2)
    XCTAssertEqual(gpeWrites, 0)
    // An armed PCI Express wake writes its disable bit clear, and every
    // other request bit is zero here.
    XCTAssertEqual(preparation.pm1EnableWritten, 0)
    XCTAssertEqual(preparation.gpeStatusBytesCleared, 0)
    XCTAssertEqual(preparation.gpeEnableBytesWritten, 0)
  }

  func testLegacySleepEntryWriteUsesTheExactTerminalSequence() throws {
    let entry = try XCTUnwrap(
      X64ACPILegacySleepEntry(
        pm1aPort: 0x1004, pm1bPort: 0x1008, controlLength: 4,
        sleepTypeA: 3, sleepTypeB: 4))
    var writes: [(UInt16, UInt16)] = []
    let written = x64WriteACPILegacySleepEntry(
      entry,
      read: { access in
        guard case .port(let port, _) = access else { return nil }
        // PM1a carries an implemented unrelated bit; PM1b carries another.
        return port == 0x1004 ? 0x0001 : 0x0010
      },
      write: { access, value in
        guard case .port(let port, _) = access else { return }
        writes.append((port, value))
      })
    XCTAssertTrue(written)
    XCTAssertEqual(writes.count, 2)
    // PM1a is written first with its own sleep type, PM1b second with its
    // own; both preserve the ORed unrelated implemented bits and set
    // SLP_EN with the type at bit ten.
    XCTAssertEqual(writes[0].0, 0x1004)
    XCTAssertEqual(writes[0].1, 0x0011 | (3 << 10) | 0x2000)
    XCTAssertEqual(writes[1].0, 0x1008)
    XCTAssertEqual(writes[1].1, 0x0011 | (4 << 10) | 0x2000)
  }

  func testLegacySleepEntryRefusesBeforeEffectWhenTheReadFails() throws {
    let entry = try XCTUnwrap(
      X64ACPILegacySleepEntry(
        pm1aPort: 0x1004, pm1bPort: 0x1008, controlLength: 4,
        sleepTypeA: 3, sleepTypeB: 3))
    var writes = 0
    // PM1a reads but the described PM1b partition does not: no write may
    // reach either block.
    let written = x64WriteACPILegacySleepEntry(
      entry,
      read: { access in
        guard case .port(let port, _) = access else { return nil }
        return port == 0x1004 ? 0 : nil
      },
      write: { _, _ in writes += 1 })
    XCTAssertFalse(written)
    XCTAssertEqual(writes, 0)
    // A failed PM1a read refuses before effect as well.
    let unreadable = x64WriteACPILegacySleepEntry(
      entry, read: { _ in nil }, write: { _, _ in writes += 1 })
    XCTAssertFalse(unreadable)
    XCTAssertEqual(writes, 0)
  }

  func testHardwareReducedSleepEntryValidation() throws {
    let control = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x2000))
    let status = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x2001))
    let pair = try XCTUnwrap(
      X64ACPIHardwareReducedSleepRegisters(control: control, status: status))
    XCTAssertNotNil(X64ACPIHardwareReducedSleepEntry(registers: pair, sleepType: 0))
    XCTAssertNotNil(X64ACPIHardwareReducedSleepEntry(registers: pair, sleepType: 7))
    // A type above the three-bit field is malformed and refused at
    // construction, never at the point of no return.
    XCTAssertNil(X64ACPIHardwareReducedSleepEntry(registers: pair, sleepType: 8))
    XCTAssertNil(X64ACPIHardwareReducedSleepEntry(registers: pair, sleepType: .max))
  }

  func testHardwareReducedSleepEntryWritesTheExactControlByte() throws {
    let control = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x2000))
    let status = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x2001))
    let pair = try XCTUnwrap(
      X64ACPIHardwareReducedSleepRegisters(control: control, status: status))
    let entry = try XCTUnwrap(X64ACPIHardwareReducedSleepEntry(registers: pair, sleepType: 5))
    var writes: [(X64ACPISleepControlAddressSpace, UInt64, UInt8)] = []
    let byte = x64WriteACPIHardwareReducedSleepEntry(entry) { space, address, value in
      writes.append((space, address, value))
    }
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes[0].0, .systemIO)
    XCTAssertEqual(writes[0].1, 0x2000)
    XCTAssertEqual(writes[0].2, 5 << 2 | 0x20)
    XCTAssertEqual(byte, writes[0].2)
    // The write goes to the control half exactly, never the status half.
    XCTAssertNotEqual(writes[0].1, 0x2001)
  }

  func testSleepOutcomeClassificationIsExactPerBit() {
    // Legacy: only the wake bit answers the question; every cause bit is
    // evidence of which event, never whether the machine slept.
    XCTAssertEqual(x64ACPILegacySleepOutcome(status: nil), .noEvidence)
    XCTAssertEqual(x64ACPILegacySleepOutcome(status: x64acpiPM1WakeStatusBit), .slept)
    XCTAssertEqual(
      x64ACPILegacySleepOutcome(
        status: x64acpiPM1WakeStatusBit | x64acpiPM1RTCStatusBit), .slept)
    XCTAssertEqual(x64ACPILegacySleepOutcome(status: 0), .notSlept)
    XCTAssertEqual(
      x64ACPILegacySleepOutcome(
        status: x64acpiPM1RTCStatusBit | x64acpiPM1PowerButtonStatusBit
          | x64acpiPM1PCIExpressWakeStatusBit), .notSlept)
    // Hardware-reduced: bit seven of the status byte is the whole fixed
    // vocabulary; reserved bits never answer either way.
    XCTAssertEqual(x64ACPIHardwareReducedSleepOutcome(status: nil), .noEvidence)
    XCTAssertEqual(x64ACPIHardwareReducedSleepOutcome(status: 0x80), .slept)
    XCTAssertEqual(x64ACPIHardwareReducedSleepOutcome(status: 0x00), .notSlept)
    XCTAssertEqual(x64ACPIHardwareReducedSleepOutcome(status: 0x7f), .notSlept)
  }

  func testFixedEventBitPositionsAreExact() {
    XCTAssertEqual(x64ACPIPM1FixedEventBit(.powerManagementTimer), x64acpiPM1TimerStatusBit)
    XCTAssertEqual(x64ACPIPM1FixedEventBit(.global), x64acpiPM1GlobalStatusBit)
    XCTAssertEqual(x64ACPIPM1FixedEventBit(.powerButton), x64acpiPM1PowerButtonStatusBit)
    XCTAssertEqual(x64ACPIPM1FixedEventBit(.sleepButton), x64acpiPM1SleepButtonStatusBit)
    XCTAssertEqual(X64ACPIPM1FixedEvent(rawValue: 0), .powerManagementTimer)
    XCTAssertEqual(X64ACPIPM1FixedEvent(rawValue: 5), .global)
    XCTAssertEqual(X64ACPIPM1FixedEvent(rawValue: 8), .powerButton)
    XCTAssertEqual(X64ACPIPM1FixedEvent(rawValue: 9), .sleepButton)
    XCTAssertNil(X64ACPIPM1FixedEvent(rawValue: 4))
    XCTAssertNil(X64ACPIPM1FixedEvent(rawValue: 10))
  }

  func testFixedEventArmingRevisesOneBitAndKeepsSiblings() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: 0x1008, byteLength: 4))
    // The machine runs with the timer and sleep button enables; arming the
    // power button must preserve both, and the partitioned reads are ORed
    // exactly as in the runtime reads.
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { access, offset in
      guard case .port(let port, _) = access, offset == 2 else { return nil }
      return port == 0x1004 ? x64acpiPM1TimerEnableBit : x64acpiPM1SleepButtonEnableBit
    }
    var writes: [(port: UInt16, offset: UInt8, value: UInt16)] = []
    let armed = x64ProgramACPIPM1FixedEvent(
      pm1: pm1, event: .powerButton, armed: true, read: read,
      write: { access, offset, value in
        guard case .port(let port, _) = access else { return }
        writes.append((port, offset, value))
      })
    XCTAssertTrue(armed)
    let expected = x64acpiPM1TimerEnableBit | x64acpiPM1SleepButtonEnableBit
      | x64acpiPM1PowerButtonEnableBit
    XCTAssertEqual(writes.count, 2)
    XCTAssertEqual(writes[0].port, 0x1004)
    XCTAssertEqual(writes[0].offset, 2)
    XCTAssertEqual(writes[0].value, expected)
    XCTAssertEqual(writes[1].port, 0x1008)
    XCTAssertEqual(writes[1].value, expected)
    // Disarming the sleep button revises exactly its bit.
    writes.removeAll()
    let disarmed = x64ProgramACPIPM1FixedEvent(
      pm1: pm1, event: .sleepButton, armed: false, read: read,
      write: { access, offset, value in
        guard case .port(let port, _) = access else { return }
        writes.append((port, offset, value))
      })
    XCTAssertTrue(disarmed)
    XCTAssertEqual(writes[0].value, x64acpiPM1TimerEnableBit)
    // An unreadable partition writes nothing.
    writes.removeAll()
    let noEvidence = x64ProgramACPIPM1FixedEvent(
      pm1: pm1, event: .powerButton, armed: true, read: { _, _ in nil },
      write: { access, offset, value in
        guard case .port(let port, _) = access else { return }
        writes.append((port, offset, value))
      })
    XCTAssertFalse(noEvidence)
    XCTAssertTrue(writes.isEmpty)
  }

  func testPendingFixedEventMaskIsTheExactConjunction() {
    // Only bits both enabled and pending in the runtime vocabulary count.
    XCTAssertEqual(
      x64ACPIPM1PendingFixedEventMask(
        status: x64acpiPM1PowerButtonStatusBit, enable: x64acpiPM1PowerButtonEnableBit),
      x64acpiPM1PowerButtonStatusBit)
    // Status without enable and enable without status are nothing.
    XCTAssertEqual(
      x64ACPIPM1PendingFixedEventMask(status: x64acpiPM1PowerButtonStatusBit, enable: 0), 0)
    XCTAssertEqual(
      x64ACPIPM1PendingFixedEventMask(status: 0, enable: x64acpiPM1PowerButtonEnableBit), 0)
    // RTC, PCI Express wake, wake status, bus master and the ignored bit
    // are not runtime events even with both halves set.
    let noise = x64acpiPM1RTCStatusBit | x64acpiPM1PCIExpressWakeStatusBit
      | x64acpiPM1WakeStatusBit | x64acpiPM1BusMasterStatusBit | x64acpiPM1IgnoredStatusBit
    XCTAssertEqual(x64ACPIPM1PendingFixedEventMask(status: noise, enable: noise), 0)
    // Timer, global and both buttons are the whole vocabulary.
    let all = x64acpiPM1TimerStatusBit | x64acpiPM1GlobalStatusBit
      | x64acpiPM1PowerButtonStatusBit | x64acpiPM1SleepButtonStatusBit
    XCTAssertEqual(x64ACPIPM1PendingFixedEventMask(status: all, enable: all), all)
  }

  func testFixedEventDispatchConsumesInAscendingOrderBeforeClearing() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: 0x1008, byteLength: 4))
    // Power button (bit 8), timer (bit 0) and global (bit 5) pending and
    // enabled, partitioned over both blocks; the sleep button is pending
    // but masked and is never an event.
    let statusA = x64acpiPM1TimerStatusBit | x64acpiPM1PowerButtonStatusBit
      | x64acpiPM1SleepButtonStatusBit
    let statusB = x64acpiPM1GlobalStatusBit
    let enableA = x64acpiPM1TimerEnableBit | x64acpiPM1PowerButtonEnableBit
    let enableB = x64acpiPM1GlobalEnableBit
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { access, offset in
      guard case .port(let port, _) = access else { return nil }
      if offset == 0 { return port == 0x1004 ? statusA : statusB }
      if offset == 2 { return port == 0x1004 ? enableA : enableB }
      return nil
    }
    var log: [UInt32] = []
    var consumed: [X64ACPIPM1FixedEvent] = []
    let write: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void = { access, offset, value in
      guard case .port(let port, _) = access else { return }
      log.append(UInt32(port) << 24 | UInt32(offset) << 16 | UInt32(value))
    }
    let dispatch = x64DispatchACPIPM1FixedEvents(pm1: pm1, read: read, write: write) { event in
      consumed.append(event)
      // At consumption time the event's own clear must not have been
      // written yet: a bit cleared before its consumption is a lost event.
      XCTAssertFalse(log.contains(where: { $0 & 0xffff == UInt32(x64ACPIPM1FixedEventBit(event)) }))
    }
    // Ascending bit order: timer, global, power button.
    XCTAssertEqual(consumed, [.powerManagementTimer, .global, .powerButton])
    XCTAssertTrue(dispatch.evidence)
    XCTAssertEqual(
      dispatch.events,
      x64acpiPM1TimerStatusBit | x64acpiPM1GlobalStatusBit | x64acpiPM1PowerButtonStatusBit)
    // Each event's exact one-bit clear goes to PM1a before PM1b at offset
    // zero, interleaved after its consumption: six writes in bit order.
    XCTAssertEqual(log.count, 6)
    XCTAssertEqual(log[0], UInt32(0x1004) << 24 | UInt32(x64acpiPM1TimerStatusBit))
    XCTAssertEqual(log[1], UInt32(0x1008) << 24 | UInt32(x64acpiPM1TimerStatusBit))
    XCTAssertEqual(log[2], UInt32(0x1004) << 24 | UInt32(x64acpiPM1GlobalStatusBit))
    XCTAssertEqual(log[3], UInt32(0x1008) << 24 | UInt32(x64acpiPM1GlobalStatusBit))
    XCTAssertEqual(log[4], UInt32(0x1004) << 24 | UInt32(x64acpiPM1PowerButtonStatusBit))
    XCTAssertEqual(log[5], UInt32(0x1008) << 24 | UInt32(x64acpiPM1PowerButtonStatusBit))
  }

  func testFixedEventDispatchWithoutEvidenceConsumesAndWritesNothing() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: 0x1008, byteLength: 4))
    var writes = 0
    var consumed = 0
    // The PM1b status read never answers: the logical word is no evidence.
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { access, offset in
      guard case .port(let port, _) = access else { return nil }
      if port == 0x1008 { return nil }
      return offset == 0 ? x64acpiPM1PowerButtonStatusBit : x64acpiPM1PowerButtonEnableBit
    }
    let dispatch = x64DispatchACPIPM1FixedEvents(
      pm1: pm1, read: read, write: { _, _, _ in writes += 1 }
    ) { _ in consumed += 1 }
    XCTAssertFalse(dispatch.evidence)
    XCTAssertEqual(dispatch.events, 0)
    XCTAssertEqual(consumed, 0)
    XCTAssertEqual(writes, 0)
    // Complete evidence with nothing pending consumes nothing and writes
    // nothing, but is evidence.
    let quiet = x64DispatchACPIPM1FixedEvents(
      pm1: pm1, read: { _, _ in 0 }, write: { _, _, _ in writes += 1 }
    ) { _ in consumed += 1 }
    XCTAssertTrue(quiet.evidence)
    XCTAssertEqual(quiet.events, 0)
    XCTAssertEqual(consumed, 0)
    XCTAssertEqual(writes, 0)
  }

  func testGPEDispatchClearsEdgeBeforeAndLevelAfterConsumption() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 4))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    // Byte zero: events 0 (level), 2 (edge) and 5 (level) pending and
    // enabled. Byte one: nothing pending.
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { _, offset in
      switch offset {
      case 0: return 0x25
      case 1: return 0x00
      case 2: return 0x25
      case 3: return 0xff
      default: return nil
      }
    }
    var writes: [(offset: UInt8, value: UInt8)] = []
    var ordered: [String] = []
    let edge: (UInt16) -> Bool = { $0 == 2 }
    let dispatch = x64DispatchACPICPEEvents(
      blocks, edge: edge, read: read,
      write: { _, offset, value in
        writes.append((offset, value))
        ordered.append("clear\(value)")
      },
      consume: { event in ordered.append("event\(event)") })
    XCTAssertEqual(dispatch.eventsDispatched, 3)
    XCTAssertEqual(dispatch.gaps, 0)
    // Event 0 level: consume then clear bit zero. Event 2 edge: clear bit
    // two before consumption. Event 5 level: consume then clear bit five.
    XCTAssertEqual(ordered, ["event0", "clear1", "clear4", "event2", "event5", "clear32"])
    // Every clear write lands at status offset zero with exactly one bit.
    XCTAssertEqual(writes.map { $0.offset }, [0, 0, 0])
    XCTAssertEqual(writes.map { $0.value }, [0x01, 0x04, 0x20])
  }

  func testGPEDispatchSkipsGapBytesAndKeepsSiblingBits() throws {
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 4))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    // Byte zero unreadable: a gap. Byte one: event 9 pending and enabled,
    // with the byte's other latched bits never written into the clear.
    let read: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { _, offset in
      switch offset {
      case 1: return 0xfe
      case 3: return 0x02
      default: return nil
      }
    }
    var writes: [(offset: UInt8, value: UInt8)] = []
    var consumed: [UInt16] = []
    let dispatch = x64DispatchACPICPEEvents(
      blocks, edge: { _ in false }, read: read,
      write: { _, offset, value in writes.append((offset, value)) },
      consume: { consumed.append($0) })
    XCTAssertEqual(dispatch.gaps, 1)
    XCTAssertEqual(dispatch.eventsDispatched, 1)
    XCTAssertEqual(consumed, [9])
    // Exactly bit one of status byte one is written; the byte's other
    // latched bits are sibling evidence left untouched.
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes[0].offset, 1)
    XCTAssertEqual(writes[0].value, 0x02)
  }

  func testHardwareReducedPreparationClearsWakeStatusBeforeEntry() throws {
    let control = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x600))
    let status = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x601))
    let registers = try XCTUnwrap(
      X64ACPIHardwareReducedSleepRegisters(control: control, status: status))
    var writes: [(space: X64ACPISleepControlAddressSpace, address: UInt64, value: UInt8)] = []
    let write: (X64ACPISleepControlAddressSpace, UInt64, UInt8) -> Void = {
      space, address, value in
      writes.append((space, address, value))
    }
    // The preparation's whole register traffic is exactly bit seven of the
    // status register, before any control write the entry performs.
    let cleared = x64PrepareACPIHardwareReducedSleep(registers, write: write)
    XCTAssertEqual(cleared, 0x80)
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes[0].address, 0x601)
    XCTAssertEqual(writes[0].value, 0x80)
    // A complete cycle orders the clear before the entry write.
    writes.removeAll()
    let entry = try XCTUnwrap(
      X64ACPIHardwareReducedSleepEntry(registers: registers, sleepType: 3))
    _ = x64PrepareACPIHardwareReducedSleep(registers, write: write)
    _ = x64WriteACPIHardwareReducedSleepEntry(entry, write: write)
    XCTAssertEqual(writes.count, 2)
    XCTAssertEqual(writes[0].address, 0x601)
    XCTAssertEqual(writes[0].value, 0x80)
    XCTAssertEqual(writes[1].address, 0x600)
    XCTAssertEqual(writes[1].value, 0x20 | (3 << 2))
  }

  func testHardwareReducedWakeReadbackClassifiesAndClearsNothing() throws {
    let control = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x600))
    let status = try XCTUnwrap(
      X64ACPISleepControlRegister(space: 1, bitWidth: 8, bitOffset: 0, address: 0x601))
    let registers = try XCTUnwrap(
      X64ACPIHardwareReducedSleepRegisters(control: control, status: status))
    let read: (X64ACPISleepControlAddressSpace, UInt64) -> UInt8? = { space, address in
      space == .systemIO && address == 0x601 ? 0x80 : nil
    }
    // A set WAK_STS is positive evidence of the whole sleep-wake cycle.
    XCTAssertEqual(
      x64ReadACPIHardwareReducedWake(registers, read: read), .slept)
    // A clear bit is the conservative not-slept reading; reserved bits
    // are never evidence either way.
    XCTAssertEqual(
      x64ReadACPIHardwareReducedWake(registers, read: { _, _ in 0x00 }), .notSlept)
    XCTAssertEqual(
      x64ReadACPIHardwareReducedWake(registers, read: { _, _ in 0x7f }), .notSlept)
    // A missing answer is no evidence, never a zero byte.
    XCTAssertEqual(
      x64ReadACPIHardwareReducedWake(registers, read: { _, _ in nil }), .noEvidence)
    // The readback performs no write traffic at all — its signature takes
    // no write closure — because the clear belongs to the dispatch path
    // that consumes the outcome.
    XCTAssertEqual(
      x64ReadACPIHardwareReducedWake(registers, read: read), .slept)
  }

  func testComposedDispatchRunsFixedHalfBeforeGPEHalfInOnePass() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: nil, byteLength: 4))
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 2))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    // Fixed half: power button pending and enabled. GPE half: level event
    // zero pending and enabled.
    let readPM1: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { _, offset in
      if offset == 0 { return x64acpiPM1PowerButtonStatusBit }
      if offset == 2 { return x64acpiPM1PowerButtonEnableBit }
      return nil
    }
    let readGPE: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { _, offset in
      switch offset {
      case 0: return 0x01
      case 1: return 0x01
      default: return nil
      }
    }
    var order: [String] = []
    let result = x64DispatchACPIEvents(
      pm1: pm1, gpes: blocks, edge: { _ in false },
      readPM1: readPM1, writePM1: { _, _, _ in },
      readGPE: readGPE, writeGPE: { _, _, _ in },
      consumeFixed: { event in order.append("fixed\(event.rawValue)") },
      consumeGPE: { event in order.append("gpe\(event)") })
    XCTAssertEqual(order, ["fixed8", "gpe0"])
    XCTAssertTrue(result.fixed.evidence)
    XCTAssertEqual(result.fixed.events, x64acpiPM1PowerButtonStatusBit)
    XCTAssertEqual(result.gpes?.eventsDispatched, 1)
    XCTAssertEqual(result.gpes?.gaps, 0)
  }

  func testComposedDispatchWithoutGPEBlocksDispatchesFixedHalfAlone() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: nil, byteLength: 4))
    var consumedGPEs = 0
    let result = x64DispatchACPIEvents(
      pm1: pm1, gpes: nil, edge: { _ in false },
      readPM1: { _, _ in 0 }, writePM1: { _, _, _ in },
      readGPE: { _, _ in nil }, writeGPE: { _, _, _ in },
      consumeFixed: { _ in },
      consumeGPE: { _ in consumedGPEs += 1 })
    XCTAssertNil(result.gpes)
    XCTAssertTrue(result.fixed.evidence)
    XCTAssertEqual(result.fixed.events, 0)
    XCTAssertEqual(consumedGPEs, 0)
  }

  func testComposedDispatchKeepsHalvesIndependentUnderMissingEvidence() throws {
    let pm1 = try XCTUnwrap(
      X64ACPIPM1EventBlocks(pm1aPort: 0x1004, pm1bPort: nil, byteLength: 4))
    let gpe0 = try XCTUnwrap(
      X64ACPICPEBlock(access: .port(0xafe0, accessBytes: 1), byteLength: 2))
    let blocks = try XCTUnwrap(X64ACPICPEBlocks(gpe0: gpe0, gpe1: nil, gpe1Base: 0))
    // The fixed half's enable read never answers: the half is no evidence
    // and consumes nothing. The halves are independent register groups, so
    // the GPE half still dispatches its own pending event.
    let readPM1: (X64ACPILegacyControlAccess, UInt8) -> UInt16? = { _, offset in
      offset == 0 ? x64acpiPM1PowerButtonStatusBit : nil
    }
    let readGPE: (X64ACPILegacyControlAccess, UInt8) -> UInt8? = { _, offset in
      offset <= 1 ? 0x01 : nil
    }
    var consumedFixed = 0
    var consumedGPEs: [UInt16] = []
    let result = x64DispatchACPIEvents(
      pm1: pm1, gpes: blocks, edge: { _ in false },
      readPM1: readPM1, writePM1: { _, _, _ in },
      readGPE: readGPE, writeGPE: { _, _, _ in },
      consumeFixed: { _ in consumedFixed += 1 },
      consumeGPE: { consumedGPEs.append($0) })
    XCTAssertFalse(result.fixed.evidence)
    XCTAssertEqual(result.fixed.events, 0)
    XCTAssertEqual(consumedFixed, 0)
    XCTAssertEqual(consumedGPEs, [0])
    XCTAssertEqual(result.gpes?.eventsDispatched, 1)
  }
}
