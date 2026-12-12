import KCore
import Testing

private struct VectorTestAllocator: KernelAllocator {
  var liveAllocations = 0
  var allocationCalls = 0
  var failNextAllocation = false

  mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    allocationCalls += 1
    guard !failNextAllocation, size != 0, size <= UInt64(Int.max), alignment <= 1024 else {
      failNextAllocation = false
      return nil
    }
    failNextAllocation = false
    let pointer = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size), alignment: Int(alignment))
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
    liveAllocations += 1
    return pointer
  }

  mutating func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? { nil }

  mutating func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? { nil }

  mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? { nil }

  mutating func free(_ pointer: UnsafeMutableRawPointer) {
    liveAllocations -= 1
    pointer.deallocate()
  }

  mutating func retain(_ pointer: UnsafeMutableRawPointer) {}
  mutating func release(_ pointer: UnsafeMutableRawPointer) {}
  mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? { nil }
  mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? { nil }
  mutating func weakRelease(_ token: UnsafeMutableRawPointer) {}
}

@Test func kernelVectorGrowsPreservesOrderAndReturnsStorage() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0001)
  let initiallyEmpty = vector.isEmpty
  let missingInitial = vector.element(0)
  #expect(initiallyEmpty)
  #expect(missingInitial == nil)

  for value in 0..<9 {
    let appended = vector.append(UInt64(value), allocator: &allocator, context: .anyContext)
    #expect(appended)
  }
  let fullCount = vector.count
  let grownCapacity = vector.capacity
  #expect(fullCount == 9)
  #expect(grownCapacity == 16)
  for value in 0..<9 {
    let readback = vector.element(value)
    #expect(readback == UInt64(value))
  }

  let replaced = vector.replace(4, with: 40)
  let removed = vector.remove(at: 1)
  let afterRemoveCount = vector.count
  #expect(replaced == 4)
  #expect(removed == 1)
  #expect(afterRemoveCount == 8)
  let e0 = vector.element(0)
  let e1 = vector.element(1)
  let e2 = vector.element(2)
  let e3 = vector.element(3)
  let e7 = vector.element(7)
  let pop8 = vector.popLast()
  let pop7 = vector.popLast()
  let afterPopCount = vector.count
  #expect(e0 == 0)
  #expect(e1 == 2)
  #expect(e2 == 3)
  #expect(e3 == 40)
  #expect(e7 == 8)
  #expect(pop8 == 8)
  #expect(pop7 == 7)
  #expect(afterPopCount == 6)

  vector.removeAll()
  let emptyCount = vector.count
  let retainedCapacity = vector.capacity
  let appendedAfterClear = vector.append(99, allocator: &allocator, context: .sleepable)
  let read99 = vector.element(0)
  #expect(emptyCount == 0)
  #expect(retainedCapacity == 16)
  #expect(appendedAfterClear)
  #expect(read99 == 99)

  vector.destroy(allocator: &allocator)
  let destroyedCount = vector.count
  let destroyedCapacity = vector.capacity
  #expect(destroyedCount == 0)
  #expect(destroyedCapacity == 0)
  #expect(allocator.liveAllocations == 0)
}

@Test func kernelVectorAllocationFailureLeavesEveryElementUntouched() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0002)
  allocator.failNextAllocation = true
  let failedAppend = vector.append(1, allocator: &allocator, context: .anyContext)
  let failedCount = vector.count
  let failedCapacity = vector.capacity
  #expect(!failedAppend)
  #expect(failedCount == 0)
  #expect(failedCapacity == 0)
  #expect(allocator.liveAllocations == 0)

  let successfulAppend = vector.append(1, allocator: &allocator, context: .anyContext)
  let read1 = vector.element(0)
  #expect(successfulAppend)
  #expect(read1 == 1)
  vector.destroy(allocator: &allocator)
  vector.destroy(allocator: &allocator)
  #expect(allocator.liveAllocations == 0)
}

@Test func kernelVectorInsertionPreservesOrderAndSwapRemoveUsesTheLastElement() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0003)
  for value in [UInt64(1), 2, 4] {
    let appended = vector.append(value, allocator: &allocator, context: .anyContext)
    #expect(appended)
  }
  let insertedMiddle = vector.insert(3, at: 2, allocator: &allocator, context: .anyContext)
  let insertedFront = vector.insert(0, at: 0, allocator: &allocator, context: .anyContext)
  let endIndex = vector.count
  let insertedEnd = vector.insert(5, at: endIndex, allocator: &allocator, context: .anyContext)
  #expect(insertedMiddle)
  #expect(insertedFront)
  #expect(insertedEnd)
  for index in 0..<6 where vector.element(index) != UInt64(index) {
    Issue.record("ordered insertion mismatch at \(index)")
  }
  let insertedNegative = vector.insert(99, at: -1, allocator: &allocator, context: .anyContext)
  let insertedPastEnd = vector.insert(99, at: 7, allocator: &allocator, context: .anyContext)
  #expect(!insertedNegative)
  #expect(!insertedPastEnd)
  if vector.count != 6 { Issue.record("count after ordered insertion") }

  let removed = vector.swapRemove(at: 1)
  #expect(removed == 1)
  if vector.count != 5 { Issue.record("count after swap removal") }
  // The ordering relaxation is exact and observable: the last element fills
  // the hole, while every other element keeps its position.
  if vector.element(0) != 0 || vector.element(1) != 5 || vector.element(2) != 2
    || vector.element(3) != 3 || vector.element(4) != 4
  {
    Issue.record("swap removal moved the wrong elements")
  }
  let outOfRangeSwapRemoval = vector.swapRemove(at: 5)
  #expect(outOfRangeSwapRemoval == nil)
  vector.destroy(allocator: &allocator)
  #expect(allocator.liveAllocations == 0)
}

