import KCore

public enum AllocatorContext: Equatable, Sendable {
  case sleepable
  case anyContext
}

public enum AllocatorObjectKind: UInt8, Equatable, Sendable {
  case empty = 0
  case raw = 1
  case counted = 2
  case unique = 3
}

/// Out-of-line object metadata. Payload bytes never carry reference counts,
/// type keys or ownership links.
public struct AllocatorObject {
  fileprivate var kind = AllocatorObjectKind.empty
  fileprivate var pointer: UInt = 0
  fileprivate var size = 0
  fileprivate var typeID: UInt64 = 0
  fileprivate var descriptor: UInt64 = 0
  fileprivate var job: UInt64 = 0
  fileprivate var chargeBytes: UInt64 = 0
  fileprivate var large = false
  fileprivate var strong: UInt32 = 0
  fileprivate var weak: UInt32 = 0
  fileprivate var generation: UInt64 = 0
  public init() {}
}

public struct AllocatorWeakReference: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64
}

public enum AllocatorReleaseResult: Equatable {
  case invalid
  case alive
  case destroyed
}

/// TIR heap-entry semantics over a type-isolated small-object arena. The
/// arena is the small-object memory source in this type; large-object mapping
/// and boot contiguous reserves are separate mechanisms. Every small allocation
/// is fronted by the caller's per-CPU cache before entering its type/size zone.
/// `reclaim` is invoked only for sleepable allocation after an immediate
/// failure. It must make progress when it returns true; AnyContext never calls
/// it and never waits.
public struct AllocatorObjectTable: ~Copyable {
  private let objects: UnsafeMutableBufferPointer<AllocatorObject>
  private let ledger: JobMemoryLedger

  /// The charge table is part of the allocator entry implementation, not an
  /// optional observer: every live allocation carries an exact job charge.
  public init(
    objects: UnsafeMutableBufferPointer<AllocatorObject>,
    chargeSlots: UnsafeMutableBufferPointer<JobChargeSlot>
  ) {
    for i in objects.indices { objects[i] = AllocatorObject() }
    self.objects = objects
    self.ledger = JobMemoryLedger(slots: chargeSlots)
  }

  public borrowing func charged(job: UInt64) -> UInt64 {
    ledger.charged(job: job)
  }

  private func smallChargeBytes(size: Int, alignment: Int) -> UInt64? {
    guard size > 0, size <= 65536, alignment > 0, alignment <= 65536,
      isPowerOfTwo(UInt64(alignment))
    else { return nil }
    var stride = UInt64(max(16, alignment))
    while stride < UInt64(size) { stride <<= 1 }
    return stride
  }

  private func chargeBytes(size: Int, alignment: Int, largeBacking: Bool, largePageSize: Int)
    -> UInt64?
  {
    if !largeBacking { return smallChargeBytes(size: size, alignment: alignment) }
    guard size > 0, let layout = largeAllocationLayout(
      size: UInt64(size), alignment: UInt64(alignment), pageSize: UInt64(largePageSize))
    else { return nil }
    return layout.totalBytes
  }

  private func uncharge(_ slot: Int) {
    _ = ledger.uncharge(job: objects[slot].job, bytes: objects[slot].chargeBytes)
  }

  private func slotIndex(_ ptr: UnsafeMutableRawPointer) -> Int? {
    let value = UInt(bitPattern: ptr)
    return objects.indices.first {
      objects[$0].kind != .empty && objects[$0].pointer == value
    }
  }

  private func emptySlot() -> Int? {
    objects.indices.first { objects[$0].kind == .empty }
  }

  /// Clearing metadata must not reset the slot generation. The generation is
  /// the only defense against a stale weak reference naming the next object
  /// that reuses this fixed slot.
  private func clearObject(_ slot: Int) {
    let generation = objects[slot].generation
    objects[slot] = AllocatorObject()
    objects[slot].generation = generation
  }

