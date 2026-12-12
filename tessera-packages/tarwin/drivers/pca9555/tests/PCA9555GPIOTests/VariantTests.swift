import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// The eight-line geometry (PCA9554, PCA9534, PCA9538): one port in
/// registers 0 through 3, lines eight and up absent, and the same pin,
/// register and interrupt semantics as the sixteen-line chip. The tests
/// hold the driver to the model exactly as the sixteen-line tests do,
/// plus the geometry evidence: which command bytes exist, how many
/// transactions a sample is and which compatible firmware names match.
final class VariantTests: XCTestCase {
  private func make() throws -> (PCA9555Lines, SimulatedPCA9555) {
    // These geometry and interrupt-machine tests start from a floating
    // low input; the PCA9554's own pull-up evidence is tested separately.
    let chip = SimulatedPCA9555(variant: .eightFloating)
    let lines = try PCA9555Lines(device: chip, interrupts: true, variant: .eightFloating)
    return (lines, chip)
  }

  func testGeometryMatchesDatasheet() {
    let eight = PCA9555Variant.eight
    XCTAssertEqual(eight.lineCount, 8)
    XCTAssertEqual(eight.portCount, 1)
    XCTAssertEqual(eight.inputRegister(0), 0)
    XCTAssertEqual(eight.outputRegister(0), 1)
    XCTAssertEqual(eight.polarityRegister(0), 2)
    XCTAssertEqual(eight.configurationRegister(0), 3)
    let sixteen = PCA9555Variant.sixteen
    XCTAssertEqual(sixteen.lineCount, 16)
    XCTAssertEqual(sixteen.portCount, 2)
    XCTAssertEqual(sixteen.inputRegister(0), 0)
    XCTAssertEqual(sixteen.inputRegister(1), 1)
    XCTAssertEqual(sixteen.outputRegister(0), 2)
    XCTAssertEqual(sixteen.outputRegister(1), 3)
    XCTAssertEqual(sixteen.polarityRegister(0), 4)
    XCTAssertEqual(sixteen.polarityRegister(1), 5)
    XCTAssertEqual(sixteen.configurationRegister(0), 6)
    XCTAssertEqual(sixteen.configurationRegister(1), 7)
  }

  func testStartupIsOneTransactionPerRegisterOfOnePort() throws {
    let chip = SimulatedPCA9555(variant: .eight)
    _ = try PCA9555Lines(device: chip, interrupts: true, variant: .eight)
    // Polarity, output and configuration read back, then the one input
    // sample: four transactions where the sixteen-line chip also costs four.
    XCTAssertEqual(chip.transactions, 4)
    XCTAssertTrue(chip.findings.isEmpty)
    let wideChip = SimulatedPCA9555()
    _ = try PCA9555Lines(device: wideChip, interrupts: true)
    XCTAssertEqual(wideChip.transactions, 4)
    XCTAssertTrue(wideChip.findings.isEmpty)
  }

