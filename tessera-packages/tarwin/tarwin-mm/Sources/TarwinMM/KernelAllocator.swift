import KCore

/// Fixed storage borrowed by the complete kernel allocator surface. Every
/// buffer must remain exclusively owned by the allocator composition for the
/// allocator's lifetime; in the kernel these are boot reservations, while
/// hosted tests pin equivalent memory for the fixture lifetime. None of this
/// storage is copied or implicitly allocated by the allocator.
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
    self.smallStorage = smallStorage
    self.smallMetadata = smallMetadata
    self.cacheLines = cacheLines
    self.cacheObjects = cacheObjects
    self.largeMemory = largeMemory
    self.largeSlots = largeSlots
    self.objectSlots = objectSlots
    self.chargeSlots = chargeSlots
    self.weakTokenSlots = weakTokenSlots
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
public struct KernelAllocatorEnvironment {
  public typealias CPUProvider = @convention(c) (UnsafeRawPointer?) -> Int
  public typealias JobProvider = @convention(c) (UnsafeRawPointer?) -> UInt64
  public typealias Destructor = @convention(c) (
    UnsafeRawPointer?, UnsafeMutableRawPointer, UInt64, UInt64
  ) -> Void

  public let context: UnsafeRawPointer?
  private let cpuProvider: CPUProvider
  private let jobProvider: JobProvider
  private let destructorOperation: Destructor

  public init(
    context: UnsafeRawPointer? = nil,
    cpuProvider: CPUProvider,
    jobProvider: JobProvider,
    destructor: Destructor
  ) {
    self.context = context
    self.cpuProvider = cpuProvider
    self.jobProvider = jobProvider
    destructorOperation = destructor
  }

  public func currentCPU() -> Int {
    cpuProvider(context)
  }

  public func currentJob() -> UInt64 {
    jobProvider(context)
  }

  public func destroy(
    _ pointer: UnsafeMutableRawPointer, typeID: UInt64, descriptor: UInt64
  ) {
    destructorOperation(context, pointer, typeID, descriptor)
  }
}

/// §14 allocator entry surface consumed through kcore's `KernelAllocator`
/// protocol. The noncopyable struct boundary owns no virtual memory itself:
/// composition supplies fixed small/large backing, object metadata,
/// job-charge metadata and the current CPU/job/destruction environment. As
/// with kcore's mutating protocol contract, composition serializes calls
/// with the kernel lock discipline appropriate to the calling context.
///
/// Every entry point is a single immediate attempt (MM-045). Sleepable
/// waiting and reclaim are caller-composed outside allocator ownership: the
/// caller reclaims or sleeps, then invokes the entry point again. This keeps
/// exclusive metadata access finite and makes `AnyContext` exactly one
/// non-sleeping attempt.
public struct TarwinKernelAllocator: ~Copyable, KernelAllocator {
  private var heap: HeapArena
  private var cache: PerCPUCaches
  private var large: LargeObjectAllocator
  private var objects: AllocatorObjectTable
  private let weakTokens: UnsafeMutableBufferPointer<KernelAllocatorWeakToken>
  private var weakFreeHead = -1
  private let environment: KernelAllocatorEnvironment

