import XCTest

@testable import PCF857xGPIO
import GPIOBus
import PCF857xSimulation
import TarwinDeviceKit

/// The two widths and the bus-transaction shape of the registerless chip:
/// byte order, repeated overwrite, write-plus-read repeated starts and the
/// oracle's malformed-transaction evidence.
final class VariantTests: XCTestCase {
  private func transfer(
    _ chip: SimulatedPCF857x, write: [UInt8], readLength: Int
  ) -> [UInt8]? {
    switch chip.transfer(write: write, readLength: readLength) {
    case .success(let bytes): return bytes
    case .failure: return nil
    }
  }

  func testGeometryMatchesDatasheets() {
    XCTAssertEqual(PCF857xVariant.eight.lineCount, 8)
    XCTAssertEqual(PCF857xVariant.eight.byteCount, 1)
    XCTAssertEqual(PCF857xVariant.eight.lineMask, 0x00ff)
    XCTAssertEqual(PCF857xVariant.eight.compatibleNames, ["nxp,pcf8574", "nxp,pcf8574a"])
    XCTAssertEqual(PCF857xVariant.sixteen.lineCount, 16)
    XCTAssertEqual(PCF857xVariant.sixteen.byteCount, 2)
    XCTAssertEqual(PCF857xVariant.sixteen.lineMask, 0xffff)
    XCTAssertEqual(PCF857xVariant.sixteen.compatibleNames, ["nxp,pcf8575"])
  }

  func testCompatiblesMatchTheirVariant() {
    XCTAssertEqual(
      PCF857xDriver.matchedVariant(["dt.compatible": .string("nxp,pcf8574")]), .eight)
    XCTAssertEqual(
      PCF857xDriver.matchedVariant(["dt.compatible": .string("nxp,pcf8574a")]), .eight)
    XCTAssertEqual(
      PCF857xDriver.matchedVariant(["dt.compatible": .string("nxp,pcf8575")]), .sixteen)
    XCTAssertEqual(
      PCF857xDriver.matchedVariant(
        ["dt.compatible": .array([.string("vendor,other"), .string("nxp,pcf8574")])]),
      .eight)
    XCTAssertNil(PCF857xDriver.matchedVariant(["dt.compatible": .string("nxp,pca8574")]))
  }

  func testSixteenLineStartupPublishesEveryLine() throws {
    let chip = SimulatedPCF857x(variant: .sixteen)
    var lines = try PCF857xLines(device: chip, interrupts: true, variant: .sixteen)
    XCTAssertEqual(lines.lineCount, 16)
    XCTAssertEqual(try lines.level(line: 15), true)
    XCTAssertThrowsError(try lines.level(line: 16))
    XCTAssertEqual(chip.transactions, 2)  // startup plus the level read
  }

  func testSixteenWriteBytesAreLowLaneFirst() {
    let chip = SimulatedPCF857x(variant: .sixteen)
    XCTAssertEqual(transfer(chip, write: [0x00, 0xff], readLength: 0), [])
    XCTAssertEqual(chip.drivenLevel(line: 0), false)
    XCTAssertEqual(chip.drivenLevel(line: 7), false)
    XCTAssertEqual(chip.drivenLevel(line: 8), true)
    XCTAssertEqual(chip.drivenLevel(line: 15), true)
    XCTAssertEqual(transfer(chip, write: [0xff, 0x00], readLength: 0), [])
    XCTAssertEqual(chip.drivenLevel(line: 0), true)
    XCTAssertEqual(chip.drivenLevel(line: 8), false)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testSixteenCompletePairsOverwriteAndOddByteIsFinding() {
    let chip = SimulatedPCF857x(variant: .sixteen)
    XCTAssertEqual(transfer(chip, write: [0x00, 0x00, 0xff, 0xff], readLength: 0), [])
    XCTAssertEqual(chip.drivenLevel(line: 0), true)
    XCTAssertEqual(chip.drivenLevel(line: 15), true)
    XCTAssertTrue(chip.findings.isEmpty)

    XCTAssertEqual(transfer(chip, write: [0x00], readLength: 0), [])
    // The unpaired byte never reaches the pins.
    XCTAssertEqual(chip.drivenLevel(line: 0), true)
    XCTAssertEqual(chip.findings, ["a sixteen-line write ended after an unpaired byte"])
  }

  func testSixteenReadsAnswerLowLaneFirstInWholeWidthGroups() {
    let chip = SimulatedPCF857x(variant: .sixteen)
    chip.driveBoard(line: 0, high: false)
    chip.driveBoard(line: 9, high: false)
    XCTAssertEqual(transfer(chip, write: [], readLength: 4), [0xfe, 0xfd, 0xfe, 0xfd])
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testWritePlusReadRepeatedStartWritesThenAnswers() {
    let chip = SimulatedPCF857x()
    XCTAssertEqual(transfer(chip, write: [0x00], readLength: 1), [0x00])
    XCTAssertEqual(chip.drivenLevel(line: 0), false)
    // A written-zero pin reads low even though every written-one pin is
    // weakly high.
    XCTAssertEqual(transfer(chip, write: [0x01], readLength: 1), [0x01])
    XCTAssertEqual(chip.drivenLevel(line: 0), true)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testReadClearsInterruptEvidence() {
    let chip = SimulatedPCF857x()
    chip.driveBoard(line: 1, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    XCTAssertEqual(transfer(chip, write: [], readLength: 1), [0xfd])
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testWriteClearsInterruptEvidence() {
    let chip = SimulatedPCF857x()
    chip.driveBoard(line: 1, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    XCTAssertEqual(transfer(chip, write: [0xff], readLength: 0), [])
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testTransactionWithNoDataIsAnOracleFinding() {
    let chip = SimulatedPCF857x()
    XCTAssertNil(transfer(chip, write: [], readLength: 0))
    XCTAssertEqual(chip.findings, ["a transaction with no data"])
  }

  func testContentionIsReportedOnceWhileItHolds() {
    let chip = SimulatedPCF857x()
    XCTAssertEqual(transfer(chip, write: [0x00], readLength: 0), [])
    chip.driveBoard(line: 0, high: true)
    _ = transfer(chip, write: [], readLength: 1)
    _ = transfer(chip, write: [], readLength: 1)
    XCTAssertEqual(chip.findings, ["line 0 driven high against the expander's low output"])
    // When the fight ends and starts again it is new evidence.
    chip.driveBoard(line: 0, high: true, driving: false)
    chip.driveBoard(line: 0, high: true)
    XCTAssertEqual(chip.findings.count, 2)
  }

  func testPowerLossRestoresTheAllHighLatchAndReference() throws {
    let chip = SimulatedPCF857x()
    XCTAssertEqual(transfer(chip, write: [0x00], readLength: 0), [])
    XCTAssertEqual(chip.drivenLevel(line: 0), false)
    chip.losePower()
    XCTAssertEqual(chip.drivenLevel(line: 0), true)
    chip.restorePower()
    // A low board input at power-on is interrupt evidence measured from
    // the all-high reset reference, even before any transfer reads it.
    chip.driveBoard(line: 2, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    var lines = try PCF857xLines(device: chip, interrupts: true)
    XCTAssertEqual(try lines.level(line: 2), false)
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testManifestCarriesEveryCompatible() {
    XCTAssertEqual(PCF857xDriver.manifestEntry.matchDictionaries.count, PCF857xDriver.compatibles.count)
    XCTAssertEqual(PCF857xDriver.manifestEntry.familiesOffered, [GPIOFamily.familyName])
  }
}
