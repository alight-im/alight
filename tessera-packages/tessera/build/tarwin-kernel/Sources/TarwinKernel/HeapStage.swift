import KCore
import TarwinImage
import TarwinMM
import TarwinMMPorts

// The kernel heap (Tarwin §14), composed from tarwin-mm's `KernelHeap`.
//
// The heap owns no memory of its own: the composition names one extent,
// which `KernelHeapShape` divides into the allocator's records, the
// small-object storage and the range allocations above 64 KiB are placed
// in. The heap stage takes it from the start of the separately randomized
// allocator range (§7.6), on frames from the page allocator, mapped
// writable and never executable, in page leaves:
//
//   guard page | home | guard page | records, small objects, large range
//              | guard page
//
// `home` holds the heap value itself and the architecture's view of the
// large range's page leaves. Device-register mappings come down from the
// end of the same range (DeviceMemory.swift); the two never meet.
//
//   serialization  the heap's own lock, taken with interrupts masked.
//   guard pages    the large range is the architecture port's
//                  (`TarwinMMPorts`): the only reachable pages of it are
//                  live payloads, so the page on either side of an
//                  allocation above 64 KiB, and the allocation once freed,
//                  fault at the access (§14.4).
//   quarantine     freed memory is reused only after a grace interval
//                  (§14.3). One kernel thread owns that time: it advances
//                  the heap's quarantine once per interval while anything
//                  freed is still held, and sleeps without a deadline
//                  otherwise; a free wakes it.
//   sleepable      an allocation that may sleep waits for the quarantine
//                  to release memory and tries again (§14.5).
//   destruction    the descriptor an object is allocated with is the
//                  address of a `KernelTypeDescriptor`.

/// What a counted or unique object is allocated with (§14.1): how the
/// allocator destroys the object when its lifetime ends.
struct KernelTypeDescriptor {
  /// Called once with the object, before its memory is zeroed and
  /// quarantined. Nil for a type with nothing to destroy.
  let destroy: (@convention(c) (UnsafeMutableRawPointer) -> Void)?
}

/// The job kernel memory is charged to while no job exists: the kernel's
/// own. Jobs are not composed yet; when they are, this is the root job.
let kernelOwnJob: UInt64 = 1

/// Interrupt masking of the processor that runs, for the heap's lock.
struct KernelInterrupts: KernelInterruptMask {
  @_semantics("tarwin.context.any")
  func maskInterrupts() -> UInt64 { archMaskInterrupts() }
  @_semantics("tarwin.context.any")
  func restoreInterrupts(_ token: UInt64) { archRestoreInterrupts(token) }
}

typealias KernelHeapReference = KernelHeapHandle<KernelInterrupts>

/// The heap, the architecture's large range and the state of the
/// quarantine's owner. The value lives in the heap's home pages for the
/// kernel's whole life.
struct KernelHeapHome: ~Copyable {
  var heap: KernelHeap<KernelInterrupts>
  /// The extent's parts, for the startup check.
  let smallBase: UInt64
  let smallBytes: UInt64
  let largeBase: UInt64
  let largeBytes: UInt64
  /// Quarantine advances still owed to memory that was freed: the first
  /// freezes it into a batch, the second releases the batch.
  var advancesOwed: UInt8 = 0
  /// The quarantine thread sleeps without a deadline: a free wakes it.
  var quarantineIdle = false
  /// Advances made since boot.
  var advances: UInt64 = 0
}

/// Time freed kernel memory stays unusable before it may be allocated again.
private let quarantineGraceNanoseconds: UInt64 = 100_000_000

private func megabytes(_ count: UInt64) -> UInt64 { count << 20 }

/// Length of the heap's extent for a machine with `usable` bytes of memory:
/// a sixteenth of it, within fixed bounds, in whole pages.
private func heapExtentBytes(usable: UInt64, page: UInt64) -> UInt64 {
  let bytes = min(max(usable / 16, megabytes(4)), megabytes(512))
  return (bytes + page - 1) & ~(page - 1)
}

private let heapProcessor: KernelAllocatorEnvironment.CPUProvider = { _ in
  // The processor running the allocation. The heap lock serializes the
  // allocator's metadata; this index chooses which per-CPU cache front the
  // allocation uses (§14.4), so secondary processors must not all contend
  // for the boot processor's lines once the scheduler runs threads on them.
  currentProcessorIndex()
}

private let heapJob: KernelAllocatorEnvironment.JobProvider = { _ in kernelOwnJob }

