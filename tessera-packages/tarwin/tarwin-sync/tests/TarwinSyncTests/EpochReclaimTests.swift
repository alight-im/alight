import Dispatch
import Synchronization
import TarwinObject
import TarwinSync
import TarwinSyncObjects
import XCTest

// A retired kernel object as its owner lays it out: the reclamation link
// first, then the header readers reach through a handle.
private struct Retirable: ~Copyable {
  var link = EpochRetired()
  let reclaimed = Atomic<Bool>(false)
}

private let headerOffset: Int = {
  let mask = MemoryLayout<ObjectHeader>.alignment - 1
  return (MemoryLayout<Retirable>.size + mask) & ~mask
}()

private func makeObject(_ ids: borrowing KoidSource) -> UnsafeMutablePointer<Retirable> {
  let raw = UnsafeMutableRawPointer.allocate(
    byteCount: headerOffset + MemoryLayout<ObjectHeader>.size,
    alignment: max(MemoryLayout<Retirable>.alignment, MemoryLayout<ObjectHeader>.alignment))
  let owner = raw.bindMemory(to: Retirable.self, capacity: 1)
  owner.initialize(to: Retirable())
  (raw + headerOffset).bindMemory(to: ObjectHeader.self, capacity: 1).initialize(
    to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.event, maximumRights: 7)!)
  return owner
}

private func header(_ owner: UnsafeMutablePointer<Retirable>) -> UnsafePointer<ObjectHeader> {
  UnsafePointer(
    (UnsafeMutableRawPointer(owner) + headerOffset).assumingMemoryBound(to: ObjectHeader.self))
}

private func destroy(_ owner: UnsafeMutablePointer<Retirable>) {
  UnsafeMutablePointer(mutating: header(owner)).deinitialize(count: 1)
  owner.deinitialize(count: 1)
  UnsafeMutableRawPointer(owner).deallocate()
}

private func container(_ node: UnsafeMutablePointer<EpochRetired>)
  -> UnsafeMutablePointer<Retirable>
{
  UnsafeMutableRawPointer(node).assumingMemoryBound(to: Retirable.self)
}

private func container(_ header: UnsafePointer<ObjectHeader>) -> UnsafeMutablePointer<Retirable> {
  (UnsafeMutableRawPointer(mutating: header) - headerOffset)
    .assumingMemoryBound(to: Retirable.self)
}

private final class Box: @unchecked Sendable {
  let slots = EpochSlots()
  let reclaimer: EpochReclaimer
  init() { reclaimer = EpochReclaimer(slots: slots.buffer)! }
}

private final class Shared: @unchecked Sendable {
  let slots = EpochSlots()
  let reclaimer: EpochReclaimer
  let view: HandleReadView
  let name = Atomic<UInt64>(0)
  let object = Atomic<UnsafeMutablePointer<Retirable>?>(nil)
  let pins = Atomic<UInt64>(0)
  let violations = Atomic<UInt64>(0)
  let stop = Atomic<Bool>(false)
  init(_ view: HandleReadView) {
    self.view = view
    reclaimer = EpochReclaimer(slots: slots.buffer)!
  }
}

final class EpochReclaimTests: XCTestCase {
  private func node() -> UnsafeMutablePointer<EpochRetired> {
    let p = UnsafeMutablePointer<EpochRetired>.allocate(capacity: 1)
    p.initialize(to: EpochRetired())
    return p
  }