  func testSampleIsOneTransaction() throws {
    var (lines, chip) = try make()
    let before = chip.transactions
    _ = try lines.level(line: 0)
    XCTAssertEqual(chip.transactions, before + 1)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testLinesEightAndUpDoNotExist() throws {
    var (lines, _) = try make()
    for line in [8, 9, 15, 16] {
      XCTAssertThrowsError(try lines.configure(line: line, .input))
      XCTAssertThrowsError(try lines.level(line: line))
      XCTAssertThrowsError(try lines.drive(line: line, high: true))
      XCTAssertThrowsError(try lines.claim(line: line, trigger: .risingEdge))
    }
    // The whole first port is present.
    for line in 0..<8 {
      XCTAssertEqual(try lines.level(line: line), false)
    }
  }

  func testOutputDrivesThroughRegisterOne() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: true))
    XCTAssertEqual(chip.drivenLevel(line: 3), true)
    try lines.drive(line: 3, high: false)
    XCTAssertEqual(chip.drivenLevel(line: 3), false)
    // The level is written before the direction on this geometry too.
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testInputAndInversionComeFromRegisterZero() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 5, high: true)
    XCTAssertEqual(try lines.level(line: 5), true)
    chip.driveBoard(line: 5, high: false)
    XCTAssertEqual(try lines.level(line: 5), false)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testInterruptMachineIdenticalOnOnePort() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .levelHigh)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: true)
    XCTAssertTrue(chip.interruptAsserted)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications(), [PCA9555Notification(line: 2, port: 7, key: 11)])
    XCTAssertFalse(chip.interruptAsserted)
    // Masked, then completed with the level still held: notified again,
    // because the chip cannot re-latch it.
    try lines.complete(line: 2, token: token)
    XCTAssertEqual(lines.takeNotifications(), [PCA9555Notification(line: 2, port: 7, key: 11)])
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testRestoreWritesExactlyTheThreeWritableRegisters() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 1, .output(high: false))
    chip.losePower()
    chip.restorePower()
    let before = chip.transactions
    try lines.restore()
    // Polarity, output and configuration in that order, then the sample:
    // four transactions, never a command byte the chip does not have.
    XCTAssertEqual(chip.transactions, before + 4)
    XCTAssertTrue(chip.findings.isEmpty)
    XCTAssertEqual(chip.drivenLevel(line: 1), false)
  }

  func testModelRefusesRegistersTheChipDoesNotHave() {
    let chip = SimulatedPCA9555(variant: .eight)
    for register in [UInt8(4), 5, 6, 7] {
      switch chip.transfer(write: [register], readLength: 1) {
      case .failure: break
      case .success: XCTFail("register \(register) answered on an eight-line chip")
      }
    }
    XCTAssertEqual(chip.findings.count, 4)
    // The sixteen-line chip answers all of them.
    let wide = SimulatedPCA9555()
    for register in UInt8(4)...UInt8(7) {
      switch wide.transfer(write: [register], readLength: 1) {
      case .success(let bytes): XCTAssertEqual(bytes.count, 1)
      case .failure(let error): XCTFail("\(error)")
      }
    }
    XCTAssertTrue(wide.findings.isEmpty)
  }

  func testPowerOnStateMatchesAcrossGeometries() throws {
    // Both geometries power up all-input with the output latches high
    // and no inversion: a started driver changes nothing.
    let chip = SimulatedPCA9555(variant: .eightFloating)
    var lines = try PCA9555Lines(device: chip, interrupts: true, variant: .eightFloating)
    for line in 0..<8 {
      XCTAssertEqual(try lines.level(line: line), false)
      XCTAssertNil(chip.drivenLevel(line: line))
    }
  }

  func testPullUpEvidenceSplitsThePlainGeometries() throws {
    XCTAssertTrue(PCA9555Variant.sixteen.pullsInputsUp)
    XCTAssertFalse(PCA9555Variant.sixteenFloating.pullsInputsUp)
    XCTAssertTrue(PCA9555Variant.eight.pullsInputsUp)
    XCTAssertFalse(PCA9555Variant.eightFloating.pullsInputsUp)

    let pulledChip = SimulatedPCA9555(variant: .eight)
    var pulled = try PCA9555Lines(device: pulledChip, interrupts: true, variant: .eight)
    XCTAssertEqual(try pulled.level(line: 0), true)
    pulledChip.driveBoard(line: 0, high: false)
    XCTAssertEqual(try pulled.level(line: 0), false)
    pulledChip.driveBoard(line: 0, high: false, driving: false)
    XCTAssertEqual(try pulled.level(line: 0), true)

    let floatingChip = SimulatedPCA9555(variant: .eightFloating)
    var floating = try PCA9555Lines(
      device: floatingChip, interrupts: true, variant: .eightFloating)
    XCTAssertEqual(try floating.level(line: 0), false)
  }

  // MARK: Driver matching

  func testCompatiblesMatchTheirVariant() {
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pca9554")]), .eight)
    for name in ["nxp,pca9534", "nxp,pca9538"] {
      XCTAssertEqual(
        PCA9555Driver.matchedVariant(["dt.compatible": .string(name)]), .eightFloating, name)
    }
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pca9555")]), .sixteen)
    for name in ["nxp,pca9535", "nxp,pca9539"] {
      XCTAssertEqual(
        PCA9555Driver.matchedVariant(["dt.compatible": .string(name)]), .sixteenFloating, name)
    }
    // The array form firmware uses when one node carries several
    // compatibles matches through any of them.
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(
        ["dt.compatible": .array([.string("vendor,other"), .string("nxp,pca9534")])]),
      .eightFloating)
    // Strangers still do not match.
    XCTAssertNil(PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pcal9554b")]))
    XCTAssertNil(PCA9555Driver.matchedVariant([:]))
  }

  func testManifestCarriesEveryCompatible() {
    let forms = PCA9555Driver.manifestEntry.matchDictionaries.flatMap { $0.forms }
    let names: [String] = forms.compactMap { form in
      guard form.0 == "dt.compatible", case .scalar(.string(let name)) = form.1 else {
        return nil
      }
      return name
    }
    for expected in PCA9555Driver.compatibles {
      XCTAssertTrue(names.contains(expected), "manifest lacks \(expected)")
    }
    XCTAssertEqual(PCA9555Driver.compatibles.count, 14)
  }
}
