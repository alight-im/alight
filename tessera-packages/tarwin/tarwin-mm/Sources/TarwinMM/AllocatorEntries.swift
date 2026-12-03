import KCore

public enum AllocatorContext: Equatable, Sendable {
  case sleepable
  case anyContext

  /// The execution-context vocabulary of kcore's allocation contract, mapped
  /// one-to-one onto the allocator's internal context. The two enumerations
  /// are the same §14.5 fact; kcore owns the public spelling.
  public init(_ context: KernelAllocationContext) {
    switch context {
    case .sleepable: self = .sleepable
    case .anyContext: self = .anyContext
    }
  }
}

public enum AllocatorObjectKind: UInt8, Equatable, Sendable {
  case empty = 0
  case raw = 1
  case counted = 2
  case unique = 3
}

fileprivate enum AllocatorObjectSlotState: UInt8 {
  /// On the table's free list; names no object.
  case free = 0
  /// Holds a live object and is linked into its pointer's hash chain.
  case occupied = 1
  /// A dead counted object retained only by weak references. It is on no
  /// hash chain, so pointer lookup cannot find it, and on no free list, so
  /// its slot and generation stay bound until the final weak reference goes.
  case deadWeak = 2
}

/// Out-of-line object metadata. Payload bytes never carry reference counts,
/// type keys or ownership links.
public struct AllocatorObject {
  fileprivate var kind = AllocatorObjectKind.empty
  fileprivate var state = AllocatorObjectSlotState.free
  /// Head of the pointer-hash chain whose bucket index is this slot's index.
  /// It belongs to the bucket, not to the object held here, and survives
  /// every change of this slot's own state.
  fileprivate var bucketHead = -1
  /// Next slot of the hash chain while occupied, of the free list while free.
  fileprivate var chainNext = -1
  /// Free-list head of the whole table, kept in slot 0 only: the table's
  /// operations are borrowing, so its index state lives in caller storage.
  fileprivate var freeHead = -1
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

/// Swift kernel-profile heap-entry semantics over a type-isolated small-object
/// arena. The arena is the small-object memory source in this type; large-object mapping
/// and boot contiguous reserves are separate mechanisms. Every small allocation
/// is fronted by the caller's per-CPU cache before entering its type/size zone.
/// Allocation is single-attempt. Sleepable waiting is caller-composed retry
/// around separate attempts: no synchronous reclaim closure can mutate the
/// same backing while the allocator's exclusive access is active.
public struct AllocatorObjectTable: ~Copyable {
  private let objects: UnsafeMutableBufferPointer<AllocatorObject>
  private let ledger: JobMemoryLedger

