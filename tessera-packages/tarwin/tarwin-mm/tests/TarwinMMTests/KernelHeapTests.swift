import Foundation
import KCore
@testable import TarwinMM
import Testing

private struct NoInterrupts: KernelInterruptMask, Sendable {
  borrowing func maskInterrupts() {}
  borrowing func restoreInterrupts(_ token: Void) {}
}

private typealias Handle = KernelHeapHandle<NoInterrupts>

/// What the heap's callbacks see: the job charged, and the destroyed objects.
private final class HeapWorld: @unchecked Sendable {
  var job: UInt64 = 7
  var handle: Handle?
  var destroyed: [UInt] = []
  /// Runs for each destroyed object, outside the heap's lock.
  var onDestroy: ((UnsafeMutableRawPointer, UInt64) -> Void)?
}

/// A heap over host memory, at a fixed address, ended with the fixture.
private final class HeapFixture {
  let memory: UnsafeMutableRawPointer
  let heap: UnsafeMutablePointer<KernelHeap<NoInterrupts>>
  let world = HeapWorld()
  let shape: KernelHeapShape
  let handle: Handle

  init?(
    bytes: Int, cpuCount: Int = 1, pageSize: Int = 4_096, objectBytes: Int = 128,
    kernelJob: UInt64 = 0
  ) {
    guard let shape = KernelHeapShape(
      bytes: bytes, cpuCount: cpuCount, pageSize: pageSize, objectBytes: objectBytes)
    else { return nil }
    self.shape = shape
    memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: pageSize)
    heap = .allocate(capacity: 1)
    let environment = KernelAllocatorEnvironment(
      context: UnsafeRawPointer(Unmanaged.passUnretained(world).toOpaque()),
      cpuProvider: { _ in 0 },
      jobProvider: { context in
        Unmanaged<HeapWorld>.fromOpaque(context!).takeUnretainedValue().job
      },
      kernelJob: kernelJob,
      destructor: { context, pointer, type, _ in
        let world = Unmanaged<HeapWorld>.fromOpaque(context!).takeUnretainedValue()
        world.destroyed.append(UInt(bitPattern: pointer))
        world.onDestroy?(pointer, type)
      })
    guard let made = KernelHeap(
      memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes), shape: shape,
      mask: NoInterrupts(), environment: environment)
    else {
      memory.deallocate()
      heap.deallocate()
      return nil
    }
    heap.initialize(to: made)
    handle = Handle(heap)
    world.handle = handle
  }

  deinit {
    heap.deinitialize(count: 1)
    heap.deallocate()
    memory.deallocate()
  }
}

nonisolated(unsafe) private let descriptor = UnsafeRawPointer(bitPattern: 0x1000)!

@Test func kernelHeapShapeDividesTheWholeExtentForEitherPageSize() throws {
  for pageSize in [4_096, 16_384] {
    for pages in [64, 257, 4_096] {
      for cpus in [1, 8] {
        let bytes = pages * pageSize
        let shape = try #require(KernelHeapShape(bytes: bytes, cpuCount: cpus, pageSize: pageSize))
        #expect(shape.totalBytes == bytes)
        #expect(shape.recordBytes % pageSize == 0)
        #expect(shape.smallBytes % pageSize == 0)
        #expect(shape.largeBytes % pageSize == 0)
        #expect(shape.smallBytes > shape.recordBytes / 4)
      }
    }
  }
  // Not an extent a heap fits in.
  #expect(KernelHeapShape(bytes: 4_096 * 3, cpuCount: 1, pageSize: 4_096) == nil)
  #expect(KernelHeapShape(bytes: 4_096 * 64 + 1, cpuCount: 1, pageSize: 4_096) == nil)
  #expect(KernelHeapShape(bytes: 8_192 * 64, cpuCount: 1, pageSize: 8_192) == nil)
  #expect(KernelHeapShape(bytes: 4_096 * 64, cpuCount: 0, pageSize: 4_096) == nil)
}

