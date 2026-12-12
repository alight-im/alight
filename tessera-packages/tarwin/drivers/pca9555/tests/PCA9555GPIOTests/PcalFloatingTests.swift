import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// The agile geometries whose programmable pulls power up disconnected:
/// PCAL6416A and low-power PCAL9535A in sixteen lines, PCAL6408A in
/// eight. They share the PCAL9555A's mask and status machine, and the
/// one-port chip packs the extended registers at its own addresses.
final class PcalFloatingTests: XCTestCase {
  private func make(
    _ variant: PCA9555Variant
  ) throws -> (PCA9555Lines, SimulatedPCA9555) {
    let chip = SimulatedPCA9555(variant: variant)
    let lines = try PCA9555Lines(device: chip, interrupts: true, variant: variant)
    return (lines, chip)
  }

  private func readRegister(_ chip: SimulatedPCA9555, _ register: UInt8) -> UInt8? {
    switch chip.transfer(write: [register], readLength: 1) {
    case .success(let bytes): return bytes.first
    case .failure: return nil
    }
  }

  private func writeRegister(_ chip: SimulatedPCA9555, _ register: UInt8, _ value: UInt8) {
    switch chip.transfer(write: [register, value], readLength: 0) {
    case .success: break
    case .failure(let error): XCTFail("write \(register): \(error)")
    }
  }

  func testSixteenLineGeometryMatchesDatasheet() {
    let variant = PCA9555Variant.pcalTranslatingSixteen
    XCTAssertEqual(variant.lineCount, 16)
    XCTAssertEqual(variant.portCount, 2)
    XCTAssertTrue(variant.hasInterruptMask)
    XCTAssertTrue(variant.hasInterruptOutput)
    XCTAssertFalse(variant.pullsInputsUp)
    XCTAssertEqual(variant.inputRegister(0), 0)
    XCTAssertEqual(variant.inputRegister(1), 1)
    XCTAssertEqual(variant.outputRegister(0), 2)
    XCTAssertEqual(variant.outputRegister(1), 3)
    XCTAssertEqual(variant.polarityRegister(0), 4)
    XCTAssertEqual(variant.polarityRegister(1), 5)
    XCTAssertEqual(variant.configurationRegister(0), 6)
    XCTAssertEqual(variant.configurationRegister(1), 7)
    XCTAssertEqual(variant.driveStrengthRegister(0), 0x40)
    XCTAssertEqual(variant.driveStrengthRegister(3), 0x43)
    XCTAssertEqual(variant.inputLatchRegister(0), 0x44)
    XCTAssertEqual(variant.inputLatchRegister(1), 0x45)
    XCTAssertEqual(variant.pullEnableRegister(0), 0x46)
    XCTAssertEqual(variant.pullEnableRegister(1), 0x47)
    XCTAssertEqual(variant.pullSelectRegister(0), 0x48)
    XCTAssertEqual(variant.pullSelectRegister(1), 0x49)
    XCTAssertEqual(variant.interruptMaskRegister(0), 0x4a)
    XCTAssertEqual(variant.interruptMaskRegister(1), 0x4b)
    XCTAssertEqual(variant.interruptStatusRegister(0), 0x4c)
    XCTAssertEqual(variant.interruptStatusRegister(1), 0x4d)
    XCTAssertEqual(variant.outputConfigurationRegister, 0x4f)
    XCTAssertEqual(variant.compatibleNames, ["nxp,pcal6416"])
  }

  func testPCAL9535AGeometryMatchesDatasheet() {
    let variant = PCA9555Variant.pcal9535
    XCTAssertEqual(variant.lineCount, 16)
    XCTAssertEqual(variant.portCount, 2)
    XCTAssertTrue(variant.hasInterruptMask)
    XCTAssertTrue(variant.hasInterruptOutput)
    XCTAssertFalse(variant.pullsInputsUp)
    XCTAssertEqual(variant.inputLatchRegister(0), 0x44)
    XCTAssertEqual(variant.inputLatchRegister(1), 0x45)
    XCTAssertEqual(variant.pullEnableRegister(0), 0x46)
    XCTAssertEqual(variant.pullEnableRegister(1), 0x47)
    XCTAssertEqual(variant.pullSelectRegister(0), 0x48)
    XCTAssertEqual(variant.pullSelectRegister(1), 0x49)
    XCTAssertEqual(variant.interruptMaskRegister(0), 0x4a)
    XCTAssertEqual(variant.interruptMaskRegister(1), 0x4b)
    XCTAssertEqual(variant.interruptStatusRegister(0), 0x4c)
    XCTAssertEqual(variant.interruptStatusRegister(1), 0x4d)
    XCTAssertEqual(variant.compatibleNames, ["nxp,pcal9535"])
  }

