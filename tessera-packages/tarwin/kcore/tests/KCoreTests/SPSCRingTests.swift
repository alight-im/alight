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
    var value = 0
    var stalled = false
    while value < total, !stalled {
      var spins = 0
      while !ring.produce(UInt64(value)) {
        spins += 1
        if spins > 20_000_000 {
          stalled = true
          break
        }
      }
      value += 1
    }
    outcome.pointee = stalled ? -1 : value
    group.leave()
  }

  guard let ring = KernelSPSCRing(storage: storage, control: control) else {
    Issue.record("consumer SPSC ring was not initialized")
    group.wait()
    return
  }
  var expected = 0
  var exact = true
  var emptySpins = 0
  while expected < total, emptySpins <= 40_000_000 {
    if let value = ring.consume() {
      exact = exact && value == UInt64(expected)
      expected += 1
      emptySpins = 0
    } else {
      emptySpins += 1
    }
  }
  group.wait()

  // The consumer must observe the producer's one sequence exactly once and
  // in order: no torn slot, no reuse before consumption, no lost publication
  // and no producer or consumer exhaustion timeout.
  #expect(exact && expected == total && producerOutcome.pointee == total)
}