  private func allocate(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, context: AllocatorContext, largeBacking: Bool,
    chargeBytes: UInt64, allocateBytes: (Int, Int, UInt64) -> UnsafeMutableRawPointer?,
    freeBytes: (UnsafeMutableRawPointer) -> Bool,
    reclaim: () -> Bool
  ) -> UnsafeMutableRawPointer? {
    guard typeID != 0, job != 0, size > 0, chargeBytes != 0, let slot = emptySlot(),
      objects[slot].generation != .max
    else { return nil }
    while true {
      if let ptr = allocateBytes(size, alignment, typeID) {
        guard ledger.charge(job: job, bytes: chargeBytes) else {
          _ = freeBytes(ptr)
          return nil
        }
        objects[slot].kind = kind
        objects[slot].pointer = UInt(bitPattern: ptr)
        objects[slot].size = size
        objects[slot].typeID = typeID
        objects[slot].descriptor = descriptor
        objects[slot].job = job
        objects[slot].chargeBytes = chargeBytes
        objects[slot].large = largeBacking
        objects[slot].strong = 1
        objects[slot].weak = 0
        objects[slot].generation += 1
        return ptr
      }
      if context == .anyContext || !reclaim() { return nil }
    }
  }

  private func allocateSmall(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, heap: inout HeapArena, cpu: Int,
    cache: inout PerCPUCaches, context: AllocatorContext,
    reclaim: () -> Bool
  ) -> UnsafeMutableRawPointer? {
    guard let charge = smallChargeBytes(size: size, alignment: alignment) else { return nil }
    return allocate(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, context: context, largeBacking: false,
      chargeBytes: charge,
      allocateBytes: { size, alignment, typeID in
        heap.allocateCached(size: size, alignment: alignment, typeID: typeID, cpu: cpu, cache: &cache)
      },
      freeBytes: { ptr in heap.free(ptr) },
      reclaim: reclaim)
  }

  /// Route every heap entry through the §14.4 size boundary: allocations
  /// larger than 64 KiB use individually guarded mappings, never type slabs.
  private func allocateRouted(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, heap: inout HeapArena, cpu: Int,
    cache: inout PerCPUCaches, large: inout LargeObjectAllocator, context: AllocatorContext,
    reclaim: () -> Bool
  ) -> UnsafeMutableRawPointer? {
    let useLarge = size > 65536
    guard let charge = chargeBytes(
      size: size, alignment: alignment, largeBacking: useLarge, largePageSize: large.pageSize)
    else { return nil }
    return allocate(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, context: context, largeBacking: useLarge,
      chargeBytes: charge,
      allocateBytes: { size, alignment, typeID in
        if useLarge { return large.allocate(size: size, alignment: alignment, typeID: typeID) }
        return heap.allocateCached(size: size, alignment: alignment, typeID: typeID, cpu: cpu, cache: &cache)
      },
      freeBytes: { ptr in
        if useLarge { return large.free(ptr) }
        return heap.free(ptr)
      },
      reclaim: reclaim)
  }

  public borrowing func allocateRaw(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext, reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateSmall(
      kind: .raw, size: size, alignment: alignment, descriptor: 0, typeID: typeID,
      job: job, heap: &heap, cpu: cpu, cache: &cache, context: context, reclaim: reclaim)
  }

  /// `Tarwin.Allocator.allocate`: unmanaged raw memory, zero-filled.
  public borrowing func allocate(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext, reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateRaw(
      size: size, alignment: alignment, typeID: typeID, job: job, heap: &heap,
      cpu: cpu, cache: &cache, context: context, reclaim: reclaim)
  }

  public borrowing func allocateCounted(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext, reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateSmall(
      kind: .counted, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, context: context,
      reclaim: reclaim)
  }

  public borrowing func allocateUnique(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext, reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateSmall(
      kind: .unique, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, context: context,
      reclaim: reclaim)
  }

  /// `Tarwin.Allocator.allocate` with the kernel's complete small/large
  /// backing pair. This is the entry used after boot once the large-object
  /// reservation exists.
  public borrowing func allocateRaw(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext,
    reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateRouted(
      kind: .raw, size: size, alignment: alignment, descriptor: 0, typeID: typeID,
      job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context,
      reclaim: reclaim)
  }

  public borrowing func allocate(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext,
    reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateRaw(
      size: size, alignment: alignment, typeID: typeID, job: job, heap: &heap,
      cpu: cpu, cache: &cache, large: &large, context: context, reclaim: reclaim)
  }

