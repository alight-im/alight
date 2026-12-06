import KCore

/// How one extent of kernel memory is divided into the kernel's heap
/// (Tarwin section 14, decision MM-216): the allocator's records first, then
/// the small-object storage, then the memory large allocations are placed
/// in. Every count follows from the extent's length, the processor count and
/// the page size, so a kernel starts its heap by naming an extent.
public struct KernelHeapShape: Equatable, Sendable {
  public let cpuCount: Int
  public let pageSize: Int
  public let linesPerCPU: Int
  public let capacityPerLine: Int
  public let slabs: Int
  public let objects: Int
  public let jobs: Int
  public let weakTokens: Int
  public let largeSlots: Int
  /// Bytes of records at the start of the extent, a whole number of pages.
  public let recordBytes: Int
  public let smallBytes: Int
  public let largeBytes: Int

  public var totalBytes: Int { recordBytes + smallBytes + largeBytes }

  /// The smallest slab a zone is grown by while storage is plentiful (64
  /// slots of the 16-byte class). Slab records are counted for a small
  /// storage made of nothing else, so storage runs out before they do.
  static var slabBytes: Int { 1_024 }

  /// Nil when the extent cannot hold a heap: `bytes` is not a whole number
  /// of pages, the page size is not one of the two the kernel runs with, or
  /// what is left after the records is less than a page of each kind of
  /// storage. `objectBytes` is the mean size the object records are counted
  /// for; an extent filled with smaller objects runs out of records first,
  /// and the allocation then fails as it does without memory.
  public init?(bytes: Int, cpuCount: Int, pageSize: Int, objectBytes: Int = 128) {
    guard pageSize == 4_096 || pageSize == 16_384, (1...4_096).contains(cpuCount),
      bytes > 0, bytes % pageSize == 0, (16...65_536).contains(objectBytes)
    else { return nil }
    let linesPerCPU = 16
    let capacityPerLine = 16
    // A quarter of the extent is for allocations above 64 KiB; each takes
    // its payload and a guard page on either side.
    let largeBytes = (bytes / 4) / pageSize * pageSize
    let largeSlots = max(1, largeBytes / (3 * pageSize))
    let lines = cpuCount * linesPerCPU
    let fixed =
      Self.aligned(lines * MemoryLayout<CacheLine>.stride)
      + Self.aligned(lines * capacityPerLine * MemoryLayout<UInt>.stride)
      + Self.aligned(largeSlots * MemoryLayout<LargeAllocationSlot>.stride)
    guard largeBytes >= 3 * pageSize, bytes - largeBytes > fixed + 2 * pageSize else { return nil }

    // Records that grow with the small storage, per byte of it, as a
    // fraction over 65,536: one object record per `objectBytes`, one charge
    // and one weak token per sixteen objects, one slab per `slabBytes`.
    let perObject =
      MemoryLayout<AllocatorObject>.stride
      + (MemoryLayout<JobChargeSlot>.stride + MemoryLayout<KernelAllocatorWeakToken>.stride + 15) / 16
    let cost = (perObject << 16) / objectBytes + (MemoryLayout<HeapSlab>.stride << 16) / Self.slabBytes
    let room = bytes - largeBytes - fixed
    // room >= small * (1 + cost / 65,536)
    let (scaled, overflow) = room.multipliedReportingOverflow(by: 65_536)
    guard !overflow else { return nil }
    var smallBytes = scaled / (65_536 + cost) / pageSize * pageSize

    // The estimate ignores rounding of each table; give a page back until
    // the whole fits. Each table rounds by less than a page, so this ends
    // within a few steps.
    var steps = 0
    while true {
      guard smallBytes >= pageSize, steps < 16 else { return nil }
      let objects = max(64, smallBytes / objectBytes) + largeSlots
      let jobs = max(64, objects / 16)
      let weakTokens = max(16, objects / 16)
      let slabs = max(16, smallBytes / Self.slabBytes)
      let records =
        fixed
        + Self.aligned(objects * MemoryLayout<AllocatorObject>.stride)
        + Self.aligned(jobs * MemoryLayout<JobChargeSlot>.stride)
        + Self.aligned(weakTokens * MemoryLayout<KernelAllocatorWeakToken>.stride)
        + Self.aligned(slabs * MemoryLayout<HeapSlab>.stride)
      let recordBytes = (records + pageSize - 1) / pageSize * pageSize
      if recordBytes + smallBytes + largeBytes <= bytes {
        self.cpuCount = cpuCount
        self.pageSize = pageSize
        self.linesPerCPU = linesPerCPU
        self.capacityPerLine = capacityPerLine
        self.slabs = slabs
        self.objects = objects
        self.jobs = jobs
        self.weakTokens = weakTokens
        self.largeSlots = largeSlots
        self.recordBytes = recordBytes
        // Pages the tables' rounding left over go to the small storage.
        self.smallBytes = bytes - largeBytes - recordBytes
        self.largeBytes = largeBytes
        return
      }
      smallBytes -= pageSize
      steps += 1
    }
  }

