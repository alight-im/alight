import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// The PCA9556/PCA9557 one-port geometry: the same four command bytes as
/// the PCA9554's, but no INT output, output latches low at reset,
/// polarity inversion set on pins four through seven, and IO0 open-drain.
final class OpenDrainTests: XCTestCase {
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

  private func make() throws -> (PCA9555Lines, SimulatedPCA9555) {
    let chip = SimulatedPCA9555(variant: .eightOpenDrain)
    let lines = try PCA9555Lines(device: chip, interrupts: true, variant: .eightOpenDrain)
    return (lines, chip)
  }

  func testGeometryAndCompatiblesMatchDatasheets() {
    let variant = PCA9555Variant.eightOpenDrain
    XCTAssertEqual(variant.lineCount, 8)
    XCTAssertEqual(variant.portCount, 1)
    XCTAssertEqual(variant.inputRegister(0), 0)
    XCTAssertEqual(variant.outputRegister(0), 1)
    XCTAssertEqual(variant.polarityRegister(0), 2)
    XCTAssertEqual(variant.configurationRegister(0), 3)
    XCTAssertFalse(variant.hasInterruptOutput)
    XCTAssertFalse(variant.pullsInputsUp)
    XCTAssertTrue(variant.firstOutputIsOpenDrain)
    XCTAssertEqual(variant.powerOnOutputs.0, 0)
    XCTAssertEqual(variant.powerOnPolarity.0, 0xf0)
    XCTAssertEqual(variant.compatibleNames, ["nxp,pca9556", "nxp,pca9557"])
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pca9556")]),
      .eightOpenDrain)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pca9557")]),
      .eightOpenDrain)
  }

  func testPowerOnRegistersAndInvertedInputs() throws {
    let chip = SimulatedPCA9555(variant: .eightOpenDrain)
    XCTAssertEqual(readRegister(chip, 1), 0)
    XCTAssertEqual(readRegister(chip, 2), 0xf0)
    XCTAssertEqual(readRegister(chip, 3), 0xff)
    // A floating input is low; pins four through seven invert it to one.
    XCTAssertEqual(readRegister(chip, 0), 0xf0)

    var (lines, _) = try make()
    XCTAssertEqual(try lines.level(line: 3), false)
    XCTAssertEqual(try lines.level(line: 4), true)
  }

  func testBoardLevelsAreInvertedExactlyOnTheHighHalf() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 3, high: true)
    chip.driveBoard(line: 4, high: true)
    XCTAssertEqual(try lines.level(line: 3), true)
    XCTAssertEqual(try lines.level(line: 4), false)
    chip.driveBoard(line: 3, high: false)
    chip.driveBoard(line: 4, high: false)
    XCTAssertEqual(try lines.level(line: 3), false)
    XCTAssertEqual(try lines.level(line: 4), true)
  }

  func testOpenDrainLineZeroReleasesHighAndPullsLow() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 0, .output(high: true))
    // Logic one on IO0 is a release, not a driven high.
    XCTAssertNil(chip.drivenLevel(line: 0))
    XCTAssertEqual(try lines.level(line: 0), false)
    // Whatever pulls the line up is the board's side; the pin reads it.
    chip.driveBoard(line: 0, high: true)
    XCTAssertEqual(try lines.level(line: 0), true)
    // Logic zero is the one level the open-drain output drives.
    try lines.drive(line: 0, high: false)
    XCTAssertEqual(chip.drivenLevel(line: 0), false)
    XCTAssertEqual(try lines.level(line: 0), false)

    // IO1 is the ordinary push-pull output stage.
    try lines.configure(line: 1, .output(high: true))
    XCTAssertEqual(chip.drivenLevel(line: 1), true)
  }

  func testNoInterruptOutputExists() throws {
    var (lines, chip) = try make()
    XCTAssertThrowsError(try lines.claim(line: 0, trigger: .bothEdges)) { error in
      guard let failure = error as? DriverError, case .unsupported = failure else {
        return XCTFail("wrong error: \(error)")
      }
    }
    chip.driveBoard(line: 2, high: true)
    chip.driveBoard(line: 2, high: false)
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testStartupAndRestoreCostTheOnePortBaseRegisters() throws {
    let chip = SimulatedPCA9555(variant: .eightOpenDrain)
    var lines = try PCA9555Lines(device: chip, interrupts: true, variant: .eightOpenDrain)
    XCTAssertEqual(chip.transactions, 4)
    try lines.configure(line: 1, .output(high: true))
    chip.losePower()
    chip.restorePower()
    let before = chip.transactions
    try lines.restore()
    XCTAssertEqual(chip.transactions, before + 4)
    // The reset image is the chip's own low-output, high-half-inverted
    // image; restore writes the driver's read-back image rather than the
    // ordinary family's high-output, uninverted one.
    XCTAssertEqual(readRegister(chip, 2), 0xf0)
    XCTAssertEqual(chip.drivenLevel(line: 1), true)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testModelKeepsTheSparseOnePortMap() {
    let chip = SimulatedPCA9555(variant: .eightOpenDrain)
    for register in [UInt8(4), 5, 6, 7, 0x40] {
      switch chip.transfer(write: [register], readLength: 1) {
      case .failure: break
      case .success: XCTFail("register \(register) answered")
      }
    }
    XCTAssertEqual(chip.findings.count, 5)
  }

  func testAgileOutputConfigurationChoosesOpenDrainPortwise() {
    let chip = SimulatedPCA9555(variant: .pcal9535)
    // Port zero open-drain, port one push-pull; both output latches high
    // and both first pins outputs.
    writeRegister(chip, 0x4f, 0x01)
    writeRegister(chip, 2, 0x01)
    writeRegister(chip, 3, 0x01)
    writeRegister(chip, 6, 0xfe)
    writeRegister(chip, 7, 0xfe)
    XCTAssertNil(chip.drivenLevel(line: 0))
    XCTAssertEqual(chip.drivenLevel(line: 8), true)
    // With no board pull the released port-zero pin floats low; the
    // board can pull it high, and a low latch still drives low.
    XCTAssertEqual(readRegister(chip, 0)! & 1, 0)
    chip.driveBoard(line: 0, high: true)
    XCTAssertEqual(readRegister(chip, 0)! & 1, 1)
    // Let go before the strong low arrives; holding high against it is
    // contention the oracle is right to name.
    chip.driveBoard(line: 0, high: true, driving: false)
    writeRegister(chip, 2, 0x00)
    XCTAssertEqual(chip.drivenLevel(line: 0), false)
    XCTAssertEqual(readRegister(chip, 0)! & 1, 0)
    XCTAssertTrue(chip.findings.isEmpty)
  }
}