private let heapDestroy: KernelAllocatorEnvironment.Destructor = { _, object, _, descriptor in
  // The descriptor was given to allocateCounted or allocateUnique by kernel
  // code and kept in the allocator's records, out of reach of the object's
  // own bytes: it is the address of a KernelTypeDescriptor in the image.
  guard let type = UnsafePointer<KernelTypeDescriptor>(bitPattern: UInt(descriptor)),
    let destroy = type.pointee.destroy
  else { return }
  destroy(object)
}

// Memory tagging (§14.3). On aarch64 the composition turns MTE on before
// the heap exists (`KernelMemory.heapTagging`); the heap then tags through
// the architecture port's IRG/STG platform. Elsewhere tagging never turns
// on, the heap runs the quarantine policy and neither platform operation
// may be reached: one that is, is a kernel that tags memory the processor
// does not check, and stops.
#if !arch(arm64)
  private let heapTagDraw: MemoryTagPlatform.Draw = { _ in schedulerFault(43) }

  private let heapTagStore: MemoryTagPlatform.Store = { _, _, _, _ in schedulerFault(44) }
#endif

/// How the port writes a leaf of the large range: table frames are plain
/// writable memory in the kernel's direct map.
let heapLeafStore: KernelEntryStore.Store = { _, _, _, entry, slot in
  slot.pointee = entry
  return true
}

private func kernelHeapHome() -> UnsafeMutablePointer<KernelHeapHome>? {
  guard let record = bootRecord(),
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
  else { return nil }
  return UnsafeMutablePointer<KernelHeapHome>(bitPattern: UInt(memory.pointee.heap))
}

/// The architecture's large range, in the home pages after the heap value.
private func largeRange(_ home: UnsafeMutablePointer<KernelHeapHome>)
  -> UnsafeMutablePointer<ArchLargeRange>
{
  let alignment = UInt(MemoryLayout<ArchLargeRange>.alignment)
  let after = UInt(bitPattern: home) + UInt(MemoryLayout<KernelHeapHome>.stride)
  return UnsafeMutablePointer<ArchLargeRange>(
    bitPattern: (after + alignment - 1) & ~(alignment - 1)
  ).unsafelyUnwrapped
}

/// The large range of the established heap, for a trap handler. Nil
/// before the heap stage.
func kernelHeapLargeRange() -> UnsafeMutablePointer<ArchLargeRange>? {
  guard let home = kernelHeapHome() else { return nil }
  return largeRange(home)
}

/// The kernel's allocator (§14.1), for kernel code after the heap stage.
/// Nil before it.
func kernelHeap() -> KernelHeapReference? {
  guard let home = kernelHeapHome() else { return nil }
  return withUnsafeMutablePointer(to: &home.pointee.heap) { KernelHeapReference($0) }
}

