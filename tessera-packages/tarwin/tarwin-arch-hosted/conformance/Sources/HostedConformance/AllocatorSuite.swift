import KCore
import TarwinMM

// The Allocator suite (Tarwin.md section 34.1) executed on the hosted
// machine. The cases drive TarwinMM's production allocator and heap, not a
// model of them: fixed caller-owned backing stands in for the boot-reserved
// kernel extent, exactly as the kernel composition supplies it. Each case
// emits the one behavior row its acceptance definition requires.

/// Fixed-memory fixture for the complete allocator surface. The allocator
/// borrows every byte; the fixture keeps the backing alive for the case.
private final class HostedKernelAllocatorFixture {
  let smallMemory: UnsafeMutableRawPointer
  let slabMemory: UnsafeMutablePointer<HeapSlab>
  let cacheLineMemory: UnsafeMutablePointer<CacheLine>
  let cacheObjectMemory: UnsafeMutablePointer<UInt>
  let largeMemory: UnsafeMutableRawPointer
  let largeSlotMemory: UnsafeMutablePointer<LargeAllocationSlot>
  let objectMemory: UnsafeMutablePointer<AllocatorObject>
  let chargeMemory: UnsafeMutablePointer<JobChargeSlot>
  let weakMemory: UnsafeMutablePointer<KernelAllocatorWeakToken>
  var allocator: TarwinKernelAllocator

  init?(smallBytes: Int = 8_192, largeBytes: Int = 1 << 20) {
    smallMemory = UnsafeMutableRawPointer.allocate(byteCount: smallBytes, alignment: 4_096)
    slabMemory = UnsafeMutablePointer<HeapSlab>.allocate(capacity: 16)
    cacheLineMemory = UnsafeMutablePointer<CacheLine>.allocate(capacity: 4)
    cacheObjectMemory = UnsafeMutablePointer<UInt>.allocate(capacity: 16)
    largeMemory = UnsafeMutableRawPointer.allocate(byteCount: largeBytes, alignment: 4_096)
    largeSlotMemory = UnsafeMutablePointer<LargeAllocationSlot>.allocate(capacity: 16)
    objectMemory = UnsafeMutablePointer<AllocatorObject>.allocate(capacity: 128)
    chargeMemory = UnsafeMutablePointer<JobChargeSlot>.allocate(capacity: 16)
    weakMemory = UnsafeMutablePointer<KernelAllocatorWeakToken>.allocate(capacity: 8)

    let backing = KernelAllocatorBacking(
      smallStorage: UnsafeMutableRawBufferPointer(start: smallMemory, count: smallBytes),
      smallMetadata: UnsafeMutableBufferPointer(start: slabMemory, count: 16),
      cacheLines: UnsafeMutableBufferPointer(start: cacheLineMemory, count: 4),
      cacheObjects: UnsafeMutableBufferPointer(start: cacheObjectMemory, count: 16),
      largeMemory: UnsafeMutableRawBufferPointer(start: largeMemory, count: largeBytes),
      largeSlots: UnsafeMutableBufferPointer(start: largeSlotMemory, count: 16),
      objectSlots: UnsafeMutableBufferPointer(start: objectMemory, count: 128),
      chargeSlots: UnsafeMutableBufferPointer(start: chargeMemory, count: 16),
      weakTokenSlots: UnsafeMutableBufferPointer(start: weakMemory, count: 8))
    guard let allocator = TarwinKernelAllocator(
      backing: backing,
      cpuCount: 1, linesPerCPU: 4, capacityPerLine: 4,
      largePageSize: 4_096,
      environment: KernelAllocatorEnvironment(
        cpuProvider: { _ in 0 },
        jobProvider: { _ in 9 },
        kernelJob: 1,
        destructor: { _, _, _, _ in }))
    else {
      smallMemory.deallocate()
      slabMemory.deallocate()
      cacheLineMemory.deallocate()
      cacheObjectMemory.deallocate()
      largeMemory.deallocate()
      largeSlotMemory.deallocate()
      objectMemory.deallocate()
      chargeMemory.deallocate()
      weakMemory.deallocate()
      return nil
    }
    self.allocator = allocator
  }

