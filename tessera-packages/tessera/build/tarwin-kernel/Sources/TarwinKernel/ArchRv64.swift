#if arch(riscv64)
  import TarwinMM
  import TarwinMMPorts
  import TarwinArchRv64
  import KCore
  import TarwinBoot
  import TarwinImage
  import TarwinPanic
  import TarwinPanicEntry

  /// Sv48 entries from the architecture package's encoders. The bootstrap
  /// can name two physical shadow-stack extents inside the image's data:
  /// the entry assembly's first stack and the composition's lane storage.
  /// They must be page leaves even when the data around them is large-leaf
  /// aligned; Zicfiss shadow operations fault through an ordinary writable
  /// leaf. Later mappings use the empty default and install shadow leaves
  /// through `KernelShadowTables` instead.
  struct ArchTables: KernelTableEncoding {
    let shadowRanges: (first: Range<UInt64>, second: Range<UInt64>)?

    init(shadowRanges: (Range<UInt64>, Range<UInt64>)? = nil) {
      self.shadowRanges = shadowRanges
    }

    var format: KernelTableFormat {
      // Sv48: four levels of nine bits over 4 KiB pages; 2 MiB and 1 GiB leaves.
      KernelTableFormat(pageShift: 12, indexBits: 9, levels: 4, largestLeafLevel: 2).unsafelyUnwrapped
    }

    private func shadowPage(_ physical: UInt64) -> Bool {
      guard let ranges = shadowRanges else { return false }
      return ranges.first.contains(physical) || ranges.second.contains(physical)
    }

    private func intersectsShadow(_ physical: UInt64, bytes: UInt64) -> Bool {
      guard let ranges = shadowRanges, bytes != 0, physical <= UInt64.max - bytes else {
        return false
      }
      let end = physical + bytes
      return (physical < ranges.first.upperBound && ranges.first.lowerBound < end)
        || (physical < ranges.second.upperBound && ranges.second.lowerBound < end)
    }

    func table(_ physical: UInt64) -> UInt64 {
      guard physical & 4095 == 0, physical < UInt64(1) << 56 else { return 0 }
      return (physical >> 12) << 10 | 1
    }

    // Not global: the transition window is dropped with an address-space
    // invalidation, which leaves global translations in place.
    func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
      switch level {
      case 0:
        if protection == .data, shadowPage(physical) {
          return rvSupervisorShadowStackPage(physical)
        }
        return rvKernelPage(
          physical, write: protection.writable, execute: protection.executable)
      case 1:
        guard !intersectsShadow(physical, bytes: 1 << 21) else { return 0 }
        return rvKernelLargePage(
          physical, write: protection.writable, execute: protection.executable, level: .page2MiB)
      case 2:
        guard !intersectsShadow(physical, bytes: 1 << 30) else { return 0 }
        return rvKernelLargePage(
          physical, write: protection.writable, execute: protection.executable, level: .page1GiB)
      default: return 0
      }
    }

    func child(_ entry: UInt64, level: Int) -> UInt64? {
      // Valid with R, W and X clear names the next table.
      guard entry & 1 != 0, entry & 0xe == 0 else { return nil }
      return (entry >> 10 & (UInt64(1) << 44 - 1)) << 12
    }
  }

  /// One root translates both halves.
  let archTransitionWindowHasOwnRoot = false

  func archEnableTranslation(root: UInt64, lowRoot: UInt64) -> Bool {
    root == lowRoot && activateRv64UserRoot(rootPhysical: root, asid: 0)
  }

  func archInvalidateAllTranslations() -> Bool {
    invalidateRv64Translations(va: 0, asid: 0)
  }

  /// Two machine contexts in the reserved storage: the one the physical
  /// stage is saved into and never resumed from, and the first thread's.
  func archPrepareThread(
    _ storage: BootStorage, entry: UInt64, stackTop: UInt64, shadowEnd: UInt64
  ) -> (save: UInt64, restore: UInt64)? {
    guard let bytes = Rv64MachineContextLayout.size(vlenb: rv64VectorLengthBytes()) else {
      return nil
    }
    let alignment = UInt64(Rv64MachineContextLayout.alignment)
    let each = (UInt64(bytes) + alignment - 1) & ~(alignment - 1)
    let save = (storage.contexts + alignment - 1) & ~(alignment - 1)
    let restore = save + each
    guard restore + each <= storage.contextsEnd, entry != 0,
      stackTop & 15 == 0, storage.shadowStackTop & 7 == 0,
      storage.shadowStackTop >= storage.shadowStack + 64,
      (storage.shadowStackTop - storage.shadowStack) & 31 == 0
    else { return nil }
    // Initialization writes the thread's first return address into the
    // word the pointer names, and the first switch pops and checks it, so
    // the pointer is the last word of a lane and not its end. The stage
    // being left pushes its own return address below its shadow-stack
    // pointer in that same switch: the new thread takes the lane the stage
    // being left is not on. The lower half of the storage is the trap
    // lane (archInstallTraps); the two thread lanes are the quarters above.
    let shadowSP: UInt64
    if shadowEnd != 0 {
      // The memory-stage transition leaves an image lane for the thread's own
      // storage. It is inactive here, so initialization may publish the first
      // return word in it; when the switch consumes that word the thread runs
      // on the shadow stack §8.3 gives it rather than on a bootstrap lane.
      guard shadowEnd & 7 == 0 else { return nil }
      shadowSP = shadowEnd - 8
    } else {
      let quarter = (storage.shadowStackTop - storage.shadowStack) / 4
      let upper = storage.shadowStackTop - quarter
      let live = rv64ShadowStackPointer()
      let onUpperLane = live > upper && live <= storage.shadowStackTop
      shadowSP = (onUpperLane ? upper : storage.shadowStackTop) - 8
    }
    // The switch refuses a save area that is not a context of this vector
    // length, so the area the physical stage is saved into is one too.
    initializeRv64MachineContext(
      save, stackTop: stackTop, entry: entry, argument: 0,
      shadowSP: shadowSP)
    initializeRv64MachineContext(
      restore, stackTop: stackTop, entry: entry, argument: 0,
      shadowSP: shadowSP)
    return (save, restore)
  }

  func archSwitch(save: UInt64, restore: UInt64) {
    switchRv64MachineContext(save: save, restore: restore)
  }

  func archInstallTraps(
    block: UInt64, exceptionStackTop: UInt64, threadStackTop: UInt64, shadowStack: UInt64,
    shadowStackTop: UInt64
  ) -> Bool {
    guard let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(block)),
      initializeRv64PerCPUControlBlock(
        UnsafeMutableBufferPointer(start: words, count: Rv64PerCPULayout.minimumSize / 8),
        exceptionStackTop: exceptionStackTop,
        kernelSSP: shadowStack + (shadowStackTop - shadowStack) / 2),
      installRv64PerCPUBase(block)
    else { return false }
    return installRv64TrapVector(address: trapVectorAddress())
  }

  // A stopped processor: interrupts masked, waiting. Nothing wakes it.
  @_semantics("tarwin.context.any")
  @inline(never)
  func archHalt() -> Never {
    _ = rv64MaskInterrupts()
    while true { rv64WaitForInterrupt() }
  }

  /// Device registers: read and write, never executable.
  func archDeviceLeaf(_ physical: UInt64) -> UInt64 {
    rvKernelPage(physical, write: true, execute: false)
  }

  /// A supervisor shadow-stack page: the Zicfiss write-only leaf encoding,
  /// never executable. Ordinary stores fault; shadow-stack instructions own
  /// the writes (Tarwin §25.2).
  func archShadowLeaf(_ physical: UInt64) -> UInt64 {
    return rvSupervisorShadowStackPage(physical)
  }

  // MARK: Scheduler stage (Scheduler.swift)

  /// A machine context holds every vector register, so its size follows the
  /// hart's vector length.
  func archContextBytes() -> UInt64? {
    Rv64MachineContextLayout.size(vlenb: rv64VectorLengthBytes()).map { UInt64($0) }
  }
  let archContextAlignment = UInt64(Rv64MachineContextLayout.alignment)

  /// The context's shadow-stack pointer names the last word of the thread's
  /// shadow-stack storage: initialization publishes the thread's first
  /// return address there and the first switch to it pops and checks it.
  func archInitializeContext(
    _ context: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowBase: UInt64,
    shadowEnd: UInt64
  ) -> Bool {
    guard context & (archContextAlignment - 1) == 0, stackTop & 15 == 0, entry != 0,
      shadowEnd & 7 == 0, shadowEnd >= shadowBase + 64
    else { return false }
    initializeRv64MachineContext(
      context, stackTop: stackTop, entry: entry, argument: argument, shadowSP: shadowEnd - 8)
    return true
  }

  func archPublishThreadStackTop(_ stackTop: UInt64) -> Bool {
    rv64PublishThreadStackTop(stackTop)
  }

  /// The supervisor interrupt files (IMSIC, part of the rv64 baseline of
  /// §5.1) of the harts in `table`, as the device tree places them: the
  /// `riscv,imsics` node whose interrupts are the harts' supervisor
  /// external interrupt, one file per hart in the order of that list.
  /// Returns the physical extent holding them and writes each hart's offset
  /// in it to `table.interruptFiles`. Nil without such a node, with one
  /// split into groups (several regions, not composed), or with one that
  /// omits a hart of the table.
  private func supervisorInterruptFiles(
    _ tree: DirectMappedBytes, into table: inout KernelProcessorTable
  ) -> (base: UInt64, bytes: UInt64)? {
    // Each hart's local interrupt controller, by phandle.
    var controllers = InlineArray<64, UInt64>(repeating: 0)
    var cursor = openTree(tree)
    var inProcessors = false
    var hart: UInt64 = .max
    var controller: UInt64 = 0
    while !cursor.failed && !cursor.ended {
      let item = nextItem(tree, c: &cursor)
      if cursor.failed { return nil }
      switch item.token {
      case 1:
        if cursor.depth == 2 { inProcessors = tree.matches(item.nameAt, item.nameLength, "cpus") }
        if cursor.depth == 3 {
          hart = .max
          controller = 0
        }
      case 2:
        if cursor.depth < 2 { inProcessors = false }
        if inProcessors, cursor.depth == 2, controller != 0 {
          for index in 0..<table.count where table.hardwareIDs[index] == hart {
            controllers[index] = controller
          }
        }
      case 3:
        guard inProcessors else { break }
        if cursor.depth == 3, tree.matches(item.nameAt, item.nameLength, "reg"),
          item.valueLength == 4 || item.valueLength == 8
        {
          hart = tree.cells(item.valueAt, count: item.valueLength / 4)
        } else if cursor.depth == 4, tree.matches(item.nameAt, item.nameLength, "phandle"),
          item.valueLength == 4
        {
          controller = UInt64(tree.word(item.valueAt))
        }
      default: break
      }
    }
    for index in 0..<table.count where controllers[index] == 0 { return nil }

    // The node. A node's `reg` is in its parent's cells; `cells[d]` is what
    // the node at depth `d` states for its children.
    let depthLimit = 8
    var addressCells = InlineArray<8, UInt64>(repeating: 2)
    var sizeCells = InlineArray<8, UInt64>(repeating: 1)
    var isFiles = false
    var registersAt: UInt64 = 0
    var registersLength: UInt64 = 0
    var interruptsAt: UInt64 = 0
    var interruptsLength: UInt64 = 0
    var guestBits: UInt64 = 0
    var groupBits: UInt64 = 0
    cursor = openTree(tree)
    while !cursor.failed && !cursor.ended {
      let item = nextItem(tree, c: &cursor)
      if cursor.failed { return nil }
      let depth = Int(cursor.depth)
      switch item.token {
      case 1:
        isFiles = false
        registersLength = 0
        interruptsLength = 0
        guestBits = 0
        groupBits = 0
        if depth >= 1, depth < depthLimit {
          addressCells[depth] = 2
          sizeCells[depth] = 1
        }
      case 3:
        guard depth >= 1, depth < depthLimit else { break }
        if tree.matches(item.nameAt, item.nameLength, "#address-cells"), item.valueLength == 4 {
          addressCells[depth] = UInt64(tree.word(item.valueAt))
        } else if tree.matches(item.nameAt, item.nameLength, "#size-cells"), item.valueLength == 4 {
          sizeCells[depth] = UInt64(tree.word(item.valueAt))
        } else if tree.matches(item.nameAt, item.nameLength, "compatible") {
          isFiles = tree.lists(item.valueAt, item.valueLength, "riscv,imsics")
        } else if tree.matches(item.nameAt, item.nameLength, "reg") {
          registersAt = item.valueAt
          registersLength = item.valueLength
        } else if tree.matches(item.nameAt, item.nameLength, "interrupts-extended") {
          interruptsAt = item.valueAt
          interruptsLength = item.valueLength
        } else if tree.matches(item.nameAt, item.nameLength, "riscv,guest-index-bits"),
          item.valueLength == 4
        {
          guestBits = UInt64(tree.word(item.valueAt))
        } else if tree.matches(item.nameAt, item.nameLength, "riscv,group-index-bits"),
          item.valueLength == 4
        {
          groupBits = UInt64(tree.word(item.valueAt))
        }
      case 2:
        // The node that ended was one deeper than the cursor now is. Its
        // interrupts are pairs of a hart's controller and a cause; cause 9
        // is the supervisor's external interrupt.
        defer { isFiles = false }
        guard isFiles, depth >= 1, depth < depthLimit, interruptsLength >= 8,
          tree.word(interruptsAt + 4) == 9
        else { break }
        let address = addressCells[depth]
        let size = sizeCells[depth]
        let each = (address + size) * 4
        guard (1...2).contains(address), (1...2).contains(size), registersLength == each,
          groupBits == 0, guestBits < 8
        else { return nil }
        let base = tree.cells(registersAt, count: address)
        let bytes = tree.cells(registersAt + address * 4, count: size)
        let shift = 12 + guestBits
        guard base & 4095 == 0, bytes & 4095 == 0, bytes != 0 else { return nil }
        for index in 0..<table.count {
          var position: UInt64 = 0
          var found = false
          while (position + 1) * 8 <= interruptsLength {
            if UInt64(tree.word(interruptsAt + position * 8)) == controllers[index] {
              found = true
              break
            }
            position += 1
          }
          guard found, (position + 1) << shift <= bytes else { return nil }
          table.interruptFiles[index] = position << shift
        }
        return (base, bytes)
      default: break
      }
    }
    return nil
  }

  /// This hart's interrupt sources: the supervisor timer comparator (Sstc,
  /// §5.1), disarmed, and its interrupt file, taking the kernel's
  /// interprocessor interrupts (§18.3). Called with interrupts masked.
  private func startHartInterrupts() -> Bool {
    rv64WriteSupervisorTimeCompare(.max)
    guard rvInstallKernelIPIs() else { return false }
    rv64EnableInterruptSources(Rv64InterruptEnable.timer | Rv64InterruptEnable.external)
    return true
  }

  /// Find and map every hart's supervisor interrupt file, then start the
  /// boot hart's interrupt sources.
  func archStartTimer(info: BootInfo, layout: KernelStartupLayout) -> Bool {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let tree = deviceTree(info: info, layout: layout),
      let files = supervisorInterruptFiles(tree, into: &memory.pointee.processors),
      let mapped = mapDeviceRegisters(record, physical: files.base, bytes: files.bytes)
    else { return false }
    for index in 0..<memory.pointee.processors.count {
      memory.pointee.processors.interruptFiles[index] += mapped
    }
    return startHartInterrupts()
  }

  /// Make processor `index` look at its run queue: the reschedule
  /// interrupt (§18.3), one write to its interrupt file.
  func archRequestReschedule(_ index: Int) -> Bool {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index >= 0, index < memory.pointee.processors.count
    else { return false }
    return rvSendKernelIPI(
      .reschedule, mappedFileAddress: memory.pointee.processors.interruptFiles[index])
  }

  /// Make processor `index` run what its remote-call queue holds: the
  /// remote-call interrupt (§18.3), one write to its interrupt file.
  func archRequestRemoteCall(_ index: Int) -> Bool {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index >= 0, index < memory.pointee.processors.count
    else { return false }
    return rvSendKernelIPI(
      .remoteCall, mappedFileAddress: memory.pointee.processors.interruptFiles[index])
  }

  /// Program the comparator in units of `time`; nil disarms it. A
  /// comparator above the counter also withdraws a pending timer interrupt.
  func archSetTimer(_ counter: UInt64?) -> Bool {
    rv64WriteSupervisorTimeCompare(counter ?? .max)
    return true
  }

  // Section 30.2's pseudo-NMI band reaches a hart inside ordinary interrupt
  // critical sections: the mask holds the timer, software interrupts and the
  // IMSIC's ordinary identities, not the stop IPI or the local counter
  // overflow. sstatus.SIE therefore stays as it was; only hart halt uses the
  // architectural global mask directly.
  @_semantics("tarwin.context.any")
  func archMaskInterrupts() -> UInt64 { Rv64OrdinaryInterruptMask().maskInterrupts() }
  @_semantics("tarwin.context.any")
  func archRestoreInterrupts(_ token: UInt64) {
    Rv64OrdinaryInterruptMask().restoreInterrupts(token)
  }
  func archUnmaskInterrupts() { rv64UnmaskInterrupts() }
  func archWaitForInterrupt() { rv64WaitForInterrupt() }

  /// The processor's pause in a spin loop.
  @_semantics("tarwin.context.any")
  func archSpinHint() { rv64SpinPause() }
  @_semantics("tarwin.context.any")
  func archRequestThreadWork() { rv64RequestThreadWork() }
  func archTakeThreadWork() -> Bool { rv64TakeThreadWork() }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ hart: UInt64, _ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff, bootProcessor: hart)
  }

  // MARK: Processors (Processors.swift)

  @_extern(c, "tarwin_rv64_secondary_entry") private func secondaryEntry()

  private typealias Symbol = @convention(c) () -> Void
  private func address(_ symbol: Symbol) -> UInt64 {
    UInt64(UInt(bitPattern: unsafeBitCast(symbol, to: UnsafeRawPointer.self)))
  }
  private typealias SecondaryStart = @convention(c) (UInt64) -> Void
  private func address(_ entry: SecondaryStart) -> UInt64 {
    UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  }

  /// Words of a start page past the architecture package's boot block,
  /// read by `kernelSecondaryStart` through the direct map.
  private enum StartWord {
    static let first = RvSecondaryBootBlock.bytes / 8
    static let hart = first
    static let translation = first + 1
    static let stackTop = first + 2
    static let exceptionStackTop = first + 3
    static let shadowStack = first + 4
    static let shadowStackTop = first + 5
  }

  /// Bytes of the architecture package's secondary entry that run at their
  /// physical addresses: from its first instruction to the jump into the
  /// upper half. The page after the one it starts in is mapped with it
  /// whenever the entry could reach it.
  private let secondaryEntryReach: UInt64 = 512

  /// The control block this hart's traps use.
  @_semantics("tarwin.context.any")
  func archControlBlock() -> UInt64 { rv64PerCPUBase() }

  /// The harts the device tree names, the boot hart first. The table keeps
  /// the boot hart alone when the tree names none this kernel can start:
  /// more than the composition holds, a list that omits the hart running
  /// this, or one firmware does not report stopped through SBI HSM.
  func archEnumerateProcessors(
    info: BootInfo, layout: KernelStartupLayout, into table: inout KernelProcessorTable
  ) {
    guard let record = bootRecord() else { return }
    let boot = record.pointee.bootProcessor
    table.count = 1
    table.hardwareIDs[0] = boot
    guard let tree = deviceTree(info: info, layout: layout) else { return }
    var scratch = InlineArray<64, FirmwareProcessor>(repeating: .empty)
    withUnsafeMutableBytes(of: &scratch) { bytes in
      let storage = bytes.bindMemory(to: FirmwareProcessor.self)
      guard let found = treeProcessors(tree, family: .rv64, into: storage), found > 1,
        found <= composedProcessorLimit
      else { return }
      var holdsBoot = false
      for index in 0..<found {
        if storage[index].hardwareID == boot {
          holdsBoot = true
        } else if !rvHartIsStopped(storage[index].hardwareID) {
          return
        }
      }
      guard holdsBoot else { return }
      var next = 1
      for index in 0..<found where storage[index].hardwareID != boot {
        table.hardwareIDs[next] = storage[index].hardwareID
        next += 1
      }
      table.count = found
    }
  }

  /// The pages of the architecture package's secondary entry, as loaded.
  private func secondaryEntryPages(
    _ record: UnsafeMutablePointer<BootRecord>
  ) -> (entry: UInt64, start: UInt64, bytes: UInt64) {
    let info = record.pointee.info
    let entry = address(secondaryEntry) &+ (info.kernelPhysical &- info.kernelVirtual)
    let start = entry & ~UInt64(4095)
    let end = (entry + secondaryEntryReach + 4095) & ~UInt64(4095)
    return (entry, start, end - start)
  }

  private func mapAtPhysicalAddress(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout, start: UInt64,
    bytes: UInt64, protection: KernelImageProtection
  ) -> Bool {
    guard let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
    else { return false }
    let root = record.pointee.lowRoot
    let token = archMaskInterrupts()
    let mapped = withKernelTables(record, layout: layout) { tables in
      tables.map(
        root: root, virtual: start, physical: start, bytes: bytes, protection: protection,
        tableFrame: {
          let table = memory.pointee.frames.allocate(cpu: 0, order: 0)
          return table.ok ? table.address : nil
        })
    }
    archRestoreInterrupts(token)
    return mapped == true
  }

  /// A hart being started turns translation on in the architecture
  /// package's secondary entry and runs on to its jump into the upper half
  /// at the entry's physical address: map the entry's pages there for as
  /// long as harts are being started.
  func archBeginProcessorStart(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> Bool {
    let pages = secondaryEntryPages(record)
    return mapAtPhysicalAddress(
      record, layout: layout, start: pages.start, bytes: pages.bytes, protection: .code)
  }

  /// Every hart runs in the upper half: nothing below it stays mapped, the
  /// entry's pages and each start page alike.
  func archEndProcessorStart(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> Bool {
    guard let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
    else { return false }
    let pages = secondaryEntryPages(record)
    let root = record.pointee.lowRoot
    let direct = layout.directMapBase
    let token = archMaskInterrupts()
    let cleared = withKernelTables(record, layout: layout) { tables in
      var done = tables.clearRoot(root, covering: pages.start, bytes: pages.bytes)
      var index = 1
      while index < memory.pointee.processors.count {
        let page = memory.pointee.processors.startPages[index]
        if page != 0 { done = tables.clearRoot(root, covering: page - direct, bytes: 4096) && done }
        index += 1
      }
      return done
    }
    let invalidated = archInvalidateAllTranslations()
    archRestoreInterrupts(token)
    return cleared == true && invalidated
  }

  /// Fill the hart's start page with the architecture package's boot block
  /// and what the hart reads after it, map the page at its physical address
  /// as the entry requires, and ask firmware to start the hart at the
  /// architecture package's secondary entry. True means firmware accepted,
  /// not that the hart is online.
  func archStartProcessor(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
    _ placement: ProcessorPlacement
  ) -> Bool {
    let page = layout.architecture.pageBytes
    let translation = rv64Satp()
    guard let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(placement.startPage)),
      translation >> 60 == Rv64Satp.modeSv48,
      RvSecondaryBootBlock.encode(
        into: UnsafeMutableRawBufferPointer(start: words, count: RvSecondaryBootBlock.bytes),
        satpValue: translation, stackTop: placement.threadStackTop,
        perCPUBase: placement.controlBlock, entry: address(kernelSecondaryStart),
        expectedVLENB: rv64VectorLengthBytes(), sv57: false)
    else { return false }
    words[StartWord.hart] = placement.hardwareID
    words[StartWord.translation] = translation
    words[StartWord.stackTop] = placement.threadStackTop
    words[StartWord.exceptionStackTop] = placement.exceptionStackTop
    // The idle stack's shadow page: the trap lane below, the hart's above.
    words[StartWord.shadowStack] = placement.threadStackTop
    words[StartWord.shadowStackTop] = placement.threadStackTop + page
    guard
      mapAtPhysicalAddress(
        record, layout: layout, start: placement.startPagePhysical, bytes: page,
        protection: .readOnly)
    else { return false }
    return startStoppedRvHart(
      placement.hardwareID, bootHart: record.pointee.bootProcessor,
      physicalEntry: secondaryEntryPages(record).entry, opaque: placement.startPagePhysical)
  }

  /// A started hart's first code in the upper half, on its idle stack,
  /// with interrupts masked and its control block in `tp`. It is the hart
  /// firmware was asked for, running the translation the boot hart runs,
  /// or it stops here and never comes online.
  @_cdecl("tarwin_kernel_secondary_start")
  public func kernelSecondaryStart(_ hart: UInt64) {
    let index = currentProcessorIndex()
    guard index > 0, let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index < memory.pointee.processors.count,
      memory.pointee.processors.hardwareIDs[index] == hart,
      let words = UnsafeMutablePointer<UInt64>(
        bitPattern: UInt(memory.pointee.processors.startPages[index])),
      words[StartWord.hart] == hart,
      rv64Satp() == words[StartWord.translation],
      rv64WriteShadowStackPointer(words[StartWord.shadowStackTop]),
      archInstallTraps(
        block: archControlBlock(), exceptionStackTop: words[StartWord.exceptionStackTop],
        threadStackTop: words[StartWord.stackTop], shadowStack: words[StartWord.shadowStack],
        shadowStackTop: words[StartWord.shadowStackTop]),
      startHartInterrupts(),
      archPublishProcessorEvidence(index),
      reportProcessorOnline(index)
    else { archHalt() }
    // This code becomes the idle thread of the hart's own run queue. A
    // queue that cannot start leaves the hart stopped; the boot hart's
    // wait for its first thread then refuses the boot.
    runProcessorScheduler()
    archHalt()
  }

  /// Ask hart `index` to stop (the panic path, Panic.swift): the stop
  /// interrupt, one write to its interrupt file. A hart whose file was
  /// never mapped enabled no interrupt source and has nothing to take.
  func archRequestStop(_ index: Int) {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index >= 0, index < memory.pointee.processors.count
    else { return }
    let file = memory.pointee.processors.interruptFiles[index]
    if file != 0 { _ = rvSendKernelIPI(.stop, mappedFileAddress: file) }
  }

  /// Thread work the trap exit runs on the interrupted thread's stack.
  @_cdecl("tarwin_rv64_thread_work")
  public func threadWork(_ frameBase: UInt64) {
    runThreadWork()
  }

  /// The interrupt sources this composition enables are, on every hart,
  /// the supervisor timer and the interrupt file's reschedule, remote-call and stop
  /// requests; no user thread exists, so every other trap is a kernel fault.
  /// Classify it the way the architecture package defines and resume only
  /// an expected copy fault.
  @_cdecl("tarwin_rv64_exception_dispatch")
  @_semantics("tarwin.context.any")
  public func exceptionDispatch(_ frameBase: UInt64) {
    guard var frame = Rv64TrapFrame(base: frameBase) else { archHalt() }
    var words = InlineArray<32, UInt64>(repeating: 0)
    let faults: RvExpectedUserCopyFaults? = withUnsafeMutableBytes(of: &words) { bytes in
      let buffer = bytes.bindMemory(to: UInt64.self)
      guard rvPopulateExpectedUserCopyFaults(into: buffer) else { return nil }
      return RvExpectedUserCopyFaults(populatedWords: UnsafeBufferPointer(buffer))
    }
    guard let faults else { archHalt() }
    // A hart may remember that a page of the heap's large range was absent
    // after the heap exposed it (no Svvptc): the port fences the page and
    // the access runs again. A guard page or a freed payload does not
    // resolve and is the kernel fault it should be.
    if !frame.isUser, !frame.cause.isInterrupt,
      frame.cause.code == 13 || frame.cause.code == 15,
      let range = kernelHeapLargeRange(), range.pointee.resolvesFault(at: frame.trapValue)
    {
      return
    }
    switch rvExceptionDisposition(
      cause: frame.cause, trapValue: frame.trapValue,
      exceptionPC: frame.loadWord(Rv64TrapLayout.sepc), fromUser: frame.isUser, copyFaults: faults)
    {
    case .copyFixup(let resume):
      frame.storeWord(Rv64TrapLayout.sepc, resume)
    case .interrupt where frame.cause == RvTrapCause.supervisorTimerInterrupt:
      watchdogTimerDuty(frame: UnsafeRawPointer(bitPattern: UInt(frameBase))!)
      timerInterrupt(number: frame.cause.code)
    case .interrupt where frame.cause == RvTrapCause.supervisorExternalInterrupt:
      // Everything the interrupt file delivers is claimed before the trap
      // returns. No device identity is enabled: one is a kernel fault.
      while let identity = rvClaimExternalInterrupt() {
        switch RvKernelIPI(acknowledged: identity) {
        case .stop:
          // Another hart is panicking (§30.1): this one records itself
          // and stays there. Without a panic behind it the request is void.
          tarwinPanicStop(2, UnsafeRawPointer(bitPattern: UInt(frameBase)))
        case .reschedule:
          rescheduleInterrupt(number: UInt64(identity))
        case .remoteCall:
          remoteCallInterrupt(number: UInt64(identity))
        case nil:
          guard let words = UnsafeRawPointer(bitPattern: UInt(frameBase)) else { archHalt() }
          panicOnKernelFault(
            frame: words, pc: frame.loadWord(Rv64TrapLayout.sepc), address: UInt64(identity),
            syndrome: frame.cause.rawValue)
          return
        }
      }
    case .interrupt, .systemCall, .machineCheck, .userFault, .kernelPanic:
      guard let words = UnsafeRawPointer(bitPattern: UInt(frameBase)) else { archHalt() }
      panicOnKernelFault(
        frame: words, pc: frame.loadWord(Rv64TrapLayout.sepc), address: frame.trapValue,
        syndrome: frame.cause.rawValue)
    }
  }

  // MARK: Panic path (Panic.swift)

  @_extern(c, "tarwin_kernel_firmware_call")
  func firmwareCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  /// The trap frame from ra through stval.
  let archPanicRegisterWords = Rv64TrapLayout.stval / 8 + 1
  let archPanicProgramCounterWord = Rv64TrapLayout.sepc / 8
  let archPanicFramePointerWord = Rv64TrapLayout.s0 / 8
  let archPanicFrameLayout = FrameRecordLayout.belowFramePointer

  func archPanicRegisters(from frame: UnsafeRawPointer, into words: UnsafeMutablePointer<UInt64>) {
    var index = 0
    while index < archPanicRegisterWords {
      words[index] = frame.load(fromByteOffset: index * 8, as: UInt64.self)
      index += 1
    }
  }

  /// `timebase-frequency` of the device tree's `/cpus` node, the only place
  /// a RISC-V machine states the rate of `time`. Zero without one.
  func archCounterFrequency(info: BootInfo, layout: KernelStartupLayout) -> UInt64 {
    guard let tree = deviceTree(info: info, layout: layout) else { return 0 }
    var cursor = openTree(tree)
    var inProcessors = false
    while !cursor.failed && !cursor.ended {
      let item = nextItem(tree, c: &cursor)
      if cursor.failed { return 0 }
      switch item.token {
      case 1:
        if cursor.depth == 2 { inProcessors = tree.matches(item.nameAt, item.nameLength, "cpus") }
      case 2:
        if cursor.depth < 2 { inProcessors = false }
      case 3:
        if inProcessors, cursor.depth == 2,
          tree.matches(item.nameAt, item.nameLength, "timebase-frequency")
        {
          if item.valueLength == 4 { return UInt64(tree.word(item.valueAt)) }
          if item.valueLength == 8 {
            return UInt64(tree.word(item.valueAt)) << 32 | UInt64(tree.word(item.valueAt + 4))
          }
          return 0
        }
      default: break
      }
    }
    return 0
  }

  @_semantics("tarwin.context.any")
  func archCounter() -> UInt64 { rv64TimeCounter() }

  /// The SBI system-reset extension: a warm reboot.
  func archReset() {
    _ = firmwareCall(0x5352_5354, 0, 2, 0)
  }

  // MARK: The heap's large range (HeapStage.swift)

  /// The page leaves of the range allocations above 64 KiB are placed in,
  /// changed in place by the memory package's rv64 port (Tarwin §14.4).
  typealias ArchLargeRange = RvKernelLargeRange

  /// Removes cached translations of kernel addresses on every hart that
  /// runs kernel threads: a fence acts on the hart that executes it, so
  /// each runs the request, the others through a remote call (§18.3). The
  /// heap calls this from its quarantine thread, outside its lock.
  private let largeRangeCarrier: KernelRangeCarrier.Run = { _, start, end in
    guard var fence = rvKernelRangeShootdown(start: start, end: end, sv57: false, svinval: false)
    else { return false }
    withUnsafePointer(to: &fence) { request in
      runOnEveryProcessor(
        .invalidateTranslations, argument: UInt64(UInt(bitPattern: request)))
    }
    return true
  }

  /// Find the leaves of `[base, base + bytes)` under the kernel's root and
  /// keep the port's view of them at `storage`. Nil unless every page of the
  /// range has a page leaf in tables inside the direct map. Nothing has
  /// proved Svinval or Svvptc on the hart, so the port fences with
  /// SFENCE.VMA, also when it exposes a page.
  func archEstablishLargeRange(
    _ storage: UnsafeMutablePointer<ArchLargeRange>, root: UInt64, layout: KernelStartupLayout,
    base: UInt64, bytes: UInt64
  ) -> LargeMappingPlatform? {
    guard
      let tables = KernelLargeRangeTables(
        format: Rv64KernelLeafFormat(sv57: false), store: KernelEntryStore(context: nil, store: heapLeafStore), root: root,
        directMapBase: UInt(layout.directMapBase), physicalBase: 0,
        physicalEnd: layout.directMapBytes, base: base, length: bytes)
    else { return nil }
    storage.initialize(
      to: RvKernelLargeRange(tables: tables, carrier: KernelRangeCarrier(run: largeRangeCarrier),
          svinval: false, svvptc: false))
    return rvLargeMappingPlatform(storage)
  }

  /// Whether every change the heap asked for was taken by the tables and
  /// the harts.
  func archLargeRangeIntact(_ range: UnsafeMutablePointer<ArchLargeRange>) -> Bool {
    range.pointee.intact && range.pointee.tables.refusedChanges == 0
  }

  func archLargeRangePageBytes(_ range: UnsafeMutablePointer<ArchLargeRange>) -> UInt64 {
    range.pointee.tables.pageBytes
  }

  /// Whether the kernel's tables translate the page at `address`.
  func archLargePageReachable(_ range: UnsafeMutablePointer<ArchLargeRange>, _ address: UInt64)
    -> Bool?
  {
    range.pointee.tables.isReachable(address)
  }

  /// Decode the calling hart's discovery snapshot from the verified boot
  /// chain's device tree, the firmware's SBI version and the hart's own
  /// architectural vector length, together with the platform evidence that
  /// an IMSIC file and an APLIC wired domain deliver to that hart. The
  /// extension facts are firmware evidence; the vector length is read on the
  /// hart being admitted, never copied from another hart.
  private func processorFeatures(
    info: BootInfo, layout: KernelStartupLayout, hart: UInt64
  ) -> RvProcessorFeatures? {
    guard let tree = deviceTree(info: info, layout: layout),
      let sbiVersion = rvReadSBISpecVersion()
    else { return nil }
    var words = InlineArray<7, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &words) { bytes in
      let buffer = bytes.bindMemory(to: UInt64.self)
      guard treeRV64ProcessorEvidence(
        tree, hardwareID: hart, sbiVersion: sbiVersion, vlenb: rv64VectorLengthBytes(),
        into: buffer)
      else { return nil }
      let interrupts = treeRV64InterruptEvidence(tree, hardwareID: hart)
      guard interrupts.interruptFile, interrupts.wiredDomain,
        let features = RvProcessorFeatures(UnsafeBufferPointer(buffer))
      else { return nil }
      return features
    }
  }

  /// Publish this hart's own admission evidence. A hart below the RVA23S64,
  /// Zicfiss/Zicfilp, Sv48, AIA and SBI 2.0 closure of §5.1 never publishes:
  /// it does not come online, and the boot is refused rather than run on an
  /// unsupported machine.
  func archPublishProcessorEvidence(_ index: Int) -> Bool {
    guard index >= 0, index < composedProcessorLimit,
      let record = bootRecord(), let layout = record.pointee.layout,
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index < memory.pointee.processors.count,
      let machine = kernelScheduler(), index < machine.pointee.count,
      let features = processorFeatures(
        info: record.pointee.info, layout: layout,
        hart: memory.pointee.processors.hardwareIDs[index]),
      features.mandatoryComplete
    else { return false }
    memory.pointee.processors.rvOptionalFeatures[index] = UInt64(features.optionalFeatures.rawValue)
    memory.pointee.processors.rvVectorLengths[index] = features.vectorLengthBytes
    (machine.pointee.processors + index).pointee.featureEvidence.storeRelease(1)
    return true
  }

  /// rv64 has no memory tagging, but the same machine-wide point is where
  /// optional hart features become usable: every online hart must have
  /// published complete mandatory evidence, optional features are the
  /// intersection, and RVV migration requires one valid uniform length.
  func archPrepareMemoryTagging() -> Bool {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let machine = kernelScheduler()
    else { return false }
    let count = machine.pointee.count
    var common: UInt8? = nil
    var vectorLength: UInt64? = nil
    for index in 0..<count {
      guard (machine.pointee.processors + index).pointee.featureEvidence.loadAcquire() != 0
      else { return false }
      let optional = UInt8(truncatingIfNeeded: memory.pointee.processors.rvOptionalFeatures[index])
      common = common.map { $0 & optional } ?? optional
      let length = memory.pointee.processors.rvVectorLengths[index]
      guard length != 0, length & (length - 1) == 0 else { return false }
      if vectorLength == nil { vectorLength = length }
      guard vectorLength == length else { return false }
    }
    guard let common, let vectorLength else { return false }
    memory.pointee.rvMachineOptionalFeatures = UInt64(common)
    memory.pointee.rvMachineVectorLengthBytes = vectorLength
    return true
  }

#endif
