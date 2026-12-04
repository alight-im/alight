import TarwinBoot
import TarwinBootstrap
import TarwinImage
import TarwinMM

// The memory stage of the bootstrap (Tarwin §7.6, §8.3, §13.2, §13.14).
//
// The established stage runs on storage inside the image: a fixed pool of
// table pages, one stack pair and one control block that kernel.ld reserves.
// This stage hands physical memory to the page allocator and moves the boot
// processor onto storage in the separately randomized startup ranges:
//
//   frames        the TBIB memory map, validated and carved into the page
//                 allocator's leaves; only memory the map calls usable, and
//                 never the image, the block, the map or the boot set.
//   layout        the kernel half's regions (direct map, allocator, per-CPU
//                 areas, kernel stacks, code) recorded as the authority later
//                 mappings are checked against.
//   stacks        the first thread's stack and the boot processor's exception
//                 stack in the kernel-stacks range, each below an unmapped
//                 guard page.
//   control block the boot processor's per-CPU block in the per-CPU range.
//
// The metadata all of this needs is taken from the tail of the largest usable
// extent before the allocator ever sees it, and reached through the direct
// map.

/// The kernel's memory authorities, established once by the memory stage.
/// The value lives in memory taken from the map and is reached only through
/// `withKernelMemory`; the caller serializes access.
struct KernelMemory: ~Copyable {
  /// Physical frames, per processor.
  var frames: PerCPUBuddySet
  /// Regions of the kernel half.
  var regions: KernelAddressLayout
  /// Live kernel stack extents.
  var stacks: KernelStackTable
  /// What the map handed to the allocator.
  let inventory: PhysicalMemoryInventory
  /// Processors the per-CPU structures are sized for.
  let processorCount: Int
  /// The processors firmware describes (Processors.swift).
  var processors = KernelProcessorTable()
  /// Storage carved for the panic entries (Panic.swift).
  let panicStorage: UInt64
  let panicStorageBytes: Int
  /// Storage carved for the watchdog entries (Watchdog.swift).
  let watchdogStorage: UInt64
  let watchdogStorageBytes: Int
  /// Storage carved for the scheduler stage (Scheduler.swift): the run
  /// queue and the scheduling state, uninitialized until that stage.
  let schedulerState: UInt64
  /// Page-aligned storage carved for the processors' trace rings
  /// (Observation.swift): it grows with the processors, past what the page
  /// allocator hands out in one piece where pages are small.
  let traceStorage: UInt64
  let traceStorageBytes: Int
  /// Where the next kernel stack extent goes in the kernel-stacks range.
  var nextStackBase: UInt64 = 0
  /// Where the next device-register mapping ends (DeviceMemory.swift);
  /// zero until the first one.
  var nextDeviceEnd: UInt64 = 0
  /// The first thread's stack top and shadow-stack storage.
  var firstStackTop: UInt64 = 0
  var firstShadowBase: UInt64 = 0
  var firstShadowEnd: UInt64 = 0
  /// Address of the kernel heap's home (`KernelHeapHome`, HeapStage.swift),
  /// zero until the heap stage, and where its part of the allocator range ends.
  var heap: UInt64 = 0
  var heapEnd: UInt64 = 0
  /// The processor checks memory tags on kernel accesses (§14.3). Set by an
  /// architecture's startup once tagging is enabled on every processor.
  var heapTagging = false
  #if arch(riscv64)
    /// Machine-wide rv64 evidence: optional features every online hart has,
    /// and the one architectural vector-register byte count they share.
    var rvMachineOptionalFeatures: UInt64 = 0
    var rvMachineVectorLengthBytes: UInt64 = 0
  #endif
  #if arch(arm64)
    /// Machine-wide aarch64 evidence: optional features every online
    /// processor has, and the narrowest ASID and physical-address widths.
    var armMachineOptionalFeatures: UInt64 = 0
    var armMachineASIDBits: UInt64 = 0
    var armMachinePhysicalAddressBits: UInt64 = 0
    /// One nonzero 16-bit random-tag-generator seed per processor, drawn
    /// from the boot entropy before the tagged heap is published.
    var armHeapTagSeeds = InlineArray<64, UInt64>(repeating: 0)
  #endif
}