/// Establish the kernel heap in the allocator range. Called once, by the
/// startup thread, with interrupts masked. False refuses the boot: the
/// range or the page allocator cannot hold the heap, or the large range is
/// not page leaves the architecture's port can change.
func establishKernelHeap(_ record: UnsafeMutablePointer<BootRecord>) -> Bool {
  guard let layout = record.pointee.layout,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    memory.pointee.heap == 0
  else { return false }
  let page = layout.architecture.pageBytes
  let extentBytes = heapExtentBytes(usable: memory.pointee.inventory.usableBytes, page: page)
  guard
    let shape = KernelHeapShape(
      bytes: Int(extentBytes), cpuCount: memory.pointee.processorCount, pageSize: Int(page))
  else { return false }
  var homeBytes = UInt64(MemoryLayout<KernelHeapHome>.stride)
  homeBytes += UInt64(MemoryLayout<ArchLargeRange>.stride + MemoryLayout<ArchLargeRange>.alignment)
  homeBytes = (homeBytes + page - 1) & ~(page - 1)

  let base = layout.base(.allocator)
  let ceiling =
    memory.pointee.nextDeviceEnd != 0
    ? memory.pointee.nextDeviceEnd : base + layout.bytes(.allocator)
  let homeAddress = base + page
  let extent = homeAddress + homeBytes + page
  let end = extent + extentBytes + page
  guard end > base, end <= ceiling else { return false }
  // Claimed before anything is mapped, so no device mapping lands inside.
  memory.pointee.heapEnd = end

  // One page leaf per page: the port changes the large range's leaves in
  // place and refuses a range that has a block leaf. On aarch64 with MTE
  // these are tagged-memory leaves. Their frames are zeroed through the
  // ordinary direct map before the leaf exists; after it exists the heap
  // alone uses the tagged mapping, so no access reuses the untagged alias
  // under different memory attributes.
  let tagging = memory.pointee.heapTagging
  let mapped = withKernelTables(record, layout: layout, tagHeapData: tagging) { tables in
    mapFreshFrames(
      memory, tables: &tables, root: record.pointee.root, layout: layout, virtual: homeAddress,
      bytes: homeBytes)
      && mapFreshFrames(
        memory, tables: &tables, root: record.pointee.root, layout: layout, virtual: extent,
        bytes: extentBytes)
  }
  let smallBase = extent + UInt64(shape.recordBytes)
  let largeBase = smallBase + UInt64(shape.smallBytes)
  guard mapped == true,
    let home = UnsafeMutablePointer<KernelHeapHome>(bitPattern: UInt(homeAddress)),
    let storage = UnsafeMutableRawPointer(bitPattern: UInt(extent))
  else { return false }
  // The large range's leaves, found once in the kernel's tables. From here
  // nothing but the heap's lock holder changes them.
  let range = largeRange(home)
  #if arch(arm64)
    let tags: MemoryTagPlatform? = tagging ? armHeapTagPlatform() : nil
  #else
    // No architecture without memory tagging turns `tagging` on, so this
    // is always nil at runtime. It is not a literal nil: the faulting
    // entries it would construct keep the small arena's indirect tag
    // calls bounded to exactly them, and a heap that somehow tags memory
    // the processor does not check stops instead of running on.
    let tags: MemoryTagPlatform? = tagging
      ? MemoryTagPlatform(draw: heapTagDraw, store: heapTagStore) : nil
  #endif
  guard
    let mapping = archEstablishLargeRange(
      range, root: record.pointee.root, layout: layout, base: largeBase,
      bytes: UInt64(shape.largeBytes)),
    let heap = KernelHeap(
      memory: UnsafeMutableRawBufferPointer(start: storage, count: Int(extentBytes)), shape: shape,
      mask: KernelInterrupts(),
      tagPolicy: kernelHeapTagPolicy(memoryTaggingOnEveryProcessor: tagging),
      tags: tags,
      largeMapping: mapping,
      environment: KernelAllocatorEnvironment(
        cpuProvider: heapProcessor, jobProvider: heapJob, destructor: heapDestroy))
  else { return false }
  home.initialize(
    to: KernelHeapHome(
      heap: heap, smallBase: smallBase, smallBytes: UInt64(shape.smallBytes),
      largeBase: largeBase, largeBytes: UInt64(shape.largeBytes)))
  memory.pointee.heap = UInt64(UInt(bitPattern: home))
  return true
}

/// Memory was freed: the quarantine owes it two advances. Wakes the
/// quarantine thread when it sleeps with nothing to do.
private func noteFreed() {
  let token = archMaskInterrupts()
  defer { archRestoreInterrupts(token) }
  guard let home = kernelHeapHome() else { return }
  home.pointee.advancesOwed = 2
  if home.pointee.quarantineIdle, let machine = kernelScheduler(),
    machine.pointee.quarantineThread != 0
  {
    home.pointee.quarantineIdle = false
    wakeKernelThread(machine.pointee.quarantineThread)
  }
}

/// Raw allocation (§14.1, §14.5). `anyContext` is one attempt that never
/// sleeps. `sleepable` waits for reclamation: the memory the kernel can
/// reclaim for itself is what its quarantine holds, so the caller sleeps
/// until the quarantine thread has released what was freed before the call
/// (two intervals: the batch in flight and the one frozen after it), trying
/// again after each. Callable from a kernel thread with interrupts unmasked
/// when sleepable.
func kernelAllocate(_ request: KernelAllocationRequest) -> UnsafeMutableRawPointer? {
  guard let heap = kernelHeap() else { return nil }
  if let memory = heap.allocate(
    size: request.size, alignment: request.alignment, type: request.type, flags: request.context)
  {
    return memory
  }
  guard request.context == .sleepable else { return nil }
  for _ in 0..<2 {
    let token = archMaskInterrupts()
    sleepRunningThread(nanoseconds: quarantineGraceNanoseconds)
    archRestoreInterrupts(token)
    if let memory = heap.allocate(
      size: request.size, alignment: request.alignment, type: request.type,
      flags: request.context)
    {
      return memory
    }
  }
  return nil
}

