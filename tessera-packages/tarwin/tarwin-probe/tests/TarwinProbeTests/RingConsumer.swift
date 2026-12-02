import Testing

@testable import TarwinProbe

private func ringConsumerShape(
  capacity: UInt64 = 64, recordBytes: UInt64 = 4
) -> ProbeMapShape {
  ProbeMapShape(kind: .ring, capacity: capacity, elementSize: recordBytes)
}

@Test
func ringConsumerCopiesOneCompleteRecordAndReleasesItsCursor() {
  let shape = ringConsumerShape()
  guard var consumer = ProbeRingConsumer(shape: shape) else {
    Issue.record("valid ring consumer shape rejected")
    return
  }
  var storage = [UInt8](repeating: 0, count: Int(shape.capacity * shape.elementSize))
  storage[0] = 0xde
  storage[1] = 0xad
  storage[2] = 0xbe
  storage[3] = 0xef
  var sinkCount = 0
  var copied = [UInt8]()
  var released: UInt64 = 0
  let result = consumer.step(
    head: 1,
    copyByte: { slot, offset in storage[Int(slot) * 4 + Int(offset)] },
    sink: { count, byte in
      sinkCount += 1
      copied = (0..<count).map { byte($0) }
      return true
    },
    releaseTail: { released = $0 })
  #expect(result == .progress)
  #expect(sinkCount == 1)
  #expect(copied == [0xde, 0xad, 0xbe, 0xef])
  #expect(consumer.consumed == 1)
  #expect(released == 1)
  #expect(
    consumer.step(
      head: 1,
      copyByte: { _, _ in 0 },
      sink: { _, _ in true },
      releaseTail: { _ in }) == .empty)
}

@Test
func ringConsumerBackpressureKeepsTheRecordAndDoesNotReleaseTail() {
  let shape = ringConsumerShape()
  guard var consumer = ProbeRingConsumer(shape: shape) else {
    Issue.record("valid ring consumer shape rejected")
    return
  }
  var releaseCount = 0
  var attempts = 0
  #expect(
    consumer.step(
      head: 1,
      copyByte: { _, _ in 9 },
      sink: { _, _ in
        attempts += 1
        return false
      },
      releaseTail: { _ in releaseCount += 1 }) == .backpressure)
  #expect(attempts == 1)
  #expect(consumer.consumed == 0)
  #expect(releaseCount == 0)
  #expect(
    consumer.step(
      head: 1,
      copyByte: { _, _ in 9 },
      sink: { _, _ in true },
      releaseTail: { _ in releaseCount += 1 }) == .progress)
  #expect(consumer.consumed == 1)
  #expect(releaseCount == 1)
}

@Test
func ringConsumerIncompleteSharedMemoryReadIsInvalidBeforeTheSinkRuns() {
  let shape = ringConsumerShape()
  guard var consumer = ProbeRingConsumer(shape: shape) else {
    Issue.record("valid ring consumer shape rejected")
    return
  }
  var sinkCount = 0
  let result = consumer.step(
    head: 1,
    copyByte: { _, offset in offset == 2 ? nil : UInt8(offset) },
    sink: { _, _ in
      sinkCount += 1
      return true
    },
    releaseTail: { _ in })
  #expect(result == .invalid)
  #expect(sinkCount == 0)
  #expect(consumer.consumed == 0)
  let validAfterMissingByte = consumer.valid
  #expect(!validAfterMissingByte)
  #expect(
    consumer.step(
      head: 1,
      copyByte: { _, _ in 1 },
      sink: { _, _ in true },
      releaseTail: { _ in }) == .invalid)
}

@Test
func ringConsumerRejectsImpossiblyDistantProducerHeadsAndStaysInvalid() {
  let shape = ringConsumerShape()
  guard var consumer = ProbeRingConsumer(shape: shape) else {
    Issue.record("valid ring consumer shape rejected")
    return
  }
  var sinkCount = 0
  #expect(
    consumer.step(
      head: shape.capacity + 1,
      copyByte: { _, _ in 1 },
      sink: { _, _ in
        sinkCount += 1
        return true
      },
      releaseTail: { _ in }) == .invalid)
  #expect(sinkCount == 0)
  #expect(consumer.consumed == 0)
  let validAfterDistantHead = consumer.valid
  #expect(!validAfterDistantHead)
  #expect(
    consumer.step(
      head: 1,
      copyByte: { _, _ in 1 },
      sink: { _, _ in true },
      releaseTail: { _ in }) == .invalid)
  #expect(sinkCount == 0)
}