/// Address space each processor owns in the per-CPU range and bytes of it
/// that are mapped: the control block the architecture package lays out
/// (with its descriptor tables on x64), in the pages kernel.ld also reserves
/// for the bootstrap's own copy.
let perCPUSlotBytes: UInt64 = startupPerCPUBytes / 4096
let perCPUBlockPages: UInt64 = 3

/// Kernel stack slots provisioned per processor before the scheduler owns
/// stack creation: a thread stack, an exception stack and an interrupt
/// stack, twice over so retiring extents never exhaust the table. The
/// scheduler stage's threads (Scheduler.swift) take theirs from these.
private let stackSlotsPerProcessor = 6
private let kernelRegionSlots = 16

/// Bump carving of the metadata extent, through the direct map.
struct MetadataCarver {
  var next: UInt64
  let end: UInt64

  static func bytes<T: ~Copyable>(_ type: T.Type, count: Int) -> UInt64 {
    UInt64(MemoryLayout<T>.stride) * UInt64(count) + UInt64(MemoryLayout<T>.alignment)
  }

  mutating func take<T: ~Copyable>(_ type: T.Type, count: Int) -> UnsafeMutableBufferPointer<T>? {
    let alignment = UInt64(MemoryLayout<T>.alignment)
    let start = (next + alignment - 1) & ~(alignment - 1)
    let bytes = UInt64(MemoryLayout<T>.stride) * UInt64(count)
    guard count > 0, start <= end, bytes <= end - start,
      let pointer = UnsafeMutablePointer<T>(bitPattern: UInt(start))
    else { return nil }
    next = start + bytes
    return UnsafeMutableBufferPointer(start: pointer, count: count)
  }
}

private func overlaps(_ start: UInt64, _ end: UInt64, _ other: UInt64, _ bytes: UInt64) -> Bool {
  bytes != 0 && start < other + bytes && other < end
}

private func memoryArchitecture(_ architecture: KernelImageArchitecture) -> MemoryArchitecture {
  switch architecture {
  case .aarch64: return .aarch64
  case .x64: return .x64
  case .rv64: return .rv64
  }
}

/// One raw entry of the TBIB memory map (Appendix A.1), through the direct map.
private func mapEntry(_ map: UnsafeRawPointer, _ index: Int) -> (base: UInt64, length: UInt64, kind: UInt32, attributes: UInt32) {
  (
    UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self)),
    UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self)),
    UInt32(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 16, as: UInt32.self)),
    UInt32(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 20, as: UInt32.self))
  )
}