/// How a lifetime the kernel holds ends.
private enum HeapLifetimeEnd {
  case free, release, weakRelease
}

@inline(never)
private func endLifetime(_ end: HeapLifetimeEnd, _ memory: UnsafeMutableRawPointer) {
  guard let heap = kernelHeap() else { return }
  switch end {
  case .free: heap.free(memory)
  case .release: heap.release(memory)
  case .weakRelease: heap.weakRelease(memory)
  }
  noteFreed()
}

/// Free raw or unique memory (§14.1).
@inline(__always)
func kernelFree(_ memory: UnsafeMutableRawPointer) { endLifetime(.free, memory) }

/// Drop one strong reference to a counted object (§14.1).
@inline(__always)
func kernelRelease(_ object: UnsafeMutableRawPointer) { endLifetime(.release, object) }

/// Drop a weak reference (§14.1).
@inline(__always)
func kernelWeakRelease(_ token: UnsafeMutableRawPointer) { endLifetime(.weakRelease, token) }

/// Quarantine advances made since boot. Each one settled, on every
/// processor, the withdrawals made before it.
func kernelHeapQuarantineAdvances() -> UInt64 {
  let token = archMaskInterrupts()
  let advances = kernelHeapHome()?.pointee.advances ?? 0
  archRestoreInterrupts(token)
  return advances
}

/// The quarantine's owner thread. Never returns.
func heapQuarantineThread() -> Never {
  while true {
    let token = archMaskInterrupts()
    guard let home = kernelHeapHome(), let heap = kernelHeap() else { schedulerFault(20) }
    if home.pointee.advancesOwed == 0 {
      // Nothing freed is held. Nothing can be freed before the sleep:
      // interrupts are masked from the check to it.
      home.pointee.quarantineIdle = true
      sleepRunningThread()
      archRestoreInterrupts(token)
      continue
    }
    home.pointee.advancesOwed -= 1
    let more = home.pointee.advancesOwed != 0
    archRestoreInterrupts(token)
    // Outside the mask: an advance settles the large range's withdrawals
    // on every processor before it takes the heap's lock.
    heap.advanceQuarantine()
    // A change the tables or the processor did not take leaves a guard
    // page or a freed payload reachable: the heap's integrity is gone.
    guard archLargeRangeIntact(largeRange(home)) else { schedulerFault(21) }
    let again = archMaskInterrupts()
    home.pointee.advances &+= 1
    if more || home.pointee.advancesOwed != 0 {
      sleepRunningThread(nanoseconds: quarantineGraceNanoseconds)
    }
    archRestoreInterrupts(again)
  }
}

// The startup check: before the kernel relies on its heap, the heap answers
// for what §14 says of it, on the storage and the processor it will serve.

/// Type identifiers of the check's own allocations, in no build's type table.
private let checkTypeA: UInt64 = 0x5441_5257_4845_4101
private let checkTypeB: UInt64 = 0x5441_5257_4845_4102
private let checkTypeCounted: UInt64 = 0x5441_5257_4845_4103
private let checkTypeLarge: UInt64 = 0x5441_5257_4845_4104

/// Destructions of the check's counted objects.
nonisolated(unsafe) private var checkDestroyed: UInt64 = 0

nonisolated(unsafe) private var checkDescriptor = KernelTypeDescriptor(destroy: { object in
  // The destructor sees the object's bytes as its owner left them.
  if object.load(as: UInt64.self) == checkTypeCounted { checkDestroyed &+= 1 }
})

private func isZero(_ memory: UnsafeMutableRawPointer, _ bytes: Int) -> Bool {
  var index = 0
  while index < bytes {
    if memory.load(fromByteOffset: index, as: UInt8.self) != 0 { return false }
    index += 1
  }
  return true
}

private func within(_ memory: UnsafeMutableRawPointer, _ bytes: Int, _ base: UInt64, _ size: UInt64)
  -> Bool
{
  let at = UInt64(UInt(bitPattern: memory))
  return at >= base && UInt64(bytes) <= size && at - base <= size - UInt64(bytes)
}

