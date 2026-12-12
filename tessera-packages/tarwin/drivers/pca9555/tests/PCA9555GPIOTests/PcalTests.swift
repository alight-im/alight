import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// The agile sixteen-line geometry (PCAL9555A): the base register map
/// of the sixteen-line chip plus the second map at 40h through 4Fh.
/// What the tests hold the driver and the model to is the maker's
/// datasheet exactly: the interrupt mask powers up all set, so a claim
/// is the write that lets a pin interrupt at all; undriven inputs read
/// their power-on pull-ups; and the agile bytes that do not exist are
/// the oracle's evidence.
final class PcalTests: XCTestCase {
  private func make() throws -> (PCA9555Lines, SimulatedPCA9555) {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    let lines = try PCA9555Lines(device: chip, interrupts: true, variant: .pcalSixteen)
    return (lines, chip)
  }

  /// The byte a direct transaction reads back from one of the chip's
  /// registers, for oracle evidence about what the driver programmed.
  private func readRegister(_ chip: SimulatedPCA9555, _ register: UInt8) -> UInt8? {
    switch chip.transfer(write: [register], readLength: 1) {
    case .success(let bytes): return bytes.first
    case .failure: return nil
    }
  }

  func testGeometryMatchesDatasheet() {
    let variant = PCA9555Variant.pcalSixteen
    XCTAssertEqual(variant.lineCount, 16)
    XCTAssertEqual(variant.portCount, 2)
    XCTAssertTrue(variant.hasInterruptMask)
    XCTAssertFalse(PCA9555Variant.sixteen.hasInterruptMask)
    XCTAssertFalse(PCA9555Variant.eight.hasInterruptMask)
    // The base map is the sixteen-line chip's own.
    XCTAssertEqual(variant.inputRegister(0), 0)
    XCTAssertEqual(variant.inputRegister(1), 1)
    XCTAssertEqual(variant.outputRegister(0), 2)
    XCTAssertEqual(variant.outputRegister(1), 3)
    XCTAssertEqual(variant.polarityRegister(0), 4)
    XCTAssertEqual(variant.polarityRegister(1), 5)
    XCTAssertEqual(variant.configurationRegister(0), 6)
    XCTAssertEqual(variant.configurationRegister(1), 7)
    // The agile map is the datasheet's table 4.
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
    XCTAssertEqual(variant.compatibleNames, ["nxp,pcal9555a"])
  }

  func testStartupReadsBaseWritesMaskSamples() throws {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    _ = try PCA9555Lines(device: chip, interrupts: true, variant: .pcalSixteen)
    // Three base-pair reads, one mask-pair write and one input-pair
    // read; the plain sixteen-line chip costs four because it writes
    // nothing.
    XCTAssertEqual(chip.transactions, 5)
    XCTAssertTrue(chip.findings.isEmpty)
    // The mask the driver wrote is the power-on all-masked state: no
    // claim exists yet, so no pin may interrupt.
    XCTAssertEqual(readRegister(chip, 0x4a), 0xff)
    XCTAssertEqual(readRegister(chip, 0x4b), 0xff)
  }

