import TarwinSync
import Testing

// Tarwin §34 massive-scale conformance over §15's wait-on-address queues:
// thousands of waiters armed at once across thousands of distinct addresses,
// FIFO wake exactness per key at full population, counted wakes exact,
// requeue preserving order at scale, stale tickets completing nothing.
// Host component evidence; the on-target acceptance keys still require
// execution on Tarwin.

private final class WaitFixture {
  let bucketStorage: UnsafeMutableBufferPointer<AddressBucket>
  let sleeperStorage: UnsafeMutableBufferPointer<AddressSleeper>
  let queue: AddressQueue
  // Per-slot completion log: the reason each ticket completed with, in
  // completion order.
  var completions: [(slot: Int, reason: WaitEnd)] = []
  var moves: [(slot: Int, to: WaitAddress)] = []

  init(slots: Int, buckets: Int) {
    bucketStorage = .allocate(capacity: buckets)
    for i in 0..<buckets {
      bucketStorage.baseAddress!.advanced(by: i).initialize(to: AddressBucket())
    }
    sleeperStorage = .allocate(capacity: slots)
    for i in 0..<slots {
      sleeperStorage.baseAddress!.advanced(by: i).initialize(to: AddressSleeper())
    }
    queue = AddressQueue(buckets: bucketStorage, sleepers: sleeperStorage, pageBytes: 4096)!
  }

  func change(_ event: AddressChange) {
    switch event {
    case .block:
      break
    case .move(let ticket, _, let to, _, _):
      moves.append((ticket.slot, to))
    case .ready(let ticket, _, _, let reason):
      completions.append((ticket.slot, reason))
    }
  }

  func teardown() {
    for i in 0..<sleeperStorage.count {
      sleeperStorage.baseAddress!.advanced(by: i).deinitialize(count: 1)
    }
    for i in 0..<bucketStorage.count {
      bucketStorage.baseAddress!.advanced(by: i).deinitialize(count: 1)
    }
    sleeperStorage.deallocate()
    bucketStorage.deallocate()
  }
}

private func key(_ frame: UInt64) -> WaitAddress {
  WaitAddress(frame: frame, offset: 0)
}

@Test func thousandsOfWaitersAcrossThousandsOfAddressesWakeExactly() {
  // Four waiters on each of 2,048 distinct addresses: 8,192 armed waits at
  // once. A counted wake of one per address must complete exactly the
  // first-armed waiter of that key and no waiter of any other key.
  let keys = 2_048
  let perKey = 4
  let fixture = WaitFixture(slots: keys * perKey, buckets: 512)
  var armed = 0
  var tickets = [Int: SleepTicket]()
  for k in 0..<keys {
    for order in 0..<perKey {
      let slot = k * perKey + order
      let result = fixture.queue.arm(
        slot: slot, key: key(UInt64(k) + 1), width: 4, expected: 0, deadline: .max,
        load: { 0 }, now: { 0 }, change: fixture.change)
      guard case .blocked(let ticket) = result else { continue }
      tickets[slot] = ticket
      armed += 1
    }
  }
  #expect(armed == keys * perKey)
  // A wake count of one per key completes exactly one waiter per key — the
  // first armed, in FIFO order — and never touches a neighbor key.
  var wakeFailures = 0
  for k in 0..<keys {
    let woken = fixture.queue.wake(key(UInt64(k) + 1), count: 1, change: fixture.change)
    if woken != 1 { wakeFailures += 1 }
  }
  #expect(wakeFailures == 0)
  #expect(fixture.completions.count == keys)
  var fifoFailures = 0
  var firstWoken = Set<Int>()
  for completion in fixture.completions {
    if completion.reason != .woken { fifoFailures += 1 }
    // The first waiter of one key is slot k * perKey exactly.
    if completion.slot % perKey != 0 { fifoFailures += 1 }
    firstWoken.insert(completion.slot / perKey)
  }
  #expect(fifoFailures == 0)
  #expect(firstWoken.count == keys)
  // The surviving three per key stay queued: draining them in order must
  // yield the exact FIFO remainder of each key.
  fixture.completions.removeAll()
  for k in 0..<keys {
    let woken = fixture.queue.wake(key(UInt64(k) + 1), count: 3, change: fixture.change)
    #expect(woken == 3)
  }
  #expect(fixture.completions.count == keys * (perKey - 1))
  var orderPerKey = [Int: [Int]]()
  for completion in fixture.completions {
    orderPerKey[completion.slot / perKey, default: []].append(completion.slot)
  }
  var remainderFailures = 0
  for (k, slots) in orderPerKey {
    let expectedOrder = [k * perKey + 1, k * perKey + 2, k * perKey + 3]
    if slots != expectedOrder { remainderFailures += 1 }
  }
  #expect(remainderFailures == 0)
  // Every queue position is now empty: a further wake finds no one, and the
  // tickets of the drained waits are stale.
  let after = fixture.queue.wake(key(1), count: 1, change: fixture.change)
  #expect(after == 0)
  if let stale = tickets[0] {
    let staleFinish = fixture.queue.finish(stale, reason: .timeout, change: fixture.change)
    #expect(!staleFinish)
  }
  fixture.teardown()
}

