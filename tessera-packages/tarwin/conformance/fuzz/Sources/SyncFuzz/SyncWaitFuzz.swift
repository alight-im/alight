import FuzzCore
import TarwinSync

/// Malformed-input harness for the physical-address wait queues behind
/// `Sync.wait32`, `Sync.wait64`, `Sync.wake` and `Sync.requeue` (Tarwin
/// section 15.2). The input drives hostile widths, alignments, words,
/// owners, deadlines, stale tickets, object-wait collisions and requeue
/// shapes through the public `AddressQueue` interface. A small FIFO model
/// written from section 15.2 decides which waiters may block, wake, move,
/// time out or keep their priority-inheritance owner.
///
/// Input layout: one shape byte, one operation-count byte, then operations
/// of an operation byte, a flavor byte and three little-endian words. The
/// words are normalized into boundary cases, so every byte string still
/// reaches meaningful valid and invalid shapes rather than only the first
/// validation failure.
public enum SyncWaitFuzz: FuzzTarget {
  public static let name = "sync-wait-address"
  public static let surface = "wait32-wait64-wake-requeue"
  public static let maximumInputBytes = 2 + 28 * 34
  public static let failureVocabulary = [
    "queue-setup-refused",
    "arm-result-differs", "arm-events-differ", "arm-load-count-differs",
    "arm-now-count-differs", "arm-ticket-not-issued",
    "sleep-result-differs", "sleep-events-differ", "sleep-now-count-differs",
    "object-arm-result-differs", "object-arm-events-differ", "object-load-count-differs",
    "wake-result-differs", "wake-events-differ",
    "object-wake-result-differs", "object-wake-events-differ", "object-snapshot-differs",
    "finish-result-differs", "finish-events-differ",
    "requeue-result-differs", "requeue-events-differ", "requeue-owner-samples-differ",
    "live-ticket-not-issued", "snapshot-query-differs", "model-slot-duplicated",
  ]

  private struct Operation {
    var op: UInt8 = 0
    var flavor: UInt8 = 0
    var a: UInt64 = 0
    var b: UInt64 = 0
    var c: UInt64 = 0
  }

  private struct Script {
    let pageBytes: UInt32
    let bucketCount: Int
    let slotCount: Int
    let operations: [Operation]

    init(_ bytes: [UInt8]) {
      var input = FuzzBytes(bytes)
      let shape = input.u8()
      pageBytes = shape & 1 == 0 ? 4096 : 16384
      bucketCount = shape & 2 == 0 ? 3 : 5
      slotCount = shape & 4 == 0 ? 4 : 6
      let count = min(28, Int(input.u8()))
      var operations: [Operation] = []
      operations.reserveCapacity(count)
      for _ in 0..<count {
        var operation = Operation()
        operation.op = input.u8()
        operation.flavor = input.u8()
        operation.a = input.u64()
        operation.b = input.u64()
        operation.c = input.u64()
        operations.append(operation)
      }
      self.operations = operations
    }
  }

  private struct Waiter {
    var slot: Int
    var key: WaitAddress
    var width: UInt32
    var owner: UInt64
    var objectMask: UInt32
    var sleep: Bool
    var ticket: SleepTicket
  }

  private struct Event: Equatable {
    var text: String
    static func block(_ ticket: SleepTicket, _ key: WaitAddress, _ owner: UInt64) -> Event {
      Event(text: "block:\(ticket.slot):\(key.frame):\(key.offset):\(owner)")
    }
    static func ready(_ ticket: SleepTicket, _ key: WaitAddress, _ owner: UInt64, _ reason: WaitEnd) -> Event {
      let name: String
      switch reason {
      case .woken: name = "woken"
      case .timeout: name = "timeout"
      case .cancelled: name = "cancelled"
      }
      return Event(text: "ready:\(ticket.slot):\(key.frame):\(key.offset):\(owner):\(name)")
    }
    static func move(_ ticket: SleepTicket, _ from: WaitAddress, _ to: WaitAddress, _ old: UInt64, _ new: UInt64) -> Event {
      Event(text: "move:\(ticket.slot):\(from.frame):\(from.offset):\(to.frame):\(to.offset):\(old):\(new)")
    }
  }

