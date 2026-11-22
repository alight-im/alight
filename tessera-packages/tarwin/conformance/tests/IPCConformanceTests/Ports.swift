import Synchronization
import TarwinIPC
import Testing

// Section 34 "Objects and IPC": port and ring semantics (§10.5, §16.3) and
// cancellation, exercised through the completion port and the shared ring
// exactly as the system-call providers drive them. Host component evidence;
// the on-target acceptance keys still require execution on Tarwin.

/// One page of ring header followed by the submission and completion arrays.
private final class RingMemory: @unchecked Sendable {
  private let raw: UnsafeMutableRawPointer
  private let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(count: UInt32) {
    let bytes = Int(RingFormat.records) + 2 * Int(count) * 64
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(64, ordering: .relaxed)
  }

  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
}

private func withPort(capacity: Int, _ body: (inout CompletionPort) -> Void) {
  var slab = [PortSlot](repeating: PortSlot(), count: capacity)
  slab.withUnsafeMutableBufferPointer { storage in
    var port = CompletionPort(storage: storage)!
    body(&port)
  }
}

private func result(_ value: UInt64) -> PortPacket {
  var packet = PortPacket()
  packet.result0 = value
  return packet
}

private func key(_ record: RingRecord) -> UInt64 {
  UInt64(record.words[0]) | UInt64(record.words[1]) << 32
}

@Test func completionsOfOneObjectArriveInSubmissionOrder() {
  withPort(capacity: 16) { port in
    // Three operations on one object and one on another. The backends
    // finish in the reverse of submission order.
    let first = port.reserve(object: 7, key: 1, kind: 1)!
    let second = port.reserve(object: 7, key: 2, kind: 1)!
    let third = port.reserve(object: 7, key: 3, kind: 1)!
    let other = port.reserve(object: 8, key: 4, kind: 1)!

    let value1 = port.finish(third, at: 1) { result(30) }
    #expect(value1 == 0)
    let value2 = port.take()
    #expect(value2 == nil)
    let value3 = port.finish(second, at: 2) { result(20) }
    #expect(value3 == 0)
    let value4 = port.take()
    #expect(value4 == nil)
    // Another object is not held back by this one.
    let value5 = port.finish(other, at: 3) { result(40) }
    #expect(value5 == 1)
    let value6 = port.take()?.key
    #expect(value6 == 4)
    // The head completes: all three become deliverable, in order.
    let value7 = port.finish(first, at: 4) { result(10) }
    #expect(value7 == 3)
    let value8 = port.take()?.result0
    #expect(value8 == 10)
    let value9 = port.take()?.result0
    #expect(value9 == 20)
    let value10 = port.take()?.result0
    #expect(value10 == 30)
    let value11 = port.take()
    #expect(value11 == nil)
  }
}

@Test func everySubmissionYieldsExactlyOneTerminalCompletion() {
  withPort(capacity: 8) { port in
    let operation = port.reserve(object: 1, key: 5, kind: 1)!
    let value12 = port.finish(operation, at: 1) { result(1) }
    #expect(value12 == 1)
    // A backend that reports twice does not produce a second completion.
    let value13 = port.finish(operation, at: 2) { result(2) }
    #expect(value13 == 0)
    let value14 = port.take()?.result0
    #expect(value14 == 1)
    let value15 = port.take()
    #expect(value15 == nil)
  }
}

@Test func cancellationByKeyCompletesEachPendingOperationOnceAsCancelled() {
  withPort(capacity: 8) { port in
    let kept = port.reserve(object: 1, key: 10, kind: 1)!
    let a = port.reserve(object: 2, key: 11, kind: 1)!
    let b = port.reserve(object: 3, key: 11, kind: 1)!

    var scheduled: [PortOperation] = []
    let value16 = port.cancel(key: 11) { scheduled.append($0) }
    #expect(value16 == 2)
    #expect(scheduled == [a, b])
    // Cancelling again finds nothing still pending under that key.
    let value17 = port.cancel(key: 11) { _ in Issue.record("cancelled twice") }
    #expect(value17 == 0)

    // The backends acknowledge. A result that raced with the cancellation
    // is not committed: the completion reports the cancellation.
    var committed = false
    for operation in scheduled {
      _ = port.finish(operation, at: 1) {
        committed = true
        return result(99)
      }
    }
    #expect(!committed)
    let first = port.take()
    let second = port.take()
    #expect(first?.key == 11 && second?.key == 11)
    #expect(first?.error != 0 && second?.error != 0)
    #expect(first?.error == second?.error)
    let value18 = port.take()
    #expect(value18 == nil)

    // The operation under another key is untouched and completes normally.
    let value19 = port.finish(kept, at: 2) { result(7) }
    #expect(value19 == 1)
    let normal = port.take()
    #expect(normal?.key == 10 && normal?.error == 0 && normal?.result0 == 7)
  }
}