@Test func kernelHeapRefusesAnExtentThatIsNotItsShape() throws {
  let shape = try #require(KernelHeapShape(bytes: 1 << 20, cpuCount: 1, pageSize: 4_096))
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 4_096)
  defer { memory.deallocate() }
  let environment = KernelAllocatorEnvironment(
    context: nil, cpuProvider: { _ in 0 }, jobProvider: { _ in 0 }, destructor: { _, _, _, _ in })
  func refused(_ extent: UnsafeMutableRawBufferPointer) -> Bool {
    switch KernelHeap(memory: extent, shape: shape, mask: NoInterrupts(), environment: environment) {
    case .some: return false
    case .none: return true
    }
  }
  #expect(refused(UnsafeMutableRawBufferPointer(start: memory, count: (1 << 20) - 4_096)))
  #expect(refused(UnsafeMutableRawBufferPointer(start: memory + 16, count: 1 << 20)))
  #expect(!refused(UnsafeMutableRawBufferPointer(start: memory, count: 1 << 20)))
}

@Test func kernelHeapServesEveryEntryAndChargesTheJob() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20))
  let heap = fixture.handle
  let raw = try #require(heap.allocate(size: 48, alignment: 16, type: 11, flags: .anyContext))
  // §14.3: zero-filled.
  #expect(UnsafeRawBufferPointer(start: raw, count: 48).allSatisfy { $0 == 0 })
  raw.storeBytes(of: 0xAB, as: UInt8.self)
  let grown = try #require(heap.reallocate(raw, size: 5_000, alignment: 16, flags: .anyContext))
  #expect(grown.load(as: UInt8.self) == 0xAB)
  let large = try #require(heap.allocate(size: 100_000, alignment: 16, type: 12, flags: .anyContext))
  large.storeBytes(of: 1, toByteOffset: 99_999, as: UInt8.self)
  let counted = try #require(
    heap.allocateCounted(size: 64, alignment: 16, descriptor: descriptor, type: 13, flags: .anyContext))
  let unique = try #require(
    heap.allocateUnique(size: 64, alignment: 16, descriptor: descriptor, type: 14, flags: .anyContext))
  #expect(heap.charged(job: 7) > 100_000)
  #expect(heap.charged(job: 8) == 0)

  heap.retain(counted)
  heap.release(counted)
  #expect(fixture.world.destroyed.isEmpty)
  heap.release(counted)
  heap.free(unique)
  #expect(fixture.world.destroyed == [UInt(bitPattern: counted), UInt(bitPattern: unique)])
  heap.free(grown)
  heap.free(large)
  #expect(heap.charged(job: 7) == 0)
  // A type identifier of zero is never served (§14.1).
  #expect(heap.allocate(size: 16, alignment: 16, type: 0, flags: .anyContext) == nil)
}

/// The reason destruction runs outside the lock: an object that owns other
/// heap objects lets go of them in its destructor.
@Test func kernelHeapDestructorsReleaseWhatTheirObjectOwned() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20))
  let heap = fixture.handle
  // Type 20 holds, in its first two words, a counted child and a unique one.
  fixture.world.onDestroy = { pointer, type in
    guard type == 20 else { return }
    let words = pointer.assumingMemoryBound(to: UInt.self)
    if let child = UnsafeMutableRawPointer(bitPattern: words[0]) { heap.release(child) }
    if let owned = UnsafeMutableRawPointer(bitPattern: words[1]) { heap.free(owned) }
  }
  func node(child: UnsafeMutableRawPointer?) throws -> UnsafeMutableRawPointer {
    let pointer = try #require(
      heap.allocateCounted(size: 32, alignment: 16, descriptor: descriptor, type: 20, flags: .anyContext))
    let owned = try #require(
      heap.allocateUnique(size: 24, alignment: 16, descriptor: descriptor, type: 21, flags: .anyContext))
    let words = pointer.assumingMemoryBound(to: UInt.self)
    words[0] = UInt(bitPattern: child)
    words[1] = UInt(bitPattern: owned)
    return pointer
  }
  var head: UnsafeMutableRawPointer? = nil
  for _ in 0..<40 { head = try node(child: head) }
  let shared = try #require(head)
  heap.retain(shared)
  heap.release(shared)
  #expect(fixture.world.destroyed.isEmpty)
  heap.release(shared)
  // Forty nodes and the forty unique objects they owned.
  #expect(fixture.world.destroyed.count == 80)
  #expect(Set(fixture.world.destroyed).count == 80)
  #expect(heap.charged(job: 7) == 0)
}

