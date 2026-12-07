import Foundation
import KCore
import Testing

private func allocateSPSCControl() -> (storage: UnsafeMutableRawBufferPointer, control: KernelSPSCRingControl)? {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: KernelSPSCRing<UInt64>.controlBytes,
    alignment: KernelSPSCRing<UInt64>.controlAlignment)
  guard let control = KernelSPSCRing<UInt64>.initializeControl(storage) else {
    storage.deallocate()
    return nil
  }
  return (storage, control)
}

@Test func spscRingControlFormationValidatesPinnedStorageGeometry() {
  let short = UnsafeMutableRawBufferPointer.allocate(
    byteCount: KernelSPSCRing<UInt64>.controlBytes - 1,
    alignment: KernelSPSCRing<UInt64>.controlAlignment)
  #expect(KernelSPSCRing<UInt64>.initializeControl(short) == nil)
  short.deallocate()

  let backing = UnsafeMutableRawBufferPointer.allocate(
    byteCount: KernelSPSCRing<UInt64>.controlBytes + 1,
    alignment: KernelSPSCRing<UInt64>.controlAlignment)
  if let base = backing.baseAddress {
    let unaligned = UnsafeMutableRawBufferPointer(
      start: base.advanced(by: 1), count: KernelSPSCRing<UInt64>.controlBytes)
    #expect(KernelSPSCRing<UInt64>.initializeControl(unaligned) == nil)
  }
  backing.deallocate()

  guard let allocation = allocateSPSCControl() else {
    Issue.record("SPSC control storage was not initialized")
    return
  }
  defer {
    KernelSPSCRing<UInt64>.deinitializeControl(allocation.control)
    allocation.storage.deallocate()
  }
  #expect(allocation.control.producer.pointee.loadRelaxed() == 0)
  #expect(allocation.control.consumer.pointee.loadRelaxed() == 0)
}

@Test func spscRingPreservesFIFOAcrossFullEmptyAndWrappedPositions() {
  let capacity = 8
  guard let allocation = allocateSPSCControl() else {
    Issue.record("SPSC control storage was not initialized")
    return
  }
  let elements = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
  elements.initialize(repeating: 0)
  defer {
    KernelSPSCRing<UInt64>.deinitializeControl(allocation.control)
    allocation.storage.deallocate()
    elements.deallocate()
  }
  guard let ring = KernelSPSCRing(storage: elements, control: allocation.control) else {
    Issue.record("SPSC ring was not initialized")
    return
  }

  var exact = true
  exact = exact && ring.capacity == capacity
  exact = exact && ring.availableToProduce() == capacity
  exact = exact && ring.availableToConsume() == 0
  exact = exact && ring.consume() == nil
  for value in 0..<capacity {
    exact = exact && ring.produce(UInt64(value))
  }
  exact = exact && !ring.produce(99)
  exact = exact && ring.availableToProduce() == 0
  exact = exact && ring.availableToConsume() == capacity
  for expected in 0..<capacity {
    exact = exact && ring.consume() == UInt64(expected)
  }
  exact = exact && ring.consume() == nil

  // Drive the monotonic positions through several wraps of the slot array:
  // each batch is half full, so FIFO order and exact emptiness are observable
  // without depending on how many times the positions have wrapped.
  for round in 0..<40 {
    for index in 0..<4 {
      exact = exact && ring.produce(UInt64(round * 4 + index))
    }
    for index in 0..<4 {
      exact = exact && ring.consume() == UInt64(round * 4 + index)
    }
  }
  exact = exact && ring.consume() == nil
  exact = exact && ring.availableToConsume() == 0
  exact = exact && ring.availableToProduce() == capacity
  #expect(exact)
}