/// Whether the heap behaves as §14 states: allocations are zero-filled and
/// distinct, small ones come from the small storage and those above 64 KiB
/// from the large range, where the kernel's tables translate the payload
/// and neither the page before it nor the page after it, and nothing of it
/// once it is freed; a counted object is destroyed exactly once when its
/// last reference goes, a weak reference to it then loads nothing, freed
/// memory is not handed out again at once, and the kernel's job is charged
/// for exactly what it holds.
@inline(never)
func kernelHeapBehaves() -> Bool {
  guard let home = kernelHeapHome(), let heap = kernelHeap() else { return false }
  let smallBase = home.pointee.smallBase
  let smallBytes = home.pointee.smallBytes
  let largeBase = home.pointee.largeBase
  let largeBytes = home.pointee.largeBytes
  let range = largeRange(home)
  let before = heap.charged(job: kernelOwnJob)

  // Raw allocations of two types.
  guard let a = heap.allocate(size: 48, alignment: 8, type: checkTypeA, flags: .anyContext),
    let b = heap.allocate(size: 48, alignment: 8, type: checkTypeB, flags: .anyContext)
  else { return false }
  guard a != b, isZero(a, 48), isZero(b, 48), within(a, 48, smallBase, smallBytes),
    within(b, 48, smallBase, smallBytes), heap.charged(job: kernelOwnJob) > before
  else { return false }
  a.storeBytes(of: UInt64.max, as: UInt64.self)

  // A counted object: two references, a weak one, destroyed by the second
  // release and not before.
  let destroyedBefore = checkDestroyed
  let counted = withUnsafePointer(to: &checkDescriptor) { descriptor in
    heap.allocateCounted(
      size: 64, alignment: 8, descriptor: UnsafeRawPointer(descriptor), type: checkTypeCounted,
      flags: .anyContext)
  }
  guard let counted, isZero(counted, 64) else { return false }
  counted.storeBytes(of: checkTypeCounted, as: UInt64.self)
  guard let weak = heap.weakNew(counted) else { return false }
  heap.retain(counted)
  kernelRelease(counted)
  guard checkDestroyed == destroyedBefore else { return false }
  kernelRelease(counted)
  guard checkDestroyed == destroyedBefore + 1, heap.weakLoad(weak) == nil else { return false }
  kernelWeakRelease(weak)

  // An allocation above 64 KiB: its pages are the only ones around it the
  // kernel's tables translate.
  let page = archLargeRangePageBytes(range)
  let largeSize = 128 << 10
  guard
    let big = heap.allocate(
      size: UInt64(largeSize), alignment: 16, type: checkTypeLarge, flags: .anyContext)
  else { return false }
  let first = UInt64(UInt(bitPattern: big)) & ~(page - 1)
  let last = (UInt64(UInt(bitPattern: big)) + UInt64(largeSize) - 1) & ~(page - 1)
  guard within(big, largeSize, largeBase, largeBytes), isZero(big, largeSize),
    first > largeBase, last + page < largeBase + largeBytes,
    archLargePageReachable(range, first) == true, archLargePageReachable(range, last) == true,
    archLargePageReachable(range, first - page) == false,
    archLargePageReachable(range, last + page) == false
  else { return false }
  big.storeBytes(of: UInt8.max, toByteOffset: largeSize - 1, as: UInt8.self)
  kernelFree(big)
  guard archLargePageReachable(range, first) == false,
    archLargePageReachable(range, last) == false, archLargeRangeIntact(range)
  else { return false }

  // Freed memory is held back: the same type and size, asked for at once,
  // is other memory, zero-filled.
  kernelFree(a)
  guard let again = heap.allocate(size: 48, alignment: 8, type: checkTypeA, flags: .anyContext)
  else { return false }
  guard again != a, isZero(again, 48) else { return false }
  kernelFree(again)
  kernelFree(b)

  // Everything the check held is uncharged.
  return heap.charged(job: kernelOwnJob) == before
}

#if TARWIN_KERNEL_GUARD_PROBE
  private let probeTypeLarge: UInt64 = 0x5441_5257_4845_4105

  /// Conformance build only (boot-check.sh guard). The allocation ends at
  /// a page boundary, so the byte after its last one is the first byte of
  /// the guard page that follows it.
  @inline(never)
  func writePastLargeAllocation() {
    guard let home = kernelHeapHome(), let heap = kernelHeap() else { return }
    let page = Int(archLargeRangePageBytes(largeRange(home)))
    let bytes = (((64 << 10) + 1 + page - 1) / page) * page
    guard
      let memory = heap.allocate(
        size: UInt64(bytes), alignment: UInt64(page), type: probeTypeLarge, flags: .anyContext)
    else { return }
    let end = memory.assumingMemoryBound(to: UInt8.self) + bytes
    (end - 1).pointee = 1
    end.pointee = 1
    kernelFree(memory)
  }
#endif