@Test func kernelHeapObjectBeingDestroyedCannotBeRevived() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20))
  let heap = fixture.handle
  let object = try #require(
    heap.allocateCounted(size: 64, alignment: 16, descriptor: descriptor, type: 30, flags: .anyContext))
  let weak = try #require(heap.weakNew(object))
  let second = try #require(heap.weakNew(object))
  var loadedInside: UnsafeMutableRawPointer? = object
  var chargedInside: UInt64 = 0
  fixture.world.onDestroy = { pointer, _ in
    heap.retain(pointer)
    heap.release(pointer)
    heap.free(pointer)
    loadedInside = heap.weakLoad(weak)
    // Dropping the last weak reference while the destructor runs does not
    // let the storage go from under it.
    heap.weakRelease(second)
    chargedInside = heap.charged(job: 7)
    pointer.storeBytes(of: 5, as: UInt64.self)
  }
  heap.release(object)
  #expect(fixture.world.destroyed == [UInt(bitPattern: object)])
  #expect(loadedInside == nil)
  #expect(chargedInside != 0)
  #expect(heap.weakLoad(weak) == nil)
  heap.weakRelease(weak)
  #expect(heap.charged(job: 7) == 0)
  // Released again, the pointer names nothing.
  heap.release(object)
  #expect(fixture.world.destroyed.count == 1)
}

@Test func kernelHeapHoldsFreedMemoryUntilTheQuarantineAdvancesTwice() throws {
  let fixture = try #require(HeapFixture(bytes: 1 << 20))
  let heap = fixture.handle
  var held: [UnsafeMutableRawPointer] = []
  while let pointer = heap.allocate(size: 4_096, alignment: 16, type: 40, flags: .anyContext) {
    held.append(pointer)
  }
  #expect(held.count > 16)
  let addresses = Set(held.map { UInt(bitPattern: $0) })
  for pointer in held { heap.free(pointer) }
  #expect(heap.charged(job: 7) == 0)
  // Freed, and not reusable yet (§14.3).
  #expect(heap.allocate(size: 4_096, alignment: 16, type: 40, flags: .anyContext) == nil)
  heap.advanceQuarantine()
  #expect(heap.allocate(size: 4_096, alignment: 16, type: 40, flags: .anyContext) == nil)
  heap.advanceQuarantine()
  var again = 0
  while let pointer = heap.allocate(size: 4_096, alignment: 16, type: 40, flags: .anyContext) {
    #expect(addresses.contains(UInt(bitPattern: pointer)))
    again += 1
  }
  #expect(again == held.count)
}

/// The kernel around a sleepable allocation: the "pressure thread" frees
/// what the test holds and the grace interval passes while the caller sleeps.
private struct WaitingKernel: ReclamationWaitMachine {
  var tickets = ReclamationTickets()
  var heap: Handle
  var reclaimable: [UnsafeMutableRawPointer]
  var waits = 0

  mutating func reclamationMark() -> UInt64 { tickets.mark() }
  mutating func requestReclamation(since mark: UInt64) -> ReclamationTicket {
    tickets.request(since: mark)
  }
  mutating func waitForReclamation(_ ticket: ReclamationTicket) -> ReclamationWaitOutcome {
    waits += 1
    if reclaimable.isEmpty {
      _ = tickets.answer(through: ticket.number, freed: false)
    } else {
      for pointer in reclaimable { heap.free(pointer) }
      reclaimable.removeAll()
      heap.advanceQuarantine()
      heap.advanceQuarantine()
      _ = tickets.answer(through: ticket.number, freed: true)
    }
    return tickets.outcome(ticket) ?? .interrupted
  }
}

