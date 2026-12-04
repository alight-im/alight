import XCTest

@testable import TarwinSyncAdvanced

final class RequeueSemanticsTests: XCTestCase {
  private func classify(
    widths: [RequeueWaitWidth], wake: UInt32, move: UInt32, target64: Bool,
    objects: [Bool] = []
  ) -> [RequeueWaiterAction] {
    var cursor = RequeuePlanCursor(wakeLimit: wake, moveLimit: move, targetAccepts64: target64)
    return widths.enumerated().map { index, width in
      cursor.include(width: width, object: index < objects.count ? objects[index] : false)
    }
  }

  func testWakeSelectionPrecedesMoveSelectionInFifoOrder() {
    XCTAssertEqual(
      classify(widths: [.bits32, .bits64, .bits32, .bits64], wake: 2, move: 2, target64: true),
      [.wake, .wake, .move, .move])
  }

  func testSixtyFourBitWaiterInsideMoveSelectionRequiresAlignedTarget() {
    var cursor = RequeuePlanCursor(wakeLimit: 1, moveLimit: 2, targetAccepts64: false)
    XCTAssertEqual(cursor.include(width: .bits32), .wake)
    XCTAssertEqual(cursor.include(width: .bits64), .invalidMove)
    XCTAssertTrue(cursor.sawInvalidMove)
    XCTAssertFalse(cursor.valid())
  }

  func testSixtyFourBitWaiterConsumedByWakeDoesNotConstrainTarget() {
    var cursor = RequeuePlanCursor(wakeLimit: 1, moveLimit: 1, targetAccepts64: false)
    XCTAssertEqual(cursor.include(width: .bits64), .wake)
    XCTAssertEqual(cursor.include(width: .bits32), .move)
    XCTAssertTrue(cursor.valid())
  }

  func testWaiterBeyondMoveCountDoesNotConstrainTarget() {
    var cursor = RequeuePlanCursor(wakeLimit: 0, moveLimit: 0, targetAccepts64: false)
    XCTAssertEqual(cursor.include(width: .bits64), .skip)
    XCTAssertTrue(cursor.valid())
  }

  func testObjectWaiterNeverConsumesWakeOrMoveSelection() {
    var cursor = RequeuePlanCursor(wakeLimit: 1, moveLimit: 1, targetAccepts64: true)
    XCTAssertEqual(cursor.include(width: .bits32, object: true), .skip)
    XCTAssertEqual(cursor.wakeCount, 0)
    XCTAssertEqual(cursor.moveCount, 0)
    XCTAssertEqual(cursor.include(width: .bits32), .wake)
    XCTAssertEqual(cursor.include(width: .bits64), .move)
  }

  func testTargetCompatibilityRule() {
    XCTAssertTrue(RequeuePlanCursor.targetAccepts(width: .bits32, targetNaturallyAligned64: false))
    XCTAssertTrue(RequeuePlanCursor.targetAccepts(width: .bits32, targetNaturallyAligned64: true))
    XCTAssertFalse(RequeuePlanCursor.targetAccepts(width: .bits64, targetNaturallyAligned64: false))
    XCTAssertTrue(RequeuePlanCursor.targetAccepts(width: .bits64, targetNaturallyAligned64: true))
  }

  func testDonationOwnerIsSampledOnceForMoved32BitWaiters() {
    var samples = 0
    var owners = RequeueDonationCursor()
    XCTAssertEqual(owners.owner(for: .bits32) {
      samples += 1
      return UInt64(123)
    }, 123)
    XCTAssertEqual(owners.owner(for: .bits32) {
      samples += 1
      return UInt64(999)
    }, 123)
    XCTAssertEqual(samples, 1)
    XCTAssertTrue(owners.wasSampled())
  }

  func testDonationOwnerIsNeverSampledFor64BitWaiters() {
    var samples = 0
    var owners = RequeueDonationCursor()
    XCTAssertEqual(owners.owner(for: .bits64) {
      samples += 1
      return 77
    }, 0)
    XCTAssertEqual(samples, 0)
    XCTAssertFalse(owners.wasSampled())
  }
}