@Test func requeueAtScalePreservesFIFOAndWakesExactly() {
  // 4,096 waiters on one address: requeue wakes 1,024 and moves 3,072 to a
  // second address in exact FIFO order.
  let waiters = 4_096
  let fixture = WaitFixture(slots: waiters, buckets: 256)
  var armed = 0
  for slot in 0..<waiters {
    let result = fixture.queue.arm(
      slot: slot, key: key(7), width: 4, expected: 0, deadline: .max,
      load: { 0 }, now: { 0 }, change: fixture.change)
    if case .blocked = result { armed += 1 }
  }
  #expect(armed == waiters)
  let outcome = fixture.queue.requeue(
    from: key(7), wake: 1_024, to: key(8), move: 3_072, change: fixture.change)
  #expect(outcome != nil)
  #expect(outcome?.woken == 1_024)
  #expect(outcome?.moved == 3_072)
  // The woken are the FIFO head: slots 0..<1024 in arming order.
  var wakeOrder = [Int]()
  for completion in fixture.completions where completion.reason == .woken {
    wakeOrder.append(completion.slot)
  }
  #expect(wakeOrder == [Int](0..<1_024))
  // The moved population kept its order at the target: draining the target
  // key must yield slots 1024..<4096 in exact order.
  fixture.completions.removeAll()
  let drained = fixture.queue.wake(key(8), count: 3_072, change: fixture.change)
  #expect(drained == 3_072)
  var targetOrder = [Int]()
  for completion in fixture.completions where completion.reason == .woken {
    targetOrder.append(completion.slot)
  }
  #expect(targetOrder == [Int](1_024..<4_096))
  // The source key is empty.
  let sourceEmpty = fixture.queue.wake(key(7), count: 1, change: fixture.change)
  #expect(sourceEmpty == 0)
  fixture.teardown()
}

@Test func timeoutAndCancellationAtScaleCompleteEachTicketOnce() {
  // 4,096 sleepers: half ended as timeouts, half cancelled, every ticket
  // exactly once, stale repeats refused.
  let waiters = 4_096
  let fixture = WaitFixture(slots: waiters, buckets: 256)
  var tickets = [SleepTicket?]()
  tickets.reserveCapacity(waiters)
  var armed = 0
  for slot in 0..<waiters {
    let result = fixture.queue.armSleep(
      slot: slot, deadline: .max, now: { 0 }, change: fixture.change)
    if case .blocked(let ticket) = result {
      tickets.append(ticket)
      armed += 1
    } else {
      tickets.append(nil)
    }
  }
  #expect(armed == waiters)
  var finishFailures = 0
  for slot in 0..<waiters {
    guard let ticket = tickets[slot] else { finishFailures += 1; continue }
    let reason: WaitEnd = slot % 2 == 0 ? .timeout : .cancelled
    if !fixture.queue.finish(ticket, reason: reason, change: fixture.change) {
      finishFailures += 1
    }
    // A repeated finish of the same ticket is stale and completes nothing.
    if fixture.queue.finish(ticket, reason: reason, change: fixture.change) {
      finishFailures += 1
    }
  }
  #expect(finishFailures == 0)
  #expect(fixture.completions.count == waiters)
  var timeouts = 0
  var cancels = 0
  var wrongReason = 0
  for completion in fixture.completions {
    let expectTimeout = completion.slot % 2 == 0
    switch completion.reason {
    case .timeout:
      timeouts += 1
      if !expectTimeout { wrongReason += 1 }
    case .cancelled:
      cancels += 1
      if expectTimeout { wrongReason += 1 }
    case .woken:
      wrongReason += 1
    }
  }
  #expect(timeouts == waiters / 2)
  #expect(cancels == waiters / 2)
  #expect(wrongReason == 0)
  // The slots re-arm cleanly after completion: the table is reusable at
  // full population without residue.
  var rearmed = 0
  for slot in 0..<waiters {
    let result = fixture.queue.armSleep(
      slot: slot, deadline: .max, now: { 0 }, change: fixture.change)
    if case .blocked = result { rearmed += 1 }
  }
  #expect(rearmed == waiters)
  fixture.teardown()
}

@Test func objectWaitsAtScaleWakeOnlyOnMatchingSignals() {
  // Thousands of object waiters across hundreds of object keys: a signal
  // publication wakes exactly the armed masks that intersect it, and an
  // unrelated bit wakes no one.
  let keys = 256
  let perKey = 8
  let fixture = WaitFixture(slots: keys * perKey, buckets: 128)
  var armed = 0
  for k in 0..<keys {
    for order in 0..<perKey {
      let slot = k * perKey + order
      // Half of each key's waiters mask bit 0, half mask bit 1.
      let mask: UInt32 = order % 2 == 0 ? 1 : 2
      let result = fixture.queue.armObject(
        slot: slot, key: key(UInt64(k) + 1), objectMask: mask, deadline: .max,
        load: { 0 }, now: { 0 }, change: fixture.change)
      if case .blocked = result { armed += 1 }
    }
  }
  #expect(armed == keys * perKey)
  // Publish bit 0 on a stride of keys: exactly the even-order waiters of
  // those keys wake.
  var wokenTotal: UInt32 = 0
  for k in stride(from: 0, to: keys, by: 2) {
    let woken = fixture.queue.wakeObject(key(UInt64(k) + 1), signals: 1, change: fixture.change)
    wokenTotal += woken ?? 0
  }
  #expect(wokenTotal == UInt32(keys / 2 * (perKey / 2)))
  // The odd-key population and the bit-1 waiters of even keys are untouched:
  // publishing a bit no one masks wakes zero.
  fixture.completions.removeAll()
  let noneWoken = fixture.queue.wakeObject(key(2), signals: 0x80, change: fixture.change)
  #expect(noneWoken == 0)
  #expect(fixture.completions.isEmpty)
  fixture.teardown()
}