  deinit {
    smallMemory.deallocate()
    slabMemory.deallocate()
    cacheLineMemory.deallocate()
    cacheObjectMemory.deallocate()
    largeMemory.deallocate()
    largeSlotMemory.deallocate()
    objectMemory.deallocate()
    chargeMemory.deallocate()
    weakMemory.deallocate()
  }
}

private func allocatorBehaviorOutcome(
  _ behavior: String, _ holds: Bool, pass: String, fail: String
) -> HostedCaseOutcome {
  let row = "allocator-behavior\t\(behavior)\t\(holds ? "completed-passed" : "completed-failed")"
  return holds ? .passed(pass, rows: [row]) : .failed(fail, rows: [row])
}

/// Type isolation is proved by both directions: after the quarantine grace
/// interval a type-91 slot is not reissued as type 92, while the same type
/// can reuse it. Reuse in the wrong type is the cross-type mixture section
/// 14 forbids; reuse in the right type shows the test did not merely exhaust
/// memory.
private func allocatorTypeIsolationHolds() -> Bool {
  guard let fixture = HostedKernelAllocatorFixture() else { return false }
  guard let first = fixture.allocator.allocate(size: 48, alignment: 16, type: 91, flags: .anyContext),
    let second = fixture.allocator.allocate(size: 48, alignment: 16, type: 91, flags: .anyContext),
    first != second
  else { return false }

  fixture.allocator.free(first)
  guard let batch = fixture.allocator.beginSmallQuarantine(),
    fixture.allocator.completeSmallQuarantine(batch)
  else { return false }

  guard let otherType = fixture.allocator.allocate(
    size: 48, alignment: 16, type: 92, flags: .anyContext)
  else { return false }
  let wrongTypeKeptOut = otherType != first
  fixture.allocator.free(otherType)

  // Small allocations are fronted by the per-CPU cache, so the quarantined
  // slot is not the next one its type hands out: the cache's own slots come
  // first, and the freed slot surfaces once a refill carries it into the
  // cache. Reuse is proved by allocating until it reappears, freeing every
  // non-match at once so nothing here exhausts the fixture. The bound is the
  // cache drain plus one refilled line: memory the grace interval released
  // must reappear within it, memory it did not release never can.
  var sameTypeReused = false
  for _ in 0..<16 {
    guard let sameType = fixture.allocator.allocate(
      size: 48, alignment: 16, type: 91, flags: .anyContext)
    else { return false }
    if sameType == first { sameTypeReused = true }
    fixture.allocator.free(sameType)
    if sameTypeReused { break }
  }
  fixture.allocator.free(second)
  return wrongTypeKeptOut && sameTypeReused
}

/// One-slot arenas make zeroing and quarantine exact: the only slot cannot
/// be reissued before the completed grace interval, and when it is reissued
/// every payload byte is zero again.
private func allocatorZeroingAndQuarantineHold() -> Bool {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1_024, alignment: 1_024)
  memory.initializeMemory(as: UInt8.self, repeating: 0xff, count: 1_024)
  defer { memory.deallocate() }
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: 1)
  return slabStorage.withUnsafeMutableBufferPointer { slabs in
    let storage = UnsafeMutableRawBufferPointer(start: memory, count: 1_024)
    guard var arena = HeapArena(storage: storage, metadata: slabs, policy: .noHardwareTags),
      arena.provision(typeID: 77, sizeClass: 64, slots: 1),
      let first = arena.allocate(size: 48, alignment: 16, typeID: 77)
    else { return false }

    var initiallyZero = true
    for offset in 0..<48 {
      if first.load(fromByteOffset: offset, as: UInt8.self) != 0 { initiallyZero = false }
      first.storeBytes(of: 0xa5, toByteOffset: offset, as: UInt8.self)
    }
    guard initiallyZero, arena.free(first) else { return false }

    // The sole slot is pending quarantine, so an immediate retry has no
    // memory to hand out even though the slab is otherwise present.
    let premature = arena.allocate(size: 48, alignment: 16, typeID: 77)
    guard premature == nil, let batch = arena.beginQuarantine(),
      arena.completeQuarantine(batch),
      let again = arena.allocate(size: 48, alignment: 16, typeID: 77)
    else { return false }

    var zeroedOnReuse = again == first
    if zeroedOnReuse {
      for offset in 0..<48 where again.load(fromByteOffset: offset, as: UInt8.self) != 0 {
        zeroedOnReuse = false
      }
    }
    _ = arena.free(again)
    return zeroedOnReuse
  }
}