#if arch(x86_64)
  /// The end of a usable extent after the x64 start mechanism's reserved
  /// frames are excised (IM-051). Each reservation is the last aligned
  /// frame of its extent, so excision only ever shortens the extent at its
  /// end; in one extent the trampoline's frame is the higher and clips
  /// first. The donor accounting and the entries handed to the allocator
  /// clip identically, so no extent both donates the metadata and feeds a
  /// reserved frame to either.
  private func x64ClippedEnd(start: UInt64, whole: UInt64, page: UInt64, table: KernelProcessorTable)
    -> UInt64
  {
    var end = whole
    if table.x64TrampolinePhysical != 0, table.x64TrampolinePhysical + page == end {
      end -= page
    }
    if table.x64SecondaryRootPhysical != 0, table.x64SecondaryRootPhysical + page == end {
      end -= page
    }
    return end
  }

  /// The clip applied to a possibly already shortened extent in the entries
  /// loop: `length` is the extent's length after the donor and zero-frame
  /// adjustments, and the answer is where it ends without the reservations.
  private func x64ClippedExtentEnd(base: UInt64, length: UInt64, page: UInt64, table: KernelProcessorTable)
    -> UInt64
  {
    let start = max((base + page - 1) & ~(page - 1), page)
    let whole = (base + length) & ~(page - 1)
    guard start < whole else { return base }
    let end = x64ClippedEnd(start: start, whole: whole, page: page, table: table)
    return max(end, base)
  }

  /// Choose the x64 start mechanism's frames (IM-051): the real-mode
  /// trampoline below 1 MiB and the secondary page-table root below 4 GiB,
  /// each the last aligned frame of a usable extent ending at or below its
  /// limit, and never the same frame. Where the only frame low enough for
  /// the root is the trampoline's own, the root is the frame below it in
  /// the same extent. A machine without either degrades to its boot
  /// processor: the fields stay zero and enumeration finds one processor.
  private func selectX64StartFrames(
    map: UnsafeRawPointer, count: Int, page: UInt64, into table: inout KernelProcessorTable
  ) {
    var trampoline: UInt64 = 0
    var trampolineStart: UInt64 = 0
    var root: UInt64 = 0
    for index in 0..<count {
      let entry = mapEntry(map, index)
      guard entry.kind == PhysicalMemoryMapKind.usable.rawValue else { continue }
      let start = max((entry.base + page - 1) & ~(page - 1), page)
      let end = (entry.base + entry.length) & ~(page - 1)
      guard start < end else { continue }
      if end <= 1 << 20, end - page >= start, end - page > trampoline {
        trampoline = end - page
        trampolineStart = start
      }
      if end <= UInt64(4) << 30, end - page >= start, end - page > root {
        root = end - page
      }
    }
    if root == trampoline {
      // The frame low enough for both is one: the root takes the frame
      // below it when the trampoline's own extent holds a second frame
      // there, and the machine degrades when it does not.
      if trampoline >= page, trampoline - page >= trampolineStart {
        root = trampoline - page
      } else {
        root = 0
      }
    }
    table.x64TrampolinePhysical = trampoline
    table.x64SecondaryRootPhysical = root
  }
#endif