@Test func spscRingBatchesPublishAndConsumeExactPrefixesAcrossWrap() {
  let capacity = 8
  guard let allocation = allocateSPSCControl() else {
    Issue.record("SPSC control storage was not initialized")
    return
  }
  let elements = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
  elements.initialize(repeating: 0)
  let input = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 10)
  input.initialize(repeating: 0)
  let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 10)
  output.initialize(repeating: 0xff)
  defer {
    KernelSPSCRing<UInt64>.deinitializeControl(allocation.control)
    allocation.storage.deallocate()
    elements.deallocate()
    input.deallocate()
    output.deallocate()
  }
  guard let ring = KernelSPSCRing(storage: elements, control: allocation.control),
    let inputBase = input.baseAddress, let outputBase = output.baseAddress
  else {
    Issue.record("SPSC batch fixture was not initialized")
    return
  }
  func source(_ count: Int) -> UnsafeBufferPointer<UInt64> {
    UnsafeBufferPointer(start: inputBase, count: count)
  }
  func destination(_ count: Int) -> UnsafeMutableBufferPointer<UInt64> {
    UnsafeMutableBufferPointer(start: outputBase, count: count)
  }
  func fillInput(_ values: [UInt64]) {
    for index in values.indices { inputBase[index] = values[index] }
  }
  var exact = true

  fillInput([0, 1, 2, 3, 4])
  exact = exact && ring.produceBatch(source(5)) == 5
  fillInput([5, 6, 7, 8])
  // Only three slots remain. The batch must publish exactly that prefix and
  // leave the excess input unrepresented rather than dropping or reordering it.
  exact = exact && ring.produceBatch(source(4)) == 3
  exact = exact && ring.availableToConsume() == capacity
  exact = exact && ring.availableToProduce() == 0

  for index in 0..<10 { outputBase[index] = 0xff }
  exact = exact && ring.consumeBatch(into: destination(6)) == 6
  for index in 0..<6 { exact = exact && outputBase[index] == UInt64(index) }
  exact = exact && outputBase[6] == 0xff
  exact = exact && ring.availableToConsume() == 2

  for index in 0..<10 { outputBase[index] = 0xff }
  exact = exact && ring.consumeBatch(into: destination(8)) == 2
  exact = exact && outputBase[0] == 6 && outputBase[1] == 7 && outputBase[2] == 0xff
  exact = exact && ring.consumeBatch(into: destination(8)) == 0

  // Wrap both monotonic positions around the slot array. One older element
  // remains when a seven-element batch exactly fills the ring behind it.
  fillInput([10, 11, 12])
  exact = exact && ring.produceBatch(source(3)) == 3
  exact = exact && ring.consume() == 10 && ring.consume() == 11
  fillInput([20, 21, 22, 23, 24, 25, 26])
  exact = exact && ring.produceBatch(source(7)) == 7
  exact = exact && ring.availableToProduce() == 0
  let expected: [UInt64] = [12, 20, 21, 22, 23, 24, 25, 26]
  for index in 0..<10 { outputBase[index] = 0xff }
  exact = exact && ring.consumeBatch(into: destination(8)) == 8
  for index in expected.indices { exact = exact && outputBase[index] == expected[index] }
  exact = exact && outputBase[8] == 0xff
  exact = exact && ring.availableToConsume() == 0
  exact = exact && ring.availableToProduce() == capacity
  #expect(exact)
}

@Test func spscRingConcurrentProducerAndConsumerExchangeAnExactSequence() {
  let capacity = 64
  let total = 20_000
  guard let allocation = allocateSPSCControl() else {
    Issue.record("SPSC control storage was not initialized")
    return
  }
  let elements = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
  elements.initialize(repeating: 0)
  defer {
    KernelSPSCRing<UInt64>.deinitializeControl(allocation.control)
    allocation.storage.deallocate()
    elements.deallocate()
  }

  let control = allocation.control
  nonisolated(unsafe) let storage = elements
  let producerOutcome = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  producerOutcome.initialize(to: 0)
  defer { producerOutcome.deallocate() }
  nonisolated(unsafe) let outcome = producerOutcome
  let group = DispatchGroup()
  group.enter()

  Thread.detachNewThread {
    guard let ring = KernelSPSCRing(storage: storage, control: control) else {
      outcome.pointee = -1
      group.leave()
      return
    }
    let batch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 17)
    batch.initialize(repeating: 0)
    defer { batch.deallocate() }
    guard let batchBase = batch.baseAddress else {
      outcome.pointee = -1
      group.leave()
      return
    }
    var value = 0
    var stalled = false
    var spins = 0
    while value < total, !stalled {
      let desired = min(1 + value % 17, total - value)
      for index in 0..<desired { batchBase[index] = UInt64(value + index) }
      let written = ring.produceBatch(UnsafeBufferPointer(start: batchBase, count: desired))
      if written == 0 {
        spins += 1
        stalled = spins > 20_000_000
      } else {
        spins = 0
        value += written
      }
    }
    outcome.pointee = stalled ? -1 : value
    group.leave()
  }

  guard let ring = KernelSPSCRing(storage: storage, control: control) else {
    Issue.record("consumer SPSC ring was not initialized")
    group.wait()
    return
  }
  let batch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 19)
  batch.initialize(repeating: 0)
  defer { batch.deallocate() }
  guard let batchBase = batch.baseAddress else {
    Issue.record("consumer batch storage was not initialized")
    group.wait()
    return
  }
  var expected = 0
  var exact = true
  var emptySpins = 0
  while expected < total, emptySpins <= 40_000_000 {
    let room = min(19, total - expected)
    let consumed = ring.consumeBatch(
      into: UnsafeMutableBufferPointer(start: batchBase, count: room))
    if consumed == 0 {
      emptySpins += 1
    } else {
      for index in 0..<consumed {
        exact = exact && batchBase[index] == UInt64(expected + index)
      }
      expected += consumed
      emptySpins = 0
    }
  }
  group.wait()

  // The consumer must observe the producer's one sequence exactly once and
  // in order: no torn slot, no reuse before consumption, no lost publication
  // and no producer or consumer exhaustion timeout.
  #expect(exact && expected == total && producerOutcome.pointee == total)
}