/// A behavioral memory-tag model: granule tags are the ones the production
/// heap stores through MemoryTagPlatform, and access follows the synchronous
/// MTE rule. An untagged access is the heap's own unchecked access.
private final class HostedTaggedMemoryModel {
  private var granules: [UInt: UInt8] = [:]
  private var draws: [UInt8]
  private var next = 0

  init(draws: [UInt8]) { self.draws = draws }

  func draw() -> UInt8 {
    defer { next += 1 }
    return draws[next % draws.count]
  }

  func store(_ address: UInt, _ length: UInt, _ tag: UInt8) {
    guard address % HeapTags.granuleBytes == 0,
      length % HeapTags.granuleBytes == 0, length != 0, tag < 16
    else { return }
    var granule = address
    while granule < address + length {
      granules[granule] = tag
      granule += HeapTags.granuleBytes
    }
  }

  func accessAllowed(_ pointer: UnsafeMutableRawPointer, length: UInt) -> Bool {
    let presented = UInt(bitPattern: pointer)
    let untagged = HeapTags.untag(presented)
    if presented == untagged { return true }
    var granule = untagged & ~(HeapTags.granuleBytes - 1)
    while granule < untagged + length {
      if (granules[granule] ?? 0) != HeapTags.tagOf(presented) { return false }
      granule += HeapTags.granuleBytes
    }
    return true
  }
}

private func untaggedHeapAddress(_ pointer: UnsafeMutableRawPointer) -> UInt {
  HeapTags.untag(UInt(bitPattern: pointer))
}

/// Synchronous tagging carries the allocation in memory, retags on free and
/// makes the old pointer fault while the reissued pointer is valid. The
/// exact tag values are the platform's draws; the behavior checked here is
/// the access rule, never a chosen constant.
private func allocatorTaggingHolds() -> Bool {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1_024, alignment: 1_024)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 1_024)
  defer { memory.deallocate() }
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: 1)
  let model = HostedTaggedMemoryModel(draws: [5, 6, 9, 11])
  return slabStorage.withUnsafeMutableBufferPointer { slabs in
    let storage = UnsafeMutableRawBufferPointer(start: memory, count: 1_024)
    guard var arena = HeapArena(
      storage: storage, metadata: slabs, policy: .synchronousMTE,
      randomTag: { model.draw() }, storeTag: { model.store($0, $1, $2) }),
      arena.provision(typeID: 78, sizeClass: 32, slots: 2),
      let first = arena.allocate(size: 20, alignment: 16, typeID: 78),
      let second = arena.allocate(size: 20, alignment: 16, typeID: 78)
    else { return false }

    let bothReachable = model.accessAllowed(first, length: 32)
      && model.accessAllowed(second, length: 32)
    let distinct = untaggedHeapAddress(first) != untaggedHeapAddress(second)
    guard bothReachable, distinct, arena.free(first) else { return false }
    let oldPointerFaults = !model.accessAllowed(first, length: 1)
    guard let again = arena.allocate(size: 20, alignment: 16, typeID: 78) else { return false }
    let reused = untaggedHeapAddress(again) == untaggedHeapAddress(first)
    let newPointerValid = model.accessAllowed(again, length: 32)
    let retiredPointerStillFaults = !model.accessAllowed(first, length: 1)
    _ = arena.free(again)
    _ = arena.free(second)
    return oldPointerFaults && reused && newPointerValid && retiredPointerStillFaults
  }
}

private func allocatorZeroTagQuarantineHolds() -> Bool {
  allocatorZeroingAndQuarantineHold() && allocatorTaggingHolds()
}

