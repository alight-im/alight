import KCore
import TarwinImage
import TarwinMM

// The kernel heap (Tarwin §14), composed from tarwin-mm's allocator.
//
// The allocator owns no memory of its own: the composition gives it fixed
// backing. The heap stage takes that backing from the start of the
// separately randomized allocator range (§7.6), on frames from the page
// allocator, mapped writable and never executable:
//
//   guard page | allocator records | guard page | small objects | guard page
//              | large objects | guard page
//
// Device-register mappings come down from the end of the same range
// (DeviceMemory.swift); the two never meet.
//
//   serialization  every entry runs with the boot processor's interrupts
//                  masked, which is exclusion while one processor runs.
//   quarantine     freed memory is reused only after a grace interval
//                  (§14.3). One kernel thread owns that time: it freezes
//                  what was freed into a batch, sleeps the interval, and
//                  releases the batch. It sleeps without a deadline while
//                  nothing is waiting; a free wakes it.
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

/// The heap and the state of its quarantine. The value lives in the heap's
/// record pages and is reached only through `withKernelHeap`.
struct KernelHeap: ~Copyable {
  var allocator: TarwinKernelAllocator
  let smallBase: UInt64
  let smallBytes: UInt64
  let largeBase: UInt64
  let largeBytes: UInt64
  /// Batches the quarantine thread froze and has not released yet.
  var small: HeapQuarantineBatch?
  var large: LargeQuarantineBatch?
  /// Batches released since boot.
  var releases: UInt64 = 0
  /// The quarantine thread sleeps without a deadline: a free wakes it.
  var quarantineIdle = false
  /// Freed since the quarantine thread last froze a batch.
  var freedSinceBatch = false
}

/// Time freed kernel memory stays unusable before it may be allocated again.
private let quarantineGraceNanoseconds: UInt64 = 100_000_000

/// Per-processor cache fronts: lines (one per zone a processor has open)
/// and objects per line.
private let cacheLinesPerProcessor = 32
private let cacheObjectsPerLine = 32

private func megabytes(_ count: UInt64) -> UInt64 { count << 20 }

/// Sizes of the heap for a machine with `usable` bytes of memory: the small
/// arena a sixty-fourth of it and the large region a thirty-second, each
/// within fixed bounds. One small arena indexes at most 4096 slabs, which
/// 16 MiB already exceeds for every size class.
private func heapSizes(usable: UInt64, page: UInt64) -> (small: UInt64, large: UInt64) {
  let small = min(max(usable / 64, megabytes(1)), megabytes(16))
  let large = min(max(usable / 32, megabytes(1)), megabytes(256))
  return ((small + page - 1) & ~(page - 1), (large + page - 1) & ~(page - 1))
}