@Test func kernelHeapSleepableAllocationWaitsForReclamationAndAnyContextDoesNot() throws {
  let fixture = try #require(HeapFixture(bytes: 1 << 20))
  let heap = fixture.handle
  var held: [UnsafeMutableRawPointer] = []
  while let pointer = heap.allocate(size: 4_096, alignment: 16, type: 50, flags: .anyContext) {
    held.append(pointer)
  }
  var kernel = WaitingKernel(heap: heap, reclaimable: held)
  // §14.5: AnyContext never sleeps.
  #expect(
    heap.allocate(size: 4_096, alignment: 16, type: 50, flags: .anyContext, waitingOn: &kernel) == nil)
  #expect(kernel.waits == 0)
  // Sleepable waits, and is served from what reclamation freed.
  let served = try #require(
    heap.allocate(size: 4_096, alignment: 16, type: 50, flags: .sleepable, waitingOn: &kernel))
  #expect(kernel.waits == 1)
  #expect(held.contains(served))
  // With nothing left to reclaim the wait ends in failure, not forever.
  while heap.allocate(size: 4_096, alignment: 16, type: 50, flags: .anyContext) != nil {}
  #expect(
    heap.allocate(size: 4_096, alignment: 16, type: 50, flags: .sleepable, waitingOn: &kernel) == nil)
  #expect(kernel.waits == 2)
}

private func fillKernelHeap(
  _ heap: Handle, type: UInt64, size: UInt64 = 4_096, alignment: UInt64 = 16
) -> [UnsafeMutableRawPointer] {
  var held: [UnsafeMutableRawPointer] = []
  while let pointer = heap.allocate(size: size, alignment: alignment, type: type, flags: .anyContext) {
    held.append(pointer)
  }
  return held
}

/// The heap handle is the allocation owner kernel subsystems actually hold,
/// so every object-producing §14.1 entry needs the same reclamation-waiting
/// behavior as raw allocation. These are native-argument forms; reclamation
/// itself runs outside the heap lock inside `WaitingKernel`.
@Test func kernelHeapSleepableCountedAndUniqueEntriesWaitForReclamation() throws {
  let fixture = try #require(HeapFixture(bytes: 1 << 20))
  let heap = fixture.handle
  var kernel = WaitingKernel(heap: heap, reclaimable: fillKernelHeap(heap, type: 52, size: 64))

  #expect(
    heap.allocateCounted(
      size: 64, alignment: 16, descriptor: descriptor, type: 52,
      flags: .anyContext, waitingOn: &kernel) == nil)
  #expect(kernel.waits == 0)
  let counted = try #require(
    heap.allocateCounted(
      size: 64, alignment: 16, descriptor: descriptor, type: 52,
      flags: .sleepable, waitingOn: &kernel))
  #expect(kernel.waits == 1)
  heap.release(counted)
  #expect(fixture.world.destroyed == [UInt(bitPattern: counted)])

  kernel.reclaimable = fillKernelHeap(heap, type: 52, size: 64)
  let unique = try #require(
    heap.allocateUnique(
      size: 64, alignment: 16, descriptor: descriptor, type: 52,
      flags: .sleepable, waitingOn: &kernel))
  #expect(kernel.waits == 2)
  heap.free(unique)
  #expect(fixture.world.destroyed == [UInt(bitPattern: counted), UInt(bitPattern: unique)])
}

/// A sleepable reallocation is atomic at every retry: the failed immediate
/// attempt preserves the old allocation and bytes, while the retry after
/// reclamation copies them into zero-filled replacement storage exactly once.
@Test func kernelHeapSleepableReallocationRetriesAtomicallyAfterReclamation() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20))
  let heap = fixture.handle
  let original = try #require(
    heap.allocate(size: 65_537, alignment: 4_096, type: 60, flags: .anyContext))
  original.storeBytes(of: UInt64(0x5aa5), as: UInt64.self)
  var kernel = WaitingKernel(
    heap: heap,
    reclaimable: fillKernelHeap(heap, type: 60, size: 80_000, alignment: 4_096))
  #expect(!kernel.reclaimable.isEmpty)

  #expect(
    heap.reallocate(original, size: 80_000, alignment: 4_096, flags: .anyContext, waitingOn: &kernel)
      == nil)
  #expect(kernel.waits == 0)
  #expect(original.load(as: UInt64.self) == 0x5aa5)

  let grown = try #require(
    heap.reallocate(original, size: 80_000, alignment: 4_096, flags: .sleepable, waitingOn: &kernel))
  #expect(kernel.waits == 1)
  #expect(grown.load(as: UInt64.self) == 0x5aa5)
  #expect(grown.load(fromByteOffset: 65_537, as: UInt8.self) == 0)
  heap.free(grown)
}

