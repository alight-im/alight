import TarwinObject
import Testing

@testable import TarwinTrace

private func traceTestMemoryObject(
  kind: UInt32 = TarwinKind.memory,
  rights: UInt64 = UserTraceMemoryRights.ringMaximum
) -> UnsafeMutablePointer<ObjectHeader>? {
  let source = KoidSource()
  guard let header = ObjectHeader(
    source: source, ownerJob: 1, kind: kind, maximumRights: rights)
  else { return nil }
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: header)
  return pointer
}

private func destroyTraceTestObject(_ pointer: UnsafeMutablePointer<ObjectHeader>) {
  #expect(pointer.pointee.release() == .destroy)
  pointer.deinitialize(count: 1)
  pointer.deallocate()
}

private final class TraceRingAllocationBox {
  let object: UnsafeMutablePointer<ObjectHeader>
  let storage: RingStorage
  let allocation: UserTraceRingObjectAllocation

  init?(capacity: UInt64 = 64, rights: UInt64 = UserTraceMemoryRights.ringMaximum) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let object = traceTestMemoryObject(rights: rights)
    else { return nil }
    let storage = RingStorage(bytes: bytes)
    guard let allocation = UserTraceRingObjectAllocation(
      header: UnsafePointer(object), region: storage.buffer, capacity: capacity)
    else {
      destroyTraceTestObject(object)
      return nil
    }
    self.object = object
    self.storage = storage
    self.allocation = allocation
  }

  func destroy() {
    destroyTraceTestObject(object)
  }
}

private final class TraceObjectSpaceBox {
  let storage: UnsafeMutableBufferPointer<UserTraceRingObjectEntry>
  let space: UserTraceRingObjectSpace

  init?(entries: Int) {
    let storage = UnsafeMutableBufferPointer<UserTraceRingObjectEntry>.allocate(
      capacity: entries)
    guard let space = UserTraceRingObjectSpace(entries: storage) else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.space = space
  }

  deinit {
    if let base = storage.baseAddress {
      base.deinitialize(count: storage.count)
    }
    storage.deallocate()
  }
}

@Test func userTraceRingObjectAllocationRequiresTheCanonicalMemoryShape() throws {
  let bytes = try #require(UserTraceRingLayout.regionBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes)
  let object = try #require(traceTestMemoryObject())
  defer { destroyTraceTestObject(object) }

  #expect(UserTraceRingObjectAllocation(
    header: UnsafePointer(object), region: storage.buffer, capacity: 64) != nil)
  #expect(UserTraceRingObjectAllocation(
    header: UnsafePointer(object), region: storage.buffer, capacity: 63) == nil)

  let unaligned = UnsafeMutableRawBufferPointer(
    start: storage.buffer.baseAddress! + 16, count: Int(bytes) - 16)
  #expect(UserTraceRingObjectAllocation(
    header: UnsafePointer(object), region: unaligned, capacity: 64) == nil)

  let noWrite = try #require(traceTestMemoryObject(
    rights: UserTraceMemoryRights.ringMaximum & ~TarwinRights.write))
  defer { destroyTraceTestObject(noWrite) }
  #expect(UserTraceRingObjectAllocation(
    header: UnsafePointer(noWrite), region: storage.buffer, capacity: 64) == nil)

  let wrongKind = try #require(traceTestMemoryObject(
    kind: TarwinKind.thread, rights: TarwinRights.validMask))
  defer { destroyTraceTestObject(wrongKind) }
  #expect(UserTraceRingObjectAllocation(
    header: UnsafePointer(wrongKind), region: storage.buffer, capacity: 64) == nil)
}

@Test func userTraceEnableObjectInitializationZeroesBackingAndPublishesAtomicBitmap() throws {
  let storage = RingStorage(bytes: 4096)
  let object = try #require(traceTestMemoryObject(
    rights: UserTraceMemoryRights.enableMaximum))
  defer { destroyTraceTestObject(object) }
  let allocation = try #require(UserTraceEnableObjectAllocation(
    header: UnsafePointer(object), region: storage.buffer, bitmapBytes: 1024))
  let memory = try #require(initializeUserTraceEnableObject(allocation))
  #expect(memory.bitmapBytes == 1024)
  #expect(memory.bitmap.count == 1024)
  #expect(storage.buffer.allSatisfy { $0 == 0 })

  let bitmapMemory = memory.bitmap
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1024 * 8)
  defer { references.deallocate() }
  var writer = try #require(UserTraceEnableBitmap(
    bitmap: bitmapMemory, references: references))
  let categoryEnabled = writer.enable(hash: 7)
  #expect(categoryEnabled)
  #expect(writer.enabled(hash: 7))
  #expect(!storage.buffer.allSatisfy { $0 == 0 })

  let short = UnsafeMutableRawBufferPointer(start: storage.buffer.baseAddress, count: 8)
  #expect(UserTraceEnableObjectAllocation(
    header: UnsafePointer(object), region: short, bitmapBytes: 1024) == nil)
  #expect(UserTraceEnableMemory(region: storage.buffer, bitmapBytes: 12) == nil)
}