/// Failure behavior: invalid shapes fail before allocation, exhaustion is a
/// clean nil in either context rather than a partial allocation or sleep
/// fabricated inside the entry, and externally completed reclamation makes a
/// later sleepable retry succeed.
private func allocatorFailureBehaviorHolds() -> Bool {
  guard let fixture = HostedKernelAllocatorFixture(smallBytes: 4_096) else { return false }

  let invalidShapeRefused =
    fixture.allocator.allocate(size: 0, alignment: 16, type: 81, flags: .anyContext) == nil
    && fixture.allocator.allocate(size: 8, alignment: 3, type: 81, flags: .anyContext) == nil
    && fixture.allocator.allocate(size: 8, alignment: 0, type: 81, flags: .anyContext) == nil
    && fixture.allocator.allocate(size: 8, alignment: 8, type: 0, flags: .anyContext) == nil
    && fixture.allocator.allocate(size: UInt64.max, alignment: 8, type: 81, flags: .anyContext) == nil
  guard invalidShapeRefused else { return false }

  var held: [UnsafeMutableRawPointer] = []
  while let pointer = fixture.allocator.allocate(size: 48, alignment: 16, type: 82, flags: .anyContext) {
    held.append(pointer)
    if held.count > 512 { return false }
  }
  guard !held.isEmpty else { return false }
  let chargeAtExhaustion = fixture.allocator.charged(job: 9)
  let anyContextRefused = fixture.allocator.allocate(
    size: 48, alignment: 16, type: 82, flags: .anyContext) == nil
  let sleepableRefused = fixture.allocator.allocate(
    size: 48, alignment: 16, type: 82, flags: .sleepable) == nil
  let noPhantomCharge = fixture.allocator.charged(job: 9) == chargeAtExhaustion
  guard anyContextRefused, sleepableRefused, noPhantomCharge, let victim = held.first
  else { return false }

  fixture.allocator.free(victim)
  guard let batch = fixture.allocator.beginSmallQuarantine(),
    fixture.allocator.completeSmallQuarantine(batch),
    let reclaimed = fixture.allocator.allocate(
      size: 48, alignment: 16, type: 82, flags: .sleepable)
  else { return false }
  let reusedReclaimedSlot = reclaimed == victim
  fixture.allocator.free(reclaimed)
  for pointer in held.dropFirst() { fixture.allocator.free(pointer) }
  return reusedReclaimedSlot
}

/// `allocator.type-isolation`: no cross-type reuse through the production
/// type-keyed heap zones.
func makeAllocatorTypeIsolationCase() -> HostedCase {
  HostedCase(
    key: "allocator.type-isolation", suite: HostedSuiteName.allocator,
    title: "type isolation: no cross-type reuse"
  ) { context in
    guard let holds = context.onCPU(0, { allocatorTypeIsolationHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return allocatorBehaviorOutcome(
      "type-isolation", holds,
      pass: "freed memory stayed in its exact type zone and was reusable by that type",
      fail: "freed memory crossed a type zone or was never reusable")
  }
}

/// `allocator.zero-tag-quarantine`: zero-fill on issue and reuse, hardware-tag
/// issue/free/reuse behavior, and the untagged heap's quarantine grace.
func makeAllocatorZeroTagQuarantineCase() -> HostedCase {
  HostedCase(
    key: "allocator.zero-tag-quarantine", suite: HostedSuiteName.allocator,
    title: "zeroing, synchronous tags and quarantine"
  ) { context in
    guard let holds = context.onCPU(0, { allocatorZeroTagQuarantineHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return allocatorBehaviorOutcome(
      "zero-tag-quarantine", holds,
      pass: "zero fill, tag retagging and quarantine reuse all held",
      fail: "zero fill, tag access or quarantine reuse was wrong")
  }
}

/// `allocator.failure`: malformed requests and exhaustion fail without a
/// phantom charge; external reclamation is what makes a sleepable retry
/// succeed.
func makeAllocatorFailureCase() -> HostedCase {
  HostedCase(
    key: "allocator.failure", suite: HostedSuiteName.allocator,
    title: "allocation failure behavior"
  ) { context in
    guard let holds = context.onCPU(0, { allocatorFailureBehaviorHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return allocatorBehaviorOutcome(
      "failure", holds,
      pass: "invalid and exhausted allocations failed cleanly; reclamation enabled retry",
      fail: "allocation failure or post-reclamation retry was wrong")
  }
}

/// The allocator cases in catalog order.
func allocatorCases() -> [HostedCase] {
  [
    makeAllocatorTypeIsolationCase(),
    makeAllocatorZeroTagQuarantineCase(),
    makeAllocatorFailureCase(),
  ]
}