/// Hand the memory map to the page allocator and record the kernel half's
/// regions. Nil refuses the boot: a map the memory manager does not accept,
/// usable memory that overlaps what the boot chain placed, or no extent
/// large enough for the metadata.
func establishKernelMemory(
  info: BootInfo, handoff: UInt64, image: KernelImageMap, layout: KernelStartupLayout
) -> UnsafeMutablePointer<KernelMemory>? {
  let architecture = memoryArchitecture(layout.architecture)
  let page = layout.architecture.pageBytes
  let leafBytes = page * 64
  // Processors are enumerated first: everything below that is per processor
  // is sized for the count.
  guard let mapVirtual = layout.directMapAddress(physical: info.mapAddress),
    let map = UnsafeRawPointer(bitPattern: UInt(mapVirtual)), info.mapCount <= UInt64(Int32.max)
  else { return nil }
  let count = Int(info.mapCount)
  var table = KernelProcessorTable()
  #if arch(x86_64)
    // x64's start mechanism needs a real-mode trampoline frame below 1 MiB
    // and a secondary page-table root below 4 GiB (IM-051). Choose both
    // before anything is sized: each is the last aligned frame of a usable
    // extent ending at or below its limit, so excising it only ever
    // shortens an extent at its end. A machine without either degrades to
    // its boot processor.
    selectX64StartFrames(map: map, count: count, page: page, into: &table)
  #endif
  #if arch(arm64) || arch(riscv64) || arch(x86_64)
    archEnumerateProcessors(info: info, layout: layout, into: &table)
  #endif
  let processors = table.count
  guard
    let availabilityWords = PerCPUBuddySet.availabilityWordCount(cpuCount: processors)
  else { return nil }

  // What the boot chain placed is never the allocator's, whatever the map
  // says about it; and the frame at address zero is never handed out, so
  // that no physical address the allocator returns is the null one.
  let imageBytes = image.extents.imageEnd
  let mapBytes = info.mapCount * 32
  var leafBound = 0
  var donor = -1
  var donorBytes: UInt64 = 0
  for index in 0..<count {
    let entry = mapEntry(map, index)
    guard entry.kind == PhysicalMemoryMapKind.usable.rawValue else { continue }
    let end = entry.base + entry.length
    guard !overlaps(entry.base, end, image.physicalBase, imageBytes),
      !overlaps(entry.base, end, handoff, 4096),
      !overlaps(entry.base, end, info.mapAddress, mapBytes),
      !overlaps(entry.base, end, info.bootSet, info.bootSetSize)
    else { return nil }
    let start = max((entry.base + page - 1) & ~(page - 1), page)
    var whole = end & ~(page - 1)
    #if arch(x86_64)
      whole = x64ClippedEnd(start: start, whole: whole, page: page, table: table)
    #endif
    guard start < whole else { continue }
    leafBound += Int((whole - start) / leafBytes) + 2
    if whole - start >= donorBytes {
      donorBytes = whole - start
      donor = index
    }
  }
  guard donor >= 0, leafBound > 0 else { return nil }

  var needed: UInt64 = 0
  needed += MetadataCarver.bytes(KernelMemory.self, count: 1)
  needed += MetadataCarver.bytes(PhysicalMemoryMapEntry.self, count: count)
  needed += MetadataCarver.bytes(PageArena.self, count: leafBound)
  needed += MetadataCarver.bytes(ArenaAssignment.self, count: leafBound)
  needed += MetadataCarver.bytes(Int.self, count: processors * 14)
  needed += MetadataCarver.bytes(UInt64.self, count: availabilityWords)
  needed += MetadataCarver.bytes(KernelRegion.self, count: kernelRegionSlots)
  needed += MetadataCarver.bytes(KernelAddressLayoutIndex.self, count: 1)
  needed += MetadataCarver.bytes(KernelStackSlot.self, count: processors * stackSlotsPerProcessor)
  guard let panicBytes = panicEntryStorageBytes(processors: processors) else { return nil }
  needed += MetadataCarver.bytes(UInt8.self, count: panicBytes)
  guard let watchdogBytes = watchdogEntryStorageBytes(processors: processors) else { return nil }
  needed += MetadataCarver.bytes(UInt8.self, count: watchdogBytes)
  let schedulerBytes = Int(schedulerStorageBytes(processors: processors))
  needed += MetadataCarver.bytes(UInt8.self, count: schedulerBytes) + 64
  guard let traceBytes = traceStorageBytes(processors: processors) else { return nil }
  needed += MetadataCarver.bytes(UInt8.self, count: traceBytes) + page
  needed = (needed + page - 1) & ~(page - 1)
  // The donor keeps at least one leaf for the allocator.
  guard needed <= donorBytes, donorBytes - needed >= leafBytes else { return nil }
  let donorEntry = mapEntry(map, donor)
  var metadataEnd = (donorEntry.base + donorEntry.length) & ~(page - 1)
  #if arch(x86_64)
    metadataEnd = x64ClippedEnd(
      start: max((donorEntry.base + page - 1) & ~(page - 1), page), whole: metadataEnd,
      page: page, table: table)
  #endif
  let metadataStart = metadataEnd - needed
  guard let metadataVirtual = layout.directMapAddress(physical: metadataStart),
    let metadata = UnsafeMutableRawPointer(bitPattern: UInt(metadataVirtual))
  else { return nil }
  metadata.initializeMemory(as: UInt8.self, repeating: 0, count: Int(needed))
  var carver = MetadataCarver(next: metadataVirtual, end: metadataVirtual + needed)

  guard let home = carver.take(KernelMemory.self, count: 1)?.baseAddress,
    let entries = carver.take(PhysicalMemoryMapEntry.self, count: count),
    let arenas = carver.take(PageArena.self, count: leafBound),
    let assignments = carver.take(ArenaAssignment.self, count: leafBound),
    let heads = carver.take(Int.self, count: processors * 14),
    let availability = carver.take(UInt64.self, count: availabilityWords),
    let regionSlots = carver.take(KernelRegion.self, count: kernelRegionSlots),
    let regionIndex = carver.take(KernelAddressLayoutIndex.self, count: 1)?.baseAddress,
    let stackSlots = carver.take(KernelStackSlot.self, count: processors * stackSlotsPerProcessor),
    let panicStorage = carver.take(UInt8.self, count: panicBytes)?.baseAddress,
    let watchdogStorage = carver.take(UInt8.self, count: watchdogBytes)?.baseAddress,
    let schedulerCarve = carver.take(UInt8.self, count: schedulerBytes + 64)?.baseAddress,
    let traceCarve = carver.take(UInt8.self, count: traceBytes + Int(page))?.baseAddress
  else { return nil }
  let traceStorage = (UInt64(UInt(bitPattern: traceCarve)) + page - 1) & ~(page - 1)
  let schedulerAlignment = UInt64(MemoryLayout<CompositionSchedulerState>.alignment)
  let schedulerState = (UInt64(UInt(bitPattern: schedulerCarve)) + schedulerAlignment - 1)
    & ~(schedulerAlignment - 1)

  // The memory manager's view of the map: the same entries, with the
  // metadata extent and the zero frame withheld from the usable ones.
  for index in 0..<count {
    let raw = mapEntry(map, index)
    var base = raw.base
    var length = raw.length
    if raw.kind == PhysicalMemoryMapKind.usable.rawValue {
      if index == donor { length = metadataStart - base }
      if base == 0 {
        let skipped = min(page, length)
        base += skipped
        length -= skipped
      }
      #if arch(x86_64)
        // The start mechanism's frames are never the allocator's (IM-051):
        // the same end-clip the donor accounting used.
        let clipped = x64ClippedExtentEnd(
          base: base, length: length, page: page, table: table)
        length = clipped &- base
      #endif
    }
    if length == 0 {
      // Nothing of the entry is left: it stays in the map, in order, as
      // memory nothing may use.
      guard raw.length != 0 else { return nil }
      entries.initializeElement(
        at: index, to: PhysicalMemoryMapEntry(base: raw.base, length: raw.length, kind: .reserved))
      continue
    }
    guard
      let entry = PhysicalMemoryMapEntry(
        base: base, length: length, kindValue: raw.kind, attributes: raw.attributes)
    else { return nil }
    entries.initializeElement(at: index, to: entry)
  }
  guard
    let inventory = carvePhysicalMemoryArenas(
      UnsafeBufferPointer(entries), pageSize: page, into: arenas),
    inventory.arenaCount > 0,
    var frames = PerCPUBuddySet(
      arenas: UnsafeMutableBufferPointer(rebasing: arenas[0..<inventory.arenaCount]),
      assignments: UnsafeMutableBufferPointer(rebasing: assignments[0..<inventory.arenaCount]),
      listHeads: heads, cpuAvailability: availability, cpuCount: processors)
  else { return nil }
  // The highest-address leaves form the boot contiguous reserve (MM-237);
  // all lower leaves serve ordinary allocation. Both classes are spread over
  // the processors in address order so each starts with a contiguous share.
  let reserveCount = bootContiguousReserveLeafCount(arenaCount: inventory.arenaCount)
  for arena in 0..<inventory.arenaCount {
    let cpu = Int(UInt64(arena) * UInt64(processors) / UInt64(inventory.arenaCount))
    let use: ArenaUse = arena + reserveCount >= inventory.arenaCount ? .contiguousReserve : .ordinary
    guard frames.assign(arena, cpu: cpu, use: use) else { return nil }
  }

  // The kernel half (Tarwin §7.6, §13.14): the four startup ranges with the
  // slide each was drawn with, and the image's code.
  guard
    let regions = KernelAddressLayout(
      regions: regionSlots, index: regionIndex, architecture: architecture, userBits: 47),
    regions.install(
      kind: .directMap, base: layout.directMapBase, size: layout.directMapBytes, randomSlide: nil)
  else { return nil }
  guard installStartupRange(regions, layout, .allocator, .allocator),
    installStartupRange(regions, layout, .perCPU, .perCPU),
    installStartupRange(regions, layout, .kernelStacks, .kernelStack)
  else { return nil }
  for index in 0..<KernelImageMap.mappingCount {
    guard let segment = image.mapping(index), segment.protection == .code else { continue }
    guard
      regions.install(
        kind: .code, base: segment.virtualAddress, size: segment.bytes, randomSlide: nil)
    else { return nil }
  }

  guard
    let stacks = KernelStackTable(
      slots: stackSlots, architecture: architecture, cpuCount: processors)
  else { return nil }
  home.initialize(
    to: KernelMemory(
      frames: frames, regions: regions, stacks: stacks, inventory: inventory,
      processorCount: processors, panicStorage: UInt64(UInt(bitPattern: panicStorage)),
      panicStorageBytes: panicBytes,
      watchdogStorage: UInt64(UInt(bitPattern: watchdogStorage)),
      watchdogStorageBytes: watchdogBytes,
      schedulerState: schedulerState,
      traceStorage: traceStorage, traceStorageBytes: traceBytes))
  home.pointee.processors = table
  return home
}

