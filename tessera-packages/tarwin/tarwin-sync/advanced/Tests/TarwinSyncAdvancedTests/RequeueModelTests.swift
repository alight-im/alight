import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Cross-validation of the production `AddressQueue.requeue` against the
/// package's shared semantic core (`RequeuePlanCursor` and
/// `RequeueDonationCursor`, Tarwin §15.2 and LibTessera §7.4). The cursor is
/// documented as the model tests of the queue implementation use; these tests
/// drive both over the same waiter populations and compare exact FIFO
/// selection, atomic validation failure, publication order and
/// read-once owner resolution.
final class RequeueModelTests: XCTestCase {
  private final class Table: @unchecked Sendable {
    let buckets: UnsafeMutableBufferPointer<AddressBucket>
    let sleepers: UnsafeMutableBufferPointer<AddressSleeper>
    let queue: UnsafeMutablePointer<AddressQueue>

    init(bucketCount: Int = 16, sleeperCount: Int = 16) {
      buckets = .allocate(capacity: bucketCount)
      sleepers = .allocate(capacity: sleeperCount)
      for index in buckets.indices {
        buckets.baseAddress!.advanced(by: index).initialize(to: AddressBucket())
      }
      for index in sleepers.indices {
        sleepers.baseAddress!.advanced(by: index).initialize(to: AddressSleeper())
      }
      queue = .allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
    }

    deinit {
      queue.deinitialize(count: 1)
      queue.deallocate()
      buckets.deallocate()
      sleepers.deallocate()
    }
  }

  private func armPhysical(
    _ table: Table, slot: Int, key: WaitAddress, width: UInt32, owner: UInt64 = 0,
    events: inout [AddressChange]
  ) -> SleepTicket? {
    // A nonzero owner must be exactly the owner the live 32-bit PI word
    // encodes; the load therefore publishes that same word.
    let word: UInt64 = width == 4 ? owner : 0
    guard
      case .blocked(let ticket) = table.queue.pointee.arm(
        slot: slot, key: key, width: width, expected: word, deadline: .max,
        owner: owner, load: { word }, now: { 0 }, change: { events.append($0) })
    else { return nil }
    return ticket
  }

  private func armObject(
    _ table: Table, slot: Int, key: WaitAddress, mask: UInt32,
    events: inout [AddressChange]
  ) -> SleepTicket? {
    guard
      case .blocked(let ticket) = table.queue.pointee.armObject(
        slot: slot, key: key, objectMask: mask, deadline: .max,
        load: { 0 }, now: { 0 }, change: { events.append($0) })
    else { return nil }
    return ticket
  }

  /// The aligned-8 source key every mixed-width population shares: width-8
  /// waiters need natural 8-byte alignment, which is also valid for width 4.
  private var source64: WaitAddress { WaitAddress(frame: 3, offset: 8) }
  /// A naturally aligned 64-bit target on another frame.
  private var target64: WaitAddress { WaitAddress(frame: 9, offset: 16) }
  /// A target aligned for a 32-bit word only.
  private var target32Only: WaitAddress { WaitAddress(frame: 9, offset: 20) }

  private func asleep(_ table: Table, _ ticket: SleepTicket, events: inout [AddressChange]) -> Bool {
    table.queue.pointee.finish(ticket, reason: .timeout) { events.append($0) }
  }