/// Request-shaped entries use the context carried by the request itself:
/// `.anyContext` remains exactly one non-sleeping attempt, while `.sleepable`
/// retries only after the pressure machine frees memory.
@Test func kernelHeapSleepableRequestEntriesUseTheRequestContext() throws {
  let fixture = try #require(HeapFixture(bytes: 1 << 20))
  let heap = fixture.handle
  let immediate = try #require(
    KernelAllocationRequest(size: 4_096, alignment: 16, type: 57, context: .anyContext))
  let sleepable = try #require(
    KernelAllocationRequest(size: 4_096, alignment: 16, type: 57, context: .sleepable))
  var kernel = WaitingKernel(heap: heap, reclaimable: fillKernelHeap(heap, type: 57))

  #expect(heap.allocate(immediate, waitingOn: &kernel) == nil)
  #expect(kernel.waits == 0)
  let raw = try #require(heap.allocate(sleepable, waitingOn: &kernel))
  #expect(kernel.waits == 1)
  heap.free(raw)

  kernel.reclaimable = fillKernelHeap(heap, type: 57)
  let counted = try #require(
    heap.allocateCounted(sleepable, descriptor: descriptor, waitingOn: &kernel))
  #expect(kernel.waits == 2)
  heap.release(counted)

  kernel.reclaimable = fillKernelHeap(heap, type: 57)
  let unique = try #require(
    heap.allocateUnique(sleepable, descriptor: descriptor, waitingOn: &kernel))
  #expect(kernel.waits == 3)
  heap.free(unique)
  #expect(fixture.world.destroyed.count == 2)
}

/// kcore's collections allocate through the heap as any `KernelAllocator`.
@Test func kernelHeapBacksKCoreCollections() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20))
  var heap = fixture.handle
  var vector = KernelVector<UInt64>(typeIdentity: 60)
  for value in 0..<10_000 as Range<UInt64> {
    #expect(vector.append(value, allocator: &heap, context: .anyContext))
  }
  #expect(vector.count == 10_000)
  #expect(vector.element(9_999) == 9_999)
  #expect(heap.charged(job: 7) >= 80_000)
  vector.destroy(allocator: &heap)
  #expect(heap.charged(job: 7) == 0)
}

/// A heap far past what one slab table used to index: every allocation is
/// distinct storage, and the cost of an allocation does not grow with how
/// many objects and zones the heap already holds.
@Test func kernelHeapScaleHundredsOfThousandsOfObjectsAcrossManyZones() throws {
  let fixture = try #require(HeapFixture(bytes: 64 << 20, cpuCount: 4, objectBytes: 48))
  let heap = fixture.handle
  let total = 200_000
  var pointers: [UnsafeMutableRawPointer] = []
  pointers.reserveCapacity(total)
  let clock = ContinuousClock()
  var batches: [Duration] = []
  var batchStart = clock.now
  for index in 0..<total {
    let type = UInt64(1 + index % 500)
    let size = UInt64(16 << (index % 3))
    guard let pointer = heap.allocate(size: size, alignment: 16, type: type, flags: .anyContext) else {
      Issue.record("allocation \(index) of \(total) failed in \(fixture.shape)")
      return
    }
    pointer.storeBytes(of: UInt64(index), as: UInt64.self)
    pointers.append(pointer)
    if (index + 1) % 40_000 == 0 {
      batches.append(clock.now - batchStart)
      batchStart = clock.now
    }
  }
  for (index, pointer) in pointers.enumerated() where index % 997 == 0 {
    #expect(pointer.load(as: UInt64.self) == UInt64(index))
  }
  #expect(Set(pointers.map { UInt(bitPattern: $0) }).count == total)
  let freeStart = clock.now
  for pointer in pointers { heap.free(pointer) }
  let freeTime = clock.now - freeStart
  #expect(heap.charged(job: 7) == 0)
  let nanoseconds = batches.map { Int($0 / .nanoseconds(1)) / 40_000 }
  print("kernel heap scale: allocate ns/op per 40,000 batch \(nanoseconds), "
    + "free ns/op \(Int(freeTime / .nanoseconds(1)) / total), shape \(fixture.shape)")
}

