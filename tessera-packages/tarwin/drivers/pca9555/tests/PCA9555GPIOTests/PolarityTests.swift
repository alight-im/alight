import XCTest

@testable import PCA9555GPIO
import PCA9555Simulation

/// A family difference the shared register positions do not show: the
/// plain chips invert Input port data regardless of the configuration,
/// while the agile chips' datasheets gate inversion to pins configured
/// as inputs.
final class PolarityTests: XCTestCase {
  private func write(_ chip: SimulatedPCA9555, _ register: UInt8, _ value: UInt8) {
    switch chip.transfer(write: [register, value], readLength: 0) {
    case .success: break
    case .failure(let error): XCTFail("write \(register): \(error)")
    }
  }

  private func input(_ chip: SimulatedPCA9555) -> UInt8? {
    switch chip.transfer(write: [0], readLength: 1) {
    case .success(let bytes): return bytes.first
    case .failure: return nil
    }
  }

  private func configureOutputHighWithInversion(_ chip: SimulatedPCA9555) {
    write(chip, 2, 0x01)  // output latch: line zero high
    write(chip, 6, 0xfe)  // configuration: line zero an output
    write(chip, 4, 0x01)  // polarity: line zero inverted
  }

  func testPlainChipInvertsInputPortDataEvenForAnOutput() {
    let chip = SimulatedPCA9555(variant: .sixteen)
    configureOutputHighWithInversion(chip)
    XCTAssertEqual(input(chip)! & 1, 0)
    write(chip, 4, 0)
    XCTAssertEqual(input(chip)! & 1, 1)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testAgileChipDoesNotInvertAnOutputConfiguredPin() {
    let chip = SimulatedPCA9555(variant: .pcalSixteen)
    configureOutputHighWithInversion(chip)
    XCTAssertEqual(input(chip)! & 1, 1)
    // The same inversion bit still acts when the pin is configured as an
    // input: board low then reads high.
    write(chip, 6, 0xff)
    chip.driveBoard(line: 0, high: false)
    XCTAssertEqual(input(chip)! & 1, 1)
    write(chip, 4, 0)
    XCTAssertEqual(input(chip)! & 1, 0)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testVariantEvidenceNamesTheDifference() {
    XCTAssertFalse(PCA9555Variant.sixteen.polarityInversionIsInputOnly)
    XCTAssertFalse(PCA9555Variant.eightOpenDrain.polarityInversionIsInputOnly)
    XCTAssertTrue(PCA9555Variant.pcalSixteen.polarityInversionIsInputOnly)
    XCTAssertTrue(PCA9555Variant.pcal9535.polarityInversionIsInputOnly)
    XCTAssertTrue(PCA9555Variant.pcalTranslatingEight.polarityInversionIsInputOnly)
  }
}
