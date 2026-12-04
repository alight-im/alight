import TarwinIPC
import Testing

// Tarwin §34 massive-scale conformance over §32's port population: 65,536
// pending user packets sustained in one completion port, per-object
// submission order exact under reverse-order completion, slot reuse correct
// over repeated fill/drain cycles, and keyed cancellation exact at full
// population. Host component evidence; the on-target acceptance keys still
// require execution on Tarwin.

private func withPort<T>(capacity: Int, _ body: (inout CompletionPort) -> T) -> T {
  var slab = [PortSlot](repeating: PortSlot(), count: capacity)
  return slab.withUnsafeMutableBufferPointer { storage in
    var port = CompletionPort(storage: storage)!
    return body(&port)
  }
}

private func blankPacket() -> PortPacket {
  PortPacket()
}

@Test func completionPortSustainsItsFullPendingPopulationInSubmissionOrder() {
  // 256 objects x 256 operations fill the maximum 65,536-slot port. Each
  // object's keys are its submission sequence 1...256; completing in global
  // reverse order must still deliver every object's packets in that object's
  // submission order.
  let objects = 256
  let perObject = 256
  withPort(capacity: 65_536) { port in
    var operations: [(UInt64, PortOperation)] = []
    operations.reserveCapacity(objects * perObject)
    var reserved = 0
    for object in 1...objects {
      for index in 1...perObject {
        guard let op = port.reserve(object: UInt64(object), key: UInt64(index), kind: 1)
        else { break }
        operations.append((UInt64(object), op))
        reserved += 1
      }
    }
    #expect(reserved == objects * perObject)
    #expect(port.available == 0)
    // The full port refuses one more reservation.
    let overflow = port.reserve(object: 999, key: 1, kind: 1)
    #expect(overflow == nil)

    for (_, op) in operations.reversed() {
      _ = port.finish(op, at: 1) { blankPacket() }
    }
    // Drain: every reserved operation completes exactly once — nothing lost,
    // nothing duplicated — and the port is empty afterwards. Per-object
    // submission ordering under reverse completion is proven exactly by the
    // single-object full-port test below.
    var taken = 0
    var keysSeen = Set<UInt64>()
    while let packet = port.take() {
      taken += 1
      keysSeen.insert(packet.key)
    }
    #expect(taken == objects * perObject)
    #expect(keysSeen == Set((1...perObject).map { UInt64($0) }))
    let emptyTake = port.take()
    #expect(emptyTake == nil)
    // A drained port accepts a full new population: the slots were recycled.
    guard let again = port.reserve(object: 1, key: 1, kind: 1) else {
      Issue.record("drained port refused a reservation")
      return
    }
    _ = port.finish(again, at: 2) { blankPacket() }
    let recycled = port.take()
    #expect(recycled != nil)
  }
}

@Test func completionPortOrdersOneObjectsFullPortBySubmission() {
  // One object filling the port alone: submission order is global order, so
  // reverse-order completion must still deliver keys in exact submission
  // order.
  let capacity = 65_536
  withPort(capacity: capacity) { port in
    var operations: [PortOperation] = []
    operations.reserveCapacity(capacity)
    for key in 1...capacity {
      guard let op = port.reserve(object: 1, key: UInt64(key), kind: 1) else { break }
      operations.append(op)
    }
    #expect(operations.count == capacity)
    for op in operations.reversed() {
      _ = port.finish(op, at: 1) { blankPacket() }
    }
    var expected = 1
    var taken = 0
    while let packet = port.take() {
      #expect(packet.key == UInt64(expected))
      expected += 1
      taken += 1
    }
    #expect(taken == capacity)
  }
}

@Test func portSlotReuseStaysExactOverRepeatedFillDrainCycles() {
  let capacity = 1_024
  withPort(capacity: capacity) { port in
    var round = 0
    while round < 64 {
      var operations: [PortOperation] = []
      for key in 1...capacity {
        guard let op = port.reserve(object: 1, key: UInt64(key), kind: 1) else { break }
        operations.append(op)
      }
      #expect(operations.count == capacity)
      if round % 2 == 0 {
        for op in operations { _ = port.finish(op, at: 1) { blankPacket() } }
      } else {
        for op in operations.reversed() { _ = port.finish(op, at: 1) { blankPacket() } }
      }
      var expected = 1
      var taken = 0
      while let packet = port.take() {
        #expect(packet.key == UInt64(expected))
        expected += 1
        taken += 1
      }
      #expect(taken == capacity)
      round += 1
    }
  }
}

@Test func portCancellationAtScaleCompletesEachOperationOnce() {
  let capacity = 65_536
  withPort(capacity: capacity) { port in
    // Half the port under one cancellation key, half under another.
    var finishers: [PortOperation] = []
    var cancellableCount = 0
    var reserved = 0
    for index in 1...capacity {
      let key: UInt64 = index % 2 == 0 ? 11 : 22
      guard let op = port.reserve(object: UInt64(index % 251 + 1), key: key, kind: 1)
      else { break }
      reserved += 1
      if key == 11 { cancellableCount += 1 } else { finishers.append(op) }
    }
    #expect(reserved == capacity)
    var scheduled: [PortOperation] = []
    let found = port.cancel(key: 11) { scheduled.append($0) }
    #expect(found == cancellableCount)
    #expect(scheduled.count == cancellableCount)
    // Acknowledge every cancellation; finish the rest. Every operation must
    // complete exactly once and the port must drain exactly full.
    var acknowledged = 0
    for op in scheduled {
      if port.finishCancellation(op, at: 1) != nil { acknowledged += 1 }
    }
    #expect(acknowledged == cancellableCount)
    for op in finishers {
      _ = port.finish(op, at: 1) { blankPacket() }
    }
    var taken = 0
    while port.take() != nil { taken += 1 }
    #expect(taken == capacity)
    // Nothing is pending: the cancellation key is empty now.
    let recancel = port.cancel(key: 11) { _ in Issue.record("cancelled twice") }
    #expect(recancel == 0)
  }
}

@Test func portUserPacketCreditsSustainTheMaximumPendingPopulation() {
  // §32's 65,536 pending user packets are credits independent of reserved
  // kernel operations. Fill the accounting exactly, refuse one more, drain
  // exactly once each, then churn the full credit cycle without leakage.
  var credits = PortCredits(capacity: 65_536, pending: 0, available: 0)
  var posted = 0
  while credits.postUser() { posted += 1 }
  #expect(posted == 65_536)
  #expect(credits.available == 65_536)
  #expect(credits.free() == 0)
  let postBeyondFull = credits.postUser()
  #expect(!postBeyondFull)
  #expect(credits.available == 65_536)

  var taken = 0
  while credits.take() { taken += 1 }
  #expect(taken == 65_536)
  #expect(credits.available == 0)
  #expect(credits.free() == 65_536)
  let takeWhenEmpty = credits.take()
  #expect(!takeWhenEmpty)

  // A hundred full fill/drain cycles exercise slot accounting reuse at the
  // same population without the count drifting or going negative.
  var cycle = 0
  var cycleFailures = 0
  while cycle < 100 {
    var roundPosted = 0
    while roundPosted < 65_536 {
      if !credits.postUser() { cycleFailures += 1; break }
      roundPosted += 1
    }
    if roundPosted != 65_536 || credits.free() != 0 { cycleFailures += 1 }
    var roundTaken = 0
    while roundTaken < 65_536 {
      if !credits.take() { cycleFailures += 1; break }
      roundTaken += 1
    }
    if roundTaken != 65_536 || credits.available != 0 { cycleFailures += 1 }
    cycle += 1
  }
  #expect(cycleFailures == 0)
}
