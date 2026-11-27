import TarwinBoot
import TarwinImage
import TarwinLoader
import TarwinPanic
import TarwinPanicEntry
import TarwinRandomCore
#if arch(x86_64)
  import TarwinArchX64

  // Activation is called directly, never through the architecture package's
  // validating Boolean wrapper: the assembly rewrites exactly its direct
  // caller's return edge onto the new shadow stack, while a wrapper would
  // still have its own pre-activation return edge missing there.
  @_extern(c, "tarwin_x64_activate_shadow_stack")
  private func activateSupervisorShadowStack(_ token: UInt64, _ supervisorCET: UInt64)
#endif

// The kernel's bootstrap (Tarwin §6.6, §7.5, §7.6, §13.14).
//
// tarboot enters the kernel at its physical placement — translation off on
// aarch64 and rv64, an identity map of the loaded images on x64 — after
// applying the image's relative relocations for the randomized virtual base.
// Until the kernel has mapped that base, every relocated pointer names
// unmapped memory, so the physical stage below touches only
// program-counter-relative code and data and the TBIB block itself.
//
//   physical stage   decode and admit the handoff, build the image's tables
//                    and a transition window, turn translation on, continue
//                    on the first thread's stack at the virtual base.
//   virtual stage    read the memory map, draw the startup ranges, build the
//                    direct map, drop the transition window, install traps.
//   memory stage     hand the memory map to the page allocator, record the
//                    kernel half's regions, and move the boot processor onto
//                    a stack and a control block in the randomized ranges
//                    (MemoryStage.swift).

/// Decode one TBIB block's bytes and accept only a producer of this kernel's
/// train. `capacity` is the block's own address space position, which the
/// encoding carries; the bytes may be reached through any valid mapping.
func decodeBootHandoffBlock(_ block: UnsafeRawPointer, capacity: UInt64) -> BootInfo? {
  var decoder = beginBootInfo(capacity, capacity: 4096)
  for offset in 0..<4096 {
    guard acceptBootByte(&decoder, byte: block.load(fromByteOffset: offset, as: UInt8.self))
    else { return nil }
  }
  guard let info = decoder.decoded else { return nil }
  var current = TarwinTrainVersion.current
  let accepted = withUnsafePointer(to: &current) {
    bootTrainAccepted(
      producerYear: info.year, producerMonth: info.month, producerWeek: info.week,
      current: $0.pointee, history: UnsafeBufferPointer(start: $0, count: 1))
  }
  return accepted ? info : nil
}

/// Decode the TBIB block at `physical`, before translation is on.
private func decodeHandoff(_ physical: UInt64) -> BootInfo? {
  guard physical != 0, let block = UnsafeRawPointer(bitPattern: UInt(physical)) else { return nil }
  return decodeBootHandoffBlock(block, capacity: physical)
}

/// A generator keyed from the boot entropy for one purpose, so no consumer
/// of the seed learns another's output.
func bootEntropyStream(_ info: BootInfo, context: StaticString) -> ChaChaStream? {
  var seed = (
    info.entropy0, info.entropy1, info.entropy2, info.entropy3, info.entropy4, info.entropy5,
    info.entropy6, info.entropy7
  )
  guard (seed.0 | seed.1 | seed.2 | seed.3 | seed.4 | seed.5 | seed.6 | seed.7) != 0 else {
    return nil
  }
  let key = withUnsafeMutableBytes(of: &seed) { bytes in
    let derived = deriveSmallBlakeKey(context: context, material: UnsafeRawBufferPointer(bytes))
    volatileZeroBytes(bytes)
    return derived
  }
  guard let key else { return nil }
  return ChaChaStream(keyWords: [key.w0, key.w1, key.w2, key.w3, key.w4, key.w5, key.w6, key.w7])
}

func bootEntropyWord(_ stream: inout ChaChaStream) -> UInt64 {
  var word: UInt64 = 0
  withUnsafeMutableBytes(of: &word) { stream.fill($0) }
  return UInt64(littleEndian: word)
}

