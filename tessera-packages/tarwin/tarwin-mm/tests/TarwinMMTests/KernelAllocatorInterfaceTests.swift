import KCore
import TarwinMM
import Testing

private typealias TestAllocatorDestructor = (
  UnsafeMutableRawPointer, UInt64, UInt64
) -> Void

private final class AllocatorCallbackState {
  let job: UInt64
  let destructor: TestAllocatorDestructor

  init(job: UInt64, destructor: @escaping TestAllocatorDestructor) {
    self.job = job
    self.destructor = destructor
  }
}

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
  let callbackState: AllocatorCallbackState
  var allocator: TarwinKernelAllocator

  init?(
    smallBytes: Int = 4_096,
    largeBytes: Int = 1 << 20,
    destructor: @escaping TestAllocatorDestructor,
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
    let callbackState = AllocatorCallbackState(job: job, destructor: destructor)
    self.callbackState = callbackState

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
        context: UnsafeRawPointer(Unmanaged.passUnretained(callbackState).toOpaque()),
        cpuProvider: { _ in 0 },
        jobProvider: { context in
          guard let context else { return 0 }
          return Unmanaged<AllocatorCallbackState>.fromOpaque(context).takeUnretainedValue().job
        },
        destructor: { context, pointer, type, descriptor in
          guard let context else { return }
          Unmanaged<AllocatorCallbackState>.fromOpaque(context).takeUnretainedValue()
            .destructor(pointer, type, descriptor)
        }))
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
    destructor: { _, _, _ in Issue.record("raw allocation must not be destroyed") })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  guard let request = KernelAllocationRequest(
    size: 17, alignment: 8, type: 77, context: .anyContext)
  else {
    Issue.record("request")
    return
  }
  guard let raw = fixture.allocator.allocate(request) else {
    Issue.record("raw allocate")
    return
  }
  for offset in 0..<17 {
    #expect(raw.load(fromByteOffset: offset, as: UInt8.self) == 0)
    raw.storeBytes(of: UInt8(40 + offset), toByteOffset: offset, as: UInt8.self)
  }
  #expect(fixture.allocator.charged(job: 9) == 32)

  guard let grown = fixture.allocator.reallocate(raw, size: 32, alignment: 8, flags: .anyContext) else {
    Issue.record("raw reallocate")
    return
  }
  for offset in 0..<17 {
    #expect(grown.load(fromByteOffset: offset, as: UInt8.self) == UInt8(40 + offset))
  }
  for offset in 17..<32 {
    #expect(grown.load(fromByteOffset: offset, as: UInt8.self) == 0)
  }
  fixture.allocator.free(grown)
  #expect(fixture.allocator.charged(job: 9) == 0)

  #expect(fixture.allocator.allocate(size: 8, alignment: 3, type: 81, flags: .anyContext) == nil)
  guard let native = fixture.allocator.allocate(size: 8, alignment: 8, type: 81, flags: .anyContext)
  else {
    Issue.record("native flags allocation")
    return
  }
  #expect(native.load(as: UInt8.self) == 0)
  fixture.allocator.free(native)
  #expect(fixture.allocator.charged(job: 9) == 0)
  withExtendedLifetime(fixture) {}
}

@Test func kernelAllocatorCountedUniqueAndWeakEntriesUseDescriptorDestruction() {
  var destructions: [(type: UInt64, descriptor: UInt64)] = []
  let fixture = KernelAllocatorFixture(
    destructor: { _, type, descriptor in destructions.append((type, descriptor)) })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  let descriptorMemory = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
  defer { descriptorMemory.deallocate() }
  let descriptorValue = UInt64(UInt(bitPattern: descriptorMemory))
  guard let request = KernelAllocationRequest(
    size: 24, alignment: 8, type: 78, context: .anyContext)
  else {
    Issue.record("request")
    return
  }

  guard let counted = fixture.allocator.allocateCounted(request, descriptor: UnsafeRawPointer(descriptorMemory)) else {
    Issue.record("counted allocate")
    return
  }
  fixture.allocator.retain(counted)
  guard let token = fixture.allocator.weakNew(counted) else {
    Issue.record("weak token")
    return
  }
  guard let loaded = fixture.allocator.weakLoad(token) else {
    Issue.record("live weak load")
    return
  }
  #expect(loaded == counted)
  fixture.allocator.release(loaded)
  fixture.allocator.release(counted)
  #expect(destructions.isEmpty)
  fixture.allocator.release(counted)
  #expect(destructions.count == 1)
  #expect(destructions.first?.type == 78)
  #expect(destructions.first?.descriptor == descriptorValue)
  #expect(fixture.allocator.weakLoad(token) == nil)
  fixture.allocator.weakRelease(token)

  guard let unique = fixture.allocator.allocateUnique(request, descriptor: UnsafeRawPointer(descriptorMemory)) else {
    Issue.record("unique allocate")
    return
  }
  fixture.allocator.free(unique)
  #expect(destructions.count == 2)
  #expect(destructions.allSatisfy { $0.type == 78 && $0.descriptor == descriptorValue })
  #expect(fixture.allocator.charged(job: 9) == 0)
  withExtendedLifetime(fixture) {}
}