  /// The charge table is part of the allocator entry implementation, not an
  /// optional observer: every live allocation carries an exact job charge.
  public init(
    objects: UnsafeMutableBufferPointer<AllocatorObject>,
    chargeSlots: UnsafeMutableBufferPointer<JobChargeSlot>
  ) {
    for i in objects.indices {
      objects[i] = AllocatorObject()
      objects[i].chainNext = i + 1 == objects.count ? -1 : i + 1
    }
    if !objects.isEmpty { objects[0].freeHead = 0 }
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

  private func hashIndex(_ pointer: UInt) -> Int? {
    guard !objects.isEmpty else { return nil }
    // MurmurHash3's 64-bit finalizer. Pointer values are already unique, but
    // their low bits are highly regular because zone slots are aligned; the
    // avalanche mix keeps linear probes distributed across the fixed table.
    var x = UInt64(pointer)
    x ^= x >> 33
    x &*= 0xff51_afd7_ed55_8ccd
    x ^= x >> 33
    x &*= 0xc4ce_b9fe_1a85_ec53
    x ^= x >> 33
    return Int(x % UInt64(objects.count))
  }

  /// Chained lookup in the fixed object table. Each bucket's chain holds
  /// exactly the live objects whose pointers hash to it, so retain, release,
  /// weak and free entry points cost the table's load factor: neither the
  /// number of unrelated objects nor how many objects have ever been freed.
  private func slotIndex(
    _ ptr: UnsafeMutableRawPointer, probes: UnsafeMutablePointer<Int>? = nil
  ) -> Int? {
    let value = UInt(bitPattern: ptr)
    guard let bucket = hashIndex(value) else { return nil }
    var cursor = objects[bucket].bucketHead
    // A chain cannot be longer than the table; the bound only stops a walk
    // over links corrupted outside the allocator's serialized ownership.
    for _ in 0..<objects.count {
      guard objects.indices.contains(cursor) else { return nil }
      probes?.pointee += 1
      if objects[cursor].pointer == value { return cursor }
      cursor = objects[cursor].chainNext
    }
    return nil
  }

  /// Diagnostic evidence for the fixed-table index: the number of slots the
  /// last lookup would inspect. Kernel operations do not depend on this value;
  /// conformance tests use it to prove that unrelated object count is not the
  /// cost of retain, release, weak or free entry points.
  borrowing func lookupProbeCount(_ ptr: UnsafeMutableRawPointer) -> Int {
    var probes = 0
    _ = slotIndex(ptr, probes: &probes)
    return probes
  }

  /// Bind a free slot to a freshly allocated pointer and link it at the head
  /// of the pointer's hash chain. A pointer already live in the table is
  /// refused. The slot comes off the free list in constant time.
  private func insertionSlot(pointer: UInt) -> Int? {
    guard let bucket = hashIndex(pointer) else { return nil }
    var cursor = objects[bucket].bucketHead
    for _ in 0..<objects.count {
      guard objects.indices.contains(cursor) else { break }
      if objects[cursor].pointer == pointer { return nil }
      cursor = objects[cursor].chainNext
    }
    let slot = objects[0].freeHead
    guard objects.indices.contains(slot), objects[slot].state == .free else { return nil }
    objects[0].freeHead = objects[slot].chainNext
    objects[slot].state = .occupied
    objects[slot].pointer = pointer
    objects[slot].chainNext = objects[bucket].bucketHead
    objects[bucket].bucketHead = slot
    return slot
  }

  /// Take an occupied slot off its hash chain. The walk to its predecessor
  /// is the same load-factor-bounded chain a lookup follows.
  private func unlinkFromChain(_ slot: Int) {
    guard objects[slot].state == .occupied, let bucket = hashIndex(objects[slot].pointer)
    else { return }
    let next = objects[slot].chainNext
    objects[slot].chainNext = -1
    if objects[bucket].bucketHead == slot {
      objects[bucket].bucketHead = next
      return
    }
    var cursor = objects[bucket].bucketHead
    for _ in 0..<objects.count {
      guard objects.indices.contains(cursor) else { return }
      if objects[cursor].chainNext == slot {
        objects[cursor].chainNext = next
        return
      }
      cursor = objects[cursor].chainNext
    }
  }

  /// A destroyed counted object that weak references still name leaves the
  /// pointer index at once, so its address can be allocated again, but keeps
  /// its slot until the last weak reference is released.
  private func retainForWeakReferences(_ slot: Int) {
    unlinkFromChain(slot)
    objects[slot].state = .deadWeak
  }

  /// Clearing metadata must not reset the slot generation. The generation is
  /// the only defense against a stale weak reference naming the next object
  /// that reuses this fixed slot. The slot returns to the free list unless
  /// its generation is exhausted, in which case it is retired for good.
  private func clearObject(_ slot: Int) {
    unlinkFromChain(slot)
    let generation = objects[slot].generation
    let bucketHead = objects[slot].bucketHead
    let freeHead = objects[slot].freeHead
    objects[slot] = AllocatorObject()
    objects[slot].generation = generation
    objects[slot].bucketHead = bucketHead
    objects[slot].freeHead = freeHead
    guard generation != .max else { return }
    objects[slot].chainNext = objects[0].freeHead
    objects[0].freeHead = slot
  }

  private func allocate(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, context: AllocatorContext, largeBacking: Bool,
    chargeBytes: UInt64, allocateBytes: (Int, Int, UInt64) -> UnsafeMutableRawPointer?,
    freeBytes: (UnsafeMutableRawPointer) -> Bool
  ) -> UnsafeMutableRawPointer? {
    // Charge before touching backing memory. A charge-table failure must not
    // turn an otherwise failed allocation into quarantined memory, and an
    // allocation failure can exactly undo the provisional charge because the
    // object is not yet published.
    guard typeID != 0, job != 0, size > 0, chargeBytes != 0,
      ledger.charge(job: job, bytes: chargeBytes)
    else { return nil }
    guard let ptr = allocateBytes(size, alignment, typeID) else {
      _ = ledger.uncharge(job: job, bytes: chargeBytes)
      return nil
    }
    guard let slot = insertionSlot(pointer: UInt(bitPattern: ptr)) else {
      _ = freeBytes(ptr)
      _ = ledger.uncharge(job: job, bytes: chargeBytes)
      return nil
    }
    objects[slot].kind = kind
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

  private func allocateSmall(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, heap: inout HeapArena, cpu: Int,
    cache: inout PerCPUCaches, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let charge = smallChargeBytes(size: size, alignment: alignment) else { return nil }
    return allocate(
      kind: kind, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, context: context, largeBacking: false,
      chargeBytes: charge,
      allocateBytes: { size, alignment, typeID in
        heap.allocateCached(size: size, alignment: alignment, typeID: typeID, cpu: cpu, cache: &cache)
      },
      freeBytes: { ptr in heap.free(ptr) })
  }

  /// Route every heap entry through the §14.4 size boundary: allocations
  /// larger than 64 KiB use individually guarded mappings, never type slabs.
  private func allocateRouted(
    kind: AllocatorObjectKind, size: Int, alignment: Int, descriptor: UInt64,
    typeID: UInt64, job: UInt64, heap: inout HeapArena, cpu: Int,
    cache: inout PerCPUCaches, large: inout LargeObjectAllocator, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    // Individually guarded mappings are mandatory above 64 KiB. They are
    // also the backing for alignments the small-zone size classes cannot
    // represent; alignments within that 64 KiB limit remain ordinary slabs.
    let useLarge = size > 65536 || alignment > 65536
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
      })
  }