/// The physical stage. Never returns: it ends by switching to the virtual
/// stage, and halts the processor on any refusal.
@inline(never)
func bootstrapAtPhysicalPlacement(handoff: UInt64, bootProcessor: UInt64 = 0) -> Never {
  guard let info = decodeHandoff(handoff),
    let image = admitOwnPlacement(
      virtualBase: info.kernelVirtual, physicalBase: info.kernelPhysical)
  else { archHalt() }
  // Wrapping: maps a virtual address inside the image to where it is now.
  let toPhysical = info.kernelPhysical &- info.kernelVirtual
  let storage = bootStorage()

  // The stack protector's guard. No protected frame entered before this
  // point ever returns: this function and its callers do not.
  guard var guardStream = bootEntropyStream(info, context: "Tarwin 1.0 kernel stack guard"),
    let guardWord = UnsafeMutablePointer<UInt64>(bitPattern: UInt(storage.stackGuard &+ toPhysical))
  else { archHalt() }
  guardWord.pointee = bootEntropyWord(&guardStream) & ~0xff
  guardStream.erase()

  let poolBytes = Int(storage.tablesEnd - storage.tables)
  #if arch(riscv64)
    // Both rv64 shadow extents live in the image's data: the architecture
    // entry's first stack, already active when the first context switch
    // runs, and the composition's lanes that switch moves to. Their leaves
    // are Zicfiss shadow leaves in both the upper-half and identity image
    // mappings; large leaves that would cover them are split to pages.
    let entryShadow = rvEntryShadowRange()
    let tableEncoding = ArchTables(
      shadowRanges: (
        (entryShadow.lowerBound &+ toPhysical)..<(entryShadow.upperBound &+ toPhysical),
        (storage.shadowStack &+ toPhysical)..<(storage.shadowStackTop &+ toPhysical)
      ))
  #else
    let tableEncoding = ArchTables()
  #endif
  guard
    let pool = UnsafeMutableRawPointer(bitPattern: UInt(storage.tables &+ toPhysical)),
    var tables = KernelBootTables(
      encoding: tableEncoding,
      storage: UnsafeMutableRawBufferPointer(start: pool, count: poolBytes),
      physical: storage.tables &+ toPhysical),
    let root = tables.allocateTable(),
    let lowRoot = archTransitionWindowHasOwnRoot ? tables.allocateTable() : root,
    tables.mapImage(root: root, image, identity: false),
    tables.mapImage(root: lowRoot, image, identity: true)
  else { archHalt() }

  // The memory map is read at the virtual stage through the transition
  // window: on x64 the entry identity map need not cover it.
  let page = tables.encoding.format.pageBytes
  let mapStart = info.mapAddress & ~(page - 1)
  let mapBytes = info.mapCount * 32
  let mapEnd = (info.mapAddress + mapBytes + page - 1) & ~(page - 1)
  guard mapBytes <= bootMemoryMapByteLimit, !imageOverlaps(image, mapStart, mapEnd - mapStart),
    tables.map(
      root: lowRoot, virtual: mapStart, physical: mapStart, bytes: mapEnd - mapStart,
      protection: .readOnly)
  else { archHalt() }

  guard
    let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(storage.record &+ toPhysical))
  else { archHalt() }
  record.initialize(
    to: BootRecord(
      info: info, image: image, root: root, lowRoot: lowRoot,
      usedTablePages: tables.usedPages, layout: nil, stage: .physical, handoff: handoff, memory: 0,
      panic: PanicComposition()))
  record.pointee.bootProcessor = bootProcessor
  publishBootStage(record, .physical)

  guard archEnableTranslation(root: root, lowRoot: lowRoot),
    let contexts = archPrepareThread(
      storage, entry: virtualStageEntryAddress(), stackTop: storage.threadStackTop, shadowEnd: 0)
  else { archHalt() }
  archSwitch(save: contexts.save, restore: contexts.restore)
  archHalt()
}

private let bootMemoryMapByteLimit: UInt64 = 1 << 20

private func imageOverlaps(_ image: KernelImageMap, _ start: UInt64, _ bytes: UInt64) -> Bool {
  let imageStart = image.physicalBase
  let imageEnd = image.physicalBase + image.extents.imageEnd
  return start < imageEnd && imageStart < start + bytes
}

