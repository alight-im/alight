import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

/// Kernel composition adapters are often move-only: they sit inside the
/// machine or lock hierarchy rather than being copyable values. Enforcement
/// must accept exactly those adapters, not only host-test structs.
private struct MoveOnlyThreading: BlockQosThreading, ~Copyable {
  var report: BlockQosThreadReport
  mutating func threadReport() -> BlockQosThreadReport? { report }
}

/// Command-level enforcement applies the class decision to exactly the
/// command being submitted. These tests pin that integration boundary: the
/// operation shape survives unchanged, the class is the only field replaced,
/// and the documented threadless fallback is impossible to invert.
final class CommandEnforcementTests: XCTestCase {
  private func command(_ qos: IoQos) -> BlockCommand {
    BlockCommand(op: .write, lba: 0x1_2340, blocks: 17, qos: qos, queue: 2)
  }

  private func assertSameShape(
    _ original: BlockCommand, _ stamped: BlockCommand,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(stamped.op, original.op, file: file, line: line)
    XCTAssertEqual(stamped.lba, original.lba, file: file, line: line)
    XCTAssertEqual(stamped.blocks, original.blocks, file: file, line: line)
    XCTAssertEqual(stamped.queue, original.queue, file: file, line: line)
    XCTAssertEqual(stamped.zone, original.zone, file: file, line: line)
  }

  func testKernelCommandKeepsItsVolumeClassWhereNoThreadExists() {
    for fallback in [IoQos.background, .utility, .standard, .initiated, .interactive, .deadline] {
      let original = command(fallback)
      var threading = ModelThreading(effective: nil, ceiling: BlockThreadClass.deadline)
      let issued = BlockQosCommands.issued(original, threading: &threading)
      XCTAssertEqual(issued.qos, fallback)
      assertSameShape(original, issued)
    }
  }

  func testKernelCommandCarriesTheRunningThreadRatherThanTheVolumeClass() {
    let original = command(.interactive)
    var threading = ModelThreading(
      effective: BlockThreadClass.background, ceiling: BlockThreadClass.deadline)
    let issued = BlockQosCommands.issued(original, threading: &threading)
    XCTAssertEqual(issued.qos, .background)
    assertSameShape(original, issued)
  }

  func testKernelCommandThreadIsCappedByTheJobCeiling() {
    let original = command(.background)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)
    let issued = BlockQosCommands.issued(original, threading: &threading)
    XCTAssertEqual(issued.qos, .utility)
    assertSameShape(original, issued)
  }

  func testClientCommandIsStampedAsAWhole() {
    let original = command(.background)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let stamped = BlockQosCommands.stamped(original, threading: &threading)
    XCTAssertEqual(stamped?.qos, .background)
    XCTAssertNotNil(stamped)
    assertSameShape(original, stamped!)
  }

  func testClientCommandWithNoPreferenceCarriesTheAuthenticatedClass() {
    // The command's input class may be only wire padding in a boundary that
    // has an explicit no-preference state. It must not lower work the
    // client never asked to lower.
    let original = command(.background)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let stamped = BlockQosCommands.stamped(original, requested: nil, threading: &threading)
    XCTAssertEqual(stamped?.qos, .interactive)
    XCTAssertNotNil(stamped)
    assertSameShape(original, stamped!)
  }

  func testClientCommandCannotBeRaisedThroughTheWireClass() {
    let original = command(.deadline)
    var threading = ModelThreading(
      effective: BlockThreadClass.utility, ceiling: BlockThreadClass.initiated)
    let stamped = BlockQosCommands.stamped(original, threading: &threading)
    XCTAssertEqual(stamped?.qos, .utility)
  }

  func testThreadlessClientBoundaryProducesNoCommand() {
    let original = command(.interactive)
    var threading = ModelThreading(effective: nil, ceiling: BlockThreadClass.deadline)
    XCTAssertNil(BlockQosCommands.stamped(original, threading: &threading))
  }

  func testMoveOnlyCompositionAdapterStampsCommands() {
    let original = command(.deadline)
    var threading = MoveOnlyThreading(
      report: BlockQosThreadReport(
        effectiveClass: BlockThreadClass.utility, ioCeiling: BlockThreadClass.deadline))
    let stamped = BlockQosCommands.stamped(original, threading: &threading)
    XCTAssertEqual(stamped?.qos, .utility)
  }

  func testZoneActionIsPartOfTheShapeNotTheClassDecision() {
    let original = BlockCommand(
      op: .zone, lba: 44, blocks: 1, qos: .interactive, queue: 1, zone: .reset)
    var threading = ModelThreading(
      effective: BlockThreadClass.utility, ceiling: BlockThreadClass.deadline)
    let stamped = BlockQosCommands.stamped(original, threading: &threading)
    XCTAssertEqual(stamped?.zone, .reset)
    XCTAssertEqual(stamped?.qos, .utility)
  }
}

/// The class partitions are behavioral boundaries, not wording: foreground
/// is exactly what bypasses, low is exactly what foreground bypasses and the
/// bandwidth share belongs to Background alone.
final class ClassPartitionTests: XCTestCase {
  func testEveryClassHasTheSection20Partition() {
    let cases: [(IoQos, foreground: Bool, low: Bool, bandwidthShared: Bool)] = [
      (.background, false, true, true),
      (.utility, false, true, false),
      (.standard, false, false, false),
      (.initiated, true, false, false),
      (.interactive, true, false, false),
      (.deadline, true, false, false),
    ]
    for entry in cases {
      let qos = entry.0
      XCTAssertEqual(blockClassIsForeground(qos), entry.foreground, "\(qos)")
      XCTAssertEqual(blockClassIsLow(qos), entry.low, "\(qos)")
      XCTAssertEqual(blockClassIsBandwidthShared(qos), entry.bandwidthShared, "\(qos)")
      XCTAssertEqual(blockClassIsForeground(qos), !blockClassIsLow(qos) && qos != .standard)
    }
  }

  func testUrgencyOrderIsTotalAcrossAllClasses() {
    let all: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    for a in all {
      for b in all {
        let lower = blockClassLower(a, b)
        XCTAssertTrue(lower == a || lower == b)
        XCTAssertLessThanOrEqual(blockClassRank(lower), blockClassRank(a))
        XCTAssertLessThanOrEqual(blockClassRank(lower), blockClassRank(b))
        if a == b {
          XCTAssertEqual(blockClassRank(a), blockClassRank(b))
        } else {
          XCTAssertNotEqual(blockClassRank(a), blockClassRank(b))
        }
      }
    }
  }
}
