import KCore
import TarwinMM
import Testing

/// Fixed-memory fixture for the complete allocator surface. The allocator
/// borrows, never owns, every byte here; the fixture's lifetime models the
/// kernel's boot-reserved backing lifetime.
private final class KernelAllocatorFixture {
  let smallMemory: UnsafeMutableRawPointer
  let slabMemory: UnsafeMutablePointer<HeapSlab>
  let cacheLineMemory: UnsafeMutablePointer<CacheLine>
  let cacheObjectMemory: UnsafeMutablePointer<UInt>
  let largeMemory: UnsafeMutableRawPointer
  let largeSlotMemory: UnsafeMutablePointer<LargeAllocationSlot>
  let objectMemory: UnsafeMutablePointer<AllocatorObject>
  let chargeMemory: UnsafeMutablePointer<JobChargeSlot>
  let weakMemory: UnsafeMutablePointer<KernelAllocatorWeakToken>
  let allocator: TarwinKernelAllocator

  init?(
    smallBytes: Int = 4_096,
    largeBytes: Int = 1 << 20,
    reclaimer: @escaping TarwinKernelAllocator.Reclaimer,
    destructor: @escaping TarwinKernelAllocator.Destructor,
    job: UInt64 = 9
  ) {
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
      cpuProvider: { 0 },
      jobProvider: { job },
      reclaimer: reclaimer,
      destructor: destructor)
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

@Test func kernelAllocatorProvisionsZeroesReallocatesAndCharges() {
  let fixture = KernelAllocatorFixture(
    reclaimer: { _ in false },
    destructor: { _, _, _ in Issue.record("raw allocation must not be destroyed") })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  let allocator = fixture.allocator
  guard let request = KernelAllocationRequest(
    size: 17, alignment: 8, type: 77, context: .anyContext)
  else {
    Issue.record("request")
    return
  }
  guard let raw = allocator.allocate(request) else {
    Issue.record("raw allocate")
    return
  }
  for offset in 0..<17 {
    #expect(raw.load(fromByteOffset: offset, as: UInt8.self) == 0)
    raw.storeBytes(of: UInt8(40 + offset), toByteOffset: offset, as: UInt8.self)
  }
  #expect(allocator.charged(job: 9) == 32)

  guard let grown = allocator.reallocate(raw, size: 32, alignment: 8, flags: .anyContext) else {
    Issue.record("raw reallocate")
    return
  }
  for offset in 0..<17 {
    #expect(grown.load(fromByteOffset: offset, as: UInt8.self) == UInt8(40 + offset))
  }
  for offset in 17..<32 {
    #expect(grown.load(fromByteOffset: offset, as: UInt8.self) == 0)
  }
  allocator.free(grown)
  #expect(allocator.charged(job: 9) == 0)

  #expect(allocator.allocate(size: 8, alignment: 3, type: 81, flags: .anyContext) == nil)
  guard let native = allocator.allocate(size: 8, alignment: 8, type: 81, flags: .anyContext)
  else {
    Issue.record("native flags allocation")
    return
  }
  #expect(native.load(as: UInt8.self) == 0)
  allocator.free(native)
  #expect(allocator.charged(job: 9) == 0)
  withExtendedLifetime(fixture) {}
}

@Test func kernelAllocatorCountedUniqueAndWeakEntriesUseDescriptorDestruction() {
  var destructions: [(type: UInt64, descriptor: UInt64)] = []
  let fixture = KernelAllocatorFixture(
    reclaimer: { _ in false },
    destructor: { _, type, descriptor in destructions.append((type, descriptor)) })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  let allocator = fixture.allocator
  let descriptorMemory = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
  defer { descriptorMemory.deallocate() }
  let descriptorValue = UInt64(UInt(bitPattern: descriptorMemory))
  guard let request = KernelAllocationRequest(
    size: 24, alignment: 8, type: 78, context: .anyContext)
  else {
    Issue.record("request")
    return
  }

  guard let counted = allocator.allocateCounted(request, descriptor: UnsafeRawPointer(descriptorMemory)) else {
    Issue.record("counted allocate")
    return
  }
  allocator.retain(counted)
  guard let token = allocator.weakNew(counted) else {
    Issue.record("weak token")
    return
  }
  guard let loaded = allocator.weakLoad(token) else {
    Issue.record("live weak load")
    return
  }
  #expect(loaded == counted)
  allocator.release(loaded)
  allocator.release(counted)
  #expect(destructions.isEmpty)
  allocator.release(counted)
  #expect(destructions.count == 1)
  #expect(destructions.first?.type == 78)
  #expect(destructions.first?.descriptor == descriptorValue)
  #expect(allocator.weakLoad(token) == nil)
  allocator.weakRelease(token)

  guard let unique = allocator.allocateUnique(request, descriptor: UnsafeRawPointer(descriptorMemory)) else {
    Issue.record("unique allocate")
    return
  }
  allocator.free(unique)
  #expect(destructions.count == 2)
  #expect(destructions.allSatisfy { $0.type == 78 && $0.descriptor == descriptorValue })
  #expect(allocator.charged(job: 9) == 0)
  withExtendedLifetime(fixture) {}
}

@Test func sleepableAllocatorReclaimsOnlyThroughExternalProgress() {
  var victims: [UnsafeMutableRawPointer] = []
  var victimFreed = false
  var reclaimCalls = 0
  let fixture = KernelAllocatorFixture(
    smallBytes: 4_096,
    reclaimer: { engine in
      reclaimCalls += 1
      guard !victimFreed, let victim = victims.first else { return false }
      victimFreed = true
      engine.free(victim)
      guard let batch = engine.beginSmallQuarantine() else { return false }
      // The reclaimer is the external grace-interval owner. In the kernel it
      // blocks until epoch completion; in this host test that elapsed wait is
      // represented before completion is published.
      return engine.completeSmallQuarantine(batch)
    },
    destructor: { _, _, _ in })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  let allocator = fixture.allocator
  guard let request = KernelAllocationRequest(
    size: 48, alignment: 8, type: 79, context: .anyContext),
    let sleepableRequest = KernelAllocationRequest(
      size: 48, alignment: 8, type: 79, context: .sleepable)
  else {
    Issue.record("requests")
    return
  }
  for _ in 0..<64 {
    guard let object = allocator.allocate(request) else {
      Issue.record("fill allocation")
      return
    }
    victims.append(object)
  }

  #expect(allocator.allocate(request) == nil)
  #expect(reclaimCalls == 0)

  guard let reclaimed = allocator.allocate(sleepableRequest) else {
    Issue.record("sleepable allocation after external reclamation")
    return
  }
  #expect(reclaimCalls == 1)
  #expect(victimFreed)
  // The completed quarantine epoch, not fresh backing, satisfied the retry:
  // the victim's exact type-isolated slot is legally reusable again.
  #expect(reclaimed == victims[0])
  allocator.free(reclaimed)
  withExtendedLifetime(fixture) {}
}

@Test func kernelAllocatorRoutesLargeObjectsToGuardedStorage() {
  let fixture = KernelAllocatorFixture(
    reclaimer: { _ in false },
    destructor: { _, _, _ in })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  let allocator = fixture.allocator
  guard let request = KernelAllocationRequest(
    size: 65_537, alignment: 4_096, type: 80, context: .anyContext)
  else {
    Issue.record("request")
    return
  }
  guard let object = allocator.allocate(request) else {
    Issue.record("large allocate")
    return
  }
  #expect(allocator.usesLargeStorage(object) == true)
  #expect(object.load(as: UInt8.self) == 0)
  allocator.free(object)
  #expect(allocator.charged(job: 9) == 0)
  withExtendedLifetime(fixture) {}
}