  public borrowing func allocateCounted(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext,
    reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateRouted(
      kind: .counted, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large,
      context: context, reclaim: reclaim)
  }

  public borrowing func allocateUnique(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext,
    reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    allocateRouted(
      kind: .unique, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large,
      context: context, reclaim: reclaim)
  }

  public borrowing func objectInfo(_ ptr: UnsafeMutableRawPointer) -> (
    kind: AllocatorObjectKind, size: Int, typeID: UInt64, job: UInt64, strong: UInt32, weak: UInt32
  )? {
    guard let i = slotIndex(ptr) else { return nil }
    return (objects[i].kind, objects[i].size, objects[i].typeID, objects[i].job,
      objects[i].strong, objects[i].weak)
  }

  public borrowing func usesLargeStorage(_ ptr: UnsafeMutableRawPointer) -> Bool? {
    guard let i = slotIndex(ptr) else { return nil }
    return objects[i].large
  }

  /// Free raw storage or destroy a consumed unique object. Counted objects
  /// are freed by the last strong release after their destroy policy runs.
  /// Unique destruction runs exactly once before the backing zeroes the bytes;
  /// exact backing ownership is validated first so a wrong-heap failure cannot
  /// leave a live but already-destroyed object.
  public borrowing func free(
    _ ptr: UnsafeMutableRawPointer, heap: inout HeapArena,
    destroy: (UnsafeMutableRawPointer) -> Void = { _ in }
  ) -> Bool {
    guard let i = slotIndex(ptr), objects[i].kind == .raw || objects[i].kind == .unique,
      objects[i].strong != 0
    else { return false }
    if objects[i].kind == .unique {
      guard heap.canFree(ptr) else { return false }
      destroy(ptr)
    }
    guard heap.free(ptr) else { return false }
    uncharge(i)
    clearObject(i)
    return true
  }

  public borrowing func free(
    _ ptr: UnsafeMutableRawPointer, heap: inout HeapArena, large: inout LargeObjectAllocator,
    destroy: (UnsafeMutableRawPointer) -> Void = { _ in }
  ) -> Bool {
    guard let i = slotIndex(ptr), objects[i].kind == .raw || objects[i].kind == .unique,
      objects[i].strong != 0
    else { return false }
    if objects[i].kind == .unique {
      let owned = objects[i].large ? large.canFree(ptr) : heap.canFree(ptr)
      guard owned else { return false }
      destroy(ptr)
    }
    let freed = objects[i].large ? large.free(ptr) : heap.free(ptr)
    guard freed else { return false }
    uncharge(i)
    clearObject(i)
    return true
  }

  public borrowing func retain(_ ptr: UnsafeMutableRawPointer) -> Bool {
    guard let i = slotIndex(ptr), objects[i].kind == .counted,
      objects[i].strong != 0, objects[i].strong != .max
    else { return false }
    objects[i].strong += 1
    return true
  }

  /// The caller's destroy closure is the TIR type's policy. It runs exactly
  /// once, after the last strong count is removed and before the slot bytes
  /// return to the type's quarantine.
  public borrowing func release(
    _ ptr: UnsafeMutableRawPointer, heap: inout HeapArena,
    destroy: (UnsafeMutableRawPointer) -> Void = { _ in }
  ) -> AllocatorReleaseResult {
    guard let i = slotIndex(ptr), objects[i].kind == .counted, objects[i].strong != 0 else {
      return .invalid
    }
    if objects[i].strong > 1 {
      objects[i].strong -= 1
      return .alive
    }
    guard heap.canFree(ptr) else { return .invalid }
    objects[i].strong = 0
    destroy(ptr)
    guard heap.free(ptr) else { return .invalid }
    uncharge(i)
    if objects[i].weak == 0 { clearObject(i) }
    return .destroyed
  }

  public borrowing func release(
    _ ptr: UnsafeMutableRawPointer, heap: inout HeapArena, large: inout LargeObjectAllocator,
    destroy: (UnsafeMutableRawPointer) -> Void = { _ in }
  ) -> AllocatorReleaseResult {
    guard let i = slotIndex(ptr), objects[i].kind == .counted, objects[i].strong != 0 else {
      return .invalid
    }
    if objects[i].strong > 1 {
      objects[i].strong -= 1
      return .alive
    }
    let owned = objects[i].large ? large.canFree(ptr) : heap.canFree(ptr)
    guard owned else { return .invalid }
    objects[i].strong = 0
    destroy(ptr)
    let freed = objects[i].large ? large.free(ptr) : heap.free(ptr)
    guard freed else { return .invalid }
    uncharge(i)
    if objects[i].weak == 0 { clearObject(i) }
    return .destroyed
  }