@Test func sleepableAllocatorReclaimsOnlyThroughExternalProgress() {
  var victims: [UnsafeMutableRawPointer] = []
  let fixture = KernelAllocatorFixture(
    smallBytes: 4_096,
    destructor: { _, _, _ in })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  guard let request = KernelAllocationRequest(
    size: 48, alignment: 8, type: 79, context: .anyContext),
    let sleepableRequest = KernelAllocationRequest(
      size: 48, alignment: 8, type: 79, context: .sleepable)
  else {
    Issue.record("requests")
    return
  }
  for _ in 0..<64 {
    guard let object = fixture.allocator.allocate(request) else {
      Issue.record("fill allocation")
      return
    }
    victims.append(object)
  }

  // Both contexts are single-attempt entries. In particular, a sleepable
  // request does not run a synchronous reclaimer while allocator metadata is
  // exclusively owned.
  #expect(fixture.allocator.allocate(request) == nil)
  #expect(fixture.allocator.allocate(sleepableRequest) == nil)

  // Reclamation is composed outside the entry point. The external owner frees
  // a victim and completes the quarantine grace interval before retrying.
  guard let victim = victims.first else {
    Issue.record("victim")
    return
  }
  fixture.allocator.free(victim)
  guard let batch = fixture.allocator.beginSmallQuarantine(),
    fixture.allocator.completeSmallQuarantine(batch)
  else {
    Issue.record("external quarantine completion")
    return
  }

  guard let reclaimed = fixture.allocator.allocate(sleepableRequest) else {
    Issue.record("sleepable allocation after external reclamation")
    return
  }
  // The completed quarantine epoch, not fresh backing, satisfied the retry:
  // the victim's exact type-isolated slot is legally reusable again.
  #expect(reclaimed == victim)
  fixture.allocator.free(reclaimed)
  withExtendedLifetime(fixture) {}
}

@Test func kernelAllocatorRoutesLargeObjectsToGuardedStorage() {
  let fixture = KernelAllocatorFixture(
    destructor: { _, _, _ in })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  guard let request = KernelAllocationRequest(
    size: 65_537, alignment: 4_096, type: 80, context: .anyContext)
  else {
    Issue.record("request")
    return
  }
  guard let object = fixture.allocator.allocate(request) else {
    Issue.record("large allocate")
    return
  }
  #expect(fixture.allocator.usesLargeStorage(object) == true)
  #expect(object.load(as: UInt8.self) == 0)
  fixture.allocator.free(object)
  #expect(fixture.allocator.charged(job: 9) == 0)
  withExtendedLifetime(fixture) {}
}

private final class AllocatorReclaimControl {
  var reclaim: () -> Bool = { false }
}

/// A deterministic reclamation machine for allocator-context behavior tests.
/// The pressure-thread half of the machine runs synchronously inside the
/// wait, exactly as a test's stand-in for the separate kernel thread.
private struct AllocatorWaitMachine: ReclamationWaitMachine {
  var tickets = ReclamationTickets()
  let control: AllocatorReclaimControl
  var waits = 0

  mutating func reclamationMark() -> UInt64 { tickets.mark() }

  mutating func requestReclamation(since mark: UInt64) -> ReclamationTicket {
    tickets.request(since: mark)
  }

  mutating func waitForReclamation(_ ticket: ReclamationTicket) -> ReclamationWaitOutcome {
    waits += 1
    _ = tickets.answer(through: ticket.number, freed: control.reclaim())
    return tickets.outcome(ticket) ?? .interrupted
  }
}