  func testEightLineGeometryMatchesDatasheet() {
    let variant = PCA9555Variant.pcalTranslatingEight
    XCTAssertEqual(variant.lineCount, 8)
    XCTAssertEqual(variant.portCount, 1)
    XCTAssertTrue(variant.hasInterruptMask)
    XCTAssertTrue(variant.hasInterruptOutput)
    XCTAssertFalse(variant.pullsInputsUp)
    XCTAssertEqual(variant.inputRegister(0), 0)
    XCTAssertEqual(variant.outputRegister(0), 1)
    XCTAssertEqual(variant.polarityRegister(0), 2)
    XCTAssertEqual(variant.configurationRegister(0), 3)
    XCTAssertEqual(variant.driveStrengthRegister(0), 0x40)
    XCTAssertEqual(variant.driveStrengthRegister(1), 0x41)
    XCTAssertEqual(variant.driveStrengthRegisterCount, 2)
    XCTAssertEqual(variant.inputLatchRegister(0), 0x42)
    XCTAssertEqual(variant.pullEnableRegister(0), 0x43)
    XCTAssertEqual(variant.pullSelectRegister(0), 0x44)
    XCTAssertEqual(variant.interruptMaskRegister(0), 0x45)
    XCTAssertEqual(variant.interruptStatusRegister(0), 0x46)
    XCTAssertEqual(variant.outputConfigurationRegister, 0x4f)
    XCTAssertEqual(variant.compatibleNames, ["nxp,pcal6408"])
  }

  func testPowerOnDefaultsMatchDatasheets() throws {
    let sixteen = SimulatedPCA9555(variant: .pcalTranslatingSixteen)
    _ = try PCA9555Lines(device: sixteen, interrupts: true, variant: .pcalTranslatingSixteen)
    // Three base-pair reads, one mask-pair write and one input-pair read.
    XCTAssertEqual(sixteen.transactions, 5)
    for register in [UInt8(0x40), 0x41, 0x42, 0x43] {
      XCTAssertEqual(readRegister(sixteen, register), 0xff, "strength \(register)")
    }
    XCTAssertEqual(readRegister(sixteen, 0x44), 0x00)
    XCTAssertEqual(readRegister(sixteen, 0x45), 0x00)
    XCTAssertEqual(readRegister(sixteen, 0x46), 0x00)
    XCTAssertEqual(readRegister(sixteen, 0x47), 0x00)
    XCTAssertEqual(readRegister(sixteen, 0x48), 0xff)
    XCTAssertEqual(readRegister(sixteen, 0x49), 0xff)
    XCTAssertEqual(readRegister(sixteen, 0x4a), 0xff)
    XCTAssertEqual(readRegister(sixteen, 0x4b), 0xff)
    XCTAssertEqual(readRegister(sixteen, 0x4c), 0x00)
    XCTAssertEqual(readRegister(sixteen, 0x4d), 0x00)
    XCTAssertEqual(readRegister(sixteen, 0x4f), 0x00)

    let eight = SimulatedPCA9555(variant: .pcalTranslatingEight)
    _ = try PCA9555Lines(device: eight, interrupts: true, variant: .pcalTranslatingEight)
    // Three base reads, exactly one mask write and one sample read.
    XCTAssertEqual(eight.transactions, 5)
    XCTAssertEqual(readRegister(eight, 0x40), 0xff)
    XCTAssertEqual(readRegister(eight, 0x41), 0xff)
    XCTAssertEqual(readRegister(eight, 0x42), 0x00)
    XCTAssertEqual(readRegister(eight, 0x43), 0x00)
    XCTAssertEqual(readRegister(eight, 0x44), 0xff)
    XCTAssertEqual(readRegister(eight, 0x45), 0xff)
    XCTAssertEqual(readRegister(eight, 0x46), 0x00)
    XCTAssertEqual(readRegister(eight, 0x4f), 0x00)
    XCTAssertTrue(sixteen.findings.isEmpty)
    XCTAssertTrue(eight.findings.isEmpty)
  }

