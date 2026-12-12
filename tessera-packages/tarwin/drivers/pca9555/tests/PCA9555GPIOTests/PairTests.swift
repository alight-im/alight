import XCTest

@testable import PCA9555GPIO
import PCA9555Simulation

/// The sixteen-line chips' register-pair transactions. The driver uses
/// them for whole-pair startup, sampling and restore; the model holds
/// the same alternating target order when a transaction starts on either
/// half of a pair.
final class PairTests: XCTestCase {
  private func transfer(
    _ chip: SimulatedPCA9555, write: [UInt8], readLength: Int
  ) -> [UInt8]? {
    switch chip.transfer(write: write, readLength: readLength) {
    case .success(let bytes): return bytes
    case .failure: return nil
    }
  }

  func testBaseRegisterPairWritesAndReadsAlternate() {
    let chip = SimulatedPCA9555(variant: .sixteen)
    XCTAssertEqual(transfer(chip, write: [2, 0x12, 0x34, 0x56], readLength: 0), [])
    XCTAssertEqual(transfer(chip, write: [2], readLength: 3), [0x56, 0x34, 0x56])
    // Starting on the odd half writes port one first, then port zero.
    XCTAssertEqual(transfer(chip, write: [3, 0xaa, 0x55], readLength: 0), [])
    XCTAssertEqual(transfer(chip, write: [2], readLength: 2), [0x55, 0xaa])
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testInputPairReadClearsEachPortInByteOrder() {
    let chip = SimulatedPCA9555(variant: .sixteen)
    chip.driveBoard(line: 0, high: false)
    chip.driveBoard(line: 8, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    // Port zero's byte is low at line zero; port one's byte is low at
    // line eight. Reading the pair refreshes both halves' references.
    XCTAssertEqual(transfer(chip, write: [0], readLength: 2), [0xfe, 0xfe])
    XCTAssertFalse(chip.interruptAsserted)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testAgileExtendedPairsAlternateFromEitherHalf() {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    XCTAssertEqual(transfer(chip, write: [0x46, 0x01, 0x02], readLength: 0), [])
    XCTAssertEqual(transfer(chip, write: [0x46], readLength: 2), [0x01, 0x02])
    XCTAssertEqual(transfer(chip, write: [0x47, 0x04, 0x08], readLength: 0), [])
    XCTAssertEqual(transfer(chip, write: [0x46], readLength: 2), [0x08, 0x04])
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testOutputConfigurationIsTheUnpairedAgileRegister() {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    XCTAssertEqual(transfer(chip, write: [0x4f, 0x01, 0x02], readLength: 0), [])
    XCTAssertEqual(transfer(chip, write: [0x4f], readLength: 2), [0x02, 0x02])
    XCTAssertTrue(chip.findings.isEmpty)
  }
}