@Test func userTraceRingObjectsPublishLookupWithdrawAndReplaceByGeneration() throws {
  let box = try #require(TraceObjectSpaceBox(entries: 4))
  let first = try #require(TraceRingAllocationBox())
  defer { first.destroy() }
  let key = UserTraceThreadKey(slot: 2, koid: 77)

  guard let token = box.space.publish(
    thread: key, process: 55, allocation: first.allocation)
  else {
    Issue.record("first publication refused")
    return
  }
  #expect(token.thread == 77)
  #expect(box.space.activeCount == 1)
  let view = try #require(UserTraceRingView(mapping: first.storage.buffer))
  #expect(view.head() == 0 && view.tail() == 0 && view.dropped == 0)

  guard let found = box.space.association(thread: key) else {
    Issue.record("published association missing")
    return
  }
  #expect(found.token == token)
  #expect(found.process == 55 && found.capacity == 64)
  let wrongKoid = box.space.association(thread: UserTraceThreadKey(slot: 2, koid: 78))
  let missingSlot = box.space.association(slot: 3)
  #expect(wrongKoid == nil)
  #expect(missingSlot == nil)

  let occupied = try #require(TraceRingAllocationBox())
  defer { occupied.destroy() }
  let occupiedPublication = box.space.publish(
    thread: UserTraceThreadKey(slot: 2, koid: 78), process: 55,
    allocation: occupied.allocation)
  #expect(occupiedPublication == nil)

  var stale = token
  stale = UserTraceRingObjectToken(
    slot: token.slot, generation: token.generation + 1, thread: token.thread)
  let staleWithdrawal = box.space.withdraw(stale)
  #expect(staleWithdrawal == nil)

  guard let withdrawal = box.space.withdraw(token) else {
    Issue.record("published object withdrawal missing")
    return
  }
  #expect(withdrawal.thread == 77 && withdrawal.process == 55)
  #expect(withdrawal.header == UnsafePointer(first.object))
  #expect(box.space.activeCount == 0)
  let withdrawnLookup = box.space.association(thread: key)
  #expect(withdrawnLookup == nil)

  let second = try #require(TraceRingAllocationBox())
  defer { second.destroy() }
  guard let replacement = box.space.publish(
    thread: UserTraceThreadKey(slot: 2, koid: 90), process: 55,
    allocation: second.allocation)
  else {
    Issue.record("replacement publication refused")
    return
  }
  #expect(replacement.thread == 90)
  #expect(replacement.generation != token.generation)
  let oldTokenWithdrawal = box.space.withdraw(token)
  let oldThreadWithdrawal = box.space.withdrawThread(UserTraceThreadKey(slot: 2, koid: 77))
  let replacementWithdrawal = box.space.withdrawThread(UserTraceThreadKey(slot: 2, koid: 90))
  #expect(oldTokenWithdrawal == nil)
  #expect(oldThreadWithdrawal == nil)
  #expect(replacementWithdrawal != nil)
  #expect(box.space.activeCount == 0)
}

@Test func userTraceRingPublicationCanonicalizesReusedBackingBeforeAssociation() throws {
  let box = try #require(TraceObjectSpaceBox(entries: 1))
  let allocation = try #require(TraceRingAllocationBox())
  defer { allocation.destroy() }
  #expect(allocation.storage.buffer.allSatisfy { $0 == 0xa5 })
  let key = UserTraceThreadKey(slot: 0, koid: 9)
  guard let token = box.space.publish(
    thread: key, process: 3, allocation: allocation.allocation)
  else {
    Issue.record("canonicalizing publication refused")
    return
  }
  defer {
    if box.space.withdraw(token) == nil {
      Issue.record("publication cleanup withdrawal failed")
    }
  }
  let bytes = try #require(UserTraceRingLayout.regionBytes(capacity: 64))
  #expect(allocation.storage.buffer[0] == 0x54 && allocation.storage.buffer[1] == 0x55)
  #expect(allocation.storage.buffer[2] == 0x54 && allocation.storage.buffer[3] == 0x52)
  #expect(allocation.storage.buffer[16..<Int(bytes)].allSatisfy { $0 == 0 })
}

@Test func userTraceRingObjectSpaceRejectsMalformedThreadKeysAndSlots() throws {
  let box = try #require(TraceObjectSpaceBox(entries: 2))
  let allocation = try #require(TraceRingAllocationBox())
  defer { allocation.destroy() }
  let outOfRangeSlot = box.space.publish(
    thread: UserTraceThreadKey(slot: 2, koid: 1), process: 1,
    allocation: allocation.allocation)
  let zeroKoid = box.space.publish(
    thread: UserTraceThreadKey(slot: 0, koid: 0), process: 1,
    allocation: allocation.allocation)
  let zeroProcess = box.space.publish(
    thread: UserTraceThreadKey(slot: 0, koid: 1), process: 0,
    allocation: allocation.allocation)
  #expect(outOfRangeSlot == nil)
  #expect(zeroKoid == nil)
  #expect(zeroProcess == nil)
  #expect(box.space.activeCount == 0)
}
