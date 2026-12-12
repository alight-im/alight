import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// The four-line geometries: PCA9537, whose four pins float when the
/// board releases them and whose INT output is the family's own, and
/// PCA9536, whose four pins have fixed weak pull-ups and which has no
/// interrupt output at all. Both carry the one-port register map at
/// command bytes 0 through 3, with the upper four input bits reading
/// one because those pins do not exist.
final class FourLineTests: XCTestCase {
  private func make(
    _ variant: PCA9555Variant, interrupts: Bool = true
  ) throws -> (PCA9555Lines, SimulatedPCA9555) {
    let chip = SimulatedPCA9555(variant: variant)
    let lines = try PCA9555Lines(device: chip, interrupts: interrupts, variant: variant)
    return (lines, chip)
  }

  private func readRegister(_ chip: SimulatedPCA9555, _ register: UInt8) -> UInt8? {
    switch chip.transfer(write: [register], readLength: 1) {
    case .success(let bytes): return bytes.first
    case .failure: return nil
    }
  }

  func testGeometryMatchesDatasheets() {
    for variant in [PCA9555Variant.four, .fourPulledUp] {
      XCTAssertEqual(variant.lineCount, 4)
      XCTAssertEqual(variant.portCount, 1)
      XCTAssertEqual(variant.inputRegister(0), 0)
      XCTAssertEqual(variant.outputRegister(0), 1)
      XCTAssertEqual(variant.polarityRegister(0), 2)
      XCTAssertEqual(variant.configurationRegister(0), 3)
      XCTAssertFalse(variant.hasInterruptMask)
    }
    XCTAssertTrue(PCA9555Variant.four.hasInterruptOutput)
    XCTAssertFalse(PCA9555Variant.fourPulledUp.hasInterruptOutput)
    XCTAssertFalse(PCA9555Variant.four.pullsInputsUp)
    XCTAssertTrue(PCA9555Variant.fourPulledUp.pullsInputsUp)
    XCTAssertEqual(PCA9555Variant.four.compatibleNames, ["nxp,pca9537"])
    XCTAssertEqual(PCA9555Variant.fourPulledUp.compatibleNames, ["nxp,pca9536"])
  }

  func testStartupIsOneTransactionPerRegisterOfOnePort() throws {
    for variant in [PCA9555Variant.four, .fourPulledUp] {
      let chip = SimulatedPCA9555(variant: variant)
      _ = try PCA9555Lines(device: chip, interrupts: true, variant: variant)
      // Polarity, output and configuration read back, then the one input
      // sample: the same four transactions as the eight-line geometry.
      XCTAssertEqual(chip.transactions, 4)
      XCTAssertTrue(chip.findings.isEmpty)
    }
  }

  func testPowerOnInputsAndUnusedBitsMatchDatasheets() throws {
    var (floatingLines, floatingChip) = try make(.four)
    for line in 0..<4 {
      XCTAssertEqual(try floatingLines.level(line: line), false, "floating line \(line)")
    }
    // The PCA9537's input register is 0xf0 when its four pins float low:
    // the absent upper pins read one.
    XCTAssertEqual(readRegister(floatingChip, 0), 0xf0)

    var (pulledLines, pulledChip) = try make(.fourPulledUp)
    for line in 0..<4 {
      XCTAssertEqual(try pulledLines.level(line: line), true, "pulled line \(line)")
    }
    // The PCA9536's fixed weak pull-ups hold its four pins high too.
    XCTAssertEqual(readRegister(pulledChip, 0), 0xff)
    XCTAssertTrue(floatingChip.findings.isEmpty)
    XCTAssertTrue(pulledChip.findings.isEmpty)
  }

  func testPulledInputStillBelongsToTheBoardWhenDriven() throws {
    var (lines, chip) = try make(.fourPulledUp)
    XCTAssertEqual(try lines.level(line: 2), true)
    chip.driveBoard(line: 2, high: false)
    XCTAssertEqual(try lines.level(line: 2), false)
    chip.driveBoard(line: 2, high: false, driving: false)
    XCTAssertEqual(try lines.level(line: 2), true)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testLinesFourAndUpDoNotExist() throws {
    for variant in [PCA9555Variant.four, .fourPulledUp] {
      var (lines, _) = try make(variant)
      for line in [4, 7, 8, 15] {
        XCTAssertThrowsError(try lines.configure(line: line, .input))
        XCTAssertThrowsError(try lines.level(line: line))
        XCTAssertThrowsError(try lines.drive(line: line, high: true))
        XCTAssertThrowsError(try lines.claim(line: line, trigger: .risingEdge))
      }
    }
  }

  func testOutputUsesOnlyTheLowHalfOfTheOnePort() throws {
    var (lines, chip) = try make(.four)
    try lines.configure(line: 2, .output(high: false))
    XCTAssertEqual(chip.drivenLevel(line: 2), false)
    // Bit two cleared, every bit above the four real pins still at its
    // power-on one.
    XCTAssertEqual(readRegister(chip, 3), 0xfb)
    try lines.drive(line: 2, high: true)
    XCTAssertEqual(chip.drivenLevel(line: 2), true)
    XCTAssertNil(chip.drivenLevel(line: 4))
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testPCA9536HasNoInterruptOutput() throws {
    var (lines, chip) = try make(.fourPulledUp, interrupts: true)
    XCTAssertThrowsError(try lines.claim(line: 1, trigger: .bothEdges)) { error in
      guard let failure = error as? DriverError, case .unsupported = failure else {
        return XCTFail("wrong error: \(error)")
      }
    }
    chip.driveBoard(line: 1, high: false)
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testPCA9537InterruptMachineIsTheFamilys() throws {
    var (lines, chip) = try make(.four)
    let token = try lines.claim(line: 3, trigger: .bothEdges)
    try lines.bind(line: 3, token: token, port: 9, key: 10)
    chip.driveBoard(line: 3, high: true)
    XCTAssertTrue(chip.interruptAsserted)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications(), [PCA9555Notification(line: 3, port: 9, key: 10)])
    XCTAssertFalse(chip.interruptAsserted)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testPowerLossAndRestoreUseTheOnePortRegisters() throws {
    for variant in [PCA9555Variant.four, .fourPulledUp] {
      var (lines, chip) = try make(variant)
      try lines.configure(line: 1, .output(high: false))
      chip.losePower()
      chip.restorePower()
      XCTAssertEqual(readRegister(chip, 0), variant.pullsInputsUp ? 0xff : 0xf0)
      let before = chip.transactions
      try lines.restore()
      // Polarity, output and configuration, then the one-port sample.
      XCTAssertEqual(chip.transactions, before + 4)
      XCTAssertEqual(chip.drivenLevel(line: 1), false)
      XCTAssertTrue(chip.findings.isEmpty)
    }
  }

  func testModelRefusesCommandBytesTheChipsDoNotHave() {
    for variant in [PCA9555Variant.four, .fourPulledUp] {
      let chip = SimulatedPCA9555(variant: variant)
      for register in [UInt8(4), 7, 0x40, 0x4a] {
        switch chip.transfer(write: [register], readLength: 1) {
        case .failure: break
        case .success: XCTFail("register \(register) answered")
        }
      }
      XCTAssertEqual(chip.findings.count, 4)
    }
  }

  func testCompatiblesMatchTheirVariant() {
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pca9537")]), .four)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(["dt.compatible": .string("nxp,pca9536")]),
      .fourPulledUp)
    XCTAssertEqual(
      PCA9555Driver.matchedVariant(
        ["dt.compatible": .array([.string("vendor,other"), .string("nxp,pca9536")])]),
      .fourPulledUp)
  }
}
