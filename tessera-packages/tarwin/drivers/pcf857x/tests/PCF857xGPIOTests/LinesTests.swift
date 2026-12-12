import XCTest

@testable import PCF857xGPIO
import GPIOBus
import PCF857xSimulation
import TarwinDeviceKit

/// The lines against the chip model: the quasi-bidirectional output
/// stage, whole-latch writes, and the software interrupt machine the
/// chip's single change detector makes necessary.
final class LinesTests: XCTestCase {
  private func make() throws -> (PCF857xLines, SimulatedPCF857x) {
    let chip = SimulatedPCF857x()
    let lines = try PCF857xLines(device: chip, interrupts: true)
    return (lines, chip)
  }

  func testStartupSamplesOnceAndWritesNothing() throws {
    let chip = SimulatedPCF857x()
    var lines = try PCF857xLines(device: chip, interrupts: true)
    XCTAssertEqual(chip.transactions, 1)
    for line in 0..<8 {
      XCTAssertEqual(try lines.level(line: line), true)
      XCTAssertEqual(chip.drivenLevel(line: line), true)
    }
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testWrittenOneIsWeakInputTheBoardCanPullDown() throws {
    var (lines, chip) = try make()
    XCTAssertEqual(try lines.level(line: 2), true)
    chip.driveBoard(line: 2, high: false)
    XCTAssertEqual(try lines.level(line: 2), false)
    // The chip is still only weakly high; when the board lets go the pin
    // floats back high through its current source.
    chip.driveBoard(line: 2, high: false, driving: false)
    XCTAssertEqual(try lines.level(line: 2), true)
    XCTAssertTrue(chip.findings.isEmpty)
  }

  func testOutputLowIsStrongAndOutputHighIsWeak() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: false))
    XCTAssertEqual(chip.drivenLevel(line: 3), false)
    XCTAssertEqual(try lines.level(line: 3), false)
    // A board high cannot overcome the strong pull-down, and the oracle
    // names the fight.
    chip.driveBoard(line: 3, high: true)
    XCTAssertEqual(try lines.level(line: 3), false)
    XCTAssertEqual(chip.findings, ["line 3 driven high against the expander's low output"])

    try lines.drive(line: 3, high: true)
    XCTAssertEqual(chip.drivenLevel(line: 3), true)
    // Written one is only weakly high: the same board driver now decides
    // the pin without a fight.
    chip.driveBoard(line: 3, high: false)
    XCTAssertEqual(try lines.level(line: 3), false)
    chip.driveBoard(line: 3, high: false, driving: false)
    XCTAssertEqual(try lines.level(line: 3), true)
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
    XCTAssertThrowsError(try lines.configure(line: 8, .input))
    XCTAssertThrowsError(try lines.level(line: -1))
  }

  func testOutputWithInterruptRefused() throws {
    var (lines, _) = try make()
    _ = try lines.claim(line: 1, trigger: .bothEdges)
    XCTAssertThrowsError(try lines.configure(line: 1, .output(high: false)))
  }

  func testClaimOnOutputRefused() throws {
    var (lines, _) = try make()
    try lines.configure(line: 1, .output(high: false))
    XCTAssertThrowsError(try lines.claim(line: 1, trigger: .bothEdges))
  }

  // MARK: Interrupts

  func testRisingEdgeNotifies() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 2, high: false)
    _ = try lines.level(line: 2)
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    XCTAssertEqual(lines.takeNotifications(), [PCF857xNotification(line: 2, port: 7, key: 11)])
    // The line is now masked: the same level produces nothing more.
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
  }

  func testFallingEdgeDoesNotFireRisingClaim() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: false)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
  }

  func testBothEdges() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 4, high: false)
    _ = try lines.level(line: 4)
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
    chip.driveBoard(line: 5, high: false)
    _ = try lines.level(line: 5)
    let token = try lines.claim(line: 5, trigger: .levelHigh)
    try lines.bind(line: 5, token: token, port: 3, key: 4)
    chip.driveBoard(line: 5, high: true)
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

  func testEdgeWhileMaskedIsLatched() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 2, high: false)
    _ = try lines.level(line: 2)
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
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    try lines.complete(line: 2, token: token)
    XCTAssertEqual(lines.takeNotifications().count, 1)
  }

  func testReleaseStopsEverything() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .risingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    try lines.release(line: 2)
    chip.driveBoard(line: 2, high: false)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    XCTAssertThrowsError(try lines.complete(line: 2, token: token))
  }

  func testUnboundLineIsAStray() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 2, high: false)
    _ = try lines.level(line: 2)
    _ = try lines.claim(line: 2, trigger: .risingEdge)
    chip.driveBoard(line: 2, high: true)
    try lines.service()
    XCTAssertTrue(lines.takeNotifications().isEmpty)
    XCTAssertEqual(lines.counters.strays, 1)
  }

  func testUnclaimedInputLandsInUnclaimed() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 6, high: false)
    try lines.service()
    XCTAssertEqual(lines.counters.unclaimed, 1)
    XCTAssertEqual(lines.counters.strays, 0)
  }

  func testInterruptlessControllerRefusesClaims() throws {
    let chip = SimulatedPCF857x()
    var lines = try PCF857xLines(device: chip, interrupts: false)
    XCTAssertThrowsError(try lines.claim(line: 0, trigger: .bothEdges)) { error in
      guard let failure = error as? DriverError, case .unsupported = failure else {
        return XCTFail("\(error)")
      }
    }
  }

  // MARK: The write side of the interrupt machine

  func testServiceClearsInt() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    chip.driveBoard(line: 2, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    try lines.service()
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testPinReturningClearsIntWithoutService() throws {
    var (lines, chip) = try make()
    _ = try lines.claim(line: 2, trigger: .bothEdges)
    _ = try lines.level(line: 2)
    chip.driveBoard(line: 2, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    chip.driveBoard(line: 2, high: true)
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testPowerOnLowInputAssertsBeforeAnyRead() {
    let chip = SimulatedPCF857x()
    chip.driveBoard(line: 0, high: false)
    XCTAssertTrue(chip.interruptAsserted)
  }

  func testWritePreservesEvidenceItWouldOtherwiseClear() throws {
    var (lines, chip) = try make()
    let token = try lines.claim(line: 2, trigger: .fallingEdge)
    try lines.bind(line: 2, token: token, port: 7, key: 11)
    chip.driveBoard(line: 2, high: false)
    XCTAssertTrue(chip.interruptAsserted)
    // The write clears INT in hardware, but the driver's bracketing read
    // takes the falling edge first and owes exactly one notification.
    try lines.configure(line: 3, .output(high: false))
    XCTAssertEqual(lines.takeNotifications(), [PCF857xNotification(line: 2, port: 7, key: 11)])
    XCTAssertFalse(chip.interruptAsserted)
  }

  func testWriteLeavesSnapshotAtThePinsItProduced() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: false))
    XCTAssertEqual(try lines.level(line: 3), false)
    try lines.drive(line: 3, high: true)
    chip.driveBoard(line: 3, high: false)
    // The post-write sample already saw the weak-high pin before the
    // board pulled it down; this service diff is exactly that one edge.
    XCTAssertEqual(try lines.level(line: 3), false)
    XCTAssertFalse(chip.interruptAsserted)
  }

  // MARK: Power and removal

  func testRestoreAfterPowerLoss() throws {
    var (lines, chip) = try make()
    try lines.configure(line: 3, .output(high: false))
    chip.losePower()
    XCTAssertEqual(chip.drivenLevel(line: 3), true)
    chip.restorePower()
    let before = chip.transactions
    try lines.restore()
    // One bracketing read and one write-plus-read transfer.
    XCTAssertEqual(chip.transactions, before + 2)
    XCTAssertEqual(chip.drivenLevel(line: 3), false)
    XCTAssertEqual(try lines.level(line: 3), false)
  }

  func testLevelChangeDuringSleepNotifiesOnRestore() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 5, high: false)
    let token = try lines.claim(line: 5, trigger: .levelHigh)
    try lines.bind(line: 5, token: token, port: 9, key: 9)
    _ = try lines.level(line: 5)
    // The level arrives while the driver is away; resume's bracketing
    // sample must find it exactly as a live one.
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
    try lines.configure(line: 0, .output(high: false))
    chip.losePower()
    XCTAssertThrowsError(try lines.drive(line: 0, high: true))
  }

  // MARK: Cost

  func testOperationsCostConstantTransactions() throws {
    var (lines, chip) = try make()
    chip.driveBoard(line: 2, high: false)
    _ = try lines.level(line: 2)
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
