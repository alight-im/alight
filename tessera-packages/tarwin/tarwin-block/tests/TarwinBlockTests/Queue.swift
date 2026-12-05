import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

final class BlockTestSlotSlab {
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  init(count: Int) {
    slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockSlot()) }
  }
  deinit {
    slots.deinitialize()
    slots.deallocate()
  }
}

@testable import TarwinBlock

final class QueueTests: XCTestCase {
  func cmd(_ op: BlockOp, _ lba: UInt64, _ blocks: UInt64, _ qos: IoQos, _ queue: UInt32)
    -> BlockCommand
  {
    return BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: queue)
  }

  func queueLimits(_ capacity: UInt64) -> BlockLimits {
    return BlockLimits(
      capacity: capacity, blockBytes: 512, maxVectors: 64, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, atomicUnit: 1)!
  }


  func testForegroundBypassesLowWithoutReorderingOverlaps() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 32, slots: slab.slots)!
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

  func testRequestIDsNotSlotReuseOrderConflictingWork() {
    let slab = BlockTestSlotSlab(count: 2)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 2, depth: 2, slots: slab.slots)!
    let filler = q.enqueue(cmd(.read, 100, 1, .interactive, 0))
    let older = q.enqueue(cmd(.write, 0, 4, .background, 0))
    XCTAssertEqual(q.dispatch(0), filler)
    XCTAssertTrue(q.complete(0, 1, filler))
    // The completed slot is physically first. Reusing it for this newer
    // interactive request must not let it pass the older conflicting write.
    let newer = q.enqueue(cmd(.read, 2, 1, .interactive, 0))
    XCTAssertNotEqual(newer, 0)
    XCTAssertEqual(q.dispatch(0), older)
    XCTAssertTrue(q.complete(0, 1, older))
    XCTAssertEqual(q.dispatch(0), newer)
  }

  func testAtMostOneIssuedLowerClassPrecedesInteractiveRead() {
    let slab = BlockTestSlotSlab(count: 8)
    var q = BlockQueue(limits: queueLimits(64), queueCount: 1, pendingLimit: 8, depth: 8, slots: slab.slots)!
    let active = q.enqueue(cmd(.read, 0, 1, .utility, 0))
    let queuedLow = q.enqueue(cmd(.read, 1, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), active)
    // Low-class requests are admitted conservatively: even if several were
    // queued before a foreground arrival, only one can already be in flight
    // on this hardware queue and therefore ahead of that arrival.
    XCTAssertEqual(q.dispatch(0), 0)
    // UserInitiated and UserInteractive are never themselves admission-limited
    // behind that low request; both bypass the queued low-class work.
    let initiated = q.enqueue(cmd(.read, 2, 1, .initiated, 0))
    let ui = q.enqueue(cmd(.read, 3, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), ui)
    XCTAssertEqual(q.dispatch(0), initiated)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, active))
    XCTAssertEqual(q.dispatch(0), queuedLow)
  }

  func testFlushSpansQueuesAndRestartRejectsStaleCompletion() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(64), queueCount: 2, pendingLimit: 64, depth: 4, slots: slab.slots)!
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
    let slab = BlockTestSlotSlab(count: 1)
    var q = BlockQueue(limits: queueLimits(0xffff_ffff_ffff_ffff), queueCount: 1, pendingLimit: 1, depth: 1, slots: slab.slots)!
    XCTAssertTrue(q.enqueue(cmd(.fua, 0xffff_ffff_ffff_fffe, 2, .interactive, 0)) == 0)
    XCTAssertTrue(q.enqueue(cmd(.flush, 0, 1, .interactive, 0)) == 0)
    XCTAssertTrue(q.enqueue(cmd(.write, 0, 1, .standard, 1)) == 0)
  }

  func testBackgroundThrottledAtFloorShareWhileForegroundActive() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 32, slots: slab.slots)!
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
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 32, slots: slab.slots)!
    // Background holds nothing of the window: below the floor it must be
    // admitted even while foreground work is issued on the device.
    q.bandwidthBackground = 0
    q.bandwidthForeground = 1000
    let fg = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    let bg = q.enqueue(cmd(.write, 100, 4, .background, 0))
    XCTAssertEqual(q.dispatch(0), bg)
  }

  func testBackgroundFloorReservesALaneUnderSaturatedForegroundDepth() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 2, slots: slab.slots)!
    q.bandwidthBackground = 0
    q.bandwidthForeground = 1000
    let first = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    let second = q.enqueue(cmd(.read, 10, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), first)
    XCTAssertEqual(q.dispatch(0), second)
    let bg = q.enqueue(cmd(.read, 100, 1, .background, 0))
    XCTAssertTrue(q.complete(0, 1, second))
    // Saturating foreground arrivals may use every lane except the final one
    // while Background is below its floor; otherwise they would starve it.
    let replacement = q.enqueue(cmd(.read, 20, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), bg)
    // The reserved lane is now occupied by Background, so the depth-two queue
    // is full until it completes; only then may the foreground replacement in.
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, bg))
    XCTAssertEqual(q.dispatch(0), replacement)
  }

  func testBackgroundFloorTimeMultiplexesASingleDeepQueue() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 1, slots: slab.slots)!
    q.bandwidthBackground = 0
    q.bandwidthForeground = 1000
    let active = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), active)
    let fg = q.enqueue(cmd(.read, 10, 1, .interactive, 0))
    let bg = q.enqueue(cmd(.read, 100, 1, .background, 0))
    let realtime = q.enqueue(cmd(.read, 200, 1, .deadline, 0))
    XCTAssertTrue(q.complete(0, 1, active))
    // The rescue is not a realtime inversion: Deadline keeps priority even on
    // the single-deep queue. Once it completes, guaranteeing the floor does
    // require occasional inversion of the ordinary foreground preference.
    XCTAssertEqual(q.dispatch(0), realtime)
    XCTAssertTrue(q.complete(0, 1, realtime))
    XCTAssertEqual(q.dispatch(0), bg)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, bg))
    XCTAssertEqual(q.dispatch(0), fg)
  }

  func testTheFloorNeverCostsAForegroundRequestASecondLowerClassWait() {
    // Lower-class requests that leave the device between a UserInteractive
    // read's arrival and its issue, at most, over single-deep and deeper
    // queues where Background is below its floor and foreground reads keep
    // arriving behind lower-class work already in flight.
    for depth: UInt32 in [1, 2, 3] {
      let slab = BlockTestSlotSlab(count: 64)
      var q = BlockQueue(
        limits: queueLimits(1 << 20), queueCount: 1, pendingLimit: 64, depth: depth,
        slots: slab.slots)!
      var flight: [(id: UInt64, low: Bool)] = []
      var arrivedAt: [UInt64: Int] = [:]
      var lowDone = 0, worst = 0, backgroundIssued = 0
      var next: UInt64 = 0
      func add(_ qos: IoQos) -> UInt64 {
        next += 8
        return q.enqueue(cmd(.read, next, 1, qos, 0))
      }
      for round in 0..<400 {
        // Two reads arrive, with Background and Utility work beside them.
        // A full pending table refuses the arrival, which then never waits.
        for _ in 0..<2 {
          let id = add(.interactive)
          if id != 0 { arrivedAt[id] = lowDone }
        }
        if round % 2 == 0 { _ = add(.background) }
        if round % 5 == 0 { _ = add(.utility) }
        while true {
          let id = q.dispatch(0)
          if id == 0 { break }
          if let before = arrivedAt.removeValue(forKey: id) {
            worst = max(worst, lowDone - before)
            flight.append((id, false))
          } else {
            backgroundIssued += 1
            flight.append((id, true))
          }
        }
        // The oldest in flight completes.
        if !flight.isEmpty {
          let done = flight.removeFirst()
          XCTAssertTrue(q.complete(0, 1, done.id))
          if done.low { lowDone += 1 }
        }
      }
      XCTAssertLessThanOrEqual(worst, 1, "depth \(depth)")
      XCTAssertGreaterThan(backgroundIssued, 0, "depth \(depth): lower classes made progress")
    }
  }

  /// Foreground blocks a waiting Background write sits behind, on one queue
  /// where one-block UserInteractive reads keep arriving, after `prepare`
  /// has given the queue its history.
  private func foregroundBlocksBeforeBackground(
    limit: Int, prepare: (inout BlockQueue) -> Void
  ) -> Int {
    let slab = BlockTestSlotSlab(count: 8)
    var q = BlockQueue(
      limits: queueLimits(UInt64(1) << 40), queueCount: 1, pendingLimit: 8, depth: 4,
      slots: slab.slots)!
    prepare(&q)
    let waiting = q.enqueue(cmd(.write, 4096, 256, .background, 0))
    var inFlight: [UInt64] = []
    var completed = 0
    while completed < limit {
      XCTAssertNotEqual(q.enqueue(cmd(.read, UInt64(completed % 1024), 1, .interactive, 0)), 0)
      while true {
        let issued = q.dispatch(0)
        if issued == 0 { break }
        if issued == waiting { return completed }
        inFlight.append(issued)
      }
      XCTAssertTrue(q.complete(0, 1, inFlight.removeFirst()))
      completed += 1
    }
    return limit
  }

  func testCompletionsUnderContentionFeedTheShare() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 32, slots: slab.slots)!
    // A Background block completes beside foreground work, then foreground
    // blocks complete while Background work waits. At seven Background
    // holds exactly one eighth and is still held; the eighth lets it go.
    var read = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    let first = q.enqueue(cmd(.write, 100, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), read)
    XCTAssertEqual(q.dispatch(0), first)
    XCTAssertTrue(q.complete(0, 1, first))
    let waiting = q.enqueue(cmd(.write, 200, 1, .background, 0))
    for i in 1...8 {
      XCTAssertEqual(q.dispatch(0), 0, "read \(i)")
      let following = q.enqueue(cmd(.read, UInt64(i * 2), 1, .interactive, 0))
      XCTAssertTrue(q.complete(0, 1, read))
      read = following
      XCTAssertEqual(q.dispatch(0), read)
    }
    XCTAssertEqual(q.dispatch(0), waiting)
  }

  /// One read and one Background write complete side by side, which puts
  /// Background over its share.
  private func contendedRound(_ q: inout BlockQueue) {
    let read = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    let write = q.enqueue(cmd(.write, 8192, 256, .background, 0))
    XCTAssertEqual(q.dispatch(0), read)
    XCTAssertEqual(q.dispatch(0), write)
    XCTAssertTrue(q.complete(0, 1, write))
    XCTAssertTrue(q.complete(0, 1, read))
  }

  func testBackgroundAloneIsNotHeldAgainstItWhenForegroundReturns() {
    // What Background wrote with the device to itself took nothing from
    // foreground work: the wait of the next Background write behind a
    // foreground stream is the same after a little and after a lot of it.
    func after(_ writes: Int) -> Int {
      foregroundBlocksBeforeBackground(limit: 100_000) { q in
        for i in 0..<writes {
          let id = q.enqueue(cmd(.write, UInt64(i) * 256, 256, .background, 0))
          XCTAssertEqual(q.dispatch(0), id)
          XCTAssertTrue(q.complete(0, 1, id))
        }
        contendedRound(&q)
      }
    }
    let little = after(1)
    let much = after(4096)
    XCTAssertEqual(little, much)
    XCTAssertGreaterThan(little, 0)
    XCTAssertLessThan(much, 100_000)
  }

  func testForegroundAloneGivesBackgroundNoCredit() {
    // Foreground work that ran with no Background work waiting is not a
    // debt to Background: afterwards Background still holds its share and
    // not more, however long the foreground history is.
    func after(_ reads: Int) -> Int {
      foregroundBlocksBeforeBackground(limit: 100_000) { q in
        for i in 0..<reads {
          let id = q.enqueue(cmd(.read, UInt64(i % 512), 1, .interactive, 0))
          XCTAssertEqual(q.dispatch(0), id)
          XCTAssertTrue(q.complete(0, 1, id))
        }
        contendedRound(&q)
      }
    }
    let little = after(8)
    let much = after(50_000)
    XCTAssertEqual(little, much)
    XCTAssertGreaterThan(little, 0)
  }

  func testAnOvershootIsForgottenInBoundedForegroundWork() {
    // One Background operation far larger than the window completes beside
    // foreground work. How long Background is then held does not follow
    // the operation's size: the window forgets.
    func after(_ blocks: UInt64) -> Int {
      foregroundBlocksBeforeBackground(limit: 1_000_000) { q in
        let read = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
        let large = q.enqueue(cmd(.discard, UInt64(1) << 36, blocks, .background, 0))
        XCTAssertEqual(q.dispatch(0), read)
        XCTAssertEqual(q.dispatch(0), large)
        XCTAssertTrue(q.complete(0, 1, large))
        XCTAssertTrue(q.complete(0, 1, read))
      }
    }
    let window = BlockQueue.shareWindow(blockBytes: 512)
    let large = after(window * 4)
    let larger = after(window * 4096)
    XCTAssertEqual(large, larger)
    XCTAssertLessThan(larger, 1_000_000)
  }

  func testTheWindowDecaysWithoutLosingTheShare() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 32, slots: slab.slots)!
    // Just under the window with Background far below its share.
    q.bandwidthForeground = q.shareWindow - 16
    q.bandwidthBackground = 8
    let pending = q.enqueue(cmd(.write, 300, 1, .utility, 0))
    let fg = q.enqueue(cmd(.read, 0, 8, .interactive, 0))
    let bg = q.enqueue(cmd(.write, 100, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    XCTAssertTrue(q.complete(0, 1, fg))
    // The counted blocks reached the window: both sides shrank and their
    // order did not change.
    XCTAssertLessThan(q.bandwidthForeground + q.bandwidthBackground, q.shareWindow)
    XCTAssertGreaterThan(q.bandwidthForeground, q.bandwidthBackground * 7)
    XCTAssertGreaterThan(q.bandwidthBackground, 0)
    // Still far below the floor, so Background is admitted beside
    // foreground work, after the foreground request itself.
    let fg2 = q.enqueue(cmd(.read, 20, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), fg2)
    XCTAssertEqual(q.dispatch(0), pending)
    XCTAssertTrue(q.complete(0, 1, pending))
    XCTAssertEqual(q.dispatch(0), bg)
  }

  func testSchedulerRejectsUnsupportedOperationsBeforeAllocation() {
    let readOnlyLimits = BlockLimits(
      capacity: 64, blockBytes: 512, maxVectors: 4, flush: false, fua: false,
      discard: false, zero: false, readOnly: true)!
    let slab = BlockTestSlotSlab(count: 4)
    var q = BlockQueue(limits: readOnlyLimits, queueCount: 1, pendingLimit: 4, depth: 2, slots: slab.slots)!
    let read = q.enqueue(cmd(.read, 0, 1, .standard, 0))
    XCTAssertNotEqual(read, 0)
    XCTAssertEqual(q.count, 1)
    XCTAssertEqual(q.enqueue(cmd(.write, 1, 1, .standard, 0)), 0)
    XCTAssertEqual(q.enqueue(cmd(.flush, 0, 0, .standard, 0)), 0)
    XCTAssertEqual(q.enqueue(cmd(.discard, 1, 1, .standard, 0)), 0)
    XCTAssertEqual(q.count, 1)
  }

  func testHugeCompletionsCannotOverflowThrottleAccounting() {
    let slab = BlockTestSlotSlab(count: 4)
    var q = BlockQueue(
      limits: queueLimits(0xffff_ffff_ffff_ffff), queueCount: 1, pendingLimit: 4,
      depth: 4, slots: slab.slots)!
    let first = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    let huge = q.enqueue(cmd(.write, 16, 0xffff_ffff_ffff_0000, .background, 0))
    XCTAssertNotEqual(huge, 0)
    XCTAssertEqual(q.dispatch(0), first)
    XCTAssertEqual(q.dispatch(0), huge)
    XCTAssertTrue(q.complete(0, 1, huge))
    XCTAssertTrue(q.complete(0, 1, first))
    XCTAssertLessThan(q.bandwidthBackground, q.shareWindow)
    let foreground = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    _ = q.enqueue(cmd(.write, 8, 1, .background, 0))
    XCTAssertEqual(q.dispatch(0), foreground)
    // The window is all Background, so the next Background request yields
    // rather than multiplying a huge counter by eight.
    XCTAssertEqual(q.dispatch(0), 0)
  }

  func testUtilityIsNotBandwidthThrottled() {
    let slab = BlockTestSlotSlab(count: 64)
    var q = BlockQueue(limits: queueLimits(1024), queueCount: 1, pendingLimit: 64, depth: 32, slots: slab.slots)!
    // §20.2 throttles Background alone; Utility yields priority order but is
    // never bandwidth-capped.
    q.bandwidthBackground = 0
    q.bandwidthForeground = 1000
    let fg = q.enqueue(cmd(.read, 0, 1, .interactive, 0))
    XCTAssertEqual(q.dispatch(0), fg)
    let u = q.enqueue(cmd(.write, 100, 4, .utility, 0))
    XCTAssertEqual(q.dispatch(0), u)
  }

  func testZoneOperationsConflictByZoneNotDeviceWide() {
    let limits = BlockLimits(
      capacity: 16, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false, zoneBlocks: 4)!
    let slab = BlockTestSlotSlab(count: 4)
    var q = BlockQueue(limits: limits, queueCount: 1, pendingLimit: 4, depth: 3, slots: slab.slots)!
    func zone(_ lba: UInt64, _ action: ZoneAction) -> BlockCommand {
      BlockCommand(op: .zone, lba: lba, blocks: 4, qos: .interactive, queue: 0, zone: action)
    }
    let first = q.enqueue(zone(0, .open))
    let disjoint = q.enqueue(zone(4, .close))
    let overlappingWrite = q.enqueue(
      BlockCommand(op: .write, lba: 1, blocks: 1, qos: .interactive, queue: 0))
    XCTAssertEqual(q.dispatch(0), first)
    XCTAssertEqual(q.dispatch(0), disjoint)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, first))
    // Once the overlapping zone operation retires, the write need not wait
    // for the still-issued operation in the disjoint second zone.
    XCTAssertEqual(q.dispatch(0), overlappingWrite)
  }

  func testZonedSequentialWritesRemainInAcceptanceOrderAcrossQoS() {
    let limits = BlockLimits(
      capacity: 16, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false, zoneBlocks: 4)!
    let slab = BlockTestSlotSlab(count: 4)
    var q = BlockQueue(limits: limits, queueCount: 1, pendingLimit: 4, depth: 2, slots: slab.slots)!
    // The two writes touch disjoint blocks, but a zoned medium joins them
    // through the zone write pointer. QoS may choose between independent
    // operations; it may not turn the second sequential write into the first
    // one the device sees.
    let first = q.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    let second = q.enqueue(
      BlockCommand(op: .write, lba: 1, blocks: 1, qos: .deadline, queue: 0))
    XCTAssertEqual(q.dispatch(0), first)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, first))
    XCTAssertEqual(q.dispatch(0), second)
  }

  func testZonedSequentialWritesInDifferentZonesStayIndependent() {
    let limits = BlockLimits(
      capacity: 16, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false, zoneBlocks: 4)!
    let slab = BlockTestSlotSlab(count: 4)
    var q = BlockQueue(limits: limits, queueCount: 1, pendingLimit: 4, depth: 2, slots: slab.slots)!
    let firstZone = q.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    let secondZone = q.enqueue(
      BlockCommand(op: .write, lba: 4, blocks: 1, qos: .deadline, queue: 0))
    XCTAssertEqual(q.dispatch(0), secondZone)
    XCTAssertEqual(q.dispatch(0), firstZone)
  }

  func testOverlappingZoneOperationsRemainOrdered() {
    let limits = BlockLimits(
      capacity: 16, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false, zoneBlocks: 4)!
    let slab = BlockTestSlotSlab(count: 2)
    var q = BlockQueue(limits: limits, queueCount: 1, pendingLimit: 2, depth: 2, slots: slab.slots)!
    func zone(_ action: ZoneAction) -> BlockCommand {
      BlockCommand(op: .zone, lba: 0, blocks: 4, qos: .interactive, queue: 0, zone: action)
    }
    let first = q.enqueue(zone(.open))
    let second = q.enqueue(zone(.finish))
    XCTAssertEqual(q.dispatch(0), first)
    XCTAssertEqual(q.dispatch(0), 0)
    XCTAssertTrue(q.complete(0, 1, first))
    XCTAssertEqual(q.dispatch(0), second)
  }

  func testZoneActionIsSchedulerStateAndSurvivesRestartReplay() {
    let limits = BlockLimits(
      capacity: 16, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false, zoneBlocks: 4)!
    let slab = BlockTestSlotSlab(count: 4)
    var q = BlockQueue(limits: limits, queueCount: 1, pendingLimit: 4, depth: 2, slots: slab.slots)!
    XCTAssertEqual(
      q.enqueue(BlockCommand(op: .zone, lba: 0, blocks: 4, qos: .standard, queue: 0)), 0)
    XCTAssertEqual(
      q.enqueue(
        BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0, zone: .reset)), 0)

    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer { memory.deallocate() }
    let pair = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    var producer = pair.endpoint(completion: false, producer: true)!
    var consumer = pair.endpoint(completion: false, producer: false)!
    func takeRequest(epoch: UInt64) -> BlockRequest? {
      var record = RingRecord()
      switch consumer.pop(into: &record) {
      case .transferred: break
      default: return nil
      }
      return BlockRequest(record: record, epoch: epoch, queue: 0)
    }
    // A payload resolver only resolves DMA pins. Even when it incorrectly
    // supplies another action, the wire must carry the scheduler-owned action.
    func publishWrongAction(_ queue: inout BlockQueue) -> BlockPublish {
      queue.publish(queue: 0, payload: { _, _ in
        BlockPayload(list: 0, vectors: 0, zone: .reset)
      }, ring: &producer)
    }
    func transferred(_ result: BlockPublish) -> Bool {
      guard case .ring(.transferred) = result else { return false }
      return true
    }

    let open = q.enqueue(
      BlockCommand(op: .zone, lba: 0, blocks: 4, qos: .standard, queue: 0, zone: .open))
    XCTAssertNotEqual(open, 0)
    XCTAssertTrue(transferred(publishWrongAction(&q)))
    XCTAssertEqual(takeRequest(epoch: 1)?.payload.zone, .open)
    XCTAssertTrue(q.complete(0, 1, open))

    let close = q.enqueue(
      BlockCommand(op: .zone, lba: 4, blocks: 4, qos: .standard, queue: 0, zone: .close))
    XCTAssertNotEqual(close, 0)
    XCTAssertTrue(transferred(publishWrongAction(&q)))
    XCTAssertEqual(takeRequest(epoch: 1)?.payload.zone, .close)
    XCTAssertTrue(q.restart())
    XCTAssertTrue(transferred(publishWrongAction(&q)))
    let replayed = takeRequest(epoch: 2)
    XCTAssertEqual(replayed?.id, close)
    XCTAssertEqual(replayed?.payload.zone, .close)
  }
}
