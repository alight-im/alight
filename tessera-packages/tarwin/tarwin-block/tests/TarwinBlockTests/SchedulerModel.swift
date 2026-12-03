import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlock

/// The §20.2 ordering rule written the obvious way: every decision rereads
/// every scheduled operation. The scheduler must issue exactly what this
/// model issues, whatever index it keeps to avoid the rereading.
private struct SchedulerModel {
  struct Entry {
    var command: BlockCommand
    var id: UInt64
    var issued = false
    var replay = false
  }

  var entries: [Entry] = []
  let depth: UInt32
  var zoneBlocks: UInt64
  /// Per queue: the newest accepted id when a Utility or Background
  /// operation last left the device there.
  var lowMark: [UInt32: UInt64] = [:]

  init(depth: UInt32, zoneBlocks: UInt64 = 0) {
    self.depth = depth
    self.zoneBlocks = zoneBlocks
  }

  /// An issued operation leaves the device (completed or withdrawn).
  mutating func left(_ entry: Entry, newest: UInt64) {
    if entry.issued,
      entry.command.qos == .utility || entry.command.qos == .background
    {
      lowMark[entry.command.queue] = newest
    }
  }

  func next(_ queue: UInt32, foregroundBlocks: UInt64, backgroundBlocks: UInt64) -> UInt64 {
    let foreground = entries.contains { priority($0.command.qos) >= priority(.initiated) }
    let measured = foregroundBlocks != 0 || backgroundBlocks != 0
    let threshold = foregroundBlocks / 7 + (foregroundBlocks % 7 == 0 ? 0 : 1)
    let throttled = foreground && measured && backgroundBlocks >= threshold
    let belowFloor = foreground && measured && backgroundBlocks < threshold
    let mine = entries.filter { $0.command.queue == queue }
    let active = mine.filter(\.issued)
    if active.count >= Int(depth) { return 0 }
    let lowInFlight = active.contains {
      $0.command.qos == .utility || $0.command.qos == .background
    }
    let pendingBackground = mine.contains { !$0.issued && $0.command.qos == .background }
    func blocked(_ entry: Entry) -> Bool {
      entries.contains { earlier in
        earlier.id < entry.id
          && (conflicts(earlier.command, entry.command, zoneBlocks: zoneBlocks)
            || (entry.replay && earlier.replay && !earlier.issued))
      }
    }
    // No foreground operation waits behind a second lower-class one: the
    // floor stands back while the oldest ready operation of a foreground
    // class was accepted before the last lower-class one left this queue.
    let mark = lowMark[queue] ?? 0
    var hadItsWait = false
    for qos in [IoQos.deadline, .interactive, .initiated] {
      // Replays leave in their own order, outside QoS admission.
      let ready = mine.filter {
        !$0.issued && !$0.replay && $0.command.qos == qos && !blocked($0)
      }
      if let oldest = ready.min(by: { $0.id < $1.id }), oldest.id <= mark {
        hadItsWait = true
      }
    }
    let deficit = pendingBackground && !lowInFlight && belowFloor && !hadItsWait
    var best: UInt64 = 0
    var rank = -1
    for entry in mine where !entry.issued {
      let qos = entry.command.qos
      if !entry.replay {
        if (qos == .utility || qos == .background) && lowInFlight { continue }
        let awaited = entries.contains {
          $0.id > entry.id && conflicts(entry.command, $0.command, zoneBlocks: zoneBlocks)
        }
        if qos == .background && throttled && !awaited { continue }
        if deficit && depth > 1 && qos != .background && active.count + 1 >= Int(depth) {
          continue
        }
      }
      if blocked(entry) { continue }
      var score = entry.replay ? 11 : priority(qos) * 2
      if deficit && depth == 1 && qos == .background && !entry.replay { score = 9 }
      if score > rank || (score == rank && entry.id < best) {
        best = entry.id
        rank = score
      }
    }
    return best
  }
}