  func testFifoSelectionMatchesModelClassification() throws {
    let table = Table()
    var events: [AddressChange] = []
    let widths: [RequeueWaitWidth] = [.bits32, .bits64, .bits32, .bits64, .bits32, .bits64]
    var tickets: [SleepTicket] = []
    for (index, width) in widths.enumerated() {
      let ticket = try XCTUnwrap(
        armPhysical(
          table, slot: index, key: source64, width: width == .bits32 ? 4 : 8, events: &events))
      tickets.append(ticket)
    }
    events.removeAll()

    var model = RequeuePlanCursor(wakeLimit: 2, moveLimit: 2, targetAccepts64: true)
    let classification = widths.map { model.include(width: $0) }
    XCTAssertEqual(classification, [.wake, .wake, .move, .move, .skip, .skip])
    XCTAssertTrue(model.valid())

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 2, to: target64, move: 2, change: { events.append($0) }))
    XCTAssertEqual(result.woken, 2)
    XCTAssertEqual(result.moved, 2)

    // Every publication matches the model exactly: the leading pair is woken
    // in FIFO order, the following pair moves in FIFO order and the tail
    // never appears in any event.
    var wokenSlots: [Int] = []
    var movedSlots: [Int] = []
    for event in events {
      switch event {
      case .ready(let ticket, let from, _, let reason):
        XCTAssertEqual(reason, .woken)
        XCTAssertTrue(from.same(source64))
        wokenSlots.append(ticket.slot)
      case .move(let ticket, let from, let to, _, _):
        XCTAssertTrue(from.same(source64))
        XCTAssertTrue(to.same(target64))
        movedSlots.append(ticket.slot)
      case .block:
        XCTFail("requeue published a block")
      }
    }
    XCTAssertEqual(wokenSlots, [0, 1])
    XCTAssertEqual(movedSlots, [2, 3])

    // The skipped tail is still asleep on the source key. A woken waiter was
    // already completed by the wake itself, so its ticket finishes nothing;
    // a moved waiter is re-keyed but still blocked, so its ticket still ends
    // exactly one sleep.
    for slot in [4, 5] {
      XCTAssertTrue(asleep(table, tickets[slot], events: &events), "slot \(slot) should still sleep")
    }
    XCTAssertFalse(asleep(table, tickets[0], events: &events))
    XCTAssertTrue(asleep(table, tickets[2], events: &events), "a moved waiter is still blocked")
  }

  func testValidationFailureIsAtomicBeforeAnyWake() throws {
    let table = Table()
    var events: [AddressChange] = []
    let narrow = try XCTUnwrap(
      armPhysical(table, slot: 0, key: source64, width: 4, events: &events))
    let wide = try XCTUnwrap(
      armPhysical(table, slot: 1, key: source64, width: 8, events: &events))
    events.removeAll()

    // The wide waiter sits inside the exact move selection and the target is
    // aligned for 32 bits only: the model rejects the operation as a whole.
    var model = RequeuePlanCursor(wakeLimit: 1, moveLimit: 1, targetAccepts64: false)
    XCTAssertEqual(model.include(width: .bits32), .wake)
    XCTAssertEqual(model.include(width: .bits64), .invalidMove)
    XCTAssertFalse(model.valid())

    XCTAssertNil(
      table.queue.pointee.requeue(
        from: source64, wake: 1, to: target32Only, move: 1, change: { events.append($0) }))
    // Failure is atomic: nothing was woken, moved or published at all.
    XCTAssertTrue(events.isEmpty)
    XCTAssertTrue(asleep(table, narrow, events: &events))
    XCTAssertTrue(asleep(table, wide, events: &events))
  }

  func testWideWaiterConsumedByWakeDoesNotConstrainTarget() throws {
    let table = Table()
    var events: [AddressChange] = []
    let wide = try XCTUnwrap(
      armPhysical(table, slot: 0, key: source64, width: 8, events: &events))
    let narrow = try XCTUnwrap(
      armPhysical(table, slot: 1, key: source64, width: 4, events: &events))
    events.removeAll()

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 1, to: target32Only, move: 1, change: { events.append($0) }))
    XCTAssertEqual(result.woken, 1)
    XCTAssertEqual(result.moved, 1)
    guard case .ready(let wokenTicket, _, _, _)? = events.first else {
      return XCTFail("no wake publication")
    }
    XCTAssertEqual(wokenTicket, wide)
    guard case .move(let movedTicket, _, let to, _, _)? = events.last else {
      return XCTFail("no move publication")
    }
    XCTAssertEqual(movedTicket, narrow)
    XCTAssertTrue(to.same(target32Only))
  }

  func testWideWaiterBeyondMoveCountDoesNotConstrainTarget() throws {
    let table = Table()
    var events: [AddressChange] = []
    let narrow = try XCTUnwrap(
      armPhysical(table, slot: 0, key: source64, width: 4, events: &events))
    let wide = try XCTUnwrap(
      armPhysical(table, slot: 1, key: source64, width: 8, events: &events))
    events.removeAll()

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 0, to: target32Only, move: 1, change: { events.append($0) }))
    XCTAssertEqual(result.woken, 0)
    XCTAssertEqual(result.moved, 1)
    guard case .move(let movedTicket, _, _, _, _)? = events.first else {
      return XCTFail("no move publication")
    }
    XCTAssertEqual(movedTicket, narrow)
    // The wide waiter beyond the move count never constrained the target and
    // is still asleep on the source key.
    XCTAssertTrue(asleep(table, wide, events: &events))
  }

  func testObjectWaiterOnSameKeyNeverWakesOrMoves() throws {
    let table = Table()
    var events: [AddressChange] = []
    // Object waits are keyed in the separate object space even when the
    // numeric frame/offset pair collides with a physical key.
    let objectKey = WaitAddress(frame: 3, offset: 8)
    let leading = try XCTUnwrap(
      armPhysical(table, slot: 0, key: objectKey, width: 4, events: &events))
    let object = try XCTUnwrap(
      armObject(table, slot: 1, key: objectKey, mask: 0x1, events: &events))
    let trailing = try XCTUnwrap(
      armPhysical(table, slot: 2, key: objectKey, width: 4, events: &events))
    events.removeAll()

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: objectKey, wake: 1, to: target64, move: 1, change: { events.append($0) }))
    XCTAssertEqual(result.woken, 1)
    XCTAssertEqual(result.moved, 1)
    guard case .ready(let wokenTicket, _, _, _)? = events.first else {
      return XCTFail("no wake publication")
    }
    XCTAssertEqual(wokenTicket, leading)
    guard case .move(let movedTicket, _, _, _, _)? = events.last else {
      return XCTFail("no move publication")
    }
    // The object waiter consumed neither selection: the trailing physical
    // waiter is the one that moves.
    XCTAssertEqual(movedTicket, trailing)
    XCTAssertTrue(asleep(table, object, events: &events))
  }

  func testMoved32BitWaitersShareOneOwnerSample() throws {
    let table = Table()
    var events: [AddressChange] = []
    var tickets: [SleepTicket] = []
    for index in 0..<3 {
      tickets.append(
        try XCTUnwrap(
          armPhysical(
            table, slot: index, key: source64, width: 4, owner: UInt64(100 + index),
            events: &events)))
    }
    events.removeAll()

    var samples = 0
    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 0, to: target64, move: 3,
        newOwner: {
          samples += 1
          return 42
        },
        change: { events.append($0) }))
    XCTAssertEqual(result.moved, 3)
    XCTAssertEqual(samples, 1, "the target word is read once for the whole move")

    // Every moved waiter's donation ends at its own source owner and begins
    // at the one sampled target owner, in FIFO order.
    var moves: [(slot: Int, oldOwner: UInt64, newOwner: UInt64)] = []
    for event in events {
      guard case .move(let ticket, _, _, let oldOwner, let newOwner) = event else {
        XCTFail("unexpected event \(event)")
        continue
      }
      moves.append((ticket.slot, oldOwner, newOwner))
    }
    XCTAssertEqual(moves.map(\.slot), [0, 1, 2])
    XCTAssertEqual(moves.map(\.oldOwner), [100, 101, 102])
    XCTAssertEqual(moves.map(\.newOwner), [42, 42, 42])
  }

  func testMovedWideWaiterNeverManufacturesADonation() throws {
    let table = Table()
    var events: [AddressChange] = []
    // The wide waiter leads the FIFO; the owner sample must still be deferred
    // to the first moved 32-bit waiter rather than taken eagerly.
    let wide = try XCTUnwrap(
      armPhysical(table, slot: 0, key: source64, width: 8, events: &events))
    let narrow = try XCTUnwrap(
      armPhysical(table, slot: 1, key: source64, width: 4, owner: 77, events: &events))
    events.removeAll()

    var samples = 0
    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 0, to: target64, move: 2,
        newOwner: {
          samples += 1
          return 42
        },
        change: { events.append($0) }))
    XCTAssertEqual(result.moved, 2)
    XCTAssertEqual(samples, 1)
    var owners: [Int: UInt64] = [:]
    for event in events {
      guard case .move(let ticket, _, _, _, let newOwner) = event else { continue }
      owners[ticket.slot] = newOwner
    }
    XCTAssertEqual(owners[wide.slot], 0, "a 64-bit wait has no PI owner encoding")
    XCTAssertEqual(owners[narrow.slot], 42)
  }

  func testNoSampleAtAllWhenOnlyWideWaitersMove() throws {
    let table = Table()
    var events: [AddressChange] = []
    for index in 0..<2 {
      _ = try XCTUnwrap(
        armPhysical(table, slot: index, key: source64, width: 8, events: &events))
    }
    events.removeAll()

    var samples = 0
    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 0, to: target64, move: 2,
        newOwner: {
          samples += 1
          return 42
        },
        change: { events.append($0) }))
    XCTAssertEqual(result.moved, 2)
    XCTAssertEqual(samples, 0, "no 32-bit waiter moved, so the target word is never read")
    for event in events {
      guard case .move(_, _, _, _, let newOwner) = event else { continue }
      XCTAssertEqual(newOwner, 0)
    }
  }

  func testAllWakesArePublishedBeforeAnyMove() throws {
    let table = Table()
    var events: [AddressChange] = []
    for index in 0..<4 {
      _ = try XCTUnwrap(
        armPhysical(table, slot: index, key: source64, width: 4, events: &events))
    }
    events.removeAll()

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 2, to: target64, move: 2, change: { events.append($0) }))
    XCTAssertEqual(result.woken, 2)
    XCTAssertEqual(result.moved, 2)
    // Execution performs every selected wake before moving anyone, so FIFO
    // arrival order at the target is preserved behind the woken waiters.
    var sawMove = false
    for event in events {
      switch event {
      case .move:
        sawMove = true
      case .ready:
        XCTAssertFalse(sawMove, "a wake was published after a move had begun")
      case .block:
        XCTFail("requeue published a block")
      }
    }
    XCTAssertTrue(sawMove)
  }

  func testMovedWaitersAnswerToTheTargetKeyAfterwards() throws {
    let table = Table()
    var events: [AddressChange] = []
    var tickets: [SleepTicket] = []
    for index in 0..<3 {
      tickets.append(
        try XCTUnwrap(
          armPhysical(table, slot: index, key: source64, width: 4, events: &events)))
    }
    events.removeAll()

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 0, to: target64, move: 2, change: { events.append($0) }))
    XCTAssertEqual(result.moved, 2)

    // The source key no longer holds the moved pair: waking it reaches
    // exactly the one unmoved tail waiter and no more.
    XCTAssertEqual(
      table.queue.pointee.wake(source64, count: .max) { events.append($0) }, 1)
    var wokenAtTarget: [Int] = []
    XCTAssertEqual(
      table.queue.pointee.wake(target64, count: .max) { event in
        if case .ready(let ticket, let from, _, _) = event {
          XCTAssertTrue(from.same(target64))
          wokenAtTarget.append(ticket.slot)
        }
      }, 2)
    XCTAssertEqual(wokenAtTarget, [0, 1])
    XCTAssertFalse(asleep(table, tickets[2], events: &events), "the source wake already ended the tail")
  }

  /// Waiters already sleeping on the target key keep their FIFO seniority:
  /// requeued waiters arrive behind them, so a later wake at the target
  /// completes the prior population first and the moved waiters in their
  /// own source FIFO order after it.
  func testMovedWaitersQueueBehindExistingTargetWaiters() throws {
    let table = Table()
    var events: [AddressChange] = []
    // Two waiters already sleep on the target before any requeue.
    let senior = try XCTUnwrap(
      armPhysical(table, slot: 0, key: target64, width: 4, events: &events))
    let seniorSecond = try XCTUnwrap(
      armPhysical(table, slot: 1, key: target64, width: 4, events: &events))
    var movers: [SleepTicket] = []
    for index in 0..<2 {
      movers.append(
        try XCTUnwrap(
          armPhysical(table, slot: 2 + index, key: source64, width: 4, events: &events)))
    }
    events.removeAll()

    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 0, to: target64, move: 2, change: { events.append($0) }))
    XCTAssertEqual(result.moved, 2)

    var order: [Int] = []
    XCTAssertEqual(
      table.queue.pointee.wake(target64, count: .max) { event in
        if case .ready(let ticket, _, _, _) = event { order.append(ticket.slot) }
      }, 4)
    XCTAssertEqual(order, [senior.slot, seniorSecond.slot, movers[0].slot, movers[1].slot])
  }

  /// Source and target in one bucket take the single-gate requeue path.
  /// The exact FIFO selection, read-once owner resolution and completion
  /// evidence are invariant under whether the operation nested two gates.
  func testSameBucketRequeuePreservesSemantics() throws {
    let table = Table()
    // Find a target frame sharing the source's bucket index in this table.
    // The modulo reproduces the table's public hash-to-bucket rule for its
    // fixed sixteen buckets.
    var sameBucketTarget: WaitAddress?
    for frame in UInt64(4)..<256 {
      let candidate = WaitAddress(frame: frame, offset: 0)
      if candidate.bucketHash() % 16 == source64.bucketHash() % 16 {
        sameBucketTarget = candidate
        break
      }
    }
    let target = try XCTUnwrap(sameBucketTarget, "no same-bucket target in 252 frames")
    var events: [AddressChange] = []
    let first = try XCTUnwrap(
      armPhysical(table, slot: 0, key: source64, width: 4, owner: 5, events: &events))
    let second = try XCTUnwrap(
      armPhysical(table, slot: 1, key: source64, width: 4, owner: 6, events: &events))
    events.removeAll()

    var samples = 0
    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 1, to: target, move: 1,
        newOwner: {
          samples += 1
          return 42
        },
        change: { events.append($0) }))
    XCTAssertEqual(result.woken, 1)
    XCTAssertEqual(result.moved, 1)
    XCTAssertEqual(samples, 1)
    guard case .ready(let wokenTicket, _, _, _)? = events.first else {
      return XCTFail("no wake publication")
    }
    XCTAssertEqual(wokenTicket, first)
    guard case .move(let movedTicket, _, let to, let oldOwner, let newOwner)? = events.last else {
      return XCTFail("no move publication")
    }
    XCTAssertEqual(movedTicket, second)
    XCTAssertTrue(to.same(target))
    XCTAssertEqual(oldOwner, 6)
    XCTAssertEqual(newOwner, 42)
  }

  func testRequeueRefusesDegenerateShapes() throws {
    let table = Table()
    var events: [AddressChange] = []
    _ = try XCTUnwrap(armPhysical(table, slot: 0, key: source64, width: 4, events: &events))
    events.removeAll()

    // Source and target must differ.
    XCTAssertNil(
      table.queue.pointee.requeue(
        from: source64, wake: 1, to: source64, move: 1, change: { events.append($0) }))
    // A target outside any natural word alignment is no wait key at all.
    XCTAssertNil(
      table.queue.pointee.requeue(
        from: source64, wake: 1, to: WaitAddress(frame: 9, offset: 2), move: 1,
        change: { events.append($0) }))
    // A source that is not even a valid 32-bit key is refused the same way.
    XCTAssertNil(
      table.queue.pointee.requeue(
        from: WaitAddress(frame: 3, offset: 1), wake: 1, to: target64, move: 1,
        change: { events.append($0) }))
    XCTAssertTrue(events.isEmpty)
  }

  func testTwoPassProtocolReclassifiesIdentically() throws {
    // The documented use is two passes over the same FIFO sequence: a
    // validation pass that may fail the operation wholesale, then a fresh
    // execution cursor over unchanged input. Pin that a fresh cursor always
    // reproduces the first pass exactly, including after an invalid move —
    // validation must not consume classification state.
    let widths: [RequeueWaitWidth] = [.bits32, .bits64, .bits32, .bits64, .bits32]
    var validation = RequeuePlanCursor(wakeLimit: 1, moveLimit: 2, targetAccepts64: false)
    let first = widths.map { validation.include(width: $0) }
    var execution = RequeuePlanCursor(wakeLimit: 1, moveLimit: 2, targetAccepts64: false)
    let second = widths.map { execution.include(width: $0) }
    XCTAssertEqual(first, second)
    XCTAssertEqual(
      first, [.wake, .invalidMove, .move, .invalidMove, .move],
      "an invalid move must not consume the move selection")
  }

  func testObjectWaitersInterleavedInsideSelectionConsumeNothing() throws {
    let table = Table()
    var events: [AddressChange] = []
    let first = try XCTUnwrap(
      armPhysical(table, slot: 0, key: source64, width: 4, events: &events))
    let object = try XCTUnwrap(
      armObject(table, slot: 1, key: source64, mask: 0x2, events: &events))
    let second = try XCTUnwrap(
      armPhysical(table, slot: 2, key: source64, width: 4, events: &events))
    let third = try XCTUnwrap(
      armPhysical(table, slot: 3, key: source64, width: 4, events: &events))
    events.removeAll()

    // wake 1, move 1: the object waiter between the physical waiters must not
    // shadow the second physical waiter from the move selection.
    let result = try XCTUnwrap(
      table.queue.pointee.requeue(
        from: source64, wake: 1, to: target64, move: 1, change: { events.append($0) }))
    XCTAssertEqual(result.woken, 1)
    XCTAssertEqual(result.moved, 1)
    var readySlot: Int?
    var movedSlot: Int?
    for event in events {
      switch event {
      case .ready(let ticket, _, _, _): readySlot = ticket.slot
      case .move(let ticket, _, _, _, _): movedSlot = ticket.slot
      case .block: XCTFail("requeue published a block")
      }
    }
    XCTAssertEqual(readySlot, first.slot)
    XCTAssertEqual(movedSlot, second.slot)
    XCTAssertTrue(asleep(table, object, events: &events))
    XCTAssertTrue(asleep(table, third, events: &events))
  }

  /// Exhaustive model-in-the-loop cross-check: for every five-waiter width
  /// population, three object interleavings, the small wake/move count grid
  /// and both target alignments, the production queue's wake/move selection,
  /// atomic validity and per-slot publication order must equal the shared
  /// classifier's exactly.
  func testExhaustiveSmallPopulationsMatchTheModel() throws {
    let objectPatterns: [[Bool]] = [
      [false, false, false, false, false],
      [false, true, false, false, false],
      [false, true, false, true, false],
    ]
    var populations = 0
    for widthBits in 0..<32 {
      for objects in objectPatterns {
        for wake in UInt32(0)...2 {
          for move in UInt32(0)...3 {
            for alignedTarget in [true, false] {
              populations += 1
              let table = Table()
              var events: [AddressChange] = []
              var widths: [RequeueWaitWidth] = []
              for index in 0..<5 {
                let wide = widthBits & (1 << index) != 0
                widths.append(wide ? .bits64 : .bits32)
                if objects[index] {
                  XCTAssertNotNil(
                    armObject(table, slot: index, key: source64, mask: 0x4, events: &events),
                    "population \(populations): object arm \(index)")
                } else {
                  XCTAssertNotNil(
                    armPhysical(
                      table, slot: index, key: source64, width: wide ? 8 : 4, events: &events),
                    "population \(populations): physical arm \(index)")
                }
              }
              events.removeAll()

              var model = RequeuePlanCursor(
                wakeLimit: wake, moveLimit: move, targetAccepts64: alignedTarget)
              let classification = widths.enumerated().map { index, width in
                model.include(width: width, object: objects[index])
              }
              let target = alignedTarget ? target64 : target32Only
              let outcome = table.queue.pointee.requeue(
                from: source64, wake: wake, to: target, move: move,
                change: { events.append($0) })
              let label = "bits \(widthBits) objects \(objects) wake \(wake) move \(move) aligned \(alignedTarget)"

              if !model.valid() {
                XCTAssertNil(outcome, label)
                XCTAssertTrue(events.isEmpty, "\(label): failed requeue published")
                continue
              }
              let result = try XCTUnwrap(outcome, label)
              XCTAssertEqual(
                result.woken, UInt32(classification.filter { $0 == .wake }.count), label)
              XCTAssertEqual(
                result.moved, UInt32(classification.filter { $0 == .move }.count), label)

              // Publication order: every wake in FIFO order, then every move
              // in FIFO order, and nothing else.
              var expectedOrder: [(slot: Int, action: RequeueWaiterAction)] = []
              for (index, action) in classification.enumerated() where action == .wake {
                expectedOrder.append((index, .wake))
              }
              for (index, action) in classification.enumerated() where action == .move {
                expectedOrder.append((index, .move))
              }
              XCTAssertEqual(events.count, expectedOrder.count, label)
              for (position, event) in events.enumerated() {
                let expected = expectedOrder[position]
                switch (event, expected.action) {
                case (.ready(let ticket, let from, _, let reason), .wake):
                  XCTAssertEqual(ticket.slot, expected.slot, label)
                  XCTAssertEqual(reason, .woken, label)
                  XCTAssertTrue(from.same(source64), label)
                case (.move(let ticket, let from, let to, _, _), .move):
                  XCTAssertEqual(ticket.slot, expected.slot, label)
                  XCTAssertTrue(from.same(source64), label)
                  XCTAssertTrue(to.same(target), label)
                default:
                  XCTFail("\(label): event \(position) mismatches \(expected.action)")
                }
              }
            }
          }
        }
      }
    }
    XCTAssertEqual(populations, 32 * 3 * 3 * 4 * 2)
  }
}
