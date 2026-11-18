import XCTest

@testable import TarwinBlock

final class QueueTests: XCTestCase {
  func cmd(_ op: BlockOp, _ lba: UInt64, _ blocks: UInt64, _ qos: IoQos, _ queue: UInt32)
    -> BlockCommand
  {
    return BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: queue)
  }

  func testForegroundBypassesLowWithoutReorderingOverlaps() {
    var q = BlockQueue(capacity: 1024, queueCount: 1, pendingLimit: 64, depth: 32)
    let a = q.enqueue(cmd(.write, 0, 4, .background, 0))
    let b = q.enqueue(cmd(.write, 4, 4, .utility, 0))
    XCTAssertTrue(q.dispatch(0) == b)
    XCTAssertTrue(q.dispatch(0) == 0)
    let c = q.enqueue(cmd(.read, 3, 1, .interactive, 0))
    let d = q.enqueue(cmd(.read, 8, 1, .interactive, 0))
    XCTAssertTrue(q.dispatch(0) == d)
    XCTAssertTrue(q.complete(0, 1, b))
    XCTAssertTrue(q.dispatch(0) == a)
    XCTAssertTrue(q.complete(0, 1, a))
    XCTAssertTrue(q.dispatch(0) == c)
  }

  func testAtMostOneIssuedLowerClassPrecedesInteractiveRead() {
    var q = BlockQueue(capacity: 64, queueCount: 1, pendingLimit: 8, depth: 8)
    let active = q.enqueue(cmd(.read, 0, 1, .standard, 0))
    XCTAssertEqual(q.dispatch(0), active)
    _ = q.enqueue(cmd(.read, 1, 1, .initiated, 0))
    XCTAssertEqual(q.dispatch(0), 0)
    let ui = q.enqueue(cmd(.read, 2, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), ui)
  }

  func testFlushSpansQueuesAndRestartRejectsStaleCompletion() {
    var q = BlockQueue(capacity: 64, queueCount: 2, pendingLimit: 64, depth: 4)
    let a = q.enqueue(cmd(.write, 0, 1, .utility, 1))
    let f = q.enqueue(cmd(.flush, 0, 0, .standard, 0))
    let b = q.enqueue(cmd(.write, 2, 1, .initiated, 1))
    XCTAssertTrue(q.dispatch(0) == 0 && q.dispatch(1) == a)
    XCTAssertTrue(q.restart())
    XCTAssertTrue(!q.complete(1, 1, a))
    XCTAssertTrue(q.dispatch(1) == a && q.complete(1, 2, a))
    XCTAssertTrue(q.dispatch(1) == 0 && q.dispatch(0) == f)
    XCTAssertTrue(q.complete(0, 2, f))
    XCTAssertTrue(q.dispatch(1) == b)
    var last: UInt64 = 0
    q.removeDevice({ id in last = id })
    XCTAssertTrue(last == b && !q.complete(1, 2, b))
    XCTAssertTrue(q.enqueue(cmd(.read, 0, 1, .standard, 0)) == 0)
  }

  func testRefusesOverflowAndMalformedFlush() {
    var q = BlockQueue(capacity: 0xffff_ffff_ffff_ffff, queueCount: 1, pendingLimit: 1, depth: 1)
    XCTAssertTrue(q.enqueue(cmd(.fua, 0xffff_ffff_ffff_fffe, 2, .interactive, 0)) == 0)
    XCTAssertTrue(q.enqueue(cmd(.flush, 0, 1, .interactive, 0)) == 0)
    XCTAssertTrue(q.enqueue(cmd(.write, 0, 1, .standard, 1)) == 0)
  }

  func testBackgroundThrottledAtFloorShareWhileForegroundActive() {
    var q = BlockQueue(capacity: 1024, queueCount: 1, pendingLimit: 64, depth: 32)
    // Seed a window exactly at the floor: background holds one eighth of
    // completed blocks, so it must yield while foreground work exists.
    q.bandwidthBackground = 1
    q.bandwidthForeground = 7
    let fg = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    let bg = q.enqueue(cmd(.write, 100, 4, .background, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, fg))
    // Foreground drained from the device: the share rises and background runs.
    XCTAssertEqual(q.dispatch(0), bg)
  }

  func testBackgroundFloorGuaranteesProgressUnderForegroundLoad() {
    var q = BlockQueue(capacity: 1024, queueCount: 1, pendingLimit: 64, depth: 32)
    // Background holds nothing of the window: below the floor it must be
    // admitted even while foreground work is issued on the device.
    q.bandwidthBackground = 0
    q.bandwidthForeground = 1000
    let fg = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    let bg = q.enqueue(cmd(.write, 100, 4, .background, 0))
    XCTAssertEqual(q.dispatch(0), bg)
  }

  func testCompletionsFeedTheThrottleWindow() {
    var q = BlockQueue(capacity: 1024, queueCount: 1, pendingLimit: 64, depth: 32)
    // Drive real completions: seven interactive blocks then one background
    // block put background exactly at the floor of one eighth.
    for i in 0..<7 {
      let id = q.enqueue(cmd(.read, UInt64(i * 2), 1, .interactive, 0))
      XCTAssertEqual(q.dispatch(0), id)
      XCTAssertTrue(q.complete(0, 1, id))
    }
    let bg = q.enqueue(cmd(.write, 100, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), bg)
    XCTAssertTrue(q.complete(0, 1, bg))
    XCTAssertEqual(q.bandwidthBackground, 1)
    XCTAssertEqual(q.bandwidthForeground, 7)
    // One more background request is now throttled once foreground appears.
    let fg = q.enqueue(cmd(.read, 40, 1, .interactive, 0))
    let bg2 = q.enqueue(cmd(.write, 200, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, fg))
    XCTAssertEqual(q.dispatch(0), bg2)
  }

  func testThrottleWindowDecaysWithoutLosingTheShare() {
    var q = BlockQueue(capacity: 1024, queueCount: 1, pendingLimit: 64, depth: 32)
    q.bandwidthForeground = (1 << 32) - 8
    q.bandwidthBackground = 8
    let fg = q.enqueue(cmd(.read, 0, 8, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    XCTAssertTrue(q.complete(0, 1, fg))
    // Total crossed 2^32: both sides halved, foreground still dominates.
    XCTAssertEqual(q.bandwidthForeground, 1 << 31)
    XCTAssertEqual(q.bandwidthBackground, 4)
    // The halved background share (4 of 2^31+4) is far below the floor, so
    // background is admitted even with foreground issued on the device —
    // after the higher-priority foreground request itself.
    let fg2 = q.enqueue(cmd(.read, 20, 1, .interactive, 0))
    let bg = q.enqueue(cmd(.write, 100, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), fg2)
    XCTAssertEqual(q.dispatch(0), bg)
  }

  func testUtilityIsNotBandwidthThrottled() {
    var q = BlockQueue(capacity: 1024, queueCount: 1, pendingLimit: 64, depth: 32)
    // §20.2 throttles Background alone; Utility yields priority order but is
    // never bandwidth-capped.
    q.bandwidthBackground = 0
    q.bandwidthForeground = 1000
    let fg = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    let u = q.enqueue(cmd(.write, 100, 4, .utility, 0))
    XCTAssertEqual(q.dispatch(0), u)
  }
}