/// The virtual stage: the first thread's entry, running at the virtual base.
@inline(never)
func bootstrapAtVirtualBase() -> Never {
  let storage = bootStorage()
  guard let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(storage.record)),
    record.pointee.stage == .physical
  else { archHalt() }
  publishBootStage(record, .virtual)
  scrubImageBoundarySlots()
  let info = record.pointee.info
  let image = record.pointee.image
  let toPhysical = info.kernelPhysical &- info.kernelVirtual
  let poolBytes = Int(storage.tablesEnd - storage.tables)
  guard let pool = UnsafeMutableRawPointer(bitPattern: UInt(storage.tables)),
    var tables = KernelBootTables(
      encoding: ArchTables(),
      adopting: UnsafeMutableRawBufferPointer(start: pool, count: poolBytes),
      physical: storage.tables &+ toPhysical, usedPages: record.pointee.usedTablePages),
    let architecture = KernelImageArchitecture.current,
    let map = UnsafeRawPointer(bitPattern: UInt(info.mapAddress))
  else { archHalt() }

  // The memory map, through the transition window: ascending, disjoint
  // extents. Its end bounds the direct map.
  let page = tables.encoding.format.pageBytes
  var physicalEnd: UInt64 = 0
  for index in 0..<Int(info.mapCount) {
    let start = map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self)
    let length = map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self)
    guard length != 0, start >= physicalEnd, start <= UInt64.max - length,
      start + length <= UInt64.max - page
    else { archHalt() }
    physicalEnd = start + length
  }
  let granule = kernelStartupGranule(architecture, .directMap)
  let directBytes = (physicalEnd + granule - 1) & ~(granule - 1)

  // Separately randomized startup ranges (Tarwin §7.6), each from its own
  // draws of a generator keyed for this purpose alone.
  guard var stream = bootEntropyStream(info, context: "Tarwin 1.0 kernel startup ranges") else {
    archHalt()
  }
  let layout = KernelStartupLayout(
    architecture: architecture, directMapBytes: directBytes,
    allocatorBytes: startupAllocatorBytes(directBytes), perCPUBytes: startupPerCPUBytes,
    kernelStacksBytes: startupKernelStacksBytes, nextWord: { bootEntropyWord(&stream) })
  stream.erase()
  guard let layout else { archHalt() }
  record.pointee.layout = layout

  // The direct map (Tarwin §13.14): every extent of the memory map, writable
  // and never executable, with the largest leaves its alignment allows.
  var mappedEnd: UInt64 = 0
  for index in 0..<Int(info.mapCount) {
    let start = map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self)
    let length = map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self)
    let from = max(start & ~(page - 1), mappedEnd)
    let to = (start + length + page - 1) & ~(page - 1)
    if from >= to { continue }
    guard let virtual = layout.directMapAddress(physical: from),
      tables.map(
        root: record.pointee.root, virtual: virtual, physical: from, bytes: to - from,
        protection: .data)
    else { archHalt() }
    mappedEnd = to
  }

  // The debug image's early console needs no firmware after this point: its
  // framebuffer is reached through the direct map. It is established while
  // the memory map is still reachable through the transition window.
  guard establishEarlyConsole(info: info, map: map, layout: layout, record: record, page: page)
  else { archHalt() }
  earlyConsoleWriteLine("tarwin kernel")

  // The global offset table goes back to virtual addresses, written through
  // the direct map because the image maps it read-only.
  guard
    restoreGlobalOffsets(
      delta: toPhysical, alias: { physical in layout.directMapAddress(physical: physical) })
  else { archHalt() }

  // Drop the transition window: nothing below the kernel half stays mapped.
  let mapStart = info.mapAddress & ~(page - 1)
  let mapEnd = (info.mapAddress + info.mapCount * 32 + page - 1) & ~(page - 1)
  guard
    tables.clearRoot(
      record.pointee.lowRoot, covering: image.physicalBase, bytes: image.extents.imageEnd),
    tables.clearRoot(record.pointee.lowRoot, covering: mapStart, bytes: mapEnd - mapStart),
    archInvalidateAllTranslations()
  else { archHalt() }

  // The seed has served the bootstrap; later consumers take it from the
  // TBIB through the direct map under their own derivations.
  record.pointee.info.entropy0 = 0
  record.pointee.info.entropy1 = 0
  record.pointee.info.entropy2 = 0
  record.pointee.info.entropy3 = 0
  record.pointee.info.entropy4 = 0
  record.pointee.info.entropy5 = 0
  record.pointee.info.entropy6 = 0
  record.pointee.info.entropy7 = 0
  record.pointee.usedTablePages = tables.usedPages

  guard
    archInstallTraps(
      block: storage.cpu, exceptionStackTop: storage.exceptionStackTop,
      threadStackTop: storage.threadStackTop, shadowStack: storage.shadowStack,
      shadowStackTop: storage.shadowStackTop)
  else { archHalt() }
  publishBootStage(record, .established)

  // The memory stage. From here table pages beyond the image's pool come
  // from the page allocator, reached through the direct map.
  guard tables.reachFrames(directMapBase: layout.directMapBase, physicalBytes: directBytes),
    let memory = establishKernelMemory(
      info: record.pointee.info, handoff: record.pointee.handoff, image: image, layout: layout),
    let placed = placeBootProcessor(
      record, memory: memory, tables: &tables, root: record.pointee.root, layout: layout)
  else { archHalt() }
  record.pointee.usedTablePages = tables.usedPages
  record.pointee.memory = UInt64(UInt(bitPattern: memory))
  // From here a kernel fault is a captured panic (Tarwin §30.1).
  guard
    establishPanicPath(
      record, layout: layout, storage: storage, placed: placed,
      entryStorage: memory.pointee.panicStorage, entryBytes: memory.pointee.panicStorageBytes,
      processors: memory.pointee.processorCount)
  else { archHalt() }
  // The watchdog and lockup entries (Tarwin §30.2), before any other
  // processor starts: the scheduler, idle and interrupt paths forward to
  // them from the scheduling stage on.
  guard
    establishWatchdogPath(
      entryStorage: memory.pointee.watchdogStorage,
      entryBytes: memory.pointee.watchdogStorageBytes,
      processors: memory.pointee.processorCount)
  else { archHalt() }
  // Traps move to the placed exception stack and control block first, so a
  // fault on the new thread stack is taken on storage that is mapped.
  guard
    archInstallTraps(
      block: placed.controlBlock, exceptionStackTop: placed.exceptionStackTop,
      threadStackTop: placed.threadStackTop, shadowStack: storage.shadowStack,
      shadowStackTop: storage.shadowStackTop),
    let contexts = archPrepareThread(
      storage, entry: memoryStageEntryAddress(), stackTop: placed.threadStackTop,
      shadowEnd: memory.pointee.firstShadowEnd)
  else { archHalt() }
  record.pointee.firstThreadContext = contexts.restore
  archSwitch(save: contexts.save, restore: contexts.restore)
  archHalt()
}