  public borrowing func allocateRaw(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateSmall(
      kind: .raw, size: size, alignment: alignment, descriptor: 0, typeID: typeID,
      job: job, heap: &heap, cpu: cpu, cache: &cache, context: context)
  }

  /// `Tarwin.Allocator.allocate`: unmanaged raw memory, zero-filled.
  public borrowing func allocate(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateRaw(
      size: size, alignment: alignment, typeID: typeID, job: job, heap: &heap,
      cpu: cpu, cache: &cache, context: context)
  }

  public borrowing func allocateCounted(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateSmall(
      kind: .counted, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, context: context)
  }

  public borrowing func allocateUnique(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateSmall(
      kind: .unique, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, context: context)
  }

  /// `Tarwin.Allocator.allocate` with the kernel's complete small/large
  /// backing pair. This is the entry used after boot once the large-object
  /// reservation exists.
  public borrowing func allocateRaw(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateRouted(
      kind: .raw, size: size, alignment: alignment, descriptor: 0, typeID: typeID,
      job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
  }

  public borrowing func allocate(
    size: Int, alignment: Int, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateRaw(
      size: size, alignment: alignment, typeID: typeID, job: job, heap: &heap,
      cpu: cpu, cache: &cache, large: &large, context: context)
  }

  public borrowing func allocateCounted(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateRouted(
      kind: .counted, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large,
      context: context)
  }

  public borrowing func allocateUnique(
    size: Int, alignment: Int, descriptor: UInt64, typeID: UInt64, job: UInt64,
    heap: inout HeapArena, cpu: Int, cache: inout PerCPUCaches,
    large: inout LargeObjectAllocator, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    allocateRouted(
      kind: .unique, size: size, alignment: alignment, descriptor: descriptor,
      typeID: typeID, job: job, heap: &heap, cpu: cpu, cache: &cache, large: &large,
      context: context)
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

  /// Compiler-supplied type and destruction descriptor for a counted or
  /// unique object, resolved with one pointer-index lookup. Raw objects carry
  /// descriptor zero. The complete allocator surface reads this only while
  /// the object entry is still live.
  public borrowing func objectDestructionInfo(_ ptr: UnsafeMutableRawPointer) -> (
    typeID: UInt64, descriptor: UInt64
  )? {
    guard let i = slotIndex(ptr) else { return nil }
    return (objects[i].typeID, objects[i].descriptor)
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

  /// The caller's destroy closure is the Swift type's kernel destruction policy. It runs exactly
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
    if objects[i].weak == 0 {
      clearObject(i)
    } else {
      retainForWeakReferences(i)
    }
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
    if objects[i].weak == 0 {
      clearObject(i)
    } else {
      retainForWeakReferences(i)
    }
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
    context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let i = slotIndex(ptr), objects[i].kind == .raw, objects[i].strong != 0,
      heap.canFree(ptr),
      let replacement = allocateRaw(
        size: size, alignment: alignment, typeID: objects[i].typeID, job: objects[i].job,
        heap: &heap, cpu: cpu, cache: &cache, context: context)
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
    large: inout LargeObjectAllocator, context: AllocatorContext
  ) -> UnsafeMutableRawPointer? {
    guard let i = slotIndex(ptr), objects[i].kind == .raw, objects[i].strong != 0,
      objects[i].large ? large.canFree(ptr) : heap.canFree(ptr),
      let replacement = allocateRaw(
        size: size, alignment: alignment, typeID: objects[i].typeID, job: objects[i].job,
        heap: &heap, cpu: cpu, cache: &cache, large: &large, context: context)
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