  public borrowing func weakNew(_ ptr: UnsafeMutableRawPointer) -> AllocatorWeakReference? {
    guard let i = slotIndex(ptr), objects[i].kind == .counted,
      objects[i].strong != 0, objects[i].weak != .max
    else { return nil }
    objects[i].weak += 1
    return AllocatorWeakReference(slot: i, generation: objects[i].generation)
  }

  /// Returns a new strong reference while the object is alive. The caller
  /// releases it with `release`; nil means the object died before the load.
  public borrowing func weakLoad(_ reference: AllocatorWeakReference) -> UnsafeMutableRawPointer? {
    guard objects.indices.contains(reference.slot),
      objects[reference.slot].generation == reference.generation,
      objects[reference.slot].kind == .counted,
      objects[reference.slot].strong != 0,
      objects[reference.slot].strong != .max
    else { return nil }
    objects[reference.slot].strong += 1
    return UnsafeMutableRawPointer(bitPattern: objects[reference.slot].pointer)
  }

  public borrowing func weakRelease(_ reference: AllocatorWeakReference) -> Bool {
    guard objects.indices.contains(reference.slot),
      objects[reference.slot].generation == reference.generation,
      objects[reference.slot].weak != 0
    else { return false }
    objects[reference.slot].weak -= 1
    if objects[reference.slot].weak == 0 && objects[reference.slot].strong == 0 {
      clearObject(reference.slot)
    }
    return true
  }

  /// Reallocate raw memory without changing its type bucket. The original is
  /// untouched on failure. Bytes beyond the old size are already zero because
  /// every arena allocation is zero-filled.
  public borrowing func reallocate(
    _ ptr: UnsafeMutableRawPointer, size: Int, alignment: Int,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext, reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    guard let i = slotIndex(ptr), objects[i].kind == .raw, objects[i].strong != 0,
      heap.canFree(ptr),
      let replacement = allocateRaw(
        size: size, alignment: alignment, typeID: objects[i].typeID, job: objects[i].job,
        heap: &heap, cpu: cpu, cache: &cache, context: context, reclaim: reclaim)
    else { return nil }
    guard let copySource = UnsafeMutableRawPointer(bitPattern: HeapTags.untag(UInt(bitPattern: ptr))),
      let copyTarget = UnsafeMutableRawPointer(
        bitPattern: HeapTags.untag(UInt(bitPattern: replacement)))
    else { return nil }
    copyTarget.copyMemory(from: copySource, byteCount: min(objects[i].size, size))
    guard free(ptr, heap: &heap) else { return nil }
    return replacement
  }

  /// Routed reallocation may cross the 64 KiB boundary in either direction.
  /// The old allocation remains owned until its replacement is fully copied.
  public borrowing func reallocate(
    _ ptr: UnsafeMutableRawPointer, size: Int, alignment: Int,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext,
    reclaim: () -> Bool = { false }
  ) -> UnsafeMutableRawPointer? {
    guard let i = slotIndex(ptr), objects[i].kind == .raw, objects[i].strong != 0,
      objects[i].large ? large.canFree(ptr) : heap.canFree(ptr),
      let replacement = allocateRaw(
        size: size, alignment: alignment, typeID: objects[i].typeID, job: objects[i].job,
        heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context,
        reclaim: reclaim)
    else { return nil }
    guard let copySource = UnsafeMutableRawPointer(bitPattern: HeapTags.untag(UInt(bitPattern: ptr))),
      let copyTarget = UnsafeMutableRawPointer(
        bitPattern: HeapTags.untag(UInt(bitPattern: replacement)))
    else { return nil }
    copyTarget.copyMemory(from: copySource, byteCount: min(objects[i].size, size))
    guard free(ptr, heap: &heap, large: &large) else { return nil }
    return replacement
  }
}
