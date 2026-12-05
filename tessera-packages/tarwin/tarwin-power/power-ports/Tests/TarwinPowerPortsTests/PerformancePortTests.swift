import TarwinPower
import TarwinPowerPorts
import XCTest

final class X64PerformancePortTests: XCTestCase {
  private func fixed(
    _ address: UInt64, width: UInt8 = 64, offset: UInt8 = 0
  ) -> PerformanceRegister {
    PerformanceRegister(
      space: PerformanceRegister.fixedHardware, bitWidth: width, bitOffset: offset, accessSize: 4,
      address: address)
  }
  private let intel = X64PerformanceFeatures(
    speedStep: true, hardwareStates: true, amdStates: false, amdCollaborative: false)
  private let amd = X64PerformanceFeatures(
    speedStep: false, hardwareStates: false, amdStates: true, amdCollaborative: true)

  /// A CPU's registers as a dictionary; a register that was never written
  /// reads as the pattern given.
  private final class Registers {
    var values: [UInt32: UInt64] = [:]
    var reads = 0
    var writes: [UInt32] = []
    let reset: UInt64
    init(reset: UInt64) { self.reset = reset }
    func read(_ msr: UInt32) -> UInt64 {
      reads += 1
      return values[msr] ?? reset
    }
    func write(_ msr: UInt32, _ value: UInt64) {
      writes.append(msr)
      values[msr] = value
    }
  }

  func testOnlyARegisterTheCPUHasIsWritten() {
    let none = X64PerformanceFeatures(
      speedStep: false, hardwareStates: false, amdStates: false, amdCollaborative: false)
    for address in [
      UInt64(x64PerformanceControlMSR), UInt64(x64HardwareRequestMSR),
      UInt64(x64AMDStateControlMSR), UInt64(x64AMDCollaborativeRequestMSR),
    ] {
      XCTAssertNil(x64PerformanceMSR(fixed(address), features: none))
      // Each register belongs to one vendor's CPUs.
      XCTAssertNotEqual(
        x64PerformanceMSR(fixed(address), features: intel) == nil,
        x64PerformanceMSR(fixed(address), features: amd) == nil)
    }
    // A status register, a counter, an address beyond 32 bits, a port and
    // memory are not request registers of this port.
    XCTAssertNil(x64PerformanceMSR(fixed(0x198), features: intel))
    XCTAssertNil(x64PerformanceMSR(fixed(0xe7), features: intel))
    XCTAssertNil(x64PerformanceMSR(fixed(0x1_0000_0199), features: intel))
    XCTAssertNil(
      x64PerformanceMSR(
        PerformanceRegister(
          space: PerformanceRegister.systemIO, bitWidth: 16, bitOffset: 0, accessSize: 2,
          address: 0x199), features: intel))
    XCTAssertNil(x64PerformanceMSR(fixed(0x199, width: 0), features: intel))
  }

  func testFeaturesFollowTheVendorsOwnLeaves() {
    let intel = X64PerformanceFeatures(
      amd: false, leaf1ECX: 1 << 7, leaf6EAX: 1 << 7, power: 1 << 7, extended: 1 << 27)
    XCTAssertTrue(intel.speedStep && intel.hardwareStates)
    XCTAssertFalse(intel.amdStates || intel.amdCollaborative)
    let amd = X64PerformanceFeatures(
      amd: true, leaf1ECX: 1 << 7, leaf6EAX: 1 << 7, power: 1 << 7, extended: 1 << 27)
    XCTAssertTrue(amd.amdStates && amd.amdCollaborative)
    XCTAssertFalse(amd.speedStep || amd.hardwareStates)
    let bare = X64PerformanceFeatures(amd: false, leaf1ECX: 0, leaf6EAX: 0, power: 0, extended: 0)
    XCTAssertFalse(bare.speedStep || bare.hardwareStates)
  }

  func testAControlValueReplacesItsFieldAndKeepsTheRest() throws {
    // A sixteen-bit control field: the bits above it stay.
    let field = try XCTUnwrap(X64PerformanceField(fixed(0x199, width: 16), features: intel))
    let registers = Registers(reset: 0x0000_0001_0000_2a00)
    XCTAssertTrue(
      x64WritePerformance(
        0x1400, target: X64PerformanceTarget(desired: field), read: registers.read,
        write: registers.write))
    XCTAssertEqual(registers.values[0x199], 0x0000_0001_0000_1400)
    // A value the field cannot hold is refused before anything is touched.
    XCTAssertFalse(
      x64WritePerformance(
        0x1_0000, target: X64PerformanceTarget(desired: field), read: registers.read,
        write: registers.write))
    XCTAssertEqual(registers.writes.count, 1)

    // A field that is the whole register needs no read.
    let whole = try XCTUnwrap(X64PerformanceField(fixed(0x199), features: intel))
    let direct = Registers(reset: .max)
    XCTAssertTrue(
      x64WritePerformance(
        0x1e00, target: X64PerformanceTarget(desired: whole), read: direct.read,
        write: direct.write))
    XCTAssertEqual(direct.values[0x199], 0x1e00)
    XCTAssertEqual(direct.reads, 0)
  }

  func testDesiredAndMaximumOfOneRegisterAreOneWrite() throws {
    let desired = try XCTUnwrap(
      X64PerformanceField(fixed(0x774, width: 8, offset: 16), features: intel))
    let maximum = try XCTUnwrap(
      X64PerformanceField(fixed(0x774, width: 8, offset: 8), features: intel))
    let registers = Registers(reset: 0x8000_ff01)
    let target = X64PerformanceTarget(desired: desired, maximum: maximum)
    XCTAssertTrue(
      x64WritePerformance(0x30, target: target, read: registers.read, write: registers.write))
    // Minimum and energy preference kept; both levels set together.
    XCTAssertEqual(registers.values[0x774], 0x8030_3001)
    XCTAssertEqual(registers.writes, [0x774])
    XCTAssertFalse(
      x64WritePerformance(0x100, target: target, read: registers.read, write: registers.write))
    XCTAssertEqual(registers.values[0x774], 0x8030_3001)
    XCTAssertFalse(
      x64WritePerformance(
        1, target: X64PerformanceTarget(desired: nil), read: registers.read,
        write: registers.write))
  }

