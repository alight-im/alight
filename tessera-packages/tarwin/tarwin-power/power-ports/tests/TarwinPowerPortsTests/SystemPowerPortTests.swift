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
}
