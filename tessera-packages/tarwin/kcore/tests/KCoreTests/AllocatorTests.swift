import KCore
import Testing

private struct RecordingAllocator: KernelAllocator {
  let objectPointer = UnsafeMutableRawPointer(bitPattern: 0x1000)!
  let tokenPointer = UnsafeMutableRawPointer(bitPattern: 0x2000)!

  var raw: (size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext)?
  var counted: (size: UInt64, alignment: UInt64, descriptor: UInt, type: UInt64, flags: KernelAllocationContext)?
  var unique: (size: UInt64, alignment: UInt64, descriptor: UInt, type: UInt64, flags: KernelAllocationContext)?
  var grown: (pointer: UInt, size: UInt64, alignment: UInt64, flags: KernelAllocationContext)?

  mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    raw = (size, alignment, type, flags)
    return objectPointer
  }

  mutating func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    counted = (size, alignment, UInt(bitPattern: descriptor), type, flags)
    return objectPointer
  }

  mutating func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    unique = (size, alignment, UInt(bitPattern: descriptor), type, flags)
    return objectPointer
  }

  mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    grown = (UInt(bitPattern: pointer), size, alignment, flags)
    return objectPointer
  }

  mutating func free(_ pointer: UnsafeMutableRawPointer) {}
  mutating func retain(_ pointer: UnsafeMutableRawPointer) {}
  mutating func release(_ pointer: UnsafeMutableRawPointer) {}
  mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    tokenPointer
  }
  mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    token == tokenPointer ? objectPointer : nil
  }
  mutating func weakRelease(_ token: UnsafeMutableRawPointer) {}
}

@Test func allocationRequestValidationFailsClosed() {
  #expect(KernelAllocationRequest(size: 0, alignment: 16, type: 7, context: .sleepable) == nil)
  #expect(KernelAllocationRequest(size: 16, alignment: 24, type: 7, context: .sleepable) == nil)
  #expect(KernelAllocationRequest(size: 16, alignment: 16, type: 0, context: .sleepable) == nil)
  #expect(KernelAllocationRequest(size: 16, alignment: 16, type: 7, context: .sleepable) != nil)
}

@Test func allocationRequestsForwardTheExactSection14EntryFields() throws {
  var allocator = RecordingAllocator()
  let request = try #require(
    KernelAllocationRequest(size: 96, alignment: 16, type: 0xfeed_0001, context: .anyContext))
  #expect(allocator.allocate(request) == allocator.objectPointer)
  #expect(allocator.raw?.size == 96)
  #expect(allocator.raw?.alignment == 16)
  #expect(allocator.raw?.type == 0xfeed_0001)
  #expect(allocator.raw?.flags == .anyContext)

  let descriptor = try #require(UnsafeRawPointer(bitPattern: 0x3000))
  #expect(allocator.allocateCounted(request, descriptor: descriptor) == allocator.objectPointer)
  #expect(allocator.counted?.descriptor == UInt(bitPattern: descriptor))
  #expect(allocator.counted?.type == request.type)
  #expect(allocator.counted?.flags == .anyContext)

  #expect(allocator.allocateUnique(request, descriptor: descriptor) == allocator.objectPointer)
  #expect(allocator.unique?.descriptor == UInt(bitPattern: descriptor))
  #expect(allocator.unique?.type == request.type)
  #expect(allocator.unique?.flags == .anyContext)
}

@Test func allocatorEntryPointSurfaceCoversSection14Operations() throws {
  var allocator = RecordingAllocator()
  let object = allocator.objectPointer
  #expect(
    allocator.allocate(size: 32, alignment: 8, type: 9, flags: .sleepable) == object)
  #expect(
    allocator.reallocate(object, size: 64, alignment: 16, flags: .anyContext) == object)
  #expect(allocator.grown?.pointer == UInt(bitPattern: object))
  #expect(allocator.grown?.size == 64)
  #expect(allocator.grown?.alignment == 16)
  #expect(allocator.grown?.flags == .anyContext)

  let createdToken = allocator.weakNew(object)
  let token = try #require(createdToken)
  #expect(token == allocator.tokenPointer)
  let loaded = allocator.weakLoad(token)
  #expect(loaded == object)
  allocator.retain(object)
  allocator.release(object)
  allocator.weakRelease(token)
  allocator.free(object)
}