private func installStartupRange(
  _ regions: borrowing KernelAddressLayout, _ layout: KernelStartupLayout,
  _ range: KernelStartupRange, _ kind: KernelRegionKind
) -> Bool {
  regions.install(
    kind: kind, base: layout.base(range), size: layout.bytes(range),
    randomSlide: layout.base(range) - kernelStartupWindow(range).lowerBound)
}

/// Where the boot processor runs once the memory stage has placed it.
struct BootProcessorStorage {
  let threadStackBase: UInt64
  let threadStackTop: UInt64
  let exceptionStackBase: UInt64
  let exceptionStackTop: UInt64
  let controlBlock: UInt64
}

/// The kernel's table format with leaves that map supervisor shadow-stack
/// memory. Ordinary stores to these pages fault on the architectures whose
/// shadow memory has a leaf encoding; the architecture hook owns that
/// encoding. Table and child entries remain the ordinary kernel format, so
/// one walk may hold these leaves beside every other kernel mapping.
struct KernelShadowTables: KernelTableEncoding {
  let memory = ArchTables()
  var format: KernelTableFormat { memory.format }
  func table(_ physical: UInt64) -> UInt64 { memory.table(physical) }
  func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
    level == 0 ? archShadowLeaf(physical) : 0
  }
  func child(_ entry: UInt64, level: Int) -> UInt64? { memory.child(entry, level: level) }
}