  func testAMaximumInAnotherRegisterIsWrittenFirst() throws {
    let desired = try XCTUnwrap(
      X64PerformanceField(fixed(0xc001_02b3, width: 8, offset: 16), features: amd))
    let maximum = try XCTUnwrap(
      X64PerformanceField(fixed(0xc001_0062, width: 8), features: amd))
    let registers = Registers(reset: 0)
    XCTAssertTrue(
      x64WritePerformance(
        0x44, target: X64PerformanceTarget(desired: desired, maximum: maximum),
        read: registers.read, write: registers.write))
    XCTAssertEqual(registers.writes, [0xc001_0062, 0xc001_02b3])
    XCTAssertEqual(registers.values[0xc001_02b3], 0x44_0000)
    XCTAssertEqual(registers.values[0xc001_0062], 0x44)
  }

  func testSpeedStepIsTurnedOnUnlessFirmwareLockedItOff() {
    XCTAssertEqual(x64SpeedStepEnable(miscEnable: 1 << 16 | 1 << 20), .enabled)
    XCTAssertEqual(x64SpeedStepEnable(miscEnable: 1 << 20 | 5), .locked)
    guard case .write(let value) = x64SpeedStepEnable(miscEnable: 5) else {
      return XCTFail("an unlocked CPU is not enabled")
    }
    // What is written turns it on and changes nothing else.
    XCTAssertEqual(x64SpeedStepEnable(miscEnable: value), .enabled)
    XCTAssertEqual(value & ~(1 << 16), 5)
  }
}

final class RvPerformancePortTests: XCTestCase {
  private func sbi(_ id: UInt64, width: UInt8 = 32, offset: UInt8 = 0) -> PerformanceRegister {
    PerformanceRegister(
      space: PerformanceRegister.fixedHardware, bitWidth: width, bitOffset: offset, accessSize: 0,
      address: 1 << 60 | id)
  }

  func testOnlyAnSBIRegisterIsAFirmwareRegister() {
    XCTAssertEqual(rvPerformanceRegisterID(sbi(5)), 5)
    XCTAssertEqual(rvPerformanceRegisterID(sbi(0x8000_0001)), 0x8000_0001)
    // A control and status register, bits firmware reserves, a field that
    // does not start at bit 0, and memory.
    XCTAssertNil(
      rvPerformanceRegisterID(
        PerformanceRegister(
          space: PerformanceRegister.fixedHardware, bitWidth: 32, bitOffset: 0, accessSize: 0,
          address: 2 << 60 | 0xc00)))
    XCTAssertNil(
      rvPerformanceRegisterID(
        PerformanceRegister(
          space: PerformanceRegister.fixedHardware, bitWidth: 32, bitOffset: 0, accessSize: 0,
          address: 1 << 60 | 1 << 40 | 5)))
    XCTAssertNil(rvPerformanceRegisterID(sbi(5, offset: 8)))
    XCTAssertNil(
      rvPerformanceRegisterID(
        PerformanceRegister(
          space: PerformanceRegister.systemMemory, bitWidth: 32, bitOffset: 0, accessSize: 0,
          address: 1 << 60 | 5)))
  }

  func testARegisterFirmwareLacksIsNoField() throws {
    XCTAssertNil(RvPerformanceField(sbi(5), probedBits: 0))
    // The narrower of the table's width and firmware's bounds a value.
    let narrow = try XCTUnwrap(RvPerformanceField(sbi(5, width: 32), probedBits: 8))
    let table = try XCTUnwrap(RvPerformanceField(sbi(5, width: 8), probedBits: 32))
    let wide = try XCTUnwrap(RvPerformanceField(sbi(5, width: 64), probedBits: 64))
    var written: [UInt64] = []
    for (field, value, taken) in [
      (narrow, UInt64(255), true), (narrow, 256, false), (table, 255, true), (table, 256, false),
      (wide, .max, true),
    ] {
      XCTAssertEqual(
        rvWritePerformance(value, target: RvPerformanceTarget(desired: field)) { _, value in
          written.append(value)
          return 0
        }, taken)
    }
    XCTAssertEqual(written, [255, 255, .max])
  }

  func testTheMaximumGoesFirstAndARefusalIsARefusal() throws {
    let desired = try XCTUnwrap(RvPerformanceField(sbi(5), probedBits: 32))
    let maximum = try XCTUnwrap(RvPerformanceField(sbi(7), probedBits: 32))
    let target = RvPerformanceTarget(desired: desired, maximum: maximum)
    var calls: [UInt32] = []
    XCTAssertTrue(
      rvWritePerformance(40, target: target) { id, value in
        XCTAssertEqual(value, 40)
        calls.append(id)
        return 0
      })
    XCTAssertEqual(calls, [7, 5])
    // Firmware refuses the limit: the desired level is not raised past it.
    calls = []
    XCTAssertFalse(
      rvWritePerformance(40, target: target) { id, _ in
        calls.append(id)
        return -3
      })
    XCTAssertEqual(calls, [7])
    XCTAssertFalse(
      rvWritePerformance(40, target: target) { id, _ in id == 5 ? -2 : 0 })
    XCTAssertFalse(
      rvWritePerformance(1, target: RvPerformanceTarget(desired: nil)) { _, _ in 0 })
  }
}
