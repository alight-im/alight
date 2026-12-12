import KCore

/// Fixed storage borrowed by the complete kernel allocator surface. Every
/// buffer must remain exclusively owned by the allocator composition for the
/// allocator's lifetime; in the kernel these are boot reservations, while
/// hosted tests pin equivalent memory for the fixture lifetime. None of this
/// storage is copied or implicitly allocated by the allocator.
@safe
public struct KernelAllocatorBacking {
  public let smallStorage: UnsafeMutableRawBufferPointer
  public let smallMetadata: UnsafeMutableBufferPointer<HeapSlab>
  public let cacheLines: UnsafeMutableBufferPointer<CacheLine>
  public let cacheObjects: UnsafeMutableBufferPointer<UInt>
  public let largeMemory: UnsafeMutableRawBufferPointer
  public let largeSlots: UnsafeMutableBufferPointer<LargeAllocationSlot>
  public let objectSlots: UnsafeMutableBufferPointer<AllocatorObject>
  public let chargeSlots: UnsafeMutableBufferPointer<JobChargeSlot>
  public let weakTokenSlots: UnsafeMutableBufferPointer<KernelAllocatorWeakToken>

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    smallStorage: UnsafeMutableRawBufferPointer,
    smallMetadata: UnsafeMutableBufferPointer<HeapSlab>,
    cacheLines: UnsafeMutableBufferPointer<CacheLine>,
    cacheObjects: UnsafeMutableBufferPointer<UInt>,
    largeMemory: UnsafeMutableRawBufferPointer,
    largeSlots: UnsafeMutableBufferPointer<LargeAllocationSlot>,
    objectSlots: UnsafeMutableBufferPointer<AllocatorObject>,
    chargeSlots: UnsafeMutableBufferPointer<JobChargeSlot>,
    weakTokenSlots: UnsafeMutableBufferPointer<KernelAllocatorWeakToken>
  ) {
    unsafe self.smallStorage = smallStorage  // Invariant: the backing buffers are the caller's, initialized for their whole count, kept allocated and reached through nothing else while the allocator is used.
    unsafe self.smallMetadata = smallMetadata  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.cacheLines = cacheLines  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.cacheObjects = cacheObjects  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.largeMemory = largeMemory  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.largeSlots = largeSlots  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.objectSlots = objectSlots  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.chargeSlots = chargeSlots  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
    unsafe self.weakTokenSlots = weakTokenSlots  // Invariant: same backing contract: caller-owned storage, alive and exclusively owned for the allocator's lifetime.
  }
}

/// Opaque weak-token storage used by the complete allocator surface. The
/// compiler/runtime receives only the address of a slot; the allocator keeps
/// the generation-checked object reference out of client payload memory.
public struct KernelAllocatorWeakToken {
  fileprivate var active = false
  fileprivate var reference: AllocatorWeakReference?
  fileprivate var nextFree = -1
  public init() {}
}

/// External scheduler/type-runtime facts used by the allocator entry points.
/// Each operation is a noncapturing C-convention function with explicit
/// context. That is the same fixed binding shape firmware and architecture
/// code already use: no escaping Swift closure is stored in kernel metadata,
/// so the allocator itself remains valid in the no-allocation kernel profile.
@safe
public struct KernelAllocatorEnvironment {
  public typealias CPUProvider = @convention(c) (UnsafeRawPointer?) -> Int
  public typealias JobProvider = @convention(c) (UnsafeRawPointer?) -> UInt64
  public typealias Destructor = @convention(c) (
    UnsafeRawPointer?, UnsafeMutableRawPointer, UInt64, UInt64
  ) -> Void