/// Back `bytes` at `virtual` with fresh zeroed frames, mapped writable and
/// never executable. A failure leaves what was mapped in place: the caller
/// refuses the boot.
func mapFreshFrames<Encoding: KernelTableEncoding>(
  _ memory: UnsafeMutablePointer<KernelMemory>,
  tables: inout KernelBootTables<Encoding>, root: UInt64, layout: KernelStartupLayout,
  virtual: UInt64, bytes: UInt64
) -> Bool {
  let page = layout.architecture.pageBytes
  var offset: UInt64 = 0
  while offset < bytes {
    let frame = memory.pointee.frames.allocate(cpu: 0, order: 0)
    guard frame.ok, let alias = layout.directMapAddress(physical: frame.address),
      let zero = UnsafeMutableRawPointer(bitPattern: UInt(alias)),
      memory.pointee.regions.permits(virtual + offset, length: page, write: true, execute: false)
    else { return false }
    zero.initializeMemory(as: UInt8.self, repeating: 0, count: Int(page))
    guard
      tables.map(
        root: root, virtual: virtual + offset, physical: frame.address, bytes: page,
        protection: .data,
        tableFrame: {
          let table = memory.pointee.frames.allocate(cpu: 0, order: 0)
          return table.ok ? table.address : nil
        })
    else { return false }
    offset += page
  }
  return true
}

