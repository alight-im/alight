import Synchronization
import TarwinIPC
import Testing

// Tarwin §34 massive-scale conformance over §32's ring population: the
// maximum 65,536-entry ring filled to its exact capacity and drained in
// order, and index wraparound exact over hundreds of thousands of pushes.
// Host component evidence; the on-target acceptance keys still require
// execution on Tarwin.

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

private func sequencedRecord(_ sequence: UInt64) -> RingRecord {
  var record = RingRecord()
  record.words[0] = UInt32(truncatingIfNeeded: sequence)
  record.words[1] = UInt32(truncatingIfNeeded: sequence >> 32)
  for word in 2..<8 {
    record.words[word] = UInt32(truncatingIfNeeded: sequence &+ UInt64(word))
  }
  return record
}

private func sequenceOf(_ record: RingRecord) -> UInt64 {
  UInt64(record.words[0]) | UInt64(record.words[1]) << 32
}

@Test func maximumRingSustainsItsFullPopulationInOrder() {
  let count: UInt32 = 65_536
  let memory = RingMemory(count: count)
  guard var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true),
    var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
  else {
    Issue.record("maximum ring endpoints refused")
    return
  }
  // Fill the ring to its exact §32 maximum population.
  var pushed: UInt64 = 0
  while pushed < UInt64(count) {
    guard case .transferred = producer.push(sequencedRecord(pushed)) else { break }
    pushed += 1
  }
  #expect(pushed == UInt64(count))
  // A full ring reports wait rather than dropping or overwriting.
  let overflowStep = producer.push(sequencedRecord(pushed))
  #expect(overflowStep == .wait)
  // Drain: every record in exact push order, payload words intact.
  var popped: UInt64 = 0
  var record = RingRecord()
  var intact = true
  while popped < UInt64(count) {
    guard case .transferred = consumer.pop(into: &record) else { break }
    if sequenceOf(record) != popped { intact = false }
    if record.words[7] != UInt32(truncatingIfNeeded: popped &+ 7) { intact = false }
    popped += 1
  }
  #expect(popped == UInt64(count))
  #expect(intact)
  let emptyStep = consumer.pop(into: &record)
  #expect(emptyStep == .wait)
}

@Test func ringWraparoundStaysExactOverHundredsOfThousandsOfTransfers() {
  let count: UInt32 = 1_024
  let memory = RingMemory(count: count)
  guard var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true),
    var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
  else {
    Issue.record("ring endpoints refused")
    return
  }
  // Stream with the ring half full: the free-running indices wrap the
  // 32-bit and the ring-capacity boundaries' arithmetic hundreds of times,
  // and order must survive every one.
  var nextPush: UInt64 = 0
  var nextPop: UInt64 = 0
  for _ in 0..<512 {
    guard case .transferred = producer.push(sequencedRecord(nextPush)) else {
      Issue.record("prime push refused")
      return
    }
    nextPush += 1
  }
  var record = RingRecord()
  var failures = 0
  let iterations = 400_000
  for _ in 0..<iterations {
    guard case .transferred = consumer.pop(into: &record) else { failures += 1; continue }
    if sequenceOf(record) != nextPop { failures += 1 }
    nextPop += 1
    guard case .transferred = producer.push(sequencedRecord(nextPush)) else {
      failures += 1
      continue
    }
    nextPush += 1
  }
  #expect(failures == 0)
  // Drain the tail: the exact continuation, nothing duplicated or lost.
  var tail = 0
  while case .transferred = consumer.pop(into: &record) {
    #expect(sequenceOf(record) == nextPop)
    nextPop += 1
    tail += 1
  }
  #expect(tail == 512)
  #expect(nextPop == nextPush)
}

@Test func ringPopulationBoundariesAreExactAcrossTheSpecRange() {
  // Every power-of-two ring size in the §32 range fills to exactly its own
  // population: small rings are not overcounted and large ones not cut short.
  for count: UInt32 in [64, 128, 256, 512, 1_024, 2_048, 4_096, 8_192, 16_384, 32_768, 65_536] {
    let memory = RingMemory(count: count)
    guard var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true),
      var consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)
    else {
      Issue.record("ring endpoints refused")
      return
    }
    var pushed: UInt64 = 0
    while case .transferred = producer.push(sequencedRecord(pushed)) {
      pushed += 1
      if pushed > UInt64(count) { break }
    }
    #expect(pushed == UInt64(count))
    var record = RingRecord()
    var popped: UInt64 = 0
    while case .transferred = consumer.pop(into: &record) {
      #expect(sequenceOf(record) == popped)
      popped += 1
    }
    #expect(popped == UInt64(count))
  }
}