/// The first thread, on its stack in the kernel-stacks range.
@inline(never)
func bootstrapOnPlacedStack() -> Never {
  let storage = bootStorage()
  guard let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(storage.record)),
    record.pointee.stage == .established, record.pointee.memory != 0
  else { archHalt() }
  publishBootStage(record, .memory)
  #if arch(x86_64)
    // The boot CPU activates its supervisor shadow stack on the first
    // thread's own mapped shadow storage before the scheduler can create
    // or switch a thread. The architecture entry primitive returns only
    // into its direct caller; this is a `Never` frame, so no return edge
    // that predates activation is ever taken (Tarwin §6.7, §25.2).
    // Invariant: the memory-stage record is pinned kernel memory and its
    // first-thread shadow range is exactly the active root's mapped x64
    // supervisor shadow-stack page, with no other owner of its top word.
    guard let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      memory.pointee.firstShadowEnd & 7 == 0,
      memory.pointee.firstShadowEnd >= memory.pointee.firstShadowBase + 8
    else { archHalt() }
    let shadowToken = memory.pointee.firstShadowEnd - 8
    guard x64SupervisorShadowToken(address: shadowToken, la57: false) != nil else { archHalt() }
    activateSupervisorShadowStack(shadowToken, X64SupervisorCET.tarwinKernel)
  #endif
  #if TARWIN_KERNEL_FAULT_PROBE
    // Conformance build only (boot-check.sh panic): unless the previous
    // kernel left a panic record, write into the first thread's guard page.
    // The fault is a kernel fault no fixup covers, so the kernel panics,
    // writes the record and resets; the boot after that finds the record.
    if !previousPanicRecorded(),
      let guardPage = UnsafeMutablePointer<UInt8>(
        bitPattern: UInt(record.pointee.panic.stacks.4 - 1))
    {
      guardPage.pointee = 1
    }
  #endif
  // The scheduler stage: this thread becomes the boot processor's idle
  // thread and does not come back. A return refuses the boot.
  startScheduler(record)
  archHalt()
}

/// Sizes of the startup ranges that are reservations of address space
/// rather than mappings: the allocator's regions scale with physical memory,
/// per-CPU areas and kernel stacks are fixed.
private func startupAllocatorBytes(_ directBytes: UInt64) -> UInt64 {
  let window = kernelStartupWindow(.allocator)
  let wanted = max(directBytes, 1 << 32) << 2
  return min(wanted, (window.upperBound - window.lowerBound) >> 2)
}
let startupPerCPUBytes: UInt64 = 1 << 36
private let startupKernelStacksBytes: UInt64 = 1 << 38

@_cdecl("tarwin_kernel_thread_exit")
public func kernelThreadExit() {
  // A kernel thread's entry returned. The first thread never does, and
  // nothing else creates threads through this path before the scheduler
  // owns thread exit; reaching here is a kernel fault.
  tarwinPanic(.assertion(cpu: 0, pc: 0, site: 0))
}

// `__stack_chk_fail` is in TarwinKernelAsm/Platform.S: it leaves the stack
// whose guard failed before it enters the panic path.