  private final class Model {
    let pageBytes: UInt32
    let slotCount: Int
    var buckets: [[Int]]
    var live: [Int: Waiter] = [:]
    var graveyard: [SleepTicket] = []
    var snapshots: [(ticket: SleepTicket, signals: UInt32)] = []

    init(pageBytes: UInt32, bucketCount: Int, slotCount: Int) {
      self.pageBytes = pageBytes
      self.slotCount = slotCount
      buckets = [[Int]](repeating: [], count: bucketCount)
    }

    func bucketIndex(_ key: WaitAddress) -> Int {
      Int(key.bucketHash() % UInt64(buckets.count))
    }

    func append(_ waiter: Waiter) {
      buckets[bucketIndex(waiter.key)].append(waiter.slot)
      live[waiter.slot] = waiter
      snapshots.removeAll { $0.ticket.slot == waiter.slot }
    }

    @discardableResult
    func remove(_ slot: Int) -> Waiter? {
      guard let waiter = live[slot] else { return nil }
      let bucket = bucketIndex(waiter.key)
      buckets[bucket].removeAll { $0 == slot }
      live[slot] = nil
      graveyard.append(waiter.ticket)
      return waiter
    }

    func physical(in bucket: Int, key: WaitAddress) -> [Waiter] {
      buckets[bucket].compactMap { slot in
        guard let waiter = live[slot], waiter.objectMask == 0, !waiter.sleep,
          waiter.key.same(key)
        else { return nil }
        return waiter
      }
    }

    func objects(in bucket: Int, key: WaitAddress, signals: UInt32) -> [Waiter] {
      buckets[bucket].compactMap { slot in
        guard let waiter = live[slot], waiter.objectMask != 0, waiter.key.same(key),
          waiter.objectMask & signals != 0
        else { return nil }
        return waiter
      }
    }

    func ticketForOperation(_ selector: UInt64) -> SleepTicket? {
      let liveTickets = live.values.map(\.ticket).sorted { $0.slot < $1.slot }
      let choices = liveTickets + graveyard
      guard !choices.isEmpty else { return nil }
      return choices[Int(selector % UInt64(choices.count))]
    }

    func liveTicket(_ ticket: SleepTicket) -> Waiter? {
      live[ticket.slot].flatMap { $0.ticket == ticket ? $0 : nil }
    }

    func snapshot(for ticket: SleepTicket) -> UInt32? {
      snapshots.first { $0.ticket == ticket }?.signals
    }
  }

  private static func observed(_ event: AddressChange) -> Event {
    switch event {
    case .block(let ticket, let key, let owner): return .block(ticket, key, owner)
    case .ready(let ticket, let key, let owner, let reason): return .ready(ticket, key, owner, reason)
    case .move(let ticket, let from, let to, let old, let new): return .move(ticket, from, to, old, new)
    }
  }

  private static func key(_ selector: UInt64, pageBytes: UInt32) -> WaitAddress {
    let frames: [UInt64] = [
      3, 5, 7, 11, 17, 0x1_0000, 0xffff_ffff, selector >> 32,
    ]
    let page = UInt64(pageBytes)
    let offsets: [UInt64] = [
      0, 4, 8, 12, 16, page - 8, page - 4, page, page + 4,
      1, 2, 3, 6, UInt64(UInt32.max),
    ]
    let frame = frames[Int(selector & 7)]
    let offset = offsets[Int((selector >> 8) % UInt64(offsets.count))]
    return WaitAddress(frame: frame, offset: UInt32(truncatingIfNeeded: offset))
  }

  private static func slot(_ word: UInt64, count: Int) -> Int {
    switch (word >> 8) % 7 {
    case 0, 1, 2: return Int(word % UInt64(count))
    case 3: return count
    case 4: return -1
    case 5: return count - 1
    default: return Int(truncatingIfNeeded: word)
    }
  }