  func testStartupRewritesAReplacedDriversMask() throws {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    // The driver this one replaces left line 3 unmasked.
    _ = chip.transfer(write: [0x4a, 0xf7], readLength: 0)
    _ = try PCA9555Lines(device: chip, interrupts: true, variant: .pcalSixteen)
    XCTAssertEqual(readRegister(chip, 0x4a), 0xff)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testUndrivenInputsReadTheirPullUps() throws {
    var (lines, chip) = try make()
    // The power-on state is a weak pull-up on every pin: nothing driven
    // reads high, where the plain chips float low.
    for line in [0, 7, 8, 15] {
      XCTAssertEqual(try lines.level(line: line), true, "line \(line)")
    }
    // The board still wins when it drives.
    chip.driveBoard(line: 3, high: false)
    XCTAssertEqual(try lines.level(line: 3), false)
    chip.driveBoard(line: 3, high: true)
    XCTAssertEqual(try lines.level(line: 3), true)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testUnclaimedPinCannotAssertInterrupt() throws {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    _ = try PCA9555Lines(device: chip, interrupts: true, variant: .pcalSixteen)
    XCTAssertFalse(chip.interruptAsserted)
    // An input change on a masked pin is invisible to the INT output,
    // however large. This is the noise the plain chips fire into the
    // driver for nobody.
    chip.driveBoard(line: 6, high: false)
    XCTAssertFalse(chip.interruptAsserted)
    // The plain sixteen-line chip asserts for the same change. Its own
    // pull-up already reads high, so the change is the drive low.
    let plain = SimulatedPCA9555()
    _ = try PCA9555Lines(device: plain, interrupts: true)
    plain.driveBoard(line: 6, high: false)
    XCTAssertTrue(plain.interruptAsserted)
  }

  func testClaimUnmasksExactlyThePin() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 10, trigger: .bothEdges)
    // Bit 2 of port 1's mask, and nothing else, cleared.
    XCTAssertEqual(readRegister(chip, 0x4a), 0xff)
    XCTAssertEqual(readRegister(chip, 0x4b), 0xfb)
    try lines.bind(line: 10, token: token, port: 5, key: 6)
    chip.driveBoard(line: 10, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications(), [PCA9555Notification(line: 10, port: 5, key: 6)])
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testReleaseMasksThePinAgain() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    XCTAssertEqual(readRegister(chip, 0x4a), 0xfb)
    try lines.release(line: 2)
    XCTAssertEqual(readRegister(chip, 0x4a), 0xff)
    // The pin now changes with no input read to clear its evidence,
    // yet the masked line cannot hold INT down.
    chip.driveBoard(line: 2, high: false)
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testMaskingTheSourceDeasserts() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    chip.driveBoard(line: 2, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    // Masking the pin whose change holds the line low de-asserts it,
    // exactly as the datasheet writes the mask's semantics.
    try lines.release(line: 2)
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testInterruptStatusNamesTheSource() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 1, trigger: .bothEdges)
    _ = try lines.claim(line: 9, trigger: .bothEdges)
    chip.driveBoard(line: 9, high: false)
    // Port 0 has no source; port 1's bit 1 is line 9.
    XCTAssertEqual(readRegister(chip, 0x4c), 0x00)
    XCTAssertEqual(readRegister(chip, 0x4d), 0x02)
    // Masked pins answer zero in the status even when they changed.
    chip.driveBoard(line: 4, high: false)
    XCTAssertEqual(readRegister(chip, 0x4c), 0x00)
  }

  func testPowerLossAndRestoreRewritesMask() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    _ = try lines.claim(line: 12, trigger: .bothEdges)
    XCTAssertEqual(readRegister(chip, 0x4a), 0xfb)
    XCTAssertEqual(readRegister(chip, 0x4b), 0xef)
    chip.losePower()
    // Power returns the mask to all set, like every other register.
    XCTAssertEqual(readRegister(chip, 0x4a), nil)  // the chip does not answer unpowered
    chip.restorePower()
    XCTAssertEqual(readRegister(chip, 0x4a), 0xff)
    XCTAssertEqual(readRegister(chip, 0x4b), 0xff)
    let before = chip.transactions
    try lines.restore()
    // Three base-pair writes, one mask-pair write and one input-pair read.
    XCTAssertEqual(chip.transactions, before + 5)
    // The claims the driver still holds interrupt again, exactly.
    XCTAssertEqual(readRegister(chip, 0x4a), 0xfb)
    XCTAssertEqual(readRegister(chip, 0x4b), 0xef)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testModelRefusesBytesThatNameNoRegister() {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    for register in [UInt8(0x08), 0x20, 0x3f, 0x4e, 0x50, 0x7f] {
      switch chip.transfer(write: [register], readLength: 1) {
      case .failure: break
      case .success: XCTFail("register \(register) answered")
      }
    }
    XCTAssertEqual(chip.findings.count, 6)
    // The agile registers themselves answer.
    for register in [UInt8(0x40), 0x44, 0x46, 0x48, 0x4a, 0x4c, 0x4f] {
      switch chip.transfer(write: [register], readLength: 1) {
      case .success(let bytes): XCTAssertEqual(bytes.count, 1)
      case .failure(let error): XCTFail("\(error)")
      }
    }
    // Power-on defaults are the datasheet's: strength, pulls and mask
    // all set, latch and output configuration clear, status empty.
    XCTAssertEqual(readRegister(chip, 0x40), 0xff)
    XCTAssertEqual(readRegister(chip, 0x44), 0x00)
    XCTAssertEqual(readRegister(chip, 0x46), 0xff)
    XCTAssertEqual(readRegister(chip, 0x48), 0xff)
    XCTAssertEqual(readRegister(chip, 0x4a), 0xff)
    XCTAssertEqual(readRegister(chip, 0x4c), 0x00)
    XCTAssertEqual(readRegister(chip, 0x4f), 0x00)
  }

  func testInterruptStatusIsReadOnly() {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    _ = chip.transfer(write: [0x4c, 0xff], readLength: 0)
    XCTAssertEqual(chip.findings.count, 1)
    XCTAssertTrue(chip.findings[0].contains("read-only"))
  }

  func testCompatibleMatchesVariant() {
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal9555a")]), .pcalSixteen)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(
        ["dt.compatible": .array([.string("vendor,other"), .string("nxp,pcal9555a")])]),
      .pcalSixteen)
    // The other agile names are not served: their power-on behavior is
    // not this driver's evidence.
    XCTAssertNil(PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal9554b")]))
  }
}