private let heapProcessor: KernelAllocatorEnvironment.CPUProvider = { _ in
  // The one processor the composition brings up (composedProcessorCount).
  0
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

// Memory tagging (§14.3). The allocator tags through two platform
// operations. No architecture's startup turns tagging on yet
// (`KernelMemory.heapTagging` stays false), so the heap runs the quarantine
// policy and neither operation may be reached: one that is, is a kernel
// that tags memory the processor does not check, and stops.
private let heapTagDraw: MemoryTagPlatform.Draw = { _ in schedulerFault(23) }

private let heapTagStore: MemoryTagPlatform.Store = { _, _, _, _ in schedulerFault(24) }

private func kernelHeap() -> UnsafeMutablePointer<KernelHeap>? {
  guard let record = bootRecord(),
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
  else { return nil }
  return UnsafeMutablePointer<KernelHeap>(bitPattern: UInt(memory.pointee.heap))
}

/// Establish the kernel heap in the allocator range. Called once, by the
/// startup thread, with interrupts masked. False refuses the boot: the
/// range or the page allocator cannot hold the heap.
func establishKernelHeap(_ record: UnsafeMutablePointer<BootRecord>) -> Bool {
  guard let layout = record.pointee.layout,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
    memory.pointee.heap == 0
  else { return false }
  let page = layout.architecture.pageBytes
  let sizes = heapSizes(usable: memory.pointee.inventory.usableBytes, page: page)
  let processors = memory.pointee.processorCount
  let tagging = memory.pointee.heapTagging
  let slabCount = 4096
  let lineCount = processors * cacheLinesPerProcessor
  let cachedCount = lineCount * cacheObjectsPerLine
  // A large allocation is at least a payload page between two guard pages.
  let largeCount = Int(sizes.large / (3 * page))
  // One record per live allocation: the smallest slot is 16 bytes, but a
  // heap of nothing but those is not what the kernel holds; one record per
  // 256 bytes of small arena, and one per large allocation.
  let objectCount = Int(sizes.small / 256) + largeCount
  let chargeCount = 1024
  let weakCount = objectCount / 16

  var recordBytes: UInt64 = 0
  recordBytes += MetadataCarver.bytes(KernelHeap.self, count: 1)
  recordBytes += MetadataCarver.bytes(HeapSlab.self, count: slabCount)
  recordBytes += MetadataCarver.bytes(CacheLine.self, count: lineCount)
  recordBytes += MetadataCarver.bytes(UInt.self, count: cachedCount)
  recordBytes += MetadataCarver.bytes(LargeAllocationSlot.self, count: largeCount)
  recordBytes += MetadataCarver.bytes(AllocatorObject.self, count: objectCount)
  recordBytes += MetadataCarver.bytes(JobChargeSlot.self, count: chargeCount)
  recordBytes += MetadataCarver.bytes(KernelAllocatorWeakToken.self, count: weakCount)
  recordBytes = (recordBytes + page - 1) & ~(page - 1)

  let base = layout.base(.allocator)
  let ceiling =
    memory.pointee.nextDeviceEnd != 0
    ? memory.pointee.nextDeviceEnd : base + layout.bytes(.allocator)
  let records = base + page
  let small = records + recordBytes + page
  let large = small + sizes.small + page
  let end = large + sizes.large + page
  guard largeCount > 0, weakCount > 0, end > base, end <= ceiling else { return false }
  // Claimed before anything is mapped, so no device mapping lands inside.
  memory.pointee.heapEnd = end

  let mapped = withKernelTables(record, layout: layout) { tables in
    mapFreshFrames(
      memory, tables: &tables, root: record.pointee.root, layout: layout, virtual: records,
      bytes: recordBytes)
      && mapFreshFrames(
        memory, tables: &tables, root: record.pointee.root, layout: layout, virtual: small,
        bytes: sizes.small)
      && mapFreshFrames(
        memory, tables: &tables, root: record.pointee.root, layout: layout, virtual: large,
        bytes: sizes.large)
  }
  guard mapped == true else { return false }

  var carver = MetadataCarver(next: records, end: records + recordBytes)
  guard let home = carver.take(KernelHeap.self, count: 1)?.baseAddress,
    let slabs = carver.take(HeapSlab.self, count: slabCount),
    let lines = carver.take(CacheLine.self, count: lineCount),
    let cached = carver.take(UInt.self, count: cachedCount),
    let largeSlots = carver.take(LargeAllocationSlot.self, count: largeCount),
    let objects = carver.take(AllocatorObject.self, count: objectCount),
    let charges = carver.take(JobChargeSlot.self, count: chargeCount),
    let weak = carver.take(KernelAllocatorWeakToken.self, count: weakCount),
    let smallStorage = UnsafeMutableRawPointer(bitPattern: UInt(small)),
    let largeStorage = UnsafeMutableRawPointer(bitPattern: UInt(large))
  else { return false }
  // The allocator takes its record storage initialized.
  slabs.initialize(repeating: HeapSlab())
  lines.initialize(repeating: CacheLine())
  cached.initialize(repeating: 0)
  largeSlots.initialize(repeating: LargeAllocationSlot())
  objects.initialize(repeating: AllocatorObject())
  charges.initialize(repeating: JobChargeSlot())
  weak.initialize(repeating: KernelAllocatorWeakToken())

  let backing = KernelAllocatorBacking(
    smallStorage: UnsafeMutableRawBufferPointer(start: smallStorage, count: Int(sizes.small)),
    smallMetadata: slabs, cacheLines: lines, cacheObjects: cached,
    largeMemory: UnsafeMutableRawBufferPointer(start: largeStorage, count: Int(sizes.large)),
    largeSlots: largeSlots, objectSlots: objects, chargeSlots: charges, weakTokenSlots: weak)
  guard
    let allocator = TarwinKernelAllocator(
      backing: backing, cpuCount: processors, linesPerCPU: cacheLinesPerProcessor,
      capacityPerLine: cacheObjectsPerLine, largePageSize: Int(page),
      smallPolicy: tagging ? .synchronousMTE : .noHardwareTags,
      largePolicy: tagging ? .synchronousMTE : .noHardwareTags,
      tags: tagging ? MemoryTagPlatform(draw: heapTagDraw, store: heapTagStore) : nil,
      environment: KernelAllocatorEnvironment(
        cpuProvider: heapProcessor, jobProvider: heapJob, destructor: heapDestroy))
  else { return false }
  home.initialize(
    to: KernelHeap(
      allocator: allocator, smallBase: small, smallBytes: sizes.small, largeBase: large,
      largeBytes: sizes.large))
  memory.pointee.heap = UInt64(UInt(bitPattern: home))
  return true
}

/// One call into the allocator (§14.1), serialized. Nil before the heap
/// stage. A call that frees memory wakes the quarantine thread when it
/// sleeps with nothing to do.
func withKernelAllocator<R>(
  freeing: Bool = false, _ body: (inout TarwinKernelAllocator) -> R
) -> R? {
  let token = archMaskInterrupts()
  defer { archRestoreInterrupts(token) }
  guard let heap = kernelHeap() else { return nil }
  let result = body(&heap.pointee.allocator)
  if freeing {
    heap.pointee.freedSinceBatch = true
    if heap.pointee.quarantineIdle {
      heap.pointee.quarantineIdle = false
      wakeKernelThread(heapQuarantineThreadID)
    }
  }
  return result
}

/// Raw allocation (§14.1, §14.5). `anyContext` is one attempt that never
/// sleeps. `sleepable` waits for reclamation: the memory the kernel can
/// reclaim for itself is what its quarantine holds, so the caller sleeps
/// until the quarantine thread has released what was freed before the call
/// (two releases: the batch in flight and the one frozen after it), trying
/// again after each. Callable from a kernel thread with interrupts unmasked
/// when sleepable.
func kernelAllocate(_ request: KernelAllocationRequest) -> UnsafeMutableRawPointer? {
  if let memory = withKernelAllocator({ $0.allocate(request) }) ?? nil { return memory }
  guard request.context == .sleepable else { return nil }
  for _ in 0..<2 {
    let token = archMaskInterrupts()
    sleepRunningThread(nanoseconds: quarantineGraceNanoseconds)
    archRestoreInterrupts(token)
    if let memory = withKernelAllocator({ $0.allocate(request) }) ?? nil { return memory }
  }
  return nil
}

/// The quarantine's owner thread. Never returns.
func heapQuarantineThread() -> Never {
  while true {
    let token = archMaskInterrupts()
    guard let heap = kernelHeap() else { schedulerFault(20) }
    heap.pointee.freedSinceBatch = false
    heap.pointee.small = heap.pointee.allocator.beginSmallQuarantine()
    heap.pointee.large = heap.pointee.allocator.beginLargeQuarantine()
    if heap.pointee.small == nil && heap.pointee.large == nil {
      // Nothing was freed. Nothing can have been since: interrupts are
      // masked from the check to the sleep.
      heap.pointee.quarantineIdle = true
      sleepRunningThread()
      archRestoreInterrupts(token)
      continue
    }
    sleepRunningThread(nanoseconds: quarantineGraceNanoseconds)
    // The interval has passed for exactly these batches.
    if let batch = heap.pointee.small {
      guard heap.pointee.allocator.completeSmallQuarantine(batch) else { schedulerFault(21) }
      heap.pointee.small = nil
    }
    if let batch = heap.pointee.large {
      guard heap.pointee.allocator.completeLargeQuarantine(batch) else { schedulerFault(22) }
      heap.pointee.large = nil
    }
    heap.pointee.releases &+= 1
    archRestoreInterrupts(token)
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
/// distinct, small ones come from the small arena and those above 64 KiB
/// from the large region, a counted object is destroyed exactly once when
/// its last reference goes, a weak reference to it then loads nothing,
/// freed memory is not handed out again at once, and the kernel's job is
/// charged for exactly what it holds.
@inline(never)
func kernelHeapBehaves() -> Bool {
  guard let heap = kernelHeap() else { return false }
  let smallBase = heap.pointee.smallBase
  let smallBytes = heap.pointee.smallBytes
  let largeBase = heap.pointee.largeBase
  let largeBytes = heap.pointee.largeBytes
  guard let before = withKernelAllocator({ $0.charged(job: kernelOwnJob) }) else { return false }

  // Raw allocations of two types.
  guard let a = withKernelAllocator({
      $0.allocate(size: 48, alignment: 8, type: checkTypeA, flags: .anyContext)
    }) ?? nil,
    let b = withKernelAllocator({
      $0.allocate(size: 48, alignment: 8, type: checkTypeB, flags: .anyContext)
    }) ?? nil
  else { return false }
  guard a != b, isZero(a, 48), isZero(b, 48), within(a, 48, smallBase, smallBytes),
    within(b, 48, smallBase, smallBytes),
    let held = withKernelAllocator({ $0.charged(job: kernelOwnJob) }), held > before
  else { return false }
  a.storeBytes(of: UInt64.max, as: UInt64.self)

  // A counted object: two references, a weak one, destroyed by the second
  // release and not before.
  let destroyedBefore = checkDestroyed
  let counted = withUnsafePointer(to: &checkDescriptor) { descriptor in
    withKernelAllocator {
      $0.allocateCounted(
        size: 64, alignment: 8, descriptor: UnsafeRawPointer(descriptor), type: checkTypeCounted,
        flags: .anyContext)
    } ?? nil
  }
  guard let counted, isZero(counted, 64) else { return false }
  counted.storeBytes(of: checkTypeCounted, as: UInt64.self)
  guard let weak = withKernelAllocator({ $0.weakNew(counted) }) ?? nil else { return false }
  _ = withKernelAllocator { $0.retain(counted) }
  _ = withKernelAllocator(freeing: true) { $0.release(counted) }
  guard checkDestroyed == destroyedBefore else { return false }
  _ = withKernelAllocator(freeing: true) { $0.release(counted) }
  guard checkDestroyed == destroyedBefore + 1,
    (withKernelAllocator({ $0.weakLoad(weak) }) ?? nil) == nil
  else { return false }
  _ = withKernelAllocator(freeing: true) { $0.weakRelease(weak) }

  // An allocation above 64 KiB.
  let largeSize = 128 << 10
  guard let big = withKernelAllocator({
      $0.allocate(size: UInt64(largeSize), alignment: 16, type: checkTypeLarge, flags: .anyContext)
    }) ?? nil
  else { return false }
  guard within(big, largeSize, largeBase, largeBytes), isZero(big, largeSize),
    withKernelAllocator({ $0.usesLargeStorage(big) }) ?? nil == true
  else { return false }
  big.storeBytes(of: UInt8.max, toByteOffset: largeSize - 1, as: UInt8.self)
  _ = withKernelAllocator(freeing: true) { $0.free(big) }

  // Freed memory is held back: the same type and size, asked for at once,
  // is other memory, zero-filled.
  _ = withKernelAllocator(freeing: true) { $0.free(a) }
  guard let again = withKernelAllocator({
      $0.allocate(size: 48, alignment: 8, type: checkTypeA, flags: .anyContext)
    }) ?? nil
  else { return false }
  guard again != a, isZero(again, 48) else { return false }
  _ = withKernelAllocator(freeing: true) { $0.free(again) }
  _ = withKernelAllocator(freeing: true) { $0.free(b) }

  // Everything the check held is uncharged.
  return withKernelAllocator({ $0.charged(job: kernelOwnJob) }) == before
}