/// Back `bytes` at `virtual` with fresh zeroed frames and map them as
/// supervisor shadow-stack memory. The frames are zeroed through the direct
/// map before their leaf exists; once the leaf exists ordinary stores are
/// not part of the shadow-stack contract (Tarwin §8.3, §25.2).
func mapFreshShadowFrames(
  _ record: UnsafeMutablePointer<BootRecord>, memory: UnsafeMutablePointer<KernelMemory>,
  layout: KernelStartupLayout, virtual: UInt64, bytes: UInt64
) -> Bool {
  withKernelTableEncoding(record, layout: layout, encoding: KernelShadowTables()) { tables in
    mapFreshFrames(
      memory, tables: &tables, root: record.pointee.root, layout: layout,
      virtual: virtual, bytes: bytes)
  } == true
}

/// The first thread's stack, the boot processor's exception stack and its
/// control block, in the randomized kernel-stacks and per-CPU ranges
/// (Tarwin §7.6, §8.3). Each stack is one `KernelStackExtent`: its guard
/// page stays unmapped. The first thread's shadow-stack storage is mapped
/// for the scheduler stage, which makes that thread a context it can
/// switch away from.
func placeBootProcessor(
  _ record: UnsafeMutablePointer<BootRecord>, memory: UnsafeMutablePointer<KernelMemory>,
  tables: inout KernelBootTables<ArchTables>, root: UInt64, layout: KernelStartupLayout
) -> BootProcessorStorage? {
  let page = layout.architecture.pageBytes
  let stacksBase = layout.base(.kernelStacks)
  guard
    let thread = memory.pointee.stacks.install(
      owner: .thread(1), base: stacksBase, shadowBytes: page),
    thread.end <= stacksBase + layout.bytes(.kernelStacks) - thread.totalBytes,
    let exception = memory.pointee.stacks.install(
      owner: .exception(cpu: 0), base: thread.end, shadowBytes: page),
    mapFreshFrames(
      memory, tables: &tables, root: root, layout: layout, virtual: thread.dataBase,
      bytes: thread.dataBytes),
    mapFreshFrames(
      memory, tables: &tables, root: root, layout: layout, virtual: exception.dataBase,
      bytes: exception.dataBytes)
  else { return nil }
  memory.pointee.nextStackBase = exception.end
  memory.pointee.firstStackTop = thread.shadowBase
  memory.pointee.firstShadowBase = thread.shadowBase
  memory.pointee.firstShadowEnd = thread.shadowBase + thread.shadowBytes
  let block = layout.base(.perCPU)
  guard perCPUBlockPages * page <= perCPUSlotBytes,
    mapFreshFrames(
      memory, tables: &tables, root: root, layout: layout, virtual: block,
      bytes: perCPUBlockPages * page),
    mapFreshShadowFrames(
      record, memory: memory, layout: layout, virtual: thread.shadowBase,
      bytes: thread.shadowBytes)
  else { return nil }
  return BootProcessorStorage(
    threadStackBase: thread.dataBase, threadStackTop: thread.shadowBase,
    exceptionStackBase: exception.dataBase, exceptionStackTop: exception.shadowBase,
    controlBlock: block)
}

/// The kernel's memory authorities, for kernel code that runs after the
/// bootstrap. Nil before the memory stage. The caller serializes access.
func withKernelMemory<R>(_ body: (inout KernelMemory) -> R) -> R? {
  let storage = bootStorage()
  guard let record = UnsafePointer<BootRecord>(bitPattern: UInt(storage.record)),
    record.pointee.stage.rawValue >= BootStage.memory.rawValue,
    let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
  else { return nil }
  return body(&memory.pointee)
}
