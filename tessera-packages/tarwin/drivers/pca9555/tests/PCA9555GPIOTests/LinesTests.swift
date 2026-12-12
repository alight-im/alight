import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// The lines against the chip model: directions, levels, and the whole
/// software interrupt machine the chip's single change latch makes
/// necessary.
final class LinesTests: XCTestCase {
  private func make() throws -> (PCA9555Lines, SimulatedPCA9555) {
    // The generic interrupt machine is independent of the input pull
    // evidence; the floating sixteen-line geometry gives every test a
    // board-controlled low start rather than the PCA9555's power-on high.
    let chip = SimulatedPCA9555(variant: .sixteenFloating)
    let lines = try PCA9555Lines(device: chip, interrupts: true, variant: .sixteenFloating)
    return (lines, chip)
  }

  func testStartsAsFirmwareLeftIt() throws {
    let chip = SimulatedPCA9555()
    var lines = try PCA9555Lines(device: chip, interrupts: true)
    // Power-on: everything an input, the PCA9555's fixed weak pull-ups
    // reading high where the board does not drive.
    for line in 0..<16 {
      XCTAssertEqual(try lines.level(line: line), true)
    }
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testOutputDrivesAfterWriteBeforeDirection() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: true))
    XCTAssertEqual(chip.drivenLevel(line: 3), true)
    // The pin never showed low: the model's board saw no transaction
    // order that configured the pin before the level was in place.
    XCTAssertTrue(chip.findings.isEmpty)
    try lines.drive(line: 3, high: false)
    XCTAssertEqual(chip.drivenLevel(line: 3), false)
    // An output reads what the chip drives.
    XCTAssertEqual(try lines.level(line: 3), false)
    try lines.drive(line: 3, high: true)
    XCTAssertEqual(try lines.level(line: 3), true)
  }

  func testInputReadsTheBoard() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 9, high: true)
    XCTAssertEqual(try lines.level(line: 9), true)
    chip.driveBoard(line: 9, high: false)
    XCTAssertEqual(try lines.level(line: 9), false)
  }

  func testDriveOnInputRefused() throws {
    var (lines, _) = try make()
    XCTAssertThrowsError(try lines.drive(line: 0, high: true)) { error in
      guard let failure = error as? DriverError, case .invalidRequest = failure else {
        return XCTFail("\(error)")
      }
    }
  }

  func testLineOutOfRange() throws {
    var (lines, _) = try make()
    XCTAssertThrowsError(try lines.configure(line: 16, .input))
    XCTAssertThrowsError(try lines.level(line: -1))
  }

  // MARK: Interrupts

  func testRisingEdgeNotifies() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    let owed = lines.takeNotifications()
    XCTAssertEqual(owed, [PCA9555Notification(line: 2, port: 7, key: 11)])
    // The line is now masked: the same level produces nothing more.
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
  }

  func testFallingEdgeDoesNotFireRisingClaim() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 2, high: true)
    _ = try lines.level(line: 2)  // the snapshot sees the high start
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: false)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
  }

  func testBothEdges() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 4, trigger: .bothEdges)
    try lines.bind(line: 4, token: token, port: 1, key: 2)
    chip.driveBoard(line: 4, high: true)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications().count, 1)
    try lines.complete(line: 4, token: token)
    _ = lines.takeNotifications()
    chip.driveBoard(line: 4, high: false)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications().count, 1)
  }

  func testLevelHighRefiresOnComplete() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 5, high: true)
    let token = try lines.claim(line: 5, trigger: .levelHigh)
    try lines.bind(line: 5, token: token, port: 3, key: 4)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications().count, 1)
    // Completing while the level holds notifies again at once, because
    // the chip has no latch that would bring it back by itself.
    try lines.complete(line: 5, token: token)
    XCTAssertEqual(lines.takeNotifications().count, 1)
    // Once it lets go, completion is quiet.
    chip.driveBoard(line: 5, high: false)
    try lines.complete(line: 5, token: token)
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
  }

  func testLevelLow() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 6, high: true)
    _ = try lines.level(line: 6)
    let token = try lines.claim(line: 6, trigger: .levelLow)
    try lines.bind(line: 6, token: token, port: 3, key: 4)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    chip.driveBoard(line: 6, high: false)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications().count, 1)
  }

  func testEdgeWhileMaskedIsLatched() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications().count, 1)
    // A second edge while the first is still uncompleted is not lost.
    chip.driveBoard(line: 2, high: false)
    try lines.service()
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)  // still masked
    try lines.complete(line: 2, token: token)
    XCTAssertEqual(lines.takeNotifications().count, 1)
  }

  func testReleaseStopsEverything() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    try lines.release(line: 2)
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    // The token dies with the claim.
    XCTAssertThrowsError(try lines.complete(line: 2, token: token))
  }

  func testUnboundLineIsAStray() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .risingEdge)
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    XCTAssertEqual(lines.counters.strays, 1)
  }

  func testUnclaimedInputLandsInUnclaimed() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 12, high: true)
    try lines.service()
    XCTAssertEqual(lines.counters.unclaimed, 1)
    XCTAssertEqual(lines.counters.strays, 0)
  }

  func testInterruptlessControllerRefusesClaims() throws {
    let chip = SimulatedPCA9555()
    var lines = try PCA9555Lines(device: chip, interrupts: false)
    XCTAssertThrowsError(try lines.claim(line: 0, trigger: .bothEdges)) { error in
      guard let failure = error as? DriverError, case .unsupported = failure else {
        return XCTFail("\(error)")
      }
    }
  }

  func testClaimOnOutputRefused() throws {
    var (lines, _) = try make()
    try lines.configure(line: 1, .output(high: false))
    XCTAssertThrowsError(try lines.claim(line: 1, trigger: .bothEdges))
  }

  func testOutputWithInterruptRefused() throws {
    var (lines, _) = try make()
    _ = try lines.claim(line: 1, trigger: .bothEdges)
    XCTAssertThrowsError(try lines.configure(line: 1, .output(high: false)))
  }

  // MARK: The interrupt machine and the chip's pin

  func testServiceClearsInt() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    chip.driveBoard(line: 2, high: true)
    XCTAssertTrue(chip.interruptAsserted)
    try lines.service()
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testPinReturningClearsIntWithoutService() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    _ = try lines.level(line: 2)
    chip.driveBoard(line: 2, high: true)
    XCTAssertTrue(chip.interruptAsserted)
    chip.driveBoard(line: 2, high: false)
    XCTAssertFalse(chip.interruptAsserted)
  }

  // MARK: Power and removal

  func testRestoreAfterPowerLoss() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: true))
    try lines.configure(line: 8, .input)
    chip.losePower()
    XCTAssertEqual(chip.drivenLevel(line: 3), nil)  // power-on is all inputs
    chip.restorePower()
    try lines.restore()
    XCTAssertEqual(chip.drivenLevel(line: 3), true)
  }

  func testLevelChangeDuringSleepNotifiesOnRestore() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 5, high: false)
    let token = try lines.claim(line: 5, trigger: .levelHigh)
    try lines.bind(line: 5, token: token, port: 9, key: 9)
    _ = try lines.level(line: 5)
    // The level arrives while the driver is away; resume's sample must
    // find it exactly as a live one.
    chip.driveBoard(line: 5, high: true)
    try lines.restore()
    XCTAssertEqual(lines.takeNotifications().count, 1)
  }

  func testRemovalFailsTransactions() throws {
    var (lines, chip) = try make()
    chip.remove()
    XCTAssertThrowsError(try lines.level(line: 0)) { error in
      guard let failure = error as? DriverError, case .deviceRemoved = failure else {
        return XCTFail("\(error)")
      }
    }
  }

  func testUnpoweredChipDoesNotAnswer() throws {
    var (lines, chip) = try make()
    chip.losePower()
    XCTAssertThrowsError(try lines.drive(line: 0, high: true))
  }

  // MARK: Contention evidence

  func testOutputDrivenFromBothSidesIsAFindingOncePerFight() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: true))
    chip.driveBoard(line: 3, high: false)
    XCTAssertEqual(chip.findings, ["line 3 driven from both sides"])
    // The continuing fight is one finding, not one for everything the
    // driver does while it holds.
    try lines.drive(line: 3, high: true)
    XCTAssertEqual(chip.findings.count, 1)
    // When the fight ends and starts again it is new evidence.
    chip.driveBoard(line: 3, high: false, driving: false)
    chip.driveBoard(line: 3, high: false)
    XCTAssertEqual(chip.findings.count, 2)
  }

  func testOutputLowFightingBoardHighIsAFindingWhenTheWriteArrives() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 3, high: true)
    XCTAssertTrue(chip.findings.isEmpty)  // the pin is still an input
    try lines.configure(line: 3, .output(high: false))
    XCTAssertEqual(chip.findings, ["line 3 driven from both sides"])
  }

  // MARK: Cost

  func testOperationsCostConstantTransactions() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .bothEdges)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    var cost: [UInt64] = []
    for round in 0..<100 {
      let before = chip.transactions
      chip.driveBoard(line: 2, high: round % 2 == 0)
      try lines.service()
      _ = lines.takeNotifications()
      try lines.complete(line: 2, token: token)
      _ = lines.takeNotifications()
      cost.append(chip.transactions - before)
    }
    // Whatever a round costs, the hundredth costs what the tenth did.
    XCTAssertEqual(cost.last, cost[10])
  }
}
