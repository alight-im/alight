import Synchronization
import TarwinProbe
import Testing

// Tarwin §34 massive-scale conformance over §27.2/§32 probe rings: the
// largest ring geometry sustained full across slot reuse, producer refusals
// at exact fullness, consumer backpressure, replacement-owner resumption and
// byte-exact draining in publication order. Host component evidence; the
// on-target acceptance keys still require execution on Tarwin.

private let probeRingScaleCapacity: UInt64 = 65_536
private let probeRingScaleRecordBytes: UInt64 = 256

private func probeRingScaleByte(sequence: UInt64, index: UInt64) -> UInt8 {
  if index < 8 {
    return UInt8((sequence >> (index * 8)) & 0xff)
  }
  return UInt8((sequence &+ index &* 31 &+ (index >> 3)) & 0xff)
}

private func probeRingScaleWord(
  _ memory: UnsafeMutableRawBufferPointer, _ offset: UInt64
) -> UnsafeMutablePointer<Atomic<UInt64>> {
  (memory.baseAddress! + Int(offset)).assumingMemoryBound(to: Atomic<UInt64>.self)
}

private func emitProbeRingScaleRecord(
  _ ring: inout ProbeRingMap,
  head: UnsafeMutablePointer<Atomic<UInt64>>,
  tail: UnsafeMutablePointer<Atomic<UInt64>>,
  sequence: UInt64
) -> Bool {
  ring.emit(
    hook: .audit, bytes: ring.recordBytes,
    consumed: tail.pointee.load(ordering: .acquiring),
    read: { index in probeRingScaleByte(sequence: sequence, index: UInt64(index)) },
    publish: { head.pointee.store($0, ordering: .releasing) })
}

private func consumeOneProbeRingScaleRecord(
  _ view: inout ProbeRingMemoryView,
  expectedSequence: UInt64,
  countFailures: inout Int,
  byteFailures: inout Int,
  accept: Bool = true
) -> ProbeRingConsumeResult {
  view.step(sink: { count, byte in
    if count != probeRingScaleRecordBytes { countFailures += 1 }
    var index: UInt64 = 0
    var exact = true
    while index < probeRingScaleRecordBytes {
      if byte(index) != probeRingScaleByte(sequence: expectedSequence, index: index) {
        exact = false
        break
      }
      index &+= 1
    }
    if !exact { byteFailures += 1 }
    return accept
  })
}