  func testNothingIsHandedBackWhileAReaderThatCouldSeeItIsInside() {
    let shared = Box()
    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let left = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      shared.reclaimer.domain.withRead(slot: 5) {
        entered.signal()
        _ = leave.wait(timeout: .now() + 10)
      }
      left.signal()
    }
    XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
    let early = node()
    shared.reclaimer.retire(early)
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    XCTAssertEqual(shared.reclaimer.advance(limit: 8) { returned.append($0) }, 0)
    // Retired after the flip: belongs to the batch behind the blocked one.
    let late = node()
    shared.reclaimer.retire(late)
    XCTAssertEqual(shared.reclaimer.advance(limit: 8) { returned.append($0) }, 0)
    XCTAssertEqual(shared.reclaimer.outstandingCount, 2)
    leave.signal()
    XCTAssertEqual(left.wait(timeout: .now() + 10), .success)
    // A reader that entered after the first flip never delays the first
    // batch, even though it is still inside.
    shared.reclaimer.domain.withRead(slot: 5) {
      XCTAssertEqual(shared.reclaimer.advance(limit: 8) { returned.append($0) }, 1)
    }
    XCTAssertEqual(returned, [early])
    XCTAssertEqual(shared.reclaimer.advance(limit: 8) { returned.append($0) }, 1)
    XCTAssertEqual(returned, [early, late])
    XCTAssertEqual(shared.reclaimer.outstandingCount, 0)
    XCTAssertEqual(shared.reclaimer.advance(limit: 8) { returned.append($0) }, 0)
    for p in returned { p.deallocate() }
  }

  func testAdvanceHandsBackOldestFirstAndNeverMoreThanTheLimit() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    let nodes = (0..<10).map { _ in node() }
    for p in nodes { reclaimer.retire(p) }
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    XCTAssertEqual(reclaimer.advance(limit: 0) { returned.append($0) }, 0)
    var rounds = 0
    while reclaimer.outstandingCount != 0 && rounds < 16 {
      let before = returned.count
      let n = reclaimer.advance(limit: 3) { returned.append($0) }
      XCTAssertLessThanOrEqual(n, 3)
      XCTAssertEqual(returned.count - before, n)
      rounds += 1
    }
    XCTAssertEqual(returned, nodes)
    for p in nodes { p.deallocate() }
  }

  /// Batch retirement is one FIFO publication of many privately owned nodes.
  /// It must preserve staging order exactly and account every element once;
  /// the fast batch link preparation must not become a second chain semantic.
  func testRetireBatchPreservesFIFOOrderAndExactAccounting() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    let nodes = (0..<12).map { _ in node() }
    reclaimer.retire(nodes[0])
    Array(nodes.dropFirst()).withUnsafeBufferPointer { reclaimer.retireBatch($0) }
    XCTAssertEqual(reclaimer.outstandingCount, UInt64(nodes.count))
    let report = reclaimer.report()
    XCTAssertEqual(report.pendingCount, UInt64(nodes.count))
    XCTAssertEqual(report.graceCount, 0)
    XCTAssertEqual(report.readyCount, 0)

    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    var rounds = 0
    while reclaimer.outstandingCount != 0 && rounds < 24 {
      _ = reclaimer.advance(limit: 5) { returned.append($0) }
      rounds += 1
    }
    XCTAssertEqual(returned, nodes)
    XCTAssertEqual(reclaimer.outstandingCount, 0)
    for p in nodes { p.deallocate() }

    let empty = UnsafeBufferPointer<UnsafeMutablePointer<EpochRetired>>(
      start: nil, count: 0)
    reclaimer.retireBatch(empty)
    XCTAssertEqual(reclaimer.outstandingCount, 0)
  }

  /// Interrupt-safe batching links private nodes before masking, then uses
  /// one masked constant-time append for the whole batch rather than one
  /// interrupt edge per element.
  func testRetireBatchInterruptsMasksOneAppendExactly() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    let nodes = (0..<5).map { _ in node() }
    var events: [String] = []
    nodes.withUnsafeBufferPointer {
      reclaimer.retireBatchInterrupts(
        $0,
        mask: {
          events.append("mask")
          return 92
        },
        restore: { events.append("restore:\($0)") })
    }
    XCTAssertEqual(events, ["mask", "restore:92"])
    XCTAssertEqual(reclaimer.outstandingCount, UInt64(nodes.count))
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    for _ in 0..<12 where reclaimer.outstandingCount != 0 {
      _ = reclaimer.advance(limit: 2) { returned.append($0) }
    }
    XCTAssertEqual(returned, nodes)
    for p in nodes { p.deallocate() }
  }

  /// Interrupt-safe retirement composes the caller's architecture token with
  /// the same intrusive FIFO retirement rather than inventing a second queue.
  func testInterruptRetireMasksBeforeGateAndRestoresExactToken() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    let retired = node()
    var events: [String] = []
    reclaimer.retireInterrupts(
      retired,
      mask: {
        events.append("mask")
        return 91
      },
      restore: { events.append("restore:\($0)") })
    XCTAssertEqual(events, ["mask", "restore:91"])
    XCTAssertEqual(reclaimer.outstandingCount, 1)
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    for _ in 0..<4 {
      if reclaimer.outstandingCount == 0 { break }
      _ = reclaimer.advance(limit: 1) { returned.append($0) }
    }
    XCTAssertEqual(returned, [retired])
    XCTAssertEqual(reclaimer.outstandingCount, 0)
    retired.deallocate()
  }

  /// The interrupt form holds the mask only across the gate critical section.
  /// Reclaim callbacks own memory destruction and must run after the exact
  /// interrupt state is restored, even though the chain was cut while masked.
  func testInterruptAdvanceRestoresBeforeReclaimCallbacks() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    let retired = node()
    reclaimer.retire(retired)
    var events: [String] = []
    var drained = 0
    for _ in 0..<2 {
      drained += reclaimer.advanceInterrupts(
        limit: 1,
        mask: {
          events.append("mask")
          return 33
        },
        restore: { events.append("restore:\($0)") }
      ) { node in
        XCTAssertEqual(node, retired)
        events.append("reclaim")
      }
    }
    XCTAssertEqual(drained, 1)
    XCTAssertEqual(events, ["mask", "restore:33", "mask", "restore:33", "reclaim"])
    retired.deallocate()
  }

  /// Handles close and their objects are retired while readers keep resolving
  /// the same names (Tarwin §9.3.4). A reader that loaded an object inside its
  /// epoch must never find it handed back before it leaves, and a successful
  /// pin keeps the object out of reclamation until the pin is dropped.
  func testReadersNeverObserveReclaimedObjectsWhileHandlesChurn() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    var table = HandleTable(storage: storage, salt: 41)!
    let shared = Shared(table.reader)
    let ids = KoidSource()
    let group = DispatchGroup()
    let launched = DispatchSemaphore(value: 0)
    for slot in 0..<3 {
      DispatchQueue.global().async(group: group) {
        launched.signal()
        while !shared.stop.load(ordering: .acquiring) {
          shared.reclaimer.domain.withRead(slot: slot) {
            if let seen = shared.object.load(ordering: .acquiring),
              seen.pointee.reclaimed.load(ordering: .acquiring)
            {
              shared.violations.wrappingAdd(1, ordering: .relaxed)
            }
          }
          let name = shared.name.load(ordering: .acquiring)
          guard
            case .found(let grant) = shared.view.pin(
              name, kind: 0, need: 0, in: shared.reclaimer.domain, slot: slot)
          else { continue }
          // The pin outlives the epoch it was taken in.
          let owner = container(grant.header)
          if owner.pointee.reclaimed.load(ordering: .acquiring) {
            shared.violations.wrappingAdd(1, ordering: .relaxed)
          }
          shared.pins.wrappingAdd(1, ordering: .relaxed)
          grant.drop { shared.reclaimer.retire(&container($0).pointee.link) }
        }
      }
    }
    for _ in 0..<3 { launched.wait() }
    var freed: [UnsafeMutablePointer<Retirable>] = []
    let reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void = { node in
      let owner = container(node)
      owner.pointee.reclaimed.store(true, ordering: .releasing)
      freed.append(owner)
    }
    let rounds = 20_000
    for round in 0..<rounds {
      let owner = makeObject(ids)
      let header = header(owner)
      guard case .installed(let name) = table.install(header, rights: 4) else {
        XCTFail("install failed")
        break
      }
      // The table now holds the only long-lived reference.
      if case .stillLive = header.pointee.release() {} else { XCTFail("table reference missing") }
      shared.object.store(owner, ordering: .releasing)
      shared.name.store(name, ordering: .releasing)
      if round == 0 {
        let deadline = DispatchTime.now() + .seconds(10)
        while shared.pins.load(ordering: .relaxed) == 0 && DispatchTime.now() < deadline {}
      }
      shared.object.store(nil, ordering: .releasing)
      XCTAssertTrue(table.close(name) { shared.reclaimer.retire(&container($0).pointee.link) })
      shared.reclaimer.advance(limit: 64, reclaim: reclaim)
    }
    shared.stop.store(true, ordering: .releasing)
    group.wait()
    while shared.reclaimer.outstandingCount != 0 {
      shared.reclaimer.advance(limit: 1024, reclaim: reclaim)
    }
    XCTAssertEqual(shared.violations.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(shared.pins.load(ordering: .relaxed), 0)
    XCTAssertEqual(freed.count, rounds)
    for owner in freed { destroy(owner) }
    storage.deinitialize()
    storage.deallocate()
  }

  /// Backpressure reporting partitions the three reclamation chains exactly
  /// at each gate edge. Bounded handback can leave safe work in `ready` while
  /// newer work is already waiting in a later grace period; those are not one
  /// undifferentiated backlog.
  func testReportPartitionsPendingGraceReadyAndOutstandingExactly() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    XCTAssertEqual(
      reclaimer.report(),
      EpochReclaimReport(
        pendingCount: 0, graceCount: 0, readyCount: 0,
        outstandingCount: 0, graceTicket: 0))
    let first = node()
    let second = node()
    let third = node()
    reclaimer.retire(first)
    reclaimer.retire(second)
    XCTAssertEqual(
      reclaimer.report(),
      EpochReclaimReport(
        pendingCount: 2, graceCount: 0, readyCount: 0,
        outstandingCount: 2, graceTicket: 0))

    XCTAssertEqual(reclaimer.advance(limit: 0) { _ in XCTFail("nothing is ready") }, 0)
    let firstReport = reclaimer.report()
    XCTAssertEqual(firstReport.pendingCount, 0)
    XCTAssertEqual(firstReport.graceCount, 2)
    XCTAssertEqual(firstReport.readyCount, 0)
    XCTAssertEqual(firstReport.outstandingCount, 2)
    XCTAssertNotEqual(firstReport.graceTicket, 0)

    reclaimer.retire(third)
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    XCTAssertEqual(reclaimer.advance(limit: 1) { returned.append($0) }, 1)
    XCTAssertEqual(returned, [first])
    let secondReport = reclaimer.report()
    XCTAssertEqual(secondReport.pendingCount, 0)
    XCTAssertEqual(secondReport.graceCount, 1)
    XCTAssertEqual(secondReport.readyCount, 1)
    XCTAssertEqual(secondReport.outstandingCount, 2)
    XCTAssertNotEqual(secondReport.graceTicket, 0)
    XCTAssertNotEqual(secondReport.graceTicket, firstReport.graceTicket)

    XCTAssertEqual(reclaimer.advance(limit: 1) { returned.append($0) }, 1)
    XCTAssertEqual(returned, [first, second])
    XCTAssertEqual(
      reclaimer.report(),
      EpochReclaimReport(
        pendingCount: 0, graceCount: 0, readyCount: 1,
        outstandingCount: 1, graceTicket: 0))
    XCTAssertEqual(reclaimer.advance(limit: 1) { returned.append($0) }, 1)
    XCTAssertEqual(returned, [first, second, third])
    XCTAssertEqual(reclaimer.report().outstandingCount, 0)
    for p in returned { p.deallocate() }
  }

  /// The reclaimer's lag inspection composes its current ticket with the
  /// domain's exact participant scan. It names a lagging CPU slot while a
  /// reader holds the batch, then becomes an active empty scan when the
  /// reader leaves but completion has not yet been driven.
  func testInspectLagNamesHoldingSlotThenNoLaggers() {
    let shared = Box()
    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let left = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      shared.reclaimer.domain.withRead(slot: 5) {
        entered.signal()
        _ = leave.wait(timeout: .now() + 10)
      }
      left.signal()
    }
    XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(shared.reclaimer.inspectLag(), .noGrace)
    let retired = node()
    shared.reclaimer.retire(retired)
    XCTAssertEqual(shared.reclaimer.advance(limit: 0) { _ in XCTFail("nothing is ready") }, 0)
    let ticket = shared.reclaimer.report().graceTicket
    XCTAssertNotEqual(ticket, 0)
    var visited: [EpochReaderLag] = []
    XCTAssertEqual(
      shared.reclaimer.inspectLag { visited.append($0) },
      .active(ticket: ticket, laggingSlots: 1, readers: 1))
    XCTAssertEqual(visited, [EpochReaderLag(slot: 5, readers: 1)])

    leave.signal()
    XCTAssertEqual(left.wait(timeout: .now() + 10), .success)
    visited.removeAll()
    XCTAssertEqual(
      shared.reclaimer.inspectLag { visited.append($0) },
      .active(ticket: ticket, laggingSlots: 0, readers: 0))
    XCTAssertTrue(visited.isEmpty)
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    XCTAssertEqual(shared.reclaimer.advance(limit: 1) { returned.append($0) }, 1)
    XCTAssertEqual(returned, [retired])
    XCTAssertEqual(shared.reclaimer.inspectLag(), .noGrace)
    retired.deallocate()
  }

  /// The interrupt-safe report is the same constant-time snapshot and keeps
  /// the caller's architecture token paired with the gate critical section.
  func testInterruptReportRestoresExactToken() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    let retired = node()
    reclaimer.retire(retired)
    var events: [String] = []
    let report = reclaimer.reportInterrupts(
      mask: {
        events.append("mask")
        return 77
      },
      restore: { events.append("restore:\($0)") })
    XCTAssertEqual(events, ["mask", "restore:77"])
    XCTAssertEqual(report.pendingCount, 1)
    XCTAssertEqual(report.outstandingCount, 1)
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    for _ in 0..<4 {
      if reclaimer.outstandingCount == 0 { break }
      _ = reclaimer.advance(limit: 1) { returned.append($0) }
    }
    XCTAssertEqual(returned, [retired])
    retired.deallocate()
  }

  /// The relaxation hint is scoped to lost reclamation-gate retries. An
  /// uncontended retire, batch append, report and advance fast path never
  /// invokes it, while interrupt forms still pair the exact architecture token.
  func testReclaimGatePauseIsSilentOnUncontendedFastPaths() {
    let slots = EpochSlots()
    let reclaimer = EpochReclaimer(slots: slots.buffer)!
    var pauses = 0
    let pause = { pauses += 1 }
    let first = node()
    let batch = [node(), node()]
    reclaimer.retire(first, pause: pause)
    batch.withUnsafeBufferPointer { reclaimer.retireBatch($0, pause: pause) }
    XCTAssertEqual(reclaimer.report(pause: pause).pendingCount, 3)
    var returned: [UnsafeMutablePointer<EpochRetired>] = []
    for _ in 0..<8 where reclaimer.outstandingCount != 0 {
      _ = reclaimer.advance(pause: pause, limit: 3) { returned.append($0) }
    }
    XCTAssertEqual(returned, [first, batch[0], batch[1]])
    XCTAssertEqual(pauses, 0)

    var events: [String] = []
    let interruptNode = node()
    reclaimer.retireInterrupts(
      interruptNode,
      pause: pause,
      mask: {
        events.append("mask")
        return 93
      },
      restore: { events.append("restore:\($0)") })
    _ = reclaimer.reportInterrupts(
      pause: pause,
      mask: {
        events.append("mask")
        return 94
      },
      restore: { events.append("restore:\($0)") })
    var interruptReturned: [UnsafeMutablePointer<EpochRetired>] = []
    _ = reclaimer.advanceInterrupts(
      pause: pause,
      limit: 1,
      mask: {
        events.append("mask")
        return 95
      },
      restore: { events.append("restore:\($0)") }) {
      interruptReturned.append($0)
    }
    XCTAssertEqual(events, [
      "mask", "restore:93",
      "mask", "restore:94",
      "mask", "restore:95",
    ])
    for _ in 0..<8 where reclaimer.outstandingCount != 0 {
      _ = reclaimer.advance(limit: 1) { interruptReturned.append($0) }
    }
    XCTAssertEqual(interruptReturned, [interruptNode])
    XCTAssertEqual(pauses, 0)
    interruptNode.deallocate()
    first.deallocate()
    batch[0].deallocate()
    batch[1].deallocate()
  }

  /// Chain accounting remains constant-time when the backlog is large. This
  /// benchmark measures report acquisition over a million retired nodes;
  /// correctness of the exact counts is pinned behaviorally above.
  func testReportBenchmarkWithAMillionQueued() {
    let count = 1_000_000
    let nodes = UnsafeMutablePointer<EpochRetired>.allocate(capacity: count)
    nodes.initialize(repeating: EpochRetired(), count: count)
    defer { nodes.deallocate() }
    let slots = EpochSlots()
    var reclaimer = EpochReclaimer(slots: slots.buffer)!
    for i in 0..<count { reclaimer.retire(nodes + i) }
    var checksum: UInt64 = 0
    withUnsafeMutablePointer(to: &reclaimer) { reclaimerPointer in
      measure {
        for _ in 0..<100_000 {
          checksum &+= reclaimerPointer.pointee.report().outstandingCount
        }
      }
    }
    XCTAssertEqual(checksum % UInt64(count), 0)
    var handed = 0
    while reclaimer.outstandingCount != 0 {
      handed += reclaimer.advance(limit: 1024) { _ in }
    }
    XCTAssertEqual(handed, count)
  }

  /// Retirement and reclamation cost the same with a million nodes queued as
  /// with one: no step walks the backlog.
  func testRetireAndAdvanceBenchmarkWithAMillionQueued() {
    let count = 1_000_000
    let nodes = UnsafeMutablePointer<EpochRetired>.allocate(capacity: count)
    nodes.initialize(repeating: EpochRetired(), count: count)
    defer { nodes.deallocate() }
    // Every CPU the kernel supports has a slot: the grace-period scan is the
    // only step that grows with it, and it runs once per batch, not per node.
    let slots = EpochSlots(4096)
    var reclaimer = EpochReclaimer(slots: slots.buffer)!
    var handed = 0
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable reclaimer rather than the reclaimer itself.
    withUnsafeMutablePointer(to: &reclaimer) { reclaimerPointer in
      measure {
        for i in 0..<count { reclaimerPointer.pointee.retire(nodes + i) }
        while reclaimerPointer.pointee.outstandingCount != 0 {
          handed += reclaimerPointer.pointee.advance(limit: 256) { _ in }
        }
      }
    }
    XCTAssertEqual(handed % count, 0)
    XCTAssertGreaterThan(handed, 0)
  }
}