  private static func width(_ word: UInt64) -> UInt32 {
    switch (word >> 16) % 11 {
    case 0, 1, 2, 3: return 4
    case 4, 5, 6: return 8
    case 7: return 0
    case 8: return 1
    case 9: return 3
    default: return UInt32.max
    }
  }

  private static func expectedWord(_ word: UInt64, flavor: UInt8) -> UInt64 {
    switch (flavor >> 2) & 7 {
    case 0: return word & 0xffff_ffff
    case 1: return word <= 0xffff_ffff ? word : word & 0xffff_ffff
    case 2: return word | 0x1_0000_0000
    case 3: return 0x8000_0000 | 19
    case 4: return 19
    case 5: return 0
    case 6: return UInt64(UInt32.max)
    default: return word
    }
  }

  private static func owner(_ word: UInt64, expected: UInt64) -> UInt64 {
    switch (word >> 24) % 6 {
    case 0, 1: return 0
    case 2: return 19
    case 3: return 20
    case 4: return WaitAddress.owner32(expected) ?? 19
    default: return UInt64.max
    }
  }

  private static func deadline(_ word: UInt64) -> (deadline: UInt64, now: UInt64) {
    let now: UInt64 = (word >> 48) % 3 == 0 ? 0 : ((word >> 48) % 3 == 1 ? 32 : 64)
    switch (word >> 40) % 7 {
    case 0, 1, 2, 3: return (.max, now)
    case 4: return (0, now)
    case 5: return (33, now)
    default: return (65, now)
    }
  }

  private static func mask(_ word: UInt64) -> UInt32 {
    switch (word >> 20) % 7 {
    case 0, 1: return 0x4
    case 2: return 0x2
    case 3: return 0xa
    case 4: return 0
    case 5: return UInt32.max
    default: return UInt32(truncatingIfNeeded: word)
    }
  }

  private static func nonmatchingSignals(_ mask: UInt32) -> UInt32 {
    for bit: UInt32 in [1, 2, 4, 8, 0x10, 0x20, 0x40, 0x80] {
      if mask & bit == 0 { return bit }
    }
    return 0
  }

  private static func objectLoad(
    mask: UInt32, flavor: UInt8, second: Bool
  ) -> UInt64? {
    let matching = UInt64(mask)
    let missing = UInt64(nonmatchingSignals(mask))
    switch flavor & 7 {
    case 0: return missing
    case 1: return matching
    case 2: return nil
    case 3: return second ? matching : missing
    case 4: return second ? nil : missing
    case 5: return missing
    case 6: return matching | 0x5a00_0000_0000_0000
    default: return second ? missing : 0
    }
  }