  public let context: UnsafeRawPointer?
  /// The job charged for memory allocated on no job's behalf (section 14.5,
  /// decision MM-220): the kernel's root job. Zero when the composition
  /// names none, and then such an allocation fails.
  public let kernelJob: UInt64
  private let cpuProvider: CPUProvider
  private let jobProvider: JobProvider
  private let destructorOperation: Destructor

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    context: UnsafeRawPointer? = nil,
    cpuProvider: CPUProvider,
    jobProvider: JobProvider,
    kernelJob: UInt64 = 0,
    destructor: Destructor
  ) {
    unsafe self.context = context
    self.kernelJob = kernelJob
    unsafe self.cpuProvider = cpuProvider
    unsafe self.jobProvider = jobProvider
    unsafe destructorOperation = destructor
  }

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the word is only handed back to it.
  public func currentCPU() -> Int {
    unsafe cpuProvider(context)
  }

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the word is only handed back to it.
  public func currentJob() -> UInt64 {
    unsafe jobProvider(context)
  }

  /// The job an allocation made now is charged to (section 14.5): the job
  /// the calling code acts for, and the kernel's own when it acts for none.
  ///
  /// The provider answers zero wherever the kernel works for itself: before
  /// the first process exists, in an interrupt handler (whose interrupted
  /// thread is not the one it works for), and in a kernel thread that
  /// serves no single process, such as the pressure thread.
  public func chargedJob() -> UInt64 {
    let job = currentJob()
    return job != 0 ? job : kernelJob
  }

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the word is only handed back to it.
  public func destroy(
    _ pointer: UnsafeMutableRawPointer, typeID: UInt64, descriptor: UInt64
  ) {
    unsafe destructorOperation(context, pointer, typeID, descriptor)
  }
}