  private static func aligned(_ bytes: Int) -> Int { (bytes + 15) & ~15 }

  /// Divide `memory` as this shape says. Nil unless `memory` is exactly the
  /// shape's length and starts on a page boundary.
  // Invariant: `memory` is the caller's extent, mapped for its whole length,
  // handed over for the life of the heap and reached through nothing else
  // (the initializer's contract of `KernelHeap`). Every table is a range of
  // it this function alone computes: consecutive, sixteen-byte aligned (no
  // record needs more), each `count * stride` long, their sum at most
  // `recordBytes`, which with the two storage ranges is `memory.count`.
  // Each table is bound to its record type once, here, before anything
  // reads it; the slab table is initialized here and the others by the
  // allocator's initializers.
  @unsafe public func carve(_ memory: UnsafeMutableRawBufferPointer) -> KernelAllocatorBacking? {
    guard let base = memory.baseAddress, memory.count == totalBytes,
      UInt(bitPattern: base) % UInt(pageSize) == 0
    else { return nil }
    var offset = 0
    func table<Record>(_ type: Record.Type, _ count: Int) -> UnsafeMutableBufferPointer<Record> {
      let start = unsafe base.advanced(by: offset)
      offset += Self.aligned(count * MemoryLayout<Record>.stride)
      return unsafe UnsafeMutableBufferPointer(
        start: start.bindMemory(to: Record.self, capacity: count), count: count)
    }
    let lines = cpuCount * linesPerCPU
    let cacheLines = unsafe table(CacheLine.self, lines)
    let cacheObjects = unsafe table(UInt.self, lines * capacityPerLine)
    let largeSlotTable = unsafe table(LargeAllocationSlot.self, largeSlots)
    let objectTable = unsafe table(AllocatorObject.self, objects)
    let chargeTable = unsafe table(JobChargeSlot.self, jobs)
    let weakTable = unsafe table(KernelAllocatorWeakToken.self, weakTokens)
    let slabTable = unsafe table(HeapSlab.self, slabs)
    guard offset <= recordBytes else { return nil }
    unsafe slabTable.initialize(repeating: HeapSlab())
    return unsafe KernelAllocatorBacking(
      smallStorage: UnsafeMutableRawBufferPointer(
        start: base.advanced(by: recordBytes), count: smallBytes),
      smallMetadata: slabTable,
      cacheLines: cacheLines,
      cacheObjects: cacheObjects,
      largeMemory: UnsafeMutableRawBufferPointer(
        start: base.advanced(by: recordBytes + smallBytes), count: largeBytes),
      largeSlots: largeSlotTable,
      objectSlots: objectTable,
      chargeSlots: chargeTable,
      weakTokenSlots: weakTable)
  }
}

/// The kernel's heap (Tarwin section 14): the allocator of section 14.1 over
/// one extent, behind the lock every processor takes to reach it. A kernel
/// keeps one of these at a fixed address for its whole life and hands out
/// `KernelHeapHandle`s to it; the handle is the `KernelAllocator` kcore's
/// collections and every other kernel package allocate through.
///
/// The lock masks interrupts, so an `AnyContext` allocation in an interrupt
/// handler cannot meet its own processor holding the heap.
public struct KernelHeap<Mask: KernelInterruptMask>: ~Copyable {
  let lock: InterruptMaskingSpinLock<Mask>
  var allocator: TarwinKernelAllocator
  let environment: KernelAllocatorEnvironment
  var smallBatch: HeapQuarantineBatch?
  var largeBatch: LargeQuarantineBatch?
  let largeMapping: LargeMappingPlatform?
  public let shape: KernelHeapShape

  /// Nil when `memory` is not the extent `shape` describes, or a tagged heap
  /// is asked for without the platform's tagging.
  ///
  /// `largeMapping` is the composition's mapping of the extent's last
  /// `shape.largeBytes`, in page leaves (section 14.4, MM-218). With it the
  /// guard pages of allocations above 64 KiB and their freed payloads are
  /// unmapped; without it they are mapped memory the allocator only
  /// zero-checks, which is for hosts and tests.
  // Invariant: the caller hands over `memory`: mapped read-write for its
  // whole length, reached through nothing else from this call on, and kept
  // that way for as long as the heap or any pointer it returned is used. It
  // is divided by `carve` and kept by the allocator; nothing is read here.
  @unsafe public init?(
    memory: UnsafeMutableRawBufferPointer, shape: KernelHeapShape, mask: Mask,
    tagPolicy: HeapTagPolicy = .noHardwareTags, tags: MemoryTagPlatform? = nil,
    largeMapping: LargeMappingPlatform? = nil,
    environment: KernelAllocatorEnvironment
  ) {
    guard let backing = unsafe shape.carve(memory),
      let allocator = TarwinKernelAllocator(
        backing: backing, cpuCount: shape.cpuCount, linesPerCPU: shape.linesPerCPU,
        capacityPerLine: shape.capacityPerLine, largePageSize: shape.pageSize,
        smallPolicy: tagPolicy, largePolicy: tagPolicy, tags: tags, largeMapping: largeMapping,
        environment: environment)
    else { return nil }
    self.lock = InterruptMaskingSpinLock(mask: mask)
    self.allocator = allocator
    self.environment = environment
    self.largeMapping = largeMapping
    self.shape = shape
  }
}