@Test func maximumProbeRingSustainsFullPopulationAcrossWrapAndOwnerReplacement() {
  let shape = ProbeMapShape(
    kind: .ring, capacity: probeRingScaleCapacity, elementSize: probeRingScaleRecordBytes)
  guard let memoryBytes = ProbeRingMemoryLayout.memoryBytes(shape: shape) else {
    Issue.record("maximum probe-ring geometry has no shared-memory layout")
    return
  }
  let memory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(memoryBytes), alignment: 4096)
  defer { memory.deallocate() }
  guard initializeProbeRingMemory(memory, shape: shape),
    let slots = probeRingMemorySlots(memory, shape: shape),
    var ring = ProbeRingMap(shape: shape, byteQuota: UInt64(slots.count), slots: slots),
    var firstView = ProbeRingMemoryView(mapping: memory, shape: shape)
  else {
    Issue.record("maximum probe-ring geometry did not initialize")
    return
  }
  let head = probeRingScaleWord(memory, ProbeRingMemoryLayout.headOffset)
  let tail = probeRingScaleWord(memory, ProbeRingMemoryLayout.tailOffset)

  // Fill the largest ring exactly once. Every accepted record carries its
  // sequence number in canonical little-endian order and a position-dependent
  // pattern in the rest of the maximum-size record.
  var emitFailures = 0
  var sequence: UInt64 = 0
  while sequence < probeRingScaleCapacity {
    if !emitProbeRingScaleRecord(&ring, head: head, tail: tail, sequence: sequence) {
      emitFailures += 1
    }
    sequence &+= 1
  }
  #expect(emitFailures == 0)
  #expect(ring.head == probeRingScaleCapacity)
  #expect(head.pointee.load(ordering: .acquiring) == probeRingScaleCapacity)
  #expect(tail.pointee.load(ordering: .acquiring) == 0)

  // At exact fullness another record is a bounded drop: it neither publishes
  // nor overwrites the oldest live record.
  let refusedBeforeDrain = emitProbeRingScaleRecord(
    &ring, head: head, tail: tail, sequence: probeRingScaleCapacity)
  #expect(!refusedBeforeDrain)
  #expect(ring.dropped == 1)
  #expect(ring.head == probeRingScaleCapacity)
  #expect(head.pointee.load(ordering: .acquiring) == probeRingScaleCapacity)

  // Backpressure copies but does not consume the first complete record. The
  // retry below must observe exactly the same bytes.
  var countFailures = 0
  var byteFailures = 0
  let backpressured = consumeOneProbeRingScaleRecord(
    &firstView, expectedSequence: 0, countFailures: &countFailures,
    byteFailures: &byteFailures, accept: false)
  #expect(backpressured == .backpressure)
  #expect(firstView.consumed == 0)
  #expect(firstView.tail() == 0)

  // Drain half the full ring through the first service owner.
  let half = probeRingScaleCapacity / 2
  var firstDrained: UInt64 = 0
  var consumeFailures = 0
  while firstDrained < half {
    let result = consumeOneProbeRingScaleRecord(
      &firstView, expectedSequence: firstDrained, countFailures: &countFailures,
      byteFailures: &byteFailures)
    if result != .progress { consumeFailures += 1 }
    firstDrained &+= 1
  }
  #expect(consumeFailures == 0)
  #expect(firstView.consumed == half)
  #expect(firstView.tail() == half)

  // A replacement service owner resumes at the shared tail rather than
  // replaying the half-population already released. The older view is not
  // used again; production ownership is one consumer lineage over the shared
  // memory.
  guard var replacement = ProbeRingMemoryView(mapping: memory, shape: shape) else {
    Issue.record("replacement maximum probe-ring consumer did not initialize")
    return
  }
  #expect(replacement.consumed == half)
  #expect(replacement.head() == probeRingScaleCapacity)
  #expect(replacement.tail() == half)

  // Produce half a ring of new records. Their slots wrap onto the entries the
  // first owner released, returning the maximum ring to exact fullness while
  // preserving the older half still live in the second half of the ring.
  var refillFailures = 0
  while sequence < probeRingScaleCapacity + half {
    if !emitProbeRingScaleRecord(&ring, head: head, tail: tail, sequence: sequence) {
      refillFailures += 1
    }
    sequence &+= 1
  }
  #expect(refillFailures == 0)
  #expect(ring.head == probeRingScaleCapacity + half)
  #expect(head.pointee.load(ordering: .acquiring) == probeRingScaleCapacity + half)
  #expect(tail.pointee.load(ordering: .acquiring) == half)

  // With every slot live again, the next emission is refused and the ring's
  // drop accounting advances without disturbing publication state.
  let refusedWhenRefilled = emitProbeRingScaleRecord(
    &ring, head: head, tail: tail, sequence: sequence)
  #expect(!refusedWhenRefilled)
  #expect(ring.dropped == 2)
  #expect(ring.head == probeRingScaleCapacity + half)
  #expect(head.pointee.load(ordering: .acquiring) == probeRingScaleCapacity + half)

  // Drain the complete full-after-wrap population. Publication order crosses
  // the physical slot boundary: first the remaining original half, then the
  // replacement records that reused the ring's first half.
  var replacementDrained: UInt64 = 0
  while replacementDrained < probeRingScaleCapacity {
    let expected = half + replacementDrained
    let result = consumeOneProbeRingScaleRecord(
      &replacement, expectedSequence: expected, countFailures: &countFailures,
      byteFailures: &byteFailures)
    if result != .progress { consumeFailures += 1 }
    replacementDrained &+= 1
  }
  #expect(consumeFailures == 0)
  #expect(countFailures == 0)
  #expect(byteFailures == 0)
  #expect(replacement.consumed == probeRingScaleCapacity + half)
  #expect(replacement.tail() == probeRingScaleCapacity + half)
  #expect(replacement.head() == replacement.tail())
  #expect(replacement.step(sink: { _, _ in true }) == .empty)

  // The drained ring accepts again at the slot sequence's next position. This
  // final record proves the full-population test did not leave producer or
  // consumer cursors wedged at the physical end of the ring.
  let acceptedAfterDrain = emitProbeRingScaleRecord(
    &ring, head: head, tail: tail, sequence: sequence)
  #expect(acceptedAfterDrain)
  #expect(ring.head == probeRingScaleCapacity + half + 1)
  let finalDrain = consumeOneProbeRingScaleRecord(
    &replacement, expectedSequence: sequence, countFailures: &countFailures,
    byteFailures: &byteFailures)
  #expect(finalDrain == .progress)
  #expect(replacement.consumed == probeRingScaleCapacity + half + 1)
  #expect(countFailures == 0)
  #expect(byteFailures == 0)
}