/// Free fixed small-heap victims and complete the external quarantine epoch
/// that makes them reusable. The allocator itself performs neither half.
private func reclaimVictims(_ victims: inout [UnsafeMutableRawPointer], fixture: KernelAllocatorFixture) -> Bool {
  guard !victims.isEmpty else { return false }
  for victim in victims { fixture.allocator.free(victim) }
  victims.removeAll()
  guard let small = fixture.allocator.beginSmallQuarantine(),
    fixture.allocator.completeSmallQuarantine(small)
  else { return false }
  if let large = fixture.allocator.beginLargeQuarantine(),
    !fixture.allocator.completeLargeQuarantine(large)
  { return false }
  return true
}

@Test func kernelAllocatorWaitingEntriesApplyContextToEveryAllocationKind() {
  var victims: [UnsafeMutableRawPointer] = []
  var destructions = 0
  let fixture = KernelAllocatorFixture(
    smallBytes: 8_192,
    destructor: { _, _, _ in destructions += 1 })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  guard let request = KernelAllocationRequest(
    size: 48, alignment: 8, type: 82, context: .sleepable),
    let immediate = KernelAllocationRequest(
      size: 48, alignment: 8, type: 82, context: .anyContext)
  else {
    Issue.record("requests")
    return
  }
  while let victim = fixture.allocator.allocate(immediate) { victims.append(victim) }
  #expect(!victims.isEmpty)

  let control = AllocatorReclaimControl()
  var machine = AllocatorWaitMachine(control: control)
  #expect(fixture.allocator.allocate(immediate, waitingOn: &machine) == nil)
  #expect(machine.waits == 0)

  control.reclaim = { reclaimVictims(&victims, fixture: fixture) }
  guard let raw = fixture.allocator.allocate(request, waitingOn: &machine) else {
    Issue.record("raw sleepable allocation")
    return
  }
  #expect(machine.waits == 1)
  fixture.allocator.free(raw)

  let descriptorMemory = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
  defer { descriptorMemory.deallocate() }
  victims = []
  while let victim = fixture.allocator.allocate(immediate) { victims.append(victim) }
  guard let counted = fixture.allocator.allocateCounted(
    request, descriptor: UnsafeRawPointer(descriptorMemory), waitingOn: &machine)
  else {
    Issue.record("counted sleepable allocation")
    return
  }
  fixture.allocator.release(counted)
  #expect(destructions == 1)

  victims = []
  while let victim = fixture.allocator.allocate(immediate) { victims.append(victim) }
  guard let unique = fixture.allocator.allocateUnique(
    request, descriptor: UnsafeRawPointer(descriptorMemory), waitingOn: &machine)
  else {
    Issue.record("unique sleepable allocation")
    return
  }
  fixture.allocator.free(unique)
  #expect(destructions == 2)
  withExtendedLifetime(fixture) {}
}

@Test func kernelAllocatorSleepableReallocationRetriesAtomicallyAfterReclamation() {
  var victims: [UnsafeMutableRawPointer] = []
  let fixture = KernelAllocatorFixture(
    smallBytes: 8_192,
    destructor: { _, _, _ in })
  guard let fixture else {
    Issue.record("allocator fixture")
    return
  }
  guard let original = fixture.allocator.allocate(size: 65_537, alignment: 4_096, type: 83, flags: .anyContext)
  else {
    Issue.record("original allocation")
    return
  }
  original.storeBytes(of: UInt64(0x5152_5354_5556_5758), as: UInt64.self)
  while let victim = fixture.allocator.allocate(size: 65_537, alignment: 4_096, type: 83, flags: .anyContext) {
    victims.append(victim)
  }
  #expect(!victims.isEmpty)

  let control = AllocatorReclaimControl()
  var machine = AllocatorWaitMachine(control: control)
  #expect(fixture.allocator.reallocate(original, size: 80_000, alignment: 4_096, flags: .anyContext, waitingOn: &machine) == nil)
  #expect(machine.waits == 0)
  #expect(original.load(as: UInt64.self) == 0x5152_5354_5556_5758)

  control.reclaim = { reclaimVictims(&victims, fixture: fixture) }
  guard let grown = fixture.allocator.reallocate(
    original, size: 80_000, alignment: 4_096, flags: .sleepable, waitingOn: &machine)
  else {
    Issue.record("sleepable reallocation")
    return
  }
  #expect(machine.waits == 1)
  #expect(grown.load(as: UInt64.self) == 0x5152_5354_5556_5758)
  for offset in 65_537..<80_000 {
    #expect(grown.load(fromByteOffset: offset, as: UInt8.self) == 0)
  }
  fixture.allocator.free(grown)
  withExtendedLifetime(fixture) {}
}