@Test func portCapacityBoundsHeldCompletionsAndIsReturnedWhenTheyAreRead() {
  withPort(capacity: 4) { port in
    var operations: [PortOperation] = []
    while let operation = port.reserve(object: UInt64(operations.count + 1), key: 1, kind: 1) {
      operations.append(operation)
    }
    #expect(!operations.isEmpty)
    // Full: neither a submission nor a user post is admitted, and nothing
    // already admitted is displaced.
    let value20 = port.post(PortPacket())
    #expect(!value20)
    for operation in operations { _ = port.finish(operation, at: 1) { result(1) } }
    let value21 = port.available
    #expect(value21 == operations.count)
    let value22 = port.reserve(object: 99, key: 1, kind: 1)
    #expect(value22 == nil)
    // Reading one completion frees room for exactly one more.
    let value23 = port.take()
    #expect(value23 != nil)
    let value24 = port.reserve(object: 99, key: 1, kind: 1)
    #expect(value24 != nil)
    let value25 = port.reserve(object: 98, key: 1, kind: 1)
    #expect(value25 == nil)
  }
}

@Test func fullCompletionRingHoldsCompletionsInTheKernelAndLosesNothing() {
  let count: UInt32 = 64
  let memory = RingMemory(count: count)
  var producer = RingEndpoint(fresh: memory.view, completion: true, producer: true)!
  var consumer = RingEndpoint(fresh: memory.view, completion: true, producer: false)!
  let total = 3 * Int(count)
  withPort(capacity: total) { port in
    // Far more completions than the ring has entries, all on one object.
    for index in 0..<total {
      let operation = port.reserve(object: 1, key: UInt64(index + 1), kind: 1)!
      _ = port.finish(operation, at: UInt64(index)) { result(UInt64(index)) }
    }
    var published = 0
    while case .transferred = port.publishNext(to: &producer) { published += 1 }
    // The ring took what fits; the rest stays in the port.
    #expect(published == Int(count))
    let value26 = port.available
    #expect(value26 == total - published)
    let value27 = port.publishNext(to: &producer)
    #expect(value27 == .wait)

    // The consumer reads entirely from shared memory; each record it
    // consumes lets the kernel publish the next held completion.
    var next: UInt64 = 1
    var record = RingRecord()
    while next <= UInt64(total) {
      guard case .transferred = consumer.pop(into: &record) else {
        Issue.record("completion \(next) was lost")
        return
      }
      #expect(key(record) == next)
      next += 1
      _ = port.acknowledgeConsumed(from: &producer) { _ in }
      _ = port.publishNext(to: &producer)
    }
    let value28 = consumer.pop(into: &record)
    #expect(value28 == .wait)
    let value29 = port.available
    #expect(value29 == 0)
  }
}

@Test func ringGeometryAcceptsOnlyPowersOfTwoInTheSpecRange() {
  func accepted(_ count: UInt32) -> Bool {
    let memory = RingMemory(count: max(count, 128))
    memory.view[2].store(count, ordering: .relaxed)
    return RingEndpoint(fresh: memory.view, completion: false, producer: true) != nil
  }
  #expect(accepted(64))
  #expect(accepted(128))
  #expect(!accepted(32))
  #expect(!accepted(96))
  #expect(!accepted(0))
}

@Test func submissionRingBackpressureAndHostilePeerCursor() {
  let memory = RingMemory(count: 64)
  var user = RingEndpoint(fresh: memory.view, completion: false, producer: true)!
  var kernel = RingEndpoint(fresh: memory.view, completion: false, producer: false)!
  var record = RingRecord()

  // An empty submission ring gives the kernel nothing to consume.
  let value30 = kernel.pop(into: &record)
  #expect(value30 == .wait)
  var accepted: UInt32 = 0
  while true {
    record.words[0] = accepted
    guard case .transferred = user.push(record) else { break }
    accepted += 1
  }
  #expect(accepted == 64)
  // Records come out in the order they were submitted.
  for expected in 0..<accepted {
    guard case .transferred = kernel.pop(into: &record) else {
      Issue.record("submission \(expected) missing")
      return
    }
    #expect(record.words[0] == expected)
  }
  let value31 = kernel.pop(into: &record)
  #expect(value31 == .wait)

  // User space moves its producer cursor backwards: the kernel refuses the
  // ring from then on instead of reading records that were never written.
  memory.view[Int(RingFormat.requestProducer) / 4].store(3, ordering: .sequentiallyConsistent)
  let value32 = kernel.pop(into: &record)
  #expect(value32 == .invalidPeer)
  let value33 = kernel.pop(into: &record)
  #expect(value33 == .invalidPeer)
}