/// A reference to the kernel's heap. Copies name the same heap; every entry
/// takes the heap's lock for the allocator's own work and nothing else.
///
/// Each allocation entry is one attempt, whatever its flags say (MM-045);
/// the `waitingOn` forms of raw, counted, unique and reallocate allocation
/// wait for reclamation when the flags allow it.
///
/// `release` and `free` run a counted or unique object's destruction
/// outside the lock (MM-215), so a destructor may release and free what
/// its object owned. How deep such a chain goes is the destroyed types'
/// to bound (section 8.1 rule 5).
@safe
public struct KernelHeapHandle<Mask: KernelInterruptMask>: KernelAllocator {
  private let heap: UnsafeMutablePointer<KernelHeap<Mask>>

  // Invariant: the caller vouches that `heap` is an initialized `KernelHeap`
  // at an address that stays valid, and is moved or ended by nothing, for as
  // long as any copy of this handle is used. The handle only keeps it.
  @unsafe public init(_ heap: UnsafeMutablePointer<KernelHeap<Mask>>) {
    unsafe self.heap = heap
  }

  // Invariant: `heap` is the live heap the handle was made over (the
  // initializer's contract). Its lock is taken before, and released after,
  // the one access to its allocator state made in `body`, so no two
  // processors and no interrupt handler are in that state at once.
  private func locked<Result>(_ body: (inout KernelHeap<Mask>) -> Result) -> Result {
    let token = unsafe heap.pointee.lock.lock(pause: {})
    let result = unsafe body(&heap.pointee)
    unsafe heap.pointee.lock.unlock(token)
    return result
  }

  // Invariant: the pointer named an object whose destruction the allocator
  // just handed out, so its storage is still the object's and no other
  // reference to it remains; it is passed to the composition's destructor
  // and then back to the allocator as an address. `heap` is the live heap.
  private func finish(_ pointer: UnsafeMutableRawPointer, _ step: AllocatorDestructionStep) {
    guard case .destroy(let typeID, let descriptor) = step else { return }
    unsafe heap.pointee.environment.destroy(pointer, typeID: typeID, descriptor: descriptor)
    _ = locked { heap in unsafe heap.allocator.finishDestruction(pointer) }
  }

  // Invariant: the pointers are the caller's,
  // valid by the contract of the entry they are passed to, and are handed
  // to the allocator as addresses; nothing is dereferenced here.
  public func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    unsafe locked { heap in
      unsafe heap.allocator.allocate(size: size, alignment: alignment, type: type, flags: flags)
    }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    unsafe locked { heap in
      unsafe heap.allocator.allocateCounted(
        size: size, alignment: alignment, descriptor: descriptor, type: type, flags: flags)
    }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    unsafe locked { heap in
      unsafe heap.allocator.allocateUnique(
        size: size, alignment: alignment, descriptor: descriptor, type: type, flags: flags)
    }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    unsafe locked { heap in
      unsafe heap.allocator.reallocate(pointer, size: size, alignment: alignment, flags: flags)
    }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func free(_ pointer: UnsafeMutableRawPointer) {
    let step = locked { heap in unsafe heap.allocator.beginFree(pointer) }
    unsafe finish(pointer, step)
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func retain(_ pointer: UnsafeMutableRawPointer) {
    locked { heap in unsafe heap.allocator.retain(pointer) }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func release(_ pointer: UnsafeMutableRawPointer) {
    let step = locked { heap in unsafe heap.allocator.beginRelease(pointer) }
    unsafe finish(pointer, step)
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    unsafe locked { heap in unsafe heap.allocator.weakNew(pointer) }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    unsafe locked { heap in unsafe heap.allocator.weakLoad(token) }
  }

  // Invariant: the pointers are the caller's, valid by the contract of the
  // entry they are passed to, and are handed to the allocator as addresses;
  // nothing is dereferenced here.
  public func weakRelease(_ token: UnsafeMutableRawPointer) {
    locked { heap in unsafe heap.allocator.weakRelease(token) }
  }

  /// Section 14.5: an `AnyContext` allocation is one attempt; a `Sleepable`
  /// one that finds no memory asks the pressure thread for reclamation,
  /// sleeps outside the heap's lock, and tries again when memory was freed.
  // Invariant: no pointer is formed or dereferenced here; the attempt is the
  // single-attempt entry above, which answers for its own access.
  public func allocate<Machine: ReclamationWaitMachine & ~Copyable>(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext,
    waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in
      unsafe allocate(size: size, alignment: alignment, type: type, flags: flags)
    }
  }

  /// Counted-object allocation with the same §14.5 waiting behavior. Every
  /// retry enters the heap independently, so the heap lock is never held
  /// across reclamation and no partially published object exists for an
  /// attempt that cannot allocate storage.
  // Invariant: as for the raw waiting entry above.
  public func allocateCounted<Machine: ReclamationWaitMachine & ~Copyable>(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in
      unsafe allocateCounted(
        size: size, alignment: alignment, descriptor: descriptor, type: type, flags: flags)
    }
  }