  private static func withQueue<T>(
    pageBytes: UInt32, bucketCount: Int, slotCount: Int,
    _ body: (borrowing AddressQueue) -> T
  ) -> T? {
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: bucketCount)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: slotCount)
    for index in buckets.indices {
      buckets.baseAddress!.advanced(by: index).initialize(to: AddressBucket())
    }
    for index in sleepers.indices {
      sleepers.baseAddress!.advanced(by: index).initialize(to: AddressSleeper())
    }
    defer {
      for index in buckets.indices {
        buckets.baseAddress!.advanced(by: index).deinitialize(count: 1)
      }
      for index in sleepers.indices {
        sleepers.baseAddress!.advanced(by: index).deinitialize(count: 1)
      }
      buckets.deallocate()
      sleepers.deallocate()
    }
    guard let queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: pageBytes)
    else { return nil }
    return body(queue)
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    let script = Script(input)
    var evaluation = FuzzEvaluation(outcome: script.operations.isEmpty ? "empty-script" : "script")
    let completed = withQueue(
      pageBytes: script.pageBytes, bucketCount: script.bucketCount, slotCount: script.slotCount
    ) { queue in
      run(script, queue: queue, evaluation: &evaluation)
    }
    guard let completed else {
      evaluation.fail("queue-setup-refused")
      return evaluation
    }
    return completed
  }

  private static func run(
    _ script: Script, queue: borrowing AddressQueue, evaluation: inout FuzzEvaluation
  ) -> FuzzEvaluation {
    let model = Model(pageBytes: script.pageBytes, bucketCount: script.bucketCount, slotCount: script.slotCount)
    var actualEvents: [Event] = []
    let change: (AddressChange) -> Void = { event in actualEvents.append(observed(event)) }

    func finishOperation(_ expectedEvents: [Event], _ failure: String) {
      if actualEvents != expectedEvents { evaluation.fail(failure) }
      actualEvents.removeAll()
    }

    for operation in script.operations {
      let flavor = operation.flavor
      switch operation.op % 8 {
      case 0:
        evaluation.edge("op:arm")
        let slot = slot(operation.a, count: script.slotCount)
        let key = key(operation.b, pageBytes: script.pageBytes)
        let width = width(operation.a)
        let expected = expectedWord(operation.c, flavor: flavor)
        let owner = owner(operation.a, expected: expected)
        let timing = deadline(operation.b)
        var expectedEvents: [Event] = []
        var loadCount = 0
        var nowCount = 0

        var expectedResult = "invalidArgument"
        var blockedTicket: SleepTicket?
        let initiallyValid = model.live.keys.contains(slot) || (0..<script.slotCount).contains(slot)
          && key.valid(script.pageBytes, width)
          && (width == 8 || expected <= UInt64(UInt32.max))
          && (width == 4 || owner == 0)
        if !initiallyValid {
          expectedResult = "invalidArgument"
        } else {
          let mode = flavor & 7
          if mode == 6 {
            expectedResult = "fault"
          } else if mode == 5 || mode == 7 {
            expectedResult = "badState"
          } else if owner != 0 && WaitAddress.owner32(expected) != owner {
            expectedResult = "invalidArgument"
          } else if timing.deadline != .max && timing.now >= timing.deadline {
            expectedResult = "timeout"
          } else if model.live[slot] != nil {
            expectedResult = "badState"
          } else {
            expectedResult = "blocked"
          }
        }

        let load: () -> UInt64? = {
          loadCount += 1
          switch flavor & 7 {
          case 6: return nil
          case 5, 7: return expected ^ 1
          default: return expected
          }
        }
        let now: () -> UInt64 = {
          nowCount += 1
          return timing.now
        }
        let result = queue.arm(
          slot: slot, key: key, width: width, expected: expected,
          deadline: timing.deadline, owner: owner, load: load, now: now, change: change)

        switch result {
        case .blocked(let ticket):
          if expectedResult != "blocked" { evaluation.fail("arm-result-differs") }
          if !queue.issued(ticket) { evaluation.fail("arm-ticket-not-issued") }
          let waiter = Waiter(
            slot: ticket.slot, key: key, width: width, owner: owner, objectMask: 0,
            sleep: false, ticket: ticket)
          if model.live[ticket.slot] != nil { evaluation.fail("model-slot-duplicated") }
          model.append(waiter)
          blockedTicket = ticket
          expectedEvents.append(.block(ticket, key, owner))
        case .invalidArgument:
          if expectedResult != "invalidArgument" { evaluation.fail("arm-result-differs") }
        case .badState:
          if expectedResult != "badState" { evaluation.fail("arm-result-differs") }
        case .timeout:
          if expectedResult != "timeout" { evaluation.fail("arm-result-differs") }
        case .fault:
          if expectedResult != "fault" { evaluation.fail("arm-result-differs") }
        }
        if let blockedTicket, model.liveTicket(blockedTicket) == nil {
          evaluation.fail("arm-result-differs")
        }
        let expectedLoads = initiallyValid ? 1 : 0
        if loadCount != expectedLoads { evaluation.fail("arm-load-count-differs") }
        let reachesNow = initiallyValid && (flavor & 7) < 5
          && !(owner != 0 && WaitAddress.owner32(expected) != owner)
          && timing.deadline != .max
        if nowCount != (reachesNow ? 1 : 0) { evaluation.fail("arm-now-count-differs") }
        finishOperation(expectedEvents, "arm-events-differ")

      case 1:
        evaluation.edge("op:wake")
        let key = key(operation.b, pageBytes: script.pageBytes)
        let count = UInt32(truncatingIfNeeded: operation.c)
        var expectedEvents: [Event] = []
        var expectedCount: UInt32?
        if key.valid(script.pageBytes, 4) {
          let bucket = model.bucketIndex(key)
          let waiters = model.physical(in: bucket, key: key)
          let selected = Array(waiters.prefix(Int(min(count, UInt32(waiters.count)))))
          for waiter in selected {
            expectedEvents.append(.ready(waiter.ticket, waiter.key, waiter.owner, .woken))
          }
          expectedCount = UInt32(selected.count)
        } else {
          expectedCount = nil
        }
        let result = queue.wake(key, count: count, change: change)
        if result != expectedCount { evaluation.fail("wake-result-differs") }
        if expectedCount != nil {
          for waiter in model.physical(in: model.bucketIndex(key), key: key).prefix(Int(expectedCount!)) {
            _ = waiter
          }
          // Removal is easiest to state exactly from the events just computed:
          // they are the operation's first FIFO waiters, in order.
          var remaining = expectedEvents.count
          for waiter in model.physical(in: model.bucketIndex(key), key: key) where remaining > 0 {
            _ = model.remove(waiter.slot)
            remaining -= 1
          }
        }
        finishOperation(expectedEvents, "wake-events-differ")

      case 2:
        evaluation.edge("op:requeue")
        let from = key(operation.b, pageBytes: script.pageBytes)
        let to = key(operation.c, pageBytes: script.pageBytes)
        let wakeCount = UInt32(truncatingIfNeeded: operation.a)
        let moveCount = UInt32(truncatingIfNeeded: operation.a >> 32)
        let sampledOwner = (operation.c >> 32) & 0x7fff_ffff
        var ownerSamples = 0
        var expectedEvents: [Event] = []
        var expected: (woken: UInt32, moved: UInt32)?
        var expectedOwnerSamples = 0

        if from.valid(script.pageBytes, 4), to.valid(script.pageBytes, 4), !from.same(to) {
          let sourceBucket = model.bucketIndex(from)
          let targetBucket = model.bucketIndex(to)
          let sourceWaiters = model.physical(in: sourceBucket, key: from)
          var movePreview = 0
          var selectionValid = true
          var scanIndex = 0
          while scanIndex < sourceWaiters.count && movePreview < moveCount {
            let waiter = sourceWaiters[scanIndex]
            scanIndex += 1
            if scanIndex <= Int(wakeCount) { continue }
            if waiter.width == 8 && !to.valid(script.pageBytes, 8) {
              selectionValid = false
              break
            }
            movePreview += 1
          }
          if selectionValid {
            let wakeSelected = Array(sourceWaiters.prefix(Int(min(wakeCount, UInt32(sourceWaiters.count)))))
            let afterWake = Array(sourceWaiters.dropFirst(wakeSelected.count))
            let moveSelected = Array(afterWake.prefix(Int(min(moveCount, UInt32(afterWake.count)))))
            for waiter in wakeSelected {
              expectedEvents.append(.ready(waiter.ticket, waiter.key, waiter.owner, .woken))
            }
            if moveSelected.contains(where: { $0.width == 4 }) { expectedOwnerSamples = 1 }
            for waiter in moveSelected {
              let newOwner = waiter.width == 4 ? sampledOwner : 0
              expectedEvents.append(.move(waiter.ticket, from, to, waiter.owner, newOwner))
            }
            expected = (UInt32(wakeSelected.count), UInt32(moveSelected.count))

            let result = queue.requeue(
              from: from, wake: wakeCount, to: to, move: moveCount,
              newOwner: {
                ownerSamples += 1
                return sampledOwner
              }, change: change)
            if result?.woken != expected?.woken || result?.moved != expected?.moved {
              evaluation.fail("requeue-result-differs")
            }
            for waiter in wakeSelected { _ = model.remove(waiter.slot) }
            for waiter in moveSelected {
              guard let old = model.remove(waiter.slot) else { continue }
              let moved = Waiter(
                slot: old.slot, key: to, width: old.width,
                owner: old.width == 4 ? sampledOwner : 0, objectMask: old.objectMask,
                sleep: old.sleep, ticket: old.ticket)
              // `remove` records the ticket as finished, but a requeued waiter is
              // still live. Move it in the model before appending at the target.
              model.graveyard.removeAll { $0 == old.ticket }
              model.append(moved)
            }
            _ = targetBucket
          } else {
            expected = nil
            let result = queue.requeue(
              from: from, wake: wakeCount, to: to, move: moveCount,
              newOwner: {
                ownerSamples += 1
                return sampledOwner
              }, change: change)
            if result != nil { evaluation.fail("requeue-result-differs") }
          }
        } else {
          expected = nil
          let result = queue.requeue(
            from: from, wake: wakeCount, to: to, move: moveCount,
            newOwner: {
              ownerSamples += 1
              return sampledOwner
            }, change: change)
          if result != nil { evaluation.fail("requeue-result-differs") }
        }
        if ownerSamples != expectedOwnerSamples { evaluation.fail("requeue-owner-samples-differ") }
        finishOperation(expectedEvents, "requeue-events-differ")

      case 3:
        evaluation.edge("op:finish")
        guard let ticket = model.ticketForOperation(operation.a) else {
          evaluation.edge("finish:no-ticket")
          finishOperation([], "finish-events-differ")
          continue
        }
        let reason: WaitEnd = (operation.b & 1) == 0 ? .timeout : .cancelled
        let liveWaiter = model.liveTicket(ticket)
        var expectedEvents: [Event] = []
        if let liveWaiter {
          expectedEvents.append(.ready(ticket, liveWaiter.key, liveWaiter.owner, reason))
        }
        let result = queue.finish(ticket, reason: reason, change: change)
        if result != (liveWaiter != nil) { evaluation.fail("finish-result-differs") }
        if let liveWaiter {
          if reason != .woken { model.snapshots.removeAll { $0.ticket == ticket } }
          _ = model.remove(liveWaiter.slot)
        }
        finishOperation(expectedEvents, "finish-events-differ")

      case 4:
        evaluation.edge("op:arm-sleep")
        let slot = slot(operation.a, count: script.slotCount)
        let timing = deadline(operation.b)
        var nowCount = 0
        var expectedEvents: [Event] = []
        var expectedResult = "invalidArgument"
        if !(0..<script.slotCount).contains(slot) {
          expectedResult = "invalidArgument"
        } else if timing.deadline != .max && timing.now >= timing.deadline {
          expectedResult = "timeout"
        } else if model.live[slot] != nil {
          expectedResult = "badState"
        } else {
          expectedResult = "blocked"
        }
        let result = queue.armSleep(
          slot: slot, deadline: timing.deadline,
          now: {
            nowCount += 1
            return timing.now
          }, change: change)
        switch result {
        case .blocked(let ticket):
          if expectedResult != "blocked" { evaluation.fail("sleep-result-differs") }
          let key = WaitAddress(frame: UInt64(ticket.slot), offset: 1)
          model.append(
            Waiter(slot: ticket.slot, key: key, width: 8, owner: 0, objectMask: 0, sleep: true, ticket: ticket))
          expectedEvents.append(.block(ticket, key, 0))
        case .invalidArgument:
          if expectedResult != "invalidArgument" { evaluation.fail("sleep-result-differs") }
        case .badState:
          if expectedResult != "badState" { evaluation.fail("sleep-result-differs") }
        case .timeout:
          if expectedResult != "timeout" { evaluation.fail("sleep-result-differs") }
        case .fault:
          evaluation.fail("sleep-result-differs")
        }
        let expectsNow = (0..<script.slotCount).contains(slot) && timing.deadline != .max
        if nowCount != (expectsNow ? 1 : 0) { evaluation.fail("sleep-now-count-differs") }
        finishOperation(expectedEvents, "sleep-events-differ")

      case 5:
        evaluation.edge("op:arm-object")
        let slot = slot(operation.a, count: script.slotCount)
        let key = key(operation.b, pageBytes: script.pageBytes)
        let objectMask = mask(operation.c)
        let timing = deadline(operation.b)
        var loadCount = 0
        var nowCount = 0
        var expectedEvents: [Event] = []
        var expectedResult = "invalidArgument"
        var expectedLoads = 0
        var expectedNows = 0

        if !(0..<script.slotCount).contains(slot) || !key.valid(script.pageBytes, 4) || objectMask == 0 {
          expectedResult = "invalidArgument"
        } else {
          expectedLoads = 1
          guard let first = objectLoad(mask: objectMask, flavor: flavor, second: false) else {
            expectedResult = "fault"
            break
          }
          let firstSignals = UInt32(truncatingIfNeeded: first)
          if firstSignals & objectMask != 0 {
            expectedResult = "ready:\(firstSignals)"
          } else {
            if timing.deadline != .max {
              expectedNows = 1
              if timing.now >= timing.deadline { expectedResult = "timeout" }
            }
            if expectedResult == "invalidArgument" {
              if model.live[slot] != nil {
                expectedResult = "badState"
              } else {
                expectedLoads = 2
                guard let second = objectLoad(mask: objectMask, flavor: flavor, second: true) else {
                  expectedResult = "fault"
                  break
                }
                let secondSignals = UInt32(truncatingIfNeeded: second)
                if secondSignals & objectMask != 0 {
                  expectedResult = "ready:\(secondSignals)"
                } else {
                  expectedResult = "blocked"
                }
              }
            }
          }
        }

        let result = queue.armObject(
          slot: slot, key: key, objectMask: objectMask, deadline: timing.deadline,
          load: {
            loadCount += 1
            return objectLoad(mask: objectMask, flavor: flavor, second: loadCount == 2)
          },
          now: {
            nowCount += 1
            return timing.now
          }, change: change)

        switch result {
        case .blocked(let ticket):
          if expectedResult != "blocked" { evaluation.fail("object-arm-result-differs") }
          model.append(
            Waiter(slot: ticket.slot, key: key, width: 4, owner: 0, objectMask: objectMask,
              sleep: false, ticket: ticket))
          expectedEvents.append(.block(ticket, key, 0))
        case .ready(let signals):
          if expectedResult != "ready:\(signals)" { evaluation.fail("object-arm-result-differs") }
        case .invalidArgument:
          if expectedResult != "invalidArgument" { evaluation.fail("object-arm-result-differs") }
        case .badState:
          if expectedResult != "badState" { evaluation.fail("object-arm-result-differs") }
        case .timeout:
          if expectedResult != "timeout" { evaluation.fail("object-arm-result-differs") }
        case .fault:
          if expectedResult != "fault" { evaluation.fail("object-arm-result-differs") }
        }
        if loadCount != expectedLoads { evaluation.fail("object-load-count-differs") }
        if nowCount != expectedNows { evaluation.fail("object-arm-result-differs") }
        finishOperation(expectedEvents, "object-arm-events-differ")

      case 6:
        evaluation.edge("op:wake-object")
        let key = key(operation.b, pageBytes: script.pageBytes)
        let signals = UInt32(truncatingIfNeeded: operation.c)
        var expectedEvents: [Event] = []
        var expectedCount: UInt32?
        var woken: [(SleepTicket, UInt32)] = []
        if key.valid(script.pageBytes, 4) {
          let bucket = model.bucketIndex(key)
          let selected = model.objects(in: bucket, key: key, signals: signals)
          expectedCount = UInt32(selected.count)
          for waiter in selected {
            expectedEvents.append(.ready(waiter.ticket, waiter.key, waiter.owner, .woken))
            woken.append((waiter.ticket, signals))
          }
        }
        let result = queue.wakeObject(key, signals: signals, change: change)
        if result != expectedCount { evaluation.fail("object-wake-result-differs") }
        if expectedCount != nil {
          let bucket = model.bucketIndex(key)
          let selected = model.objects(in: bucket, key: key, signals: signals)
          for waiter in selected {
            model.snapshots.append((waiter.ticket, signals))
            _ = model.remove(waiter.slot)
          }
        }
        for (ticket, signal) in woken {
          if queue.objectWakeSnapshot(ticket) != signal { evaluation.fail("object-snapshot-differs") }
        }
        finishOperation(expectedEvents, "object-wake-events-differ")

      default:
        evaluation.edge("op:snapshot")
        guard let ticket = model.ticketForOperation(operation.a) else {
          evaluation.edge("snapshot:no-ticket")
          finishOperation([], "finish-events-differ")
          continue
        }
        let expected = model.snapshot(for: ticket)
        if queue.objectWakeSnapshot(ticket) != expected {
          evaluation.fail("snapshot-query-differs")
        }
        finishOperation([], "finish-events-differ")
      }

      for (slot, waiter) in model.live {
        if slot != waiter.slot || !queue.issued(waiter.ticket) {
          evaluation.fail("live-ticket-not-issued")
        }
      }
    }
    evaluation.edge("slots:\(model.live.count)")
    evaluation.edge("script-operations:\(script.operations.count)")
    return evaluation
  }

  public static func seeds() -> [[UInt8]] {
    func operation(_ op: UInt8, _ flavor: UInt8, a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(op)
      writer.u8(flavor)
      writer.u64(a)
      writer.u64(b)
      writer.u64(c)
      return writer.bytes
    }
    func script(_ operations: [[UInt8]], shape: UInt8 = 0) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(shape)
      writer.u8(UInt8(operations.count))
      for operation in operations { writer.append(operation) }
      return writer.bytes
    }

    // In the normalized encoding these selector words choose slot 0/1,
    // aligned keys, width 4 or 8 and an infinite deadline. Flavor zero makes
    // the physical word exactly the expected word and object loads quiet.
    let narrowArm = operation(0, 0, a: 0, b: 0, c: 5)
    let narrowArmSlot1 = operation(0, 0, a: 1, b: 0, c: 5)
    let wideArm = operation(0, 0, a: 4 << 16, b: 8 << 8, c: 7)
    let wakeOne = operation(1, 0, a: 0, b: 0, c: 1)
    let timeoutFirst = operation(3, 0, a: 0, b: 0)
    let cancelFirst = operation(3, 0, a: 0, b: 1)
    let moveOne = operation(2, 0, a: 1 << 32, b: 0, c: 8 << 8)
    let sleepArm = operation(4, 0, a: 2, b: 0)
    let objectArm = operation(5, 0, a: 0, b: 0, c: 4)
    let objectWake = operation(6, 0, a: 0, b: 0, c: 4)
    let snapshot = operation(7, 0, a: 0)

    return [
      // One valid narrow wait, one wake, then a stale finish.
      script([narrowArm, wakeOne, timeoutFirst]),
      // A valid wide wait and a cancellation through its live ticket.
      script([wideArm, cancelFirst]),
      // Narrow waiters move to a naturally aligned target; the target key
      // selector differs from the source and both offsets are aligned.
      script([narrowArm, narrowArmSlot1, moveOne, operation(1, 0, a: 0, b: 8 << 8, c: 2)]),
      // Invalid widths, offsets, high expected bits and load faults.
      script([
        operation(0, 0, a: 7 << 16, b: 0, c: 0),
        operation(0, 6, a: 0, b: 0, c: 0),
        operation(0, 0, a: 0, b: 9 << 8, c: 0),
      ]),
      // Priority inheritance: owner 19 matches the canonical waiters-flag
      // word; owner 20 is forged and must be refused.
      script([
        operation(0, 12, a: 4 << 24, b: 0, c: 0),
        operation(0, 12, a: 3 << 24, b: 0, c: 0),
      ], shape: 2),
      // Sleep, object wait, object publication, its snapshot and a stale
      // completion attempt.
      script([sleepArm, objectArm, objectWake, snapshot, cancelFirst], shape: 4),
      // Object signal changes that do not match the mask wake nobody.
      script([objectArm, operation(6, 0, a: 0, b: 0, c: 1)]),
    ]
  }
}