  func testUndrivenInputsFloatLowUntilTheirPullsAreEnabled() throws {
    for variant in [PCA9555Variant.pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight] {
      var (lines, chip) = try make(variant)
      XCTAssertEqual(try lines.level(line: 0), false)
      let enable = variant.pullEnableRegister(0)
      let select = variant.pullSelectRegister(0)
      writeRegister(chip, enable, 0x01)
      XCTAssertEqual(try lines.level(line: 0), true)
      // Selection zero is the 100 kΩ pull-down.
      writeRegister(chip, select, 0x00)
      XCTAssertEqual(try lines.level(line: 0), false)
      writeRegister(chip, select, 0xff)
      writeRegister(chip, enable, 0x00)
      XCTAssertEqual(try lines.level(line: 0), false)
      XCTAssertTrue(chip.findings.isEmpty, String(describing: variant))
    }
  }

  func testOnePortClaimWritesOnlyTheOneMaskRegister() throws {
    var (lines, chip) = try make(.pcalTranslatingEight)
    let token = try lines.claim(line: 6, trigger: .bothEdges)
    XCTAssertEqual(readRegister(chip, 0x45), 0xbf)
    try lines.bind(line: 6, token: token, port: 3, key: 4)
    chip.driveBoard(line: 6, high: true)
    XCTAssertTrue(chip.interruptAsserted)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications(), [PCA9555Notification(line: 6, port: 3, key: 4)])
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testOnePortReleaseAndStatusUseThePackedAddresses() throws {
    var (lines, chip) = try make(.pcalTranslatingEight)
    _ = try lines.claim(line: 1, trigger: .bothEdges)
    XCTAssertEqual(readRegister(chip, 0x45), 0xfd)
    chip.driveBoard(line: 1, high: true)
    XCTAssertEqual(readRegister(chip, 0x46), 0x02)
    try lines.release(line: 1)
    XCTAssertEqual(readRegister(chip, 0x45), 0xff)
    XCTAssertFalse(chip.interruptAsserted)
    XCTAssertEqual(readRegister(chip, 0x46), 0x00)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testPowerLossAndRestoreRewriteExactlyTheMasksThatExist() throws {
    var (lines, chip) = try make(.pcalTranslatingEight)
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    chip.losePower()
    chip.restorePower()
    XCTAssertEqual(readRegister(chip, 0x43), 0x00)
    XCTAssertEqual(readRegister(chip, 0x45), 0xff)
    let before = chip.transactions
    try lines.restore()
    // Three base writes, exactly one mask write and one sample read.
    XCTAssertEqual(chip.transactions, before + 5)
    XCTAssertEqual(readRegister(chip, 0x45), 0xfb)
    XCTAssertTrue(chip.findings.isEmpty)

    var (wideLines, wideChip) = try make(.pcalTranslatingSixteen)
    _ = try wideLines.claim(line: 12, trigger: .bothEdges)
    wideChip.losePower()
    wideChip.restorePower()
    let wideBefore = wideChip.transactions
    try wideLines.restore()
    XCTAssertEqual(wideChip.transactions, wideBefore + 5)
    XCTAssertEqual(readRegister(wideChip, 0x4b), 0xef)
    XCTAssertTrue(wideChip.findings.isEmpty)
  }

  func testModelRefusesHolesInEachSparseMap() {
    let sixteen = SimulatedPCA9555(variant: .pcalTranslatingSixteen)
    for register in [UInt8(0x08), 0x3f, 0x4e, 0x50] {
      switch sixteen.transfer(write: [register], readLength: 1) {
      case .failure: break
      case .success: XCTFail("sixteen register \(register) answered")
      }
    }
    XCTAssertEqual(sixteen.findings.count, 4)

    let eight = SimulatedPCA9555(variant: .pcalTranslatingEight)
    for register in [UInt8(0x04), 0x07, 0x47, 0x4a, 0x4e, 0x50] {
      switch eight.transfer(write: [register], readLength: 1) {
      case .failure: break
      case .success: XCTFail("eight register \(register) answered")
      }
    }
    XCTAssertEqual(eight.findings.count, 6)
  }

  func testCompatiblesMatchTheirVariant() {
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal6416")]),
      .pcalTranslatingSixteen)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal6408")]),
      .pcalTranslatingEight)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal9535")]), .pcal9535)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(
        ["dt.compatible": .array([.string("vendor,other"), .string("nxp,pcal6408")])]),
      .pcalTranslatingEight)
    // The chip names' trailing A is not the firmware compatible's spelling.
    XCTAssertNil(PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal6416a")]))
    XCTAssertNil(PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal6408a")]))
    XCTAssertNil(PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal9535a")]))
  }
}