  public init?(
    backing: KernelAllocatorBacking,
    cpuCount: Int, linesPerCPU: Int, capacityPerLine: Int,
    largePageSize: Int, smallPolicy: HeapTagPolicy = .noHardwareTags,
    largePolicy: HeapTagPolicy = .noHardwareTags,
    randomTag: MemoryTagEntropy? = nil,
    environment: KernelAllocatorEnvironment
  ) {
    guard !backing.objectSlots.isEmpty, !backing.chargeSlots.isEmpty,
      let heap = HeapArena(
        storage: backing.smallStorage, metadata: backing.smallMetadata,
        policy: smallPolicy, randomTag: randomTag),
      let cache = PerCPUCaches(
        lines: backing.cacheLines, objects: backing.cacheObjects,
        cpuCount: cpuCount, linesPerCPU: linesPerCPU, capacityPerLine: capacityPerLine),
      let large = LargeObjectAllocator(
        memory: backing.largeMemory, slots: backing.largeSlots,
        pageSize: largePageSize, policy: largePolicy, randomTag: randomTag)
    else { return nil }
    self.heap = heap
    self.cache = cache
    self.large = large
    self.objects = AllocatorObjectTable(
      objects: backing.objectSlots, chargeSlots: backing.chargeSlots)
    self.weakTokens = backing.weakTokenSlots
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

  private mutating func allocateOnce(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, cpu: Int, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    switch kind {
    case .raw:
      return objects.allocateRaw(
        size: size, alignment: alignment, typeID: typeID, job: job,
        heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    case .counted:
      return objects.allocateCounted(
        size: size, alignment: alignment, descriptor: descriptor, typeID: typeID,
        job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    case .unique:
      return objects.allocateUnique(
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

  private mutating func allocateObject(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let cpu = currentCPU(), typeID != 0, validAllocationShape(size: size, alignment: alignment)
    else { return nil }
    let job = environment.currentJob()
    guard job != 0 else { return nil }

    if let pointer = allocateOnce(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, cpu: cpu, context: context)
    { return pointer }

    // A first-use or exhausted exact zone can grow inside memory already
    // owned by the allocator. Do this at most once per entry attempt so a
    // metadata-capacity failure cannot consume the whole heap as empty slabs.
    if size <= 65_536, alignment <= 65_536,
      let sizeClass = smallSizeClass(size: size, alignment: alignment),
      provisionSmall(typeID: typeID, sizeClass: sizeClass),
      let pointer = allocateOnce(
        kind: kind, size: size, alignment: alignment, descriptor: descriptor,
        typeID: typeID, job: job, cpu: cpu, context: context)
    { return pointer }

    // A sleepable caller may reclaim or wait outside allocator ownership and
    // then make another single-attempt entry call. No closure runs while the
    // allocator's mutable heap state is exclusively active.
    return nil
  }

  private func intSize(_ value: UInt64) -> Int? {
    guard value <= UInt64(Int.max) else { return nil }
    return Int(value)
  }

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
    return allocateObject(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: request.type, context: context)
  }

  /// §14.1 raw entry in the vocabulary kcore's `KernelAllocator` protocol
  /// fixes for every kernel subsystem. The job is the current-job composition
  /// evidence rather than a caller-controlled integer.
  public mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment)
    else { return nil }
    return allocateObject(
      kind: .raw, size: sizeInt, alignment: alignmentInt, descriptor: 0,
      typeID: type, context: AllocatorContext(flags))
  }

  public mutating func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment)
    else { return nil }
    return allocateObject(
      kind: .counted, size: sizeInt, alignment: alignmentInt,
      descriptor: UInt64(UInt(bitPattern: descriptor)),
      typeID: type, context: AllocatorContext(flags))
  }

  public mutating func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment)
    else { return nil }
    return allocateObject(
      kind: .unique, size: sizeInt, alignment: alignmentInt,
      descriptor: UInt64(UInt(bitPattern: descriptor)),
      typeID: type, context: AllocatorContext(flags))
  }

  public mutating func allocate(_ request: KernelAllocationRequest) -> UnsafeMutableRawPointer? {
    allocateRequest(kind: .raw, request: request, descriptor: 0)
  }

  public mutating func allocateCounted(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer? {
    allocateRequest(
      kind: .counted, request: request, descriptor: UInt64(UInt(bitPattern: descriptor)))
  }

  public mutating func allocateUnique(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer? {
    allocateRequest(
      kind: .unique, request: request, descriptor: UInt64(UInt(bitPattern: descriptor)))
  }

  /// §14.1 reallocation entry. The execution context is part of the contract;
  /// like allocation, every entry call makes one immediate attempt.
  public mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    reallocate(pointer, size: size, alignment: alignment, context: AllocatorContext(flags))
  }

  /// Concrete reallocation entry with the context required by §14.1.
  public mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let sizeInt = intSize(size), let alignmentInt = intSize(alignment),
      validAllocationShape(size: sizeInt, alignment: alignmentInt),
      let cpu = currentCPU(), let original = objects.objectInfo(pointer),
      original.kind == .raw
    else { return nil }

    if let replacement = objects.reallocate(
      pointer, size: sizeInt, alignment: alignmentInt,
      heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    { return replacement }
    if sizeInt <= 65_536, alignmentInt <= 65_536,
      let info = objects.objectInfo(pointer),
      let sizeClass = smallSizeClass(size: sizeInt, alignment: alignmentInt),
      provisionSmall(typeID: info.typeID, sizeClass: sizeClass),
      let replacement = objects.reallocate(
        pointer, size: sizeInt, alignment: alignmentInt,
        heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
    { return replacement }

    return nil
  }

  private func destroyIfObject(_ pointer: UnsafeMutableRawPointer) {
    guard let info = objects.objectDestructionInfo(pointer) else { return }
    environment.destroy(pointer, typeID: info.typeID, descriptor: info.descriptor)
  }

  public mutating func free(_ pointer: UnsafeMutableRawPointer) {
    let destruction = objects.objectDestructionInfo(pointer)
    let environment = self.environment
    _ = objects.free(
      pointer, heap: &heap, large: &large,
      destroy: { pointer in
        if let destruction {
          environment.destroy(pointer, typeID: destruction.typeID, descriptor: destruction.descriptor)
        }
      })
  }

  public mutating func retain(_ pointer: UnsafeMutableRawPointer) {
    _ = objects.retain(pointer)
  }

  public mutating func release(_ pointer: UnsafeMutableRawPointer) {
    let destruction = objects.objectDestructionInfo(pointer)
    let environment = self.environment
    _ = objects.release(
      pointer, heap: &heap, large: &large,
      destroy: { pointer in
        if let destruction {
          environment.destroy(pointer, typeID: destruction.typeID, descriptor: destruction.descriptor)
        }
      })
  }

  private func tokenPointer(_ index: Int) -> UnsafeMutableRawPointer? {
    guard weakTokens.indices.contains(index), let base = weakTokens.baseAddress else { return nil }
    return UnsafeMutableRawPointer(base.advanced(by: index))
  }

  private func tokenIndex(_ pointer: UnsafeMutableRawPointer) -> Int? {
    guard let base = weakTokens.baseAddress else { return nil }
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

  public mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    let index = weakFreeHead
    guard index >= 0, weakTokens.indices.contains(index) else { return nil }
    weakFreeHead = weakTokens[index].nextFree
    weakTokens[index].nextFree = -1
    guard let reference = objects.weakNew(pointer) else {
      weakTokens[index].nextFree = weakFreeHead
      weakFreeHead = index
      return nil
    }
    weakTokens[index].reference = reference
    weakTokens[index].active = true
    return tokenPointer(index)
  }

  public mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    guard let index = tokenIndex(token), weakTokens[index].active,
      let reference = weakTokens[index].reference
    else { return nil }
    return objects.weakLoad(reference)
  }

  public mutating func weakRelease(_ token: UnsafeMutableRawPointer) {
    guard let index = tokenIndex(token), weakTokens[index].active else { return }
    let reference = weakTokens[index].reference
    weakTokens[index].active = false
    weakTokens[index].reference = nil
    weakTokens[index].nextFree = weakFreeHead
    weakFreeHead = index
    if let reference { _ = objects.weakRelease(reference) }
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

  public func usesLargeStorage(_ pointer: UnsafeMutableRawPointer) -> Bool? {
    objects.usesLargeStorage(pointer)
  }
}