final class SchedulerModelTests: XCTestCase {
  private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
  }

  private func run(
    seed: UInt64, depth: UInt32, queues: UInt32, slots: Int, steps: Int, mostlyBackground: Bool,
    zoned: Bool = false
  ) {
    let slab = BlockTestSlotSlab(count: slots)
    let zoneBlocks: UInt64 = zoned ? 10 : 0
    let limits = BlockLimits(
      capacity: 96, blockBytes: 512, maxVectors: 8, flush: true, fua: true,
      discard: !zoned, zero: true, readOnly: false, atomicUnit: 1, zoneBlocks: zoneBlocks)!
    var queue = BlockQueue(
      limits: limits, queueCount: queues, pendingLimit: slots, depth: depth, slots: slab.slots)!
    var model = SchedulerModel(depth: depth, zoneBlocks: limits.zoneBlocks)
    var random = Random(state: seed)
    // The second mix leaves Background work as the only candidate often
    // enough to exercise its throttle, floor and waiting rules.
    let classes: [IoQos] =
      mostlyBackground
      ? [.background, .background, .background, .background, .background, .interactive]
      : [.background, .utility, .standard, .initiated, .interactive, .deadline]
    let operations: [BlockOp] =
      zoned
      ? [.read, .read, .read, .write, .write, .fua, .zero, .atomic]
      : [.read, .read, .read, .write, .write, .discard, .fua]
    let zoneActions: [ZoneAction] = [.open, .close, .finish, .reset]

    for step in 0..<steps {
      let choice = random.next(100)
      if choice < 40 {
        let flush = random.next(12) == 0
        var op: BlockOp = flush ? .flush : operations[random.next(operations.count)]
        var lba: UInt64 = flush ? 0 : UInt64(random.next(80))
        var blocks: UInt64 = flush ? 0 : UInt64(1 + random.next(8))
        var zone = ZoneAction.none
        if zoned, !flush {
          // Ten-block zones over ninety-six blocks leave a short final zone.
          // Generate only media-valid shapes so acceptance remains a test of
          // fixed capacity, never accidental shape refusal.
          let zoneCount = 10
          let zoneIndex = UInt64(random.next(zoneCount))
          let zoneStart = zoneIndex * zoneBlocks
          let zoneLength = min(zoneBlocks, limits.capacity - zoneStart)
          if random.next(12) == 0 {
            op = .zone
            lba = zoneStart
            blocks = zoneLength
            zone = zoneActions[random.next(zoneActions.count)]
          } else if op != .read {
            let offset = UInt64(random.next(Int(zoneLength)))
            lba = zoneStart + offset
            blocks = op == .atomic ? 1 : UInt64(1 + random.next(Int(zoneLength - offset)))
          }
        }
        let command = BlockCommand(
          op: op, lba: lba, blocks: blocks,
          qos: classes[random.next(classes.count)], queue: UInt32(random.next(Int(queues))),
          zone: zone)
        let id = queue.enqueue(command)
        XCTAssertEqual(id != 0, model.entries.count < slots, "seed \(seed) step \(step)")
        if id != 0 { model.entries.append(.init(command: command, id: id)) }
      } else if choice < 75 {
        let lane = UInt32(random.next(Int(queues)))
        let expected = model.next(
          lane, foregroundBlocks: queue.bandwidthForeground,
          backgroundBlocks: queue.bandwidthBackground)
        let issued = queue.dispatch(lane)
        XCTAssertEqual(issued, expected, "seed \(seed) step \(step) queue \(lane)")
        guard issued == expected else { return }
        if let at = model.entries.firstIndex(where: { $0.id == issued }) {
          model.entries[at].issued = true
        }
      } else if choice < 95 {
        let issued = model.entries.indices.filter { model.entries[$0].issued }
        guard !issued.isEmpty else { continue }
        let entry = model.entries.remove(at: issued[random.next(issued.count)])
        model.left(entry, newest: queue.lastId)
        XCTAssertTrue(
          queue.complete(entry.command.queue, queue.epoch, entry.id), "seed \(seed) step \(step)")
      } else if choice < 98 {
        // A cancelled or retired operation leaves from either state.
        guard !model.entries.isEmpty else { continue }
        let entry = model.entries.remove(at: random.next(model.entries.count))
        model.left(entry, newest: queue.lastId)
        queue.clearSchedulerIdentity(at: queue.index(of: entry.id)!)
      } else {
        XCTAssertTrue(queue.restart())
        for at in model.entries.indices {
          model.entries[at].issued = false
          model.entries[at].replay = true
        }
      }
      XCTAssertEqual(queue.count, model.entries.count, "seed \(seed) step \(step)")
    }
    // Whatever is left drains completely, in the model's order.
    for entry in model.entries where entry.issued {
      model.left(entry, newest: queue.lastId)
      XCTAssertTrue(queue.complete(entry.command.queue, queue.epoch, entry.id))
    }
    model.entries.removeAll(where: \.issued)
    var stalled = 0
    while !model.entries.isEmpty && stalled < 2 {
      var moved = false
      for lane in 0..<queues {
        let expected = model.next(
          lane, foregroundBlocks: queue.bandwidthForeground,
          backgroundBlocks: queue.bandwidthBackground)
        XCTAssertEqual(queue.dispatch(lane), expected, "seed \(seed) drain")
        if expected != 0 {
          if var entry = model.entries.first(where: { $0.id == expected }) {
            entry.issued = true
            model.left(entry, newest: queue.lastId)
          }
          XCTAssertTrue(queue.complete(lane, queue.epoch, expected))
          model.entries.removeAll { $0.id == expected }
          moved = true
        }
      }
      stalled = moved ? 0 : stalled + 1
    }
    XCTAssertTrue(model.entries.isEmpty, "seed \(seed): work stayed blocked")
    XCTAssertEqual(queue.count, 0)
  }

  func testSchedulerIssuesWhatTheRuleIssuesOnRandomWorkloads() {
    var seed: UInt64 = 1
    for depth: UInt32 in [1, 2, 4] {
      for queues: UInt32 in [1, 3] {
        for _ in 0..<12 {
          seed &+= 0x9e37_79b9_7f4a_7c15
          run(
            seed: seed, depth: depth, queues: queues, slots: 40, steps: 3_000,
            mostlyBackground: seed % 2 == 0)
        }
      }
    }
  }

  /// The same conformance over zoned media. Disjoint write-like operations
  /// in one zone are ordered through its write pointer while operations in
  /// different zones stay independent; the index has to reproduce that rule
  /// exactly through partial zones, zone-management operations, flush
  /// barriers, cancellation and restart replay.
  func testSchedulerIssuesWhatTheRuleIssuesOnRandomZonedWorkloads() {
    var seed: UInt64 = 0x5eed_20ed_0000_0001
    for depth: UInt32 in [1, 2, 4] {
      for queues: UInt32 in [1, 3] {
        for _ in 0..<8 {
          seed &+= 0x9e37_79b9_7f4a_7c15
          run(
            seed: seed, depth: depth, queues: queues, slots: 40, steps: 3_000,
            mostlyBackground: seed % 2 == 0, zoned: true)
        }
      }
    }
  }

  private func wide() -> BlockLimits {
    BlockLimits(
      capacity: 4096, blockBytes: 512, maxVectors: 8, flush: true, fua: true, discard: true,
      zero: true, readOnly: false, atomicUnit: 1)!
  }

  /// A Background read completes while a foreground read waits on the
  /// device, which leaves Background over its share.
  private func saturateBackground(_ queue: inout BlockQueue) {
    let background = queue.enqueue(
      BlockCommand(op: .read, lba: 2100, blocks: 8, qos: .background, queue: 0))
    XCTAssertEqual(queue.dispatch(0), background)
    let foreground = queue.enqueue(
      BlockCommand(op: .read, lba: 2000, blocks: 8, qos: .interactive, queue: 0))
    XCTAssertTrue(queue.complete(0, queue.epoch, background))
    XCTAssertEqual(queue.dispatch(0), foreground)
    XCTAssertTrue(queue.complete(0, queue.epoch, foreground))
  }

  func testThrottledBackgroundWorkStillLeavesWhenForegroundWorkWaitsOnIt() {
    let slab = BlockTestSlotSlab(count: 8)
    var queue = BlockQueue(
      limits: wide(), queueCount: 1, pendingLimit: 8, depth: 2, slots: slab.slots)!
    saturateBackground(&queue)
    let unrelated = queue.enqueue(
      BlockCommand(op: .write, lba: 64, blocks: 8, qos: .background, queue: 0))
    let write = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 8, qos: .background, queue: 0))
    let read = queue.enqueue(
      BlockCommand(op: .read, lba: 4, blocks: 1, qos: .interactive, queue: 0))
    // The read may not pass the write it overlaps, so the write goes first
    // although Background is over its share; the unrelated one stays held.
    XCTAssertEqual(queue.dispatch(0), write)
    XCTAssertEqual(queue.dispatch(0), 0)
    XCTAssertTrue(queue.complete(0, queue.epoch, write))
    XCTAssertEqual(queue.dispatch(0), read)
    XCTAssertEqual(queue.dispatch(0), 0)
    XCTAssertTrue(queue.complete(0, queue.epoch, read))
    XCTAssertEqual(queue.dispatch(0), unrelated)
  }

  func testReplaysLeaveInOrderWhateverTheirClass() {
    let slab = BlockTestSlotSlab(count: 8)
    var queue = BlockQueue(
      limits: wide(), queueCount: 1, pendingLimit: 8, depth: 1, slots: slab.slots)!
    saturateBackground(&queue)
    let background = queue.enqueue(
      BlockCommand(op: .write, lba: 64, blocks: 8, qos: .background, queue: 0))
    let foreground = queue.enqueue(
      BlockCommand(op: .read, lba: 0, blocks: 8, qos: .interactive, queue: 0))
    XCTAssertTrue(queue.restart())
    XCTAssertEqual(queue.dispatch(0), background)
    XCTAssertTrue(queue.complete(0, queue.epoch, background))
    XCTAssertEqual(queue.dispatch(0), foreground)
  }

  func testRequestsAndCompletionsAreReportedOnceEachWhenTheyHappen() {
    let slab = BlockTestSlotSlab(count: 8)
    var queue = BlockQueue(
      limits: wide(), queueCount: 1, pendingLimit: 8, depth: 2, slots: slab.slots)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { memory.deallocate() }
    var ring = IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: true)!
    var events: [BlockEvent] = []
    let payload = BlockPayload(list: 0x1000, vectors: 1)
    let command = BlockCommand(op: .write, lba: 16, blocks: 8, qos: .utility, queue: 0)
    let id = queue.enqueue(command)

    // A publication the resolver refuses reaches no driver and reports nothing.
    XCTAssertEqual(
      queue.publish(queue: 0, payload: { _, _ in nil }, ring: &ring, events: { events.append($0) }),
      .invalid)
    XCTAssertTrue(events.isEmpty)
    XCTAssertEqual(
      queue.publish(
        queue: 0, payload: { _, _ in payload }, ring: &ring, events: { events.append($0) }),
      .ring(.transferred(notifyPeer: false)))
    let issued = BlockTicket(command: command, id: id, state: .pending, replay: false)
    XCTAssertEqual(events, [.request(issued, queue: 0, epoch: 1)])

    // The restarted driver receives the request again, marked as a replay.
    XCTAssertTrue(queue.restart())
    XCTAssertEqual(
      queue.publish(
        queue: 0, payload: { _, _ in payload }, ring: &ring, events: { events.append($0) }),
      .ring(.transferred(notifyPeer: false)))
    let replayed = BlockTicket(command: command, id: id, state: .pending, replay: true)
    XCTAssertEqual(events.last, .request(replayed, queue: 0, epoch: 2))

    // A reply from the dead driver's epoch completes nothing and reports nothing.
    let stale = BlockCompletion(id: id, epoch: 1, queue: 0, status: .ok).record()
    XCTAssertFalse(
      queue.finish(queue: 0, record: stale, events: { events.append($0) }) { _, _ in XCTFail() })
    XCTAssertEqual(events.count, 2)
    let reply = BlockCompletion(id: id, epoch: 2, queue: 0, status: .media).record()
    XCTAssertTrue(queue.finish(queue: 0, record: reply, events: { events.append($0) }) { _, _ in })
    let finished = BlockTicket(command: command, id: id, state: .issued, replay: true)
    XCTAssertEqual(events.last, .completion(finished, queue: 0, epoch: 2, status: .media))
    XCTAssertEqual(events.count, 3)
  }

  func testSlabMustHoldOneSlotForEachHardwareQueue() {
    let slab = BlockTestSlotSlab(count: 2)
    let limits = BlockLimits(
      capacity: 96, blockBytes: 512, maxVectors: 8, flush: true, fua: true, discard: true,
      zero: true, readOnly: false, atomicUnit: 1)!
    func accepted(_ queues: UInt32) -> Bool {
      if BlockQueue(
        limits: limits, queueCount: queues, pendingLimit: 2, depth: 1, slots: slab.slots) != nil
      {
        return true
      }
      return false
    }
    XCTAssertFalse(accepted(3))
    XCTAssertTrue(accepted(2))
  }
}