@Test func kernelVectorInsertionAndRemovalMatchAnArrayModelUnderChurn() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0004)
  var model: [UInt64] = []
  var nextValue: UInt64 = 0
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  func random() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }

  for step in 0..<800 {
    if model.isEmpty || random() % 5 < 2 {
      let position = Int(random() % UInt64(model.count + 1))
      let inserted = vector.insert(
        nextValue, at: position, allocator: &allocator, context: .anyContext)
      #expect(inserted)
      model.insert(nextValue, at: position)
      nextValue += 1
    } else {
      let position = Int(random() % UInt64(model.count))
      if random() % 2 == 0 {
        let removed = vector.remove(at: position)
        #expect(removed == model[position])
        model.remove(at: position)
      } else {
        let removed = vector.swapRemove(at: position)
        #expect(removed == model[position])
        let last = model.removeLast()
        if position != model.count {
          model[position] = last
        }
      }
    }
    if vector.count != model.count { Issue.record("count mismatch at \(step)") }
    if step % 23 == 0 {
      for index in model.indices where vector.element(index) != model[index] {
        Issue.record("element mismatch at \(step), index \(index)")
      }
    }
  }
  // A controlled drain after the same positional churn transfers the whole
  // population in exact vector order rather than in removal or storage order.
  let outputCapacity = max(1, model.count)
  let output = UnsafeMutablePointer<UInt64>.allocate(capacity: outputCapacity)
  defer { output.deallocate() }
  let drained = unsafe vector.drain(into: output, capacity: model.count)
  #expect(drained == model.count)
  for index in model.indices {
    #expect(output[index] == model[index])
  }
  output.deinitialize(count: model.count)
  if !vector.isEmpty { Issue.record("drained vector not empty") }
  vector.destroy(allocator: &allocator)
  #expect(allocator.liveAllocations == 0)
}

@Test func kernelVectorFailedInsertionGrowthLeavesTheWholeVectorUntouched() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0005)
  let reserved = vector.reserveCapacity(4, allocator: &allocator, context: .anyContext)
  #expect(reserved)
  for value in 0..<4 {
    let appended = vector.append(UInt64(value + 20), allocator: &allocator, context: .anyContext)
    #expect(appended)
  }
  let before = (0..<4).map { vector.element($0) }
  let beforeCount = vector.count
  let beforeCapacity = vector.capacity
  allocator.failNextAllocation = true
  let failedInsertion = vector.insert(99, at: 1, allocator: &allocator, context: .anyContext)
  #expect(!failedInsertion)
  if vector.count != beforeCount || vector.capacity != beforeCapacity {
    Issue.record("failed insertion changed vector state")
  }
  for index in 0..<4 where vector.element(index) != before[index] {
    Issue.record("failed insertion changed element \(index)")
  }
  let recoveredInsertion = vector.insert(99, at: 1, allocator: &allocator, context: .anyContext)
  #expect(recoveredInsertion)
  if vector.element(1) != 99 { Issue.record("recovered insertion misplaced") }
  vector.destroy(allocator: &allocator)
  #expect(allocator.liveAllocations == 0)
}

@Test func kernelVectorDrainTransfersExactOrderedOwnership() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0006)
  for value in [UInt64(11), 22, 33, 44] {
    #expect(vector.append(value, allocator: &allocator, context: .anyContext))
  }
  let output = UnsafeMutablePointer<UInt64>.allocate(capacity: 5)
  defer { output.deallocate() }
  (output + 4).initialize(to: 0xffff)
  defer { (output + 4).deinitialize(count: 1) }

  let short = unsafe vector.drain(into: output, capacity: 3)
  #expect(short == nil)
  #expect(vector.count == 4)
  for index in 0..<4 {
    #expect(vector.element(index) == [UInt64(11), 22, 33, 44][index])
  }

  let drained = unsafe vector.drain(into: output, capacity: 4)
  #expect(drained == 4)
  let emptyAfterDrain = vector.isEmpty
  let retainedCapacity = vector.capacity
  #expect(vector.count == 0)
  #expect(emptyAfterDrain)
  #expect(retainedCapacity >= 4)
  for index in 0..<4 {
    #expect(output[index] == [UInt64(11), 22, 33, 44][index])
  }
  #expect(output[4] == 0xffff)
  output.deinitialize(count: 4)

  // The allocation remains reusable after ownership transfer; draining is a
  // population transition, not destruction of the vector's storage.
  #expect(vector.append(55, allocator: &allocator, context: .anyContext))
  #expect(vector.element(0) == 55)
  vector.destroy(allocator: &allocator)
  #expect(allocator.liveAllocations == 0)
}

@Test func kernelVectorDrainNegativeCapacityAndEmptyVectorChangeNothing() {
  var allocator = VectorTestAllocator()
  var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0007)
  let output = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  defer { output.deallocate() }

  #expect(unsafe vector.drain(into: output, capacity: -1) == nil)
  #expect(unsafe vector.drain(into: output, capacity: 0) == 0)
  let initiallyEmpty = vector.isEmpty
  #expect(initiallyEmpty)

  #expect(vector.append(9, allocator: &allocator, context: .anyContext))
  #expect(unsafe vector.drain(into: output, capacity: -1) == nil)
  #expect(vector.count == 1)
  #expect(vector.element(0) == 9)
  vector.destroy(allocator: &allocator)
  #expect(allocator.liveAllocations == 0)
}