@Test
func ringConsumerRejectsNonMonotonicProducerHeadsAndStaysInvalid() {
  let shape = ringConsumerShape()
  guard var consumer = ProbeRingConsumer(shape: shape) else {
    Issue.record("valid ring consumer shape rejected")
    return
  }
  #expect(
    consumer.step(
      head: 1,
      copyByte: { _, _ in 1 },
      sink: { _, _ in true },
      releaseTail: { _ in }) == .progress)
  #expect(
    consumer.step(
      head: 0,
      copyByte: { _, _ in 1 },
      sink: { _, _ in true },
      releaseTail: { _ in }) == .invalid)
  let validAfterRewind = consumer.valid
  #expect(!validAfterRewind)
  #expect(
    consumer.step(
      head: 2,
      copyByte: { _, _ in 1 },
      sink: { _, _ in true },
      releaseTail: { _ in }) == .invalid)
}

@Test
func ringConsumerUsesPowerOfTwoSlotsAcrossAWrapBoundary() {
  let shape = ringConsumerShape(capacity: 64, recordBytes: 2)
  guard var consumer = ProbeRingConsumer(shape: shape) else {
    Issue.record("valid ring consumer shape rejected")
    return
  }
  var storage = [UInt8](repeating: 0, count: 128)
  // Consume 63 ordinary records so the next cursor positions itself at the
  // last slot. Record sequence 63 is exactly the wrap-boundary case.
  var sequence: UInt64 = 0
  while sequence < 63 {
    sequence += 1
    #expect(
      consumer.step(
        head: sequence,
        copyByte: { _, _ in 0 },
        sink: { _, _ in true },
        releaseTail: { _ in }) == .progress)
  }
  storage[126] = 7
  storage[127] = 8
  var got = [UInt8]()
  #expect(
    consumer.step(
      head: 64,
      copyByte: { slot, offset in storage[Int(slot) * 2 + Int(offset)] },
      sink: { count, byte in
        got = (0..<count).map { byte($0) }
        return true
      },
      releaseTail: { _ in }) == .progress)
  #expect(got == [7, 8])
  #expect(consumer.consumed == 64)
}

@Test
func ringProducerAndConsumerRoundTripPreservesOrderAndBackpressure() {
  let shape = ringConsumerShape(recordBytes: 2)
  var backing = [UInt8](repeating: 0, count: 128)
  backing.withUnsafeMutableBytes { mem in
    guard var producer = ProbeRingMap(shape: shape, byteQuota: 128, slots: mem),
      var consumer = ProbeRingConsumer(shape: shape)
    else {
      Issue.record("valid producer/consumer pair rejected")
      return
    }
    var tail: UInt64 = 0
    var published: UInt64 = 0
    for sequence: UInt8 in [1, 2] {
      let emitted = producer.emit(
        hook: .tracepoint, bytes: 2, consumed: tail,
        read: { $0 == 0 ? sequence : sequence + 16 },
        publish: { published = $0 })
      #expect(emitted)
    }
    var received = [UInt8]()
    while consumer.consumed < producer.head {
      let result = consumer.step(
        head: published,
        copyByte: { slot, offset in mem[Int(slot) * 2 + Int(offset)] },
        sink: { _, byte in
          received.append(byte(0))
          received.append(byte(1))
          return true
        },
        releaseTail: { tail = $0 })
      #expect(result == .progress)
    }
    #expect(received == [1, 17, 2, 18])
    #expect(tail == 2)
    #expect(producer.dropped == 0)
  }
}

@Test
func ringConsumerRejectsShapesOutsideTheRingContract() {
  for shape in [
    ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 4),
    ringConsumerShape(capacity: 63),
    ringConsumerShape(capacity: 64, recordBytes: 257),
  ] {
    if ProbeRingConsumer(shape: shape) != nil {
      Issue.record("invalid ring consumer shape accepted")
    }
  }
}