/// §14 allocator entry surface consumed through kcore's `KernelAllocator`
/// protocol. The noncopyable struct boundary owns no virtual memory itself:
/// composition supplies fixed small/large backing, object metadata,
/// job-charge metadata and the current CPU/job/destruction environment. As
/// with kcore's mutating protocol contract, composition serializes calls
/// with the kernel lock discipline appropriate to the calling context.
///
/// Every underlying entry point is a single immediate attempt (MM-045). The
/// `waitingOn` forms compose the §14.5 reclamation wait around those entries
/// without changing their ownership discipline: allocator metadata is held
/// only for one finite attempt, the caller's pressure machine reclaims and
/// sleeps outside that ownership, and a later attempt re-enters the allocator
/// from a clean boundary. This makes `AnyContext` exactly one non-sleeping
/// attempt even when the waiting form is named.
public struct TarwinKernelAllocator: ~Copyable, KernelAllocator {
  private var heap: HeapArena
  private var cache: PerCPUCaches
  private var large: LargeObjectAllocator
  private var objects: AllocatorObjectTable
  private let weakTokens: RecordTable<KernelAllocatorWeakToken>
  private var weakFreeHead = -1
  private let environment: KernelAllocatorEnvironment

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    backing: KernelAllocatorBacking,
    cpuCount: Int, linesPerCPU: Int, capacityPerLine: Int,
    largePageSize: Int, smallPolicy: HeapTagPolicy = .noHardwareTags,
    largePolicy: HeapTagPolicy = .noHardwareTags,
    tags: MemoryTagPlatform? = nil,
    largeMapping: LargeMappingPlatform? = nil,
    environment: KernelAllocatorEnvironment
  ) {
    guard unsafe !backing.objectSlots.isEmpty, unsafe !backing.chargeSlots.isEmpty,
      let heap = unsafe HeapArena(
        storage: backing.smallStorage, metadata: backing.smallMetadata,
        policy: smallPolicy, tags: tags),
      let cache = unsafe PerCPUCaches(
        lines: backing.cacheLines, objects: backing.cacheObjects,
        cpuCount: cpuCount, linesPerCPU: linesPerCPU, capacityPerLine: capacityPerLine),
      let large = unsafe LargeObjectAllocator(
        memory: backing.largeMemory, slots: backing.largeSlots,
        pageSize: largePageSize, policy: largePolicy, tags: tags, mapping: largeMapping)
    else { return nil }
    self.heap = heap
    self.cache = cache
    self.large = large
    self.objects = unsafe AllocatorObjectTable(
      objects: backing.objectSlots, chargeSlots: backing.chargeSlots,
      kernelJob: environment.kernelJob)
    self.weakTokens = unsafe RecordTable(backing.weakTokenSlots)
    for index in weakTokens.indices {
      weakTokens[index] = KernelAllocatorWeakToken()
      weakTokens[index].nextFree = index + 1 == weakTokens.count ? -1 : index + 1
    }
    self.weakFreeHead = weakTokens.isEmpty ? -1 : 0
    self.environment = environment
  }

  private func currentCPU() -> Int? {
    let cpu = environment.currentCPU()
    guard cpu >= 0, cpu < cache.cpuCount else { return nil }
    return cpu
  }

  private func smallSizeClass(size: Int, alignment: Int) -> Int? {
    guard size > 0, size <= 65_536, alignment > 0, alignment <= 65_536,
      isPowerOfTwo(UInt64(alignment))
    else { return nil }
    var stride = max(16, alignment)
    while stride < size { stride <<= 1 }
    return stride
  }

  /// Grow one exact type/size zone inside the already-owned small backing.
  /// Slab population is bounded by the fixed 64-slot bitmap. Trying smaller
  /// populations is at most 64 constant steps and lets edge fragments serve
  /// one exact zone without ever changing that zone's type key.
  private mutating func provisionSmall(typeID: UInt64, sizeClass: Int) -> Bool {
    guard typeID != 0, sizeClass > 0 else { return false }
    let preferred = max(1, min(64, 4_096 / sizeClass))
    for slots in stride(from: preferred, through: 1, by: -1) {
      if heap.provision(typeID: typeID, sizeClass: sizeClass, slots: slots) { return true }
    }
    return false
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private mutating func allocateOnce(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, cpu: Int, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    switch kind {
    case .raw:
      return unsafe objects.allocateRaw(
        size: size, alignment: alignment, typeID: typeID, job: job,
        heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    case .counted:
      return unsafe objects.allocateCounted(
        size: size, alignment: alignment, descriptor: descriptor, typeID: typeID,
        job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    case .unique:
      return unsafe objects.allocateUnique(
        size: size, alignment: alignment, descriptor: descriptor, typeID: typeID,
        job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    case .empty:
      return nil
    }
  }

  private func validAllocationShape(size: Int, alignment: Int) -> Bool {
    guard size > 0, alignment > 0, isPowerOfTwo(UInt64(alignment)) else { return false }
    if size <= 65_536, alignment <= 65_536 {
      return smallSizeClass(size: size, alignment: alignment) != nil
    }
    return largeAllocationLayout(
      size: UInt64(size), alignment: UInt64(alignment), pageSize: UInt64(large.pageSize)) != nil
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private mutating func allocateObject(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let cpu = currentCPU(), typeID != 0, validAllocationShape(size: size, alignment: alignment)
    else { return nil }
    let job = environment.chargedJob()
    guard job != 0 else { return nil }

    if let pointer = unsafe allocateOnce(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, cpu: cpu, context: context)
    { return unsafe pointer }

    // A first-use or exhausted exact zone can grow inside memory already
    // owned by the allocator. Do this at most once per entry attempt so a
    // metadata-capacity failure cannot consume the whole heap as empty slabs.
    if size <= 65_536, alignment <= 65_536,
      let sizeClass = smallSizeClass(size: size, alignment: alignment),
      provisionSmall(typeID: typeID, sizeClass: sizeClass),
      let pointer = unsafe allocateOnce(
        kind: kind, size: size, alignment: alignment, descriptor: descriptor,
        typeID: typeID, job: job, cpu: cpu, context: context)
    { return unsafe pointer }

    // A sleepable caller may reclaim or wait outside allocator ownership and
    // then make another single-attempt entry call. No closure runs while the
    // allocator's mutable heap state is exclusively active.
    return nil
  }

  private func intSize(_ value: UInt64) -> Int? {
    guard value <= UInt64(Int.max) else { return nil }
    return Int(value)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private mutating func allocateRequest(
    kind: AllocatorObjectKind, request: KernelAllocationRequest, descriptor: UInt64
  ) -> UnsafeMutableRawPointer? {
    guard let size = intSize(request.size), let alignment = intSize(request.alignment),
      let context: AllocatorContext = {
        switch request.context {
        case .anyContext: return .anyContext
        case .sleepable: return .sleepable
        }
      }()
    else { return nil }
    return unsafe allocateObject(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: request.type, context: context)
  }

  /// §14.1 raw entry in the vocabulary kcore's `KernelAllocator` protocol
  /// fixes for every kernel subsystem. The job is the current-job composition
  /// evidence rather than a caller-controlled integer.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment)
    else { return nil }
    return unsafe allocateObject(
      kind: .raw, size: sizeInt, alignment: alignmentInt, descriptor: 0,
      typeID: type, context: AllocatorContext(flags))
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment)
    else { return nil }
    return unsafe allocateObject(
      kind: .counted, size: sizeInt, alignment: alignmentInt,
      descriptor: UInt64(UInt(bitPattern: descriptor)),
      typeID: type, context: AllocatorContext(flags))
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment)
    else { return nil }
    return unsafe allocateObject(
      kind: .unique, size: sizeInt, alignment: alignmentInt,
      descriptor: UInt64(UInt(bitPattern: descriptor)),
      typeID: type, context: AllocatorContext(flags))
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func allocate(_ request: KernelAllocationRequest) -> UnsafeMutableRawPointer? {
    unsafe allocateRequest(kind: .raw, request: request, descriptor: 0)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func allocateCounted(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer? {
    unsafe allocateRequest(
      kind: .counted, request: request, descriptor: UInt64(UInt(bitPattern: descriptor)))
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func allocateUnique(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer? {
    unsafe allocateRequest(
      kind: .unique, request: request, descriptor: UInt64(UInt(bitPattern: descriptor)))
  }

  /// §14.1 reallocation entry. The execution context is part of the contract;
  /// like allocation, every entry call makes one immediate attempt.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    unsafe reallocate(pointer, size: size, alignment: alignment, context: AllocatorContext(flags))
  }

  /// Concrete reallocation entry with the context required by §14.1.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment),
      validAllocationShape(size: sizeInt, alignment: alignmentInt),
      let cpu = currentCPU(), let original = unsafe objects.objectInfo(pointer),
      original.kind == .raw
    else { return nil }

    if let replacement = unsafe objects.reallocate(
      pointer, size: sizeInt, alignment: alignmentInt,
      heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    { return unsafe replacement }
    if sizeInt <= 65_536, alignmentInt <= 65_536,
      let info = unsafe objects.objectInfo(pointer),
      let sizeClass = smallSizeClass(size: sizeInt, alignment: alignmentInt),
      provisionSmall(typeID: info.typeID, sizeClass: sizeClass),
      let replacement = unsafe objects.reallocate(
        pointer, size: sizeInt, alignment: alignmentInt,
        heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    { return unsafe replacement }

    return nil
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func destroyIfObject(_ pointer: UnsafeMutableRawPointer) {
    guard let info = unsafe objects.objectDestructionInfo(pointer) else { return }
    unsafe environment.destroy(pointer, typeID: info.typeID, descriptor: info.descriptor)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func free(_ pointer: UnsafeMutableRawPointer) {
    let destruction = unsafe objects.objectDestructionInfo(pointer)
    let environment = self.environment
    _ = unsafe objects.free(
      pointer, heap: &heap, large: &large,
      destroy: { pointer in
        if let destruction {
          unsafe environment.destroy(pointer, typeID: destruction.typeID, descriptor: destruction.descriptor)
        }
      })
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func retain(_ pointer: UnsafeMutableRawPointer) {
    _ = unsafe objects.retain(pointer)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func release(_ pointer: UnsafeMutableRawPointer) {
    let destruction = unsafe objects.objectDestructionInfo(pointer)
    let environment = self.environment
    _ = unsafe objects.release(
      pointer, heap: &heap, large: &large,
      destroy: { pointer in
        if let destruction {
          unsafe environment.destroy(pointer, typeID: destruction.typeID, descriptor: destruction.descriptor)
        }
      })
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func tokenPointer(_ index: Int) -> UnsafeMutableRawPointer? {
    guard weakTokens.indices.contains(index), let base = unsafe weakTokens.baseAddress else { return nil }
    return unsafe UnsafeMutableRawPointer(base.advanced(by: index))
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func tokenIndex(_ pointer: UnsafeMutableRawPointer) -> Int? {
    guard let base = unsafe weakTokens.baseAddress else { return nil }
    let baseValue = UInt(bitPattern: base)
    let value = UInt(bitPattern: pointer)
    guard value >= baseValue else { return nil }
    let stride = UInt(MemoryLayout<KernelAllocatorWeakToken>.stride)
    let displacement = value - baseValue
    guard displacement % stride == 0 else { return nil }
    let index = displacement / stride
    guard index < UInt(weakTokens.count) else { return nil }
    return Int(index)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    let index = weakFreeHead
    guard index >= 0, weakTokens.indices.contains(index) else { return nil }
    weakFreeHead = weakTokens[index].nextFree
    weakTokens[index].nextFree = -1
    guard let reference = unsafe objects.weakNew(pointer) else {
      weakTokens[index].nextFree = weakFreeHead
      weakFreeHead = index
      return nil
    }
    weakTokens[index].reference = reference
    weakTokens[index].active = true
    return unsafe tokenPointer(index)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    guard let index = unsafe tokenIndex(token), weakTokens[index].active,
      let reference = weakTokens[index].reference
    else { return nil }
    return unsafe objects.weakLoad(reference)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func weakRelease(_ token: UnsafeMutableRawPointer) {
    guard let index = unsafe tokenIndex(token), weakTokens[index].active else { return }
    let reference = weakTokens[index].reference
    weakTokens[index].active = false
    weakTokens[index].reference = nil
    weakTokens[index].nextFree = weakFreeHead
    weakFreeHead = index
    if let reference { _ = objects.weakRelease(reference) }
  }

  /// `release` in two halves, for a caller whose destructors come back into
  /// the allocator (decision MM-215). See `AllocatorObjectTable.beginRelease`.
  // Invariant: the pointer is handed on as an address; nothing is
  // dereferenced here.
  public mutating func beginRelease(_ pointer: UnsafeMutableRawPointer) -> AllocatorDestructionStep {
    unsafe objects.beginRelease(pointer, heap: &heap, large: &large)
  }

  /// `free` in two halves. See `AllocatorObjectTable.beginFree`.
  // Invariant: the pointer is handed on as an address; nothing is
  // dereferenced here.
  public mutating func beginFree(_ pointer: UnsafeMutableRawPointer) -> AllocatorDestructionStep {
    unsafe objects.beginFree(pointer, heap: &heap, large: &large)
  }

  /// Return the storage of an object whose destruction `beginRelease` or
  /// `beginFree` handed out.
  // Invariant: the pointer is handed on as an address; nothing is
  // dereferenced here.
  public mutating func finishDestruction(_ pointer: UnsafeMutableRawPointer) -> Bool {
    unsafe objects.finishDestruction(pointer, heap: &heap, large: &large)
  }

  /// Begin the small heap's next external quarantine epoch. The caller that
  /// owns reclamation time completes the returned batch only after its grace
  /// interval; allocation itself never fabricates that interval.
  public mutating func beginSmallQuarantine() -> HeapQuarantineBatch? {
    heap.beginQuarantine()
  }

  public mutating func completeSmallQuarantine(_ batch: HeapQuarantineBatch) -> Bool {
    heap.completeQuarantine(batch)
  }

  public mutating func beginLargeQuarantine() -> LargeQuarantineBatch? {
    large.beginQuarantine()
  }

  public mutating func completeLargeQuarantine(_ batch: LargeQuarantineBatch) -> Bool {
    large.completeQuarantine(batch)
  }

  public func charged(job: UInt64) -> UInt64 {
    objects.charged(job: job)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func usesLargeStorage(_ pointer: UnsafeMutableRawPointer) -> Bool? {
    unsafe objects.usesLargeStorage(pointer)
  }
}

extension TarwinKernelAllocator {
  /// §14.1 raw allocation with the context behavior of §14.5 applied at the
  /// allocator boundary. `.anyContext` is exactly the single immediate entry
  /// attempt. `.sleepable` repeats that attempt only after the supplied
  /// reclamation machine reports newly freed memory, and fails when the
  /// machine reports honest exhaustion or interruption. The caller's lock is
  /// held only inside each attempt, never across the sleep.
  public mutating func allocate<Machine: ReclamationWaitMachine & ~Copyable>(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext,
    waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and an allocation the attempt returns is owned by the caller.
      unsafe allocate(size: size, alignment: alignment, type: type, flags: flags)
    }
  }

  /// Counted-object allocation with the same §14.5 waiting contract. The
  /// descriptor is passed unchanged to every attempt; no object is published
  /// or destroyed for an attempt that cannot allocate storage.
  public mutating func allocateCounted<Machine: ReclamationWaitMachine & ~Copyable>(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and an allocation the attempt returns is owned by the caller.
      unsafe allocateCounted(
        size: size, alignment: alignment, descriptor: descriptor, type: type, flags: flags)
    }
  }

  /// Unique-object allocation with the same §14.5 waiting contract. The
  /// descriptor is passed unchanged to every attempt; no object is published
  /// or destroyed for an attempt that cannot allocate storage.
  public mutating func allocateUnique<Machine: ReclamationWaitMachine & ~Copyable>(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and an allocation the attempt returns is owned by the caller.
      unsafe allocateUnique(
        size: size, alignment: alignment, descriptor: descriptor, type: type, flags: flags)
    }
  }

  /// Raw reallocation with the context behavior of §14.5 applied at the
  /// allocator boundary. Each attempt is atomic for the caller: failure
  /// leaves `pointer` and its bytes owned by the original allocation, while
  /// success retires the old storage exactly once. A sleepable retry is made
  /// only after reclamation evidence, never merely because time passed.
  public mutating func reallocate<Machine: ReclamationWaitMachine & ~Copyable>(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: flags, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and `pointer` remains owned by its original allocation unless the attempt succeeds.
      unsafe reallocate(pointer, size: size, alignment: alignment, flags: flags)
    }
  }

  /// Request-form raw allocation with §14.5 waiting. This is the same
  /// operation as the protocol-shaped entry; the request carries the context
  /// used both for the immediate attempt and for deciding whether waiting is
  /// permitted at all.
  public mutating func allocate<Machine: ReclamationWaitMachine & ~Copyable>(
    _ request: KernelAllocationRequest, waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: request.context, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and an allocation the attempt returns is owned by the caller.
      unsafe allocate(request)
    }
  }

  /// Request-form counted allocation with §14.5 waiting.
  public mutating func allocateCounted<Machine: ReclamationWaitMachine & ~Copyable>(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer,
    waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: request.context, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and an allocation the attempt returns is owned by the caller.
      unsafe allocateCounted(request, descriptor: descriptor)
    }
  }

  /// Request-form unique allocation with §14.5 waiting.
  public mutating func allocateUnique<Machine: ReclamationWaitMachine & ~Copyable>(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer,
    waitingOn machine: inout Machine
  ) -> UnsafeMutableRawPointer? {
    unsafe TarwinMM.allocate(in: request.context, machine: &machine) { _ in  // Invariant: the machine is borrowed only for this call, the closure is non-escaping, and an allocation the attempt returns is owned by the caller.
      unsafe allocateUnique(request, descriptor: descriptor)
    }
  }
}