  /// Unique-object allocation with the same §14.5 waiting behavior. The
  /// descriptor is passed unchanged to every finite locked attempt.
  // Invariant: as for the raw waiting entry above.
  public func allocateUnique<Machine: ReclamationWaitMachine & ~Copyable>(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in
      unsafe allocateUnique(
        size: size, alignment: alignment, descriptor: descriptor, type: type, flags: flags)
    }
  }

  /// Raw reallocation with §14.5 waiting. Each attempt remains atomic for
  /// the caller: failure leaves `pointer` and its bytes owned exactly as
  /// before, while success retires the old allocation once. A sleepable retry
  /// is made only after the pressure machine reports newly freed memory.
  // Invariant: as for the raw waiting entry above.
  public func reallocate<Machine: ReclamationWaitMachine & ~Copyable>(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in
      unsafe reallocate(pointer, size: size, alignment: alignment, flags: flags)
    }
  }

  /// Request-form raw allocation with §14.5 waiting. The request's context
  /// controls both the immediate allocator attempt and whether waiting is
  /// permitted at all.
  // Invariant: as for the raw waiting entry above.
  public func allocate<Machine: ReclamationWaitMachine & ~Copyable>(
    _ request: KernelAllocationRequest, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: request.context, machine: &machine) { _ in
      unsafe allocate(
        size: request.size, alignment: request.alignment, type: request.type,
        flags: request.context)
    }
  }

  /// Request-form counted-object allocation with §14.5 waiting.
  // Invariant: as for the raw waiting entry above.
  public func allocateCounted<Machine: ReclamationWaitMachine & ~Copyable>(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer,
    waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: request.context, machine: &machine) { _ in
      unsafe allocateCounted(
        size: request.size, alignment: request.alignment, descriptor: descriptor,
        type: request.type, flags: request.context)
    }
  }

  /// Request-form unique-object allocation with §14.5 waiting.
  // Invariant: as for the raw waiting entry above.
  public func allocateUnique<Machine: ReclamationWaitMachine & ~Copyable>(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer,
    waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: request.context, machine: &machine) { _ in
      unsafe allocateUnique(
        size: request.size, alignment: request.alignment, descriptor: descriptor,
        type: request.type, flags: request.context)
    }
  }

  /// Section 14.3, "freed memory is held in a quarantine before reuse": the
  /// kernel calls this once per grace interval. Memory freed before the
  /// previous call becomes reusable now; memory freed since then waits for
  /// the next call. A heap nobody advances never reuses freed memory.
  // Invariant: `heap` is the live heap the handle was made over; the mapping
  // platform is a constant of it, read without the lock.
  public func advanceQuarantine() {
    // Freed large payloads were withdrawn on the freeing processor only;
    // every processor loses them here, outside the lock, where the
    // composition may wait for the others.
    unsafe heap.pointee.largeMapping?.settle()
    locked { heap in
      if let batch = heap.smallBatch, heap.allocator.completeSmallQuarantine(batch) {
        heap.smallBatch = nil
      }
      if let batch = heap.largeBatch, heap.allocator.completeLargeQuarantine(batch) {
        heap.largeBatch = nil
      }
      if heap.smallBatch == nil { heap.smallBatch = heap.allocator.beginSmallQuarantine() }
      if heap.largeBatch == nil { heap.largeBatch = heap.allocator.beginLargeQuarantine() }
    }
  }

  /// Kernel memory charged to `job` (section 14.5).
  public func charged(job: UInt64) -> UInt64 {
    locked { heap in heap.allocator.charged(job: job) }
  }
}

// The handle is an address every processor uses; all it reaches is behind
// the heap's lock.
extension KernelHeapHandle: @unchecked Sendable where Mask: Sendable {}