@Test func kernelHeapIsSharedByProcessors() async throws {
  let fixture = try #require(HeapFixture(bytes: 16 << 20, cpuCount: 4))
  let heap = fixture.handle
  let workers = 4
  let rounds = 20_000
  let failures = await withTaskGroup(of: Int.self) { group in
    for worker in 0..<workers {
      group.addTask {
        var failures = 0
        var mine: [UnsafeMutableRawPointer] = []
        for round in 0..<rounds {
          guard let pointer = heap.allocate(
            size: 64, alignment: 16, type: UInt64(70 + worker), flags: .anyContext)
          else {
            failures += 1
            continue
          }
          pointer.storeBytes(of: UInt64(worker << 32 | round), as: UInt64.self)
          mine.append(pointer)
          if mine.count == 64 {
            for (offset, held) in mine.enumerated() {
              if held.load(as: UInt64.self) != UInt64(worker << 32 | (round - 63 + offset)) {
                failures += 1
              }
              heap.free(held)
            }
            mine.removeAll(keepingCapacity: true)
            heap.advanceQuarantine()
          }
        }
        for held in mine { heap.free(held) }
        return failures
      }
    }
    return await group.reduce(0, +)
  }
  #expect(failures == 0)
  #expect(heap.charged(job: 7) == 0)
}

/// Section 14.5, decision MM-220: memory allocated on no job's behalf (the
/// provider answers zero: boot, an interrupt handler, a kernel thread) is
/// charged to the kernel's own job; memory allocated for a job is charged to
/// that job, and each charge goes back to the job that carried it whoever
/// frees the memory.
@Test func kernelHeapChargesTheKernelsOwnJobWhenItActsForNone() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20, kernelJob: 1))
  let heap = fixture.handle
  fixture.world.job = 0
  let own = try #require(heap.allocate(size: 4_000, alignment: 16, type: 21, flags: .anyContext))
  let ownLarge = try #require(
    heap.allocate(size: 100_000, alignment: 16, type: 22, flags: .anyContext))
  let ownCounted = try #require(
    heap.allocateCounted(size: 64, alignment: 16, descriptor: descriptor, type: 23, flags: .anyContext))
  let kernelCharge = heap.charged(job: 1)
  #expect(kernelCharge >= 104_064)
  #expect(heap.charged(job: 7) == 0)

  fixture.world.job = 7
  let theirs = try #require(heap.allocate(size: 4_000, alignment: 16, type: 21, flags: .anyContext))
  #expect(heap.charged(job: 1) == kernelCharge)
  let jobCharge = heap.charged(job: 7)
  #expect(jobCharge >= 4_000)
  // Growing the kernel's memory while a job runs keeps it the kernel's.
  let grown = try #require(heap.reallocate(own, size: 9_000, alignment: 16, flags: .anyContext))
  #expect(heap.charged(job: 7) == jobCharge)
  #expect(heap.charged(job: 1) > kernelCharge)
  // The job's thread frees the kernel's memory; the kernel frees the job's.
  heap.free(grown)
  heap.free(ownLarge)
  heap.release(ownCounted)
  #expect(heap.charged(job: 1) == 0)
  #expect(heap.charged(job: 7) == jobCharge)
  fixture.world.job = 0
  heap.free(theirs)
  #expect(heap.charged(job: 7) == 0)
  // The kernel's job is still there after its charge reached zero.
  let again = try #require(heap.allocate(size: 32, alignment: 16, type: 21, flags: .anyContext))
  #expect(heap.charged(job: 1) >= 32)
  heap.free(again)
}

/// Without a kernel job named, an allocation for no job fails as before.
@Test func kernelHeapWithoutAKernelJobRefusesAnAllocationForNoJob() throws {
  let fixture = try #require(HeapFixture(bytes: 4 << 20))
  fixture.world.job = 0
  #expect(fixture.handle.allocate(size: 32, alignment: 16, type: 21, flags: .anyContext) == nil)
  fixture.world.job = 7
  let pointer = try #require(
    fixture.handle.allocate(size: 32, alignment: 16, type: 21, flags: .anyContext))
  fixture.handle.free(pointer)
}
