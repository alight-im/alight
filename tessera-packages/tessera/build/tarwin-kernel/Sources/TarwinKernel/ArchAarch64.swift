#if arch(arm64)
  import TarwinMM
  import TarwinMMPorts
  import TarwinArchAarch64
  import TarwinBoot
  import TarwinImage
  import TarwinPanic
  import TarwinPanicEntry
  import TarwinRandomCore

  /// Stage-one descriptors of the EL2&0 host regime under the 16 KiB granule
  /// and the direct permission layout. Every descriptor is the architecture
  /// package's (AA-058): this type only maps the image builder's levels,
  /// counted from the leaf, and its protection classes onto them.
  struct ArchTables: KernelTableEncoding {
    /// True only while the tagged heap's backing leaves are being installed.
    /// This is construction state, not a load from boot memory: table entries
    /// are encoded before the virtual boot record may safely be dereferenced.
    var tagHeapData = false

    var format: KernelTableFormat {
      // 48-bit halves: 14 offset bits, three levels of eleven bits and one
      // bit at the root. Leaves are 16 KiB pages and 32 MiB blocks; a level-one
      // block needs FEAT_LPA2 descriptors, which the translation control the
      // architecture package builds leaves off.
      KernelTableFormat(
        pageShift: 14, indexBits: 11, levels: 4, largestLeafLevel: 1, rootIndexBits: 1
      ).unsafelyUnwrapped
    }

    func table(_ physical: UInt64) -> UInt64 { armTableDescriptor(physical) }

    func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
      // Code is a guarded page: with SCTLR_EL2.BT set by the entry shim, an
      // indirect branch into kernel code must land on a BTI instruction
      // (Tarwin §13.14); the build compiles every module with them.
      let access: ArmKernelLeafAccess =
        protection.executable ? .code : (protection.writable ? .data : .readOnly)
      let encoded: UInt64
      switch level {
      case 0: encoded = armKernelPage(physical, access: access)
      case 1: encoded = armKernelBlock32MiB(physical, access: access)
      default: return 0
      }
      // While the tagged heap's backing is being installed, writable data
      // leaves select tagged normal memory (MAIR index 4). The permission
      // bits are the ordinary kernel-data leaf's; only the memory type
      // changes, exactly as the architecture package's tagged direct-map
      // encodings state it.
      guard encoded != 0, protection == .data, tagHeapData else { return encoded }
      return (encoded & ~(UInt64(7) << 2)) | (armTaggedMemoryAttrIndex << 2)
    }

    func child(_ entry: UInt64, level: Int) -> UInt64? {
      // The builder counts levels from the leaf; the walk counts from the root.
      guard level >= 0, level <= 3 else { return nil }
      return armTableDescriptorTarget(entry, level: UInt8(3 - level))
    }
  }

  /// The lower half has its own root (TTBR0); the kernel's is TTBR1.
  let archTransitionWindowHasOwnRoot = true

  /// The identification registers of this processor, decoded, or nil when
  /// they cannot be read or the processor is not one Tarwin supports. Every
  /// caller refuses on nil, so the kernel halts on such a machine before it
  /// turns translation on.
  private func processorFeatures() -> (features: ArmProcessorFeatures, words: InlineArray<17, UInt64>)? {
    var words = InlineArray<17, UInt64>(repeating: 0)
    let features: ArmProcessorFeatures? = withUnsafeMutableBytes(of: &words) { bytes in
      let buffer = bytes.bindMemory(to: UInt64.self)
      guard armReadProcessorIDRegisters(into: buffer) else { return nil }
      return ArmProcessorFeatures(UnsafeBufferPointer(buffer))
    }
    guard let features else { return nil }
    // Tarwin §5.1: a machine whose processors do not all meet the mandatory
    // column is not supported. Every processor runs this for itself before
    // it is put to work (the boot processor before it turns translation on,
    // a started one in `kernelSecondaryStart`), and one that fails it never
    // comes online, which refuses the boot (IM-039).
    var machine = ArmProcessorSetFeatures()
    machine.insert(features)
    guard machine.supportsTarwin else { return nil }
    return (features, words)
  }

  /// Enters the VHE host regime and turns translation on with the kernel's
  /// root in TTBR1 and the transition window's in TTBR0. Every register is
  /// written whole from the architecture package's values and read back.
  func archEnableTranslation(root: UInt64, lowRoot: UInt64) -> Bool {
    guard root != lowRoot, lowRoot & 16383 == 0, lowRoot != 0,
      let (features, _) = processorFeatures(),
      features.translationGranule16,
      let configuration = ArmEL2TranslationConfiguration(
        physicalAddressBits: features.physicalAddressBits, asidBits: features.asidBits,
        layout: .direct, machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0)),
      let kernelRoot = armKernelRootTTBR1Value(physicalRoot: root)
    else { return false }

    armWriteHypervisorControl(armEL2VHEHypervisorControl)
    guard armReadHypervisorControl() & armEL2VHEHypervisorControl == armEL2VHEHypervisorControl
    else { return false }
    // Under E2H the coprocessor control has the CPACR layout: FPEN = 3 keeps
    // the eager floating-point and vector state of §11.3 usable at EL2 and
    // EL0; the scalable units stay trapped until first use.
    armWriteEL2CoprocessorControl(3 << 20)
    armWriteEL2MemoryAttributes(configuration.memoryAttributes)
    armWriteEL2TranslationControl(configuration.translationControl)
    guard armReadEL2TranslationControl() == configuration.translationControl else { return false }
    if let control2 = configuration.translationControl2 {
      armWriteEL2TranslationControl2(control2)
    }
    armWriteUserTranslationRootRegister(lowRoot)
    armWriteKernelTranslationRootRegister(kernelRoot)
    guard armInvalidateStage1(.vmalle1is, va: 0, asid: 0, asidBits: features.asidBits) else {
      return false
    }
    // M, C, SA, I and WXN on top of the control-flow bits the entry shim set.
    let control =
      armReadEL2SystemControl() | 1 | 1 << 2 | 1 << 3 | 1 << 12 | 1 << 19
    armWriteEL2SystemControl(control)
    return armReadEL2SystemControl() & control == control
      && ArmControlFlowSCTLR.kernelControlFlowEnabled(in: control)
  }

  func archInvalidateAllTranslations() -> Bool {
    guard let (features, _) = processorFeatures() else { return false }
    return armInvalidateStage1(.vmalle1is, va: 0, asid: 0, asidBits: features.asidBits)
  }

  /// Two machine contexts in the reserved storage: the one the physical
  /// stage is saved into and never resumed from, and the first thread's.
  func archPrepareThread(
    _ storage: BootStorage, entry: UInt64, stackTop: UInt64
  ) -> (save: UInt64, restore: UInt64)? {
    let alignment = UInt64(ArmMachineContextLayout.alignment)
    let each = (UInt64(ArmMachineContextLayout.size) + alignment - 1) & ~(alignment - 1)
    let save = (storage.contexts + alignment - 1) & ~(alignment - 1)
    let restore = save + each
    guard restore + each <= storage.contextsEnd, entry != 0,
      initializeArmMachineContext(
        storage: save, stackTop: stackTop, entry: entry, argument: 0,
        shadowStackPointer: storage.shadowStackTop - 8),
      initializeArmMachineContext(
        storage: restore, stackTop: stackTop, entry: entry, argument: 0,
        shadowStackPointer: storage.shadowStackTop - 8)
    else { return nil }
    return (save, restore)
  }

  func archSwitch(save: UInt64, restore: UInt64) {
    switchArmMachineContext(save: save, restore: restore)
  }

  /// The boot processor's exception-control words (TPIDR_EL1) and vectors.
  /// The entry mitigation word comes from the architecture package's §25.8
  /// admission; without a firmware answer an unknown core is refused.
  func archInstallTraps(
    block: UInt64, exceptionStackTop: UInt64, threadStackTop: UInt64, shadowStack: UInt64,
    shadowStackTop: UInt64
  ) -> Bool {
    guard let (_, id) = processorFeatures(),
      case .mitigated(let speculation) = armSpeculationAdmission(
        midr: id[10], pfr0: id[1], mmfr1: id[7], isar2: id[5], firmware: .notSupported),
      exceptionStackTop & 15 == 0,
      let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(block))
    else { return false }
    words[ArmPerCPUExceptionLayout.exceptionStackTop / 8] = exceptionStackTop
    words[ArmPerCPUExceptionLayout.exceptionNesting / 8] = 0
    words[ArmPerCPUExceptionLayout.userGCS / 8] = 0
    words[ArmPerCPUExceptionLayout.memoryTagging / 8] = 0
    words[ArmPerCPUExceptionLayout.speculation / 8] = speculation.rawValue
    words[ArmPerCPUExceptionLayout.threadWork / 8] = 0
    words[ArmPerCPUExceptionLayout.threadStackTop / 8] = threadStackTop
    return armInstallPerCPUBase(block) && installArmExceptionVectors(table: trapVectorAddress())
  }

  // A stopped processor: every exception masked, waiting.
  @inline(never)
  @_semantics("tarwin.context.any")
  func archHalt() -> Never {
    _ = armMaskArchitectedExceptions()
    while true { armWaitForInterrupt() }
  }

  /// Device registers: AttrIndx 1 of `armCacheMair` (device-nGnRnE),
  /// privileged read and write, never executable.
  func archDeviceLeaf(_ physical: UInt64) -> UInt64 {
    guard physical & 16383 == 0, physical >> 48 == 0 else { return 0 }
    return physical | 3 | 1 << 2 | 1 << 10 | 1 << 53 | 1 << 54
  }

  /// Kernel shadow storage while GCS is not active. FEAT_GCS is optional
  /// evidence and its guarded-permission layout is a machine-wide choice
  /// made with the processor evidence; until that composition selects it,
  /// the storage remains ordinary kernel data and is never used as a GCS
  /// stack. x64 and rv64 use their dedicated shadow-stack leaf encodings.
  func archShadowLeaf(_ physical: UInt64) -> UInt64 {
    return armKernelPage(physical, access: .data)
  }

  // MARK: Scheduler stage (Scheduler.swift)

  func archContextBytes() -> UInt64? { UInt64(ArmMachineContextLayout.size) }
  let archContextAlignment = UInt64(ArmMachineContextLayout.alignment)

  /// The context's guarded-control-stack pointer is the last eight-byte slot
  /// of the thread's shadow-stack storage: the architecture package stores
  /// the thread entry's return record there, and the first return leaves the
  /// pointer at the end of the storage, the empty stack.
  func archInitializeContext(
    _ context: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowBase: UInt64,
    shadowEnd: UInt64
  ) -> Bool {
    shadowEnd >= shadowBase + 8
      && initializeArmMachineContext(
        storage: context, stackTop: stackTop, entry: entry, argument: argument,
        shadowStackPointer: shadowEnd - 8)
  }

  /// The context of the thread already running on this CPU. These boot
  /// paths activate no CET-style token over the thread's own dynamic shadow
  /// storage before initialization, so the ordinary first-context form is
  /// exact here; the first switch away still replaces the shadow field with
  /// the live suspended state.
  func archInitializeRunningContext(
    _ context: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowBase: UInt64,
    shadowEnd: UInt64
  ) -> Bool {
    archInitializeContext(
      context, stackTop: stackTop, entry: entry, argument: argument,
      shadowBase: shadowBase, shadowEnd: shadowEnd)
  }

  func archPublishThreadStackTop(_ stackTop: UInt64) -> Bool {
    armPublishThreadStackTop(stackTop)
  }

  /// The EL2 physical timer's interrupt: a private peripheral interrupt of
  /// each processor, fixed by the Arm base system architecture.
  private let timerInterruptID: UInt32 = 26
  /// Reads of a register-write or wake completion bit before the interrupt
  /// controller is taken to be absent.
  private let controllerPolls = 1_000_000

  /// The GICv3 distributor and redistributor region the device tree names.
  private func interruptControllerRegisters(
    info: BootInfo, layout: KernelStartupLayout
  ) -> (distributor: UInt64, redistributors: UInt64, redistributorBytes: UInt64)? {
    guard let tree = deviceTree(info: info, layout: layout) else { return nil }
    var cursor = openTree(tree)
    // The specification's defaults for a root that states neither.
    var addressCells: UInt64 = 2
    var sizeCells: UInt64 = 1
    var isController = false
    var registersAt: UInt64 = 0
    var registersLength: UInt64 = 0
    while !cursor.failed && !cursor.ended {
      let item = nextItem(tree, c: &cursor)
      if cursor.failed { return nil }
      switch item.token {
      case 1:
        if cursor.depth == 2 {
          isController = false
          registersLength = 0
        }
      case 3:
        if cursor.depth == 1, item.valueLength == 4 {
          if tree.matches(item.nameAt, item.nameLength, "#address-cells") {
            addressCells = UInt64(tree.word(item.valueAt))
          } else if tree.matches(item.nameAt, item.nameLength, "#size-cells") {
            sizeCells = UInt64(tree.word(item.valueAt))
          }
        } else if cursor.depth == 2 {
          if tree.matches(item.nameAt, item.nameLength, "compatible") {
            isController = tree.lists(item.valueAt, item.valueLength, "arm,gic-v3")
          } else if tree.matches(item.nameAt, item.nameLength, "reg") {
            registersAt = item.valueAt
            registersLength = item.valueLength
          }
        }
      case 2:
        if cursor.depth == 1, isController {
          // Two regions: the distributor, then the redistributors.
          let each = (addressCells + sizeCells) * 4
          guard (1...2).contains(addressCells), (1...2).contains(sizeCells),
            registersLength >= 2 * each
          else { return nil }
          return (
            tree.cells(registersAt, count: addressCells),
            tree.cells(registersAt + each, count: addressCells),
            tree.cells(registersAt + each + addressCells * 4, count: sizeCells)
          )
        }
      default: break
      }
    }
    return nil
  }

  /// This processor's part of the interrupt controller: its redistributor
  /// awake, its CPU interface initialized with Tarwin's priorities and the
  /// kernel's interprocessor interrupts (§18.3) deliverable to it. The
  /// redistributor frame and the priorities in force, or nil.
  private func startProcessorInterrupts(
    framesAt: UInt64, bytes: UInt64
  ) -> (frame: UInt64, policy: ArmGICPseudoNMIPolicy)? {
    // This processor's redistributor: the frame whose affinity is its own.
    let affinity = armProcessorAffinity()
    let own = UInt32(truncatingIfNeeded: affinity & 0xff_ffff | (affinity >> 32 & 0xff) << 24)
    var offset: UInt64 = 0
    var frameAt: UInt64 = 0
    while offset + 2 * 65536 <= bytes {
      guard let frame = ArmGICRedistributorMMIO(rdBase: framesAt + offset) else { return nil }
      let typer = ArmGICRedistributorTyper(rawValue: frame.read64(.typer))
      if UInt32(truncatingIfNeeded: typer.rawValue >> 32) == own {
        frameAt = framesAt + offset
        break
      }
      if typer.isLastRedistributor { break }
      offset += typer.supportsVirtualLPIs ? 4 * 65536 : 2 * 65536
    }
    guard frameAt != 0, let redistributor = ArmGICRedistributorMMIO(rdBase: frameAt) else {
      return nil
    }
    redistributor.wakeWrite()
    var polls = 0
    while !redistributor.wakeReadComplete() {
      polls += 1
      guard polls < controllerPolls else { return nil }
    }

    // The system-register interface, before any other ICC register is read.
    ArmGICCPUInterface.writeSystemRegisterEnable(
      ArmGICCPUInterface.readSystemRegisterEnable() | 1 | 1 << 3)
    guard ArmGICCPUInterface.readSystemRegisterEnable() & 1 != 0,
      let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
      let policy = armGICTarwinPseudoNMIPolicy(space: space),
      ArmGICCPUInterface.initializeForTarwin(policy: policy),
      archSetTimer(nil),
      redistributor.installKernelIPIs(policy: policy, registerWritePolls: UInt32(controllerPolls))
    else { return nil }
    return (frameAt, policy)
  }

  /// The interrupt controller as far as the boot processor needs it: the
  /// distributor enabled with affinity routing, this processor's part
  /// (`startProcessorInterrupts`), and the EL2 physical timer's interrupt
  /// enabled, disarmed. The redistributor frames are kept for the
  /// processors started later.
  func archStartTimer(info: BootInfo, layout: KernelStartupLayout) -> Bool {
    guard
      let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record)),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let found = interruptControllerRegisters(info: info, layout: layout),
      found.redistributorBytes >= 2 * 65536,
      let distributorAt = mapDeviceRegisters(record, physical: found.distributor, bytes: 65536),
      let framesAt = mapDeviceRegisters(
        record, physical: found.redistributors, bytes: found.redistributorBytes),
      let distributor = ArmGICDistributorMMIO(base: distributorAt)
    else { return false }
    distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
    var polls = 0
    while !distributor.waitForRegisterWriteComplete() {
      polls += 1
      guard polls < controllerPolls else { return false }
    }
    memory.pointee.processors.controllerFrames = framesAt
    memory.pointee.processors.controllerFrameBytes = found.redistributorBytes
    memory.pointee.processors.rangeSelectors =
      ArmGICDistributorTyper(rawValue: distributor.read32(.typer)).rangeSelectorSupport ? 1 : 0
    return startProcessorTimer(framesAt: framesAt, bytes: found.redistributorBytes)
  }

  /// This processor's interrupt interface, with its timer's private
  /// interrupt enabled at the ordinary priority.
  private func startProcessorTimer(framesAt: UInt64, bytes: UInt64) -> Bool {
    guard let own = startProcessorInterrupts(framesAt: framesAt, bytes: bytes),
      let redistributor = ArmGICRedistributorMMIO(rdBase: own.frame),
      redistributor.assignPrivateToGroup1(timerInterruptID),
      redistributor.writePrivatePriority(timerInterruptID, own.policy.ordinaryPriority),
      redistributor.setPrivateEnabled(timerInterruptID, enabled: true)
    else { return false }
    return true
  }

  /// Make processor `index` look at its run queue: the reschedule
  /// interrupt (§18.3), one write to this processor's interface.
  func archRequestReschedule(_ index: Int) -> Bool {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index >= 0, index < memory.pointee.processors.count
    else { return false }
    return armSendKernelIPI(
      .reschedule, to: ArmGICAffinity(mpidr: memory.pointee.processors.hardwareIDs[index]),
      rangeSelectorsSupported: memory.pointee.processors.rangeSelectors != 0)
  }

  /// Make processor `index` run what its remote-call queue holds: the
  /// remote-call interrupt (§18.3).
  func archRequestRemoteCall(_ index: Int) -> Bool {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index >= 0, index < memory.pointee.processors.count
    else { return false }
    return armSendKernelIPI(
      .remoteCall, to: ArmGICAffinity(mpidr: memory.pointee.processors.hardwareIDs[index]),
      rangeSelectorsSupported: memory.pointee.processors.rangeSelectors != 0)
  }

  /// Program the EL2 physical timer's comparator in counter units; nil
  /// stops the timer, which also withdraws its level-triggered interrupt.
  func archSetTimer(_ counter: UInt64?) -> Bool {
    guard let counter else {
      armWriteEL2PhysicalTimerControl(
        ArmEL2PhysicalTimerControl(enable: false, interruptMasked: true))
      return true
    }
    armWriteEL2PhysicalTimerCompare(counter)
    armWriteEL2PhysicalTimerControl(
      ArmEL2PhysicalTimerControl(enable: true, interruptMasked: false))
    return true
  }

  @_semantics("tarwin.context.any")
  func archMaskInterrupts() -> UInt64 { armMaskArchitectedExceptions() }
  @_semantics("tarwin.context.any")
  func archRestoreInterrupts(_ token: UInt64) { armRestoreArchitectedExceptionMask(token) }
  /// Clears PSTATE.I and leaves the other exception masks as they are.
  func archUnmaskInterrupts() {
    armRestoreArchitectedExceptionMask(armArchitectedExceptionMask() & ~(UInt64(1) << 7))
  }
  func archWaitForInterrupt() { armWaitForInterrupt() }
  @_semantics("tarwin.context.any")
  func archRequestThreadWork() { armRequestThreadWork() }
  func archTakeThreadWork() -> Bool { armTakeThreadWork() }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff)
  }

  // MARK: Processors (Processors.swift)

  @_extern(c, "tarwin_aarch64_secondary_entry") private func secondaryEntry()
  @_extern(c, "tarwin_aarch64_pac_key_storage") private func pacKeyStorage()
  @_extern(c, "tarwin_aarch64_enable_translation_start_address")
  private func enableRoutineStart() -> UInt64
  @_extern(c, "tarwin_aarch64_enable_translation_end_address")
  private func enableRoutineEnd() -> UInt64

  private typealias Symbol = @convention(c) () -> Void
  private func address(_ symbol: Symbol) -> UInt64 {
    UInt64(UInt(bitPattern: unsafeBitCast(symbol, to: UnsafeRawPointer.self)))
  }
  private typealias SecondaryStart = @convention(c) (UInt64) -> Void
  private func address(_ entry: SecondaryStart) -> UInt64 {
    UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  }

  /// Words of a start page past the architecture package's handoff. The
  /// first twelve are what `tarwin_kernel_secondary_bootstrap`
  /// (TarwinKernelAsm/Platform.S) loads with translation off; the rest are
  /// read by `kernelSecondaryStart` through the direct map.
  private enum StartWord {
    static let first = ArmSecondaryEntryLayout.size / 8
    static let hypervisorControl = first
    static let coprocessorControl = first + 1
    static let hasTranslationControl2 = first + 2
    static let translationControl2 = first + 3
    static let transitionRoot = first + 4
    static let kernelRoot = first + 5
    static let translationControl = first + 6
    static let memoryAttributes = first + 7
    static let systemControl = first + 8
    static let continuation = first + 9
    static let stackTop = first + 10
    static let argument = first + 11
    static let index = first + 12
    static let affinity = first + 13
    static let controlBlock = first + 14
    static let exceptionStackTop = first + 15
    static let controllerFrames = first + 16
    static let controllerFrameBytes = first + 17
  }

  /// The control block this processor's exceptions use.
  @_semantics("tarwin.context.any")
  func archControlBlock() -> UInt64 { armPerCPUBase() }

  /// The processors the device tree names, the boot processor first. The
  /// table keeps the boot processor alone when the tree names none this
  /// kernel can start: more than the composition holds, one that is not
  /// started through PSCI, no PSCI over the secure-monitor conduit, or a
  /// list that omits the processor running this.
  func archEnumerateProcessors(
    info: BootInfo, layout: KernelStartupLayout, into table: inout KernelProcessorTable
  ) {
    let boot = armPSCIAffinityID(rawMPIDR: armProcessorAffinity())
    table.count = 1
    table.hardwareIDs[0] = boot
    guard let tree = deviceTree(info: info, layout: layout), treeSupportsEL2PSCI(tree) else {
      return
    }
    var scratch = InlineArray<64, FirmwareProcessor>(repeating: .empty)
    withUnsafeMutableBytes(of: &scratch) { bytes in
      let storage = bytes.bindMemory(to: FirmwareProcessor.self)
      guard let found = treeProcessors(tree, family: .arm64, into: storage), found > 1,
        found <= composedProcessorLimit
      else { return }
      var holdsBoot = false
      for index in 0..<found {
        guard storage[index].usesPSCI else { return }
        if storage[index].hardwareID == boot { holdsBoot = true }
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

  /// The pages of the architecture package's enable routine, as loaded.
  private func enableRoutinePages(
    _ record: UnsafeMutablePointer<BootRecord>
  ) -> (start: UInt64, bytes: UInt64) {
    let info = record.pointee.info
    let toPhysical = info.kernelPhysical &- info.kernelVirtual
    let start = (enableRoutineStart() &+ toPhysical) & ~UInt64(16383)
    let end = ((enableRoutineEnd() &+ toPhysical) + 16383) & ~UInt64(16383)
    return (start, end - start)
  }

  /// A processor being started turns translation on in the architecture
  /// package's enable routine, whose next instruction is fetched through
  /// the lower half: map that routine's pages there, at their physical
  /// addresses, for as long as processors are being started.
  func archBeginProcessorStart(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> Bool {
    guard ArmPSCIClient() != nil,
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory))
    else { return false }
    let pages = enableRoutinePages(record)
    let lowRoot = record.pointee.lowRoot
    let token = archMaskInterrupts()
    let mapped = withKernelTables(record, layout: layout) { tables in
      tables.map(
        root: lowRoot, virtual: pages.start, physical: pages.start, bytes: pages.bytes,
        protection: .code,
        tableFrame: {
          let table = memory.pointee.frames.allocate(cpu: 0, order: 0)
          return table.ok ? table.address : nil
        })
    }
    archRestoreInterrupts(token)
    return mapped == true
  }

  /// Every processor runs in the upper half: nothing below it stays mapped.
  func archEndProcessorStart(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> Bool {
    let pages = enableRoutinePages(record)
    let lowRoot = record.pointee.lowRoot
    let token = archMaskInterrupts()
    let cleared = withKernelTables(record, layout: layout) { tables in
      tables.clearRoot(lowRoot, covering: pages.start, bytes: pages.bytes)
    }
    let invalidated = archInvalidateAllTranslations()
    archRestoreInterrupts(token)
    return cleared == true && invalidated
  }

  /// Fill the processor's start page with this processor's translation
  /// regime and ask firmware to start it at the architecture package's
  /// secondary entry. True means firmware accepted, not that it is online.
  func archStartProcessor(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
    _ placement: ProcessorPlacement
  ) -> Bool {
    let info = record.pointee.info
    let toPhysical = info.kernelPhysical &- info.kernelVirtual
    let page = layout.architecture.pageBytes
    let keys = address(pacKeyStorage) &+ toPhysical
    // The entry's stack, used with translation off, is the page's tail.
    let stackTop = placement.startPagePhysical + page
    guard let (features, _) = processorFeatures(),
      let configuration = ArmEL2TranslationConfiguration(
        physicalAddressBits: features.physicalAddressBits, asidBits: features.asidBits,
        layout: .direct, machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0)),
      let kernelRoot = armKernelRootTTBR1Value(physicalRoot: record.pointee.root),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(placement.startPage)),
      ArmSecondaryEntryLayout.validate(
        handoffPhysical: placement.startPagePhysical, stackTopPhysical: stackTop,
        keysPhysical: keys, reserved1: 0),
      let client = ArmPSCIClient()
    else { return false }
    words[ArmSecondaryEntryLayout.stackTop / 8] = stackTop
    words[ArmSecondaryEntryLayout.context / 8] = placement.startPagePhysical
    words[ArmSecondaryEntryLayout.keys / 8] = keys
    words[ArmSecondaryEntryLayout.reserved1 / 8] = 0
    words[StartWord.hypervisorControl] = armReadHypervisorControl()
    words[StartWord.coprocessorControl] = armReadEL2CoprocessorControl()
    words[StartWord.hasTranslationControl2] = configuration.translationControl2 == nil ? 0 : 1
    words[StartWord.translationControl2] = configuration.translationControl2 ?? 0
    words[StartWord.transitionRoot] = record.pointee.lowRoot
    words[StartWord.kernelRoot] = kernelRoot
    words[StartWord.translationControl] = configuration.translationControl
    words[StartWord.memoryAttributes] = configuration.memoryAttributes
    words[StartWord.systemControl] = armReadEL2SystemControl()
    words[StartWord.continuation] = address(kernelSecondaryStart)
    words[StartWord.stackTop] = placement.threadStackTop
    words[StartWord.argument] = placement.startPage
    words[StartWord.index] = UInt64(placement.index)
    words[StartWord.affinity] = placement.hardwareID
    words[StartWord.controlBlock] = placement.controlBlock
    words[StartWord.exceptionStackTop] = placement.exceptionStackTop
    words[StartWord.controllerFrames] = memory.pointee.processors.controllerFrames
    words[StartWord.controllerFrameBytes] = memory.pointee.processors.controllerFrameBytes
    return client.startCPU(
      affinity: placement.hardwareID,
      bootAffinity: armPSCIAffinityID(rawMPIDR: armProcessorAffinity()),
      physicalEntry: address(secondaryEntry) &+ toPhysical,
      context: placement.startPagePhysical)
  }

  /// A started processor's first code in the upper half, on its idle
  /// stack, with interrupts masked: `start` is its start page. It is the
  /// processor firmware was asked for, running the regime the boot
  /// processor runs, or it stops here and never comes online.
  @_cdecl("tarwin_kernel_secondary_start")
  public func kernelSecondaryStart(_ start: UInt64) {
    guard let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(start)),
      armPSCIAffinityID(rawMPIDR: armProcessorAffinity()) == words[StartWord.affinity],
      let (features, _) = processorFeatures(),
      features.translationGranule16,
      let configuration = ArmEL2TranslationConfiguration(
        physicalAddressBits: features.physicalAddressBits, asidBits: features.asidBits,
        layout: .direct, machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0)),
      configuration.translationControl == words[StartWord.translationControl],
      armReadEL2TranslationControl() == words[StartWord.translationControl],
      armReadHypervisorControl() == words[StartWord.hypervisorControl],
      armReadEL2SystemControl() == words[StartWord.systemControl],
      ArmControlFlowSCTLR.kernelControlFlowEnabled(in: armReadEL2SystemControl()),
      archInstallTraps(
        block: words[StartWord.controlBlock],
        exceptionStackTop: words[StartWord.exceptionStackTop],
        threadStackTop: words[StartWord.stackTop], shadowStack: 0, shadowStackTop: 0),
      startProcessorTimer(
        framesAt: words[StartWord.controllerFrames],
        bytes: words[StartWord.controllerFrameBytes]),
      archPublishProcessorEvidence(Int(words[StartWord.index])),
      reportProcessorOnline(Int(words[StartWord.index]))
    else { archHalt() }
    // This code becomes the idle thread of the processor's own run queue.
    // A queue that cannot start leaves the processor stopped; the boot
    // processor's wait for its first thread then refuses the boot.
    runProcessorScheduler()
    archHalt()
  }

  /// Ask every other processor to stop (the panic path, Panic.swift).
  @_semantics("tarwin.context.any")
  func archRequestStop() { armBroadcastStopIPI() }

  /// Thread work the exception exit runs on the interrupted thread's stack.
  @_cdecl("tarwin_aarch64_thread_work")
  public func threadWork(_ frameBase: UInt64, _ kind: UInt64) {
    runThreadWork()
  }

  /// The interrupts this composition enables are, on every processor, the
  /// EL2 physical timer's and the reschedule, remote-call and stop requests; no user
  /// thread exists, so every other exception is a kernel
  /// fault. Classify it the way the architecture package defines and resume
  /// only an expected copy fault.
  ///
  /// Entered from the vector on the exception stack with interrupts masked
  /// (the architecture package's `kernel-profile.annotations` names it as
  /// an entry), so it and everything it calls keeps `@AnyContext`.
  @_cdecl("tarwin_aarch64_exception_dispatch")
  @_semantics("tarwin.context.any")
  public func exceptionDispatch(_ frameBase: UInt64, _ kind: UInt64) {
    guard let frame = UnsafeMutableRawPointer(bitPattern: UInt(frameBase)),
      frameBase & 15 == 0,
      let slot = ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: kind)), kind < 16
    else { archHalt() }
    var words = InlineArray<16, UInt64>(repeating: 0)
    let faults: ArmExpectedUserCopyFaults? = withUnsafeMutableBytes(of: &words) { bytes in
      let buffer = bytes.bindMemory(to: UInt64.self)
      guard armPopulateExpectedUserCopyFaults(into: buffer) else { return nil }
      return ArmExpectedUserCopyFaults(populatedWords: UnsafeBufferPointer(buffer))
    }
    guard let faults else { archHalt() }
    let link = (frame + ArmTrapLayout.elr).assumingMemoryBound(to: UInt64.self)
    let syndrome = (frame + ArmTrapLayout.esr).assumingMemoryBound(to: UInt64.self).pointee
    switch armExceptionDisposition(
      slot: slot, syndrome: ArmExceptionSyndrome(rawValue: syndrome),
      exceptionLink: link.pointee, copyFaults: faults)
    {
    case .copyFixup(let resume):
      link.pointee = resume
    case .interrupt:
      // A spurious acknowledgement names no interrupt and is not finished.
      guard let interrupt = ArmGICGroup1InterruptIO.acknowledge() else { return }
      if ArmKernelIPI(acknowledged: interrupt) == .stop {
        // Another processor is panicking (§30.1): this one records itself
        // and stays here. Without a panic behind it the request is void.
        tarwinPanicStop(2, UnsafeRawPointer(frame))
        ArmGICGroup1InterruptIO.finish(interrupt)
        return
      }
      if ArmKernelIPI(acknowledged: interrupt) == .reschedule {
        rescheduleInterrupt(number: UInt64(interrupt))
        ArmGICGroup1InterruptIO.finish(interrupt)
        return
      }
      if ArmKernelIPI(acknowledged: interrupt) == .remoteCall {
        remoteCallInterrupt(number: UInt64(interrupt))
        ArmGICGroup1InterruptIO.finish(interrupt)
        return
      }
      guard interrupt == timerInterruptID else {
        panicOnKernelFault(
          frame: frame, pc: link.pointee, address: UInt64(interrupt), syndrome: syndrome)
        return
      }
      timerInterrupt(number: UInt64(interrupt))
      ArmGICGroup1InterruptIO.finish(interrupt)
    case .systemCall, .machineCheck, .enableExtendedVector, .userFault, .kernelPanic:
      panicOnKernelFault(
        frame: frame, pc: link.pointee,
        address: (frame + ArmTrapLayout.faultAddress).assumingMemoryBound(to: UInt64.self).pointee,
        syndrome: syndrome)
    }
  }

  // MARK: Panic path (Panic.swift)

  @_extern(c, "tarwin_kernel_firmware_call")
  func firmwareCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  /// x0...x30, the stack pointer, ELR and SPSR as the trap frame holds them,
  /// then the syndrome and the fault address.
  let archPanicRegisterWords = 36
  let archPanicProgramCounterWord = ArmTrapLayout.elr / 8
  let archPanicFramePointerWord = 29
  let archPanicFrameLayout = FrameRecordLayout.atFramePointer

  func archPanicRegisters(from frame: UnsafeRawPointer, into words: UnsafeMutablePointer<UInt64>) {
    var index = 0
    while index < 34 {
      words[index] = frame.load(fromByteOffset: index * 8, as: UInt64.self)
      index += 1
    }
    words[34] = frame.load(fromByteOffset: ArmTrapLayout.esr, as: UInt64.self)
    words[35] = frame.load(fromByteOffset: ArmTrapLayout.faultAddress, as: UInt64.self)
  }

  func archCounterFrequency(info: BootInfo, layout: KernelStartupLayout) -> UInt64 {
    UInt64(armCounterFrequency())
  }

  @_semantics("tarwin.context.any")
  func archCounter() -> UInt64 { armPhysicalCounter() }

  /// PSCI SYSTEM_RESET over the secure-monitor conduit, the firmware
  /// interface of a kernel that runs at EL2.
  func archReset() {
    _ = firmwareCall(UInt64(ArmPSCIFunctionID.systemReset.rawValue), 0, 0, 0)
  }


  /// Publish this processor's own feature evidence. The processor writes
  /// only its own slots; the release store is what lets the boot processor
  /// read them after the matching acquire.
  func archPublishProcessorEvidence(_ index: Int) -> Bool {
    guard index >= 0, index < composedProcessorLimit,
      let (features, _) = processorFeatures(), armASIDWidthValid(features.asidBits),
      features.physicalAddressBits != 0,
      let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let machine = kernelScheduler(), index < machine.pointee.count
    else { return false }
    memory.pointee.processors.armOptionalFeatures[index] = UInt64(features.optionalFeatures.rawValue)
    memory.pointee.processors.armASIDBits[index] = UInt64(features.asidBits)
    memory.pointee.processors.armPhysicalAddressBits[index] = UInt64(features.physicalAddressBits)
    (machine.pointee.processors + index).pointee.featureEvidence.storeRelease(1)
    return true
  }

  /// The boot information block as tarboot wrote it, reached through the
  /// direct map. The copy in the boot record has its entropy scrubbed; the
  /// block itself remains the boot chain's entropy source for consumers that
  /// derive an independent stream.
  private func handoffBootInfo(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> BootInfo? {
    guard let virtual = layout.directMapAddress(physical: record.pointee.handoff),
      let block = UnsafeRawPointer(bitPattern: UInt(virtual))
    else { return nil }
    return decodeBootHandoffBlock(block, capacity: record.pointee.handoff)
  }

  /// Draw one nonzero, distinct seed for every processor's allocation-tag generator,
  /// from a stream separated from every other consumer of the boot entropy.
  private func drawHeapTagSeeds(
    _ record: UnsafeMutablePointer<BootRecord>, memory: UnsafeMutablePointer<KernelMemory>,
    layout: KernelStartupLayout, count: Int
  ) -> Bool {
    guard let info = handoffBootInfo(record, layout: layout),
      var stream = bootEntropyStream(info, context: "Tarwin 1.0 kernel heap tag seeds")
    else { return false }
    for index in 0..<count {
      var seed: UInt16 = 0
      var accepted = false
      var attempts = 0
      while !accepted && attempts < 8 {
        let word = bootEntropyWord(&stream)
        seed = UInt16(truncatingIfNeeded: word ^ (word >> 16) ^ (word >> 32) ^ (word >> 48))
        attempts += 1
        guard seed != 0 else { continue }
        accepted = true
        for prior in 0..<index {
          if memory.pointee.armHeapTagSeeds[prior] == UInt64(seed) { accepted = false }
        }
      }
      guard accepted else {
        stream.erase()
        return false
      }
      memory.pointee.armHeapTagSeeds[index] = UInt64(seed)
    }
    stream.erase()
    return true
  }

  /// Intersect the evidence every online processor published and, when MTE
  /// is machine-wide, activate it everywhere before the heap exists. False
  /// refuses the boot: a processor that did not publish evidence is not one
  /// whose optional features the kernel may assume.
  func archPrepareMemoryTagging() -> Bool {
    guard let record = bootRecord(), let layout = record.pointee.layout,
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let machine = kernelScheduler()
    else { return false }
    let count = machine.pointee.count
    var common: UInt16? = nil
    var asidBits: UInt64 = UInt64.max
    var physicalBits: UInt64 = UInt64.max
    for index in 0..<count {
      guard (machine.pointee.processors + index).pointee.featureEvidence.loadAcquire() != 0
      else { return false }
      let optional = UInt16(truncatingIfNeeded: memory.pointee.processors.armOptionalFeatures[index])
      common = common.map { $0 & optional } ?? optional
      asidBits = min(asidBits, memory.pointee.processors.armASIDBits[index])
      physicalBits = min(physicalBits, memory.pointee.processors.armPhysicalAddressBits[index])
    }
    guard let common, asidBits == 8 || asidBits == 16,
      physicalBits >= 32 && physicalBits <= 52
    else { return false }
    memory.pointee.armMachineOptionalFeatures = UInt64(common)
    memory.pointee.armMachineASIDBits = asidBits
    memory.pointee.armMachinePhysicalAddressBits = physicalBits
    let features = ArmOptionalProcessorFeatures(rawValue: common)
    guard features.contains(.mte2) else { return true }
    guard drawHeapTagSeeds(record, memory: memory, layout: layout, count: count) else { return false }
    runOnEveryProcessor(.enableMemoryTagging, argument: 0)
    for index in 0..<count {
      guard (machine.pointee.processors + index).pointee.memoryTaggingEnabled.loadAcquire() != 0
      else { return false }
    }
    memory.pointee.heapTagging = true
    kernelLog(.boot, .info, "memory tagging enabled on every processor")
    return true
  }

  /// Remote-call routine (interrupts masked, exception stack): program this
  /// processor's exact tagged-memory controls and seed its tag generator.
  /// Any refusal is a kernel integrity failure: machine-wide evidence said
  /// the feature exists, so a control that does not take leaves the machine
  /// outside the state the kernel is about to rely on.
  @_semantics("tarwin.context.any")
  func archServeMemoryTagging() {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let machine = kernelScheduler()
    else { schedulerFault(37) }
    let index = currentProcessorIndex()
    guard index < machine.pointee.count, index < composedProcessorLimit else { schedulerFault(38) }
    let rawFeatures = memory.pointee.armMachineOptionalFeatures
    let asidBits = memory.pointee.armMachineASIDBits
    let physicalBits = memory.pointee.armMachinePhysicalAddressBits
    let seed = memory.pointee.armHeapTagSeeds[index]
    guard rawFeatures <= UInt64(UInt16.max), seed != 0, seed <= 0xffff,
      asidBits == 8 || asidBits == 16, physicalBits >= 32 && physicalBits <= 52
    else { schedulerFault(39) }
    let machineWide = ArmOptionalProcessorFeatures(rawValue: UInt16(truncatingIfNeeded: rawFeatures))
    guard machineWide.contains(.mte2),
      let configuration = ArmEL2TranslationConfiguration(
        physicalAddressBits: UInt8(truncatingIfNeeded: physicalBits),
        asidBits: UInt8(truncatingIfNeeded: asidBits), layout: .direct,
        machineWideFeatures: machineWide),
      armMTEWriteHypervisorControl(machineWideFeatures: machineWide)
    else { schedulerFault(40) }
    armWriteEL2MemoryAttributes(configuration.memoryAttributes)
    armWriteEL2TranslationControl(configuration.translationControl)
    if let control2 = configuration.translationControl2 {
      armWriteEL2TranslationControl2(control2)
      guard armReadEL2TranslationControl2() == control2 else { schedulerFault(42) }
    }
    guard armReadEL2TranslationControl() == configuration.translationControl,
      armMTETranslationControlMatches(armReadEL2TranslationControl()),
      armInvalidateStage1(
        .vmalle1is, va: 0, asid: 0, asidBits: UInt8(truncatingIfNeeded: asidBits)),
      armStartKernelHeapTagging(
        machineWideFeatures: machineWide, seed: UInt16(truncatingIfNeeded: seed)),
      let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(archControlBlock()))
    else { schedulerFault(41) }
    // Invariant: the per-CPU control block was validated and word three is
    // its MTE publication gate. Bit zero states exactly what the two writes
    // above established: machine-wide evidence and synchronous kernel
    // checking. No user asynchronous mode exists yet, so bit one stays clear.
    unsafe words[ArmPerCPUExceptionLayout.memoryTagging / 8] = armMTEExceptionControl(
      kernelChecking: true, asynchronousUserChecking: false)
    (machine.pointee.processors + index).pointee.memoryTaggingEnabled.storeRelease(1)
  }

  // MARK: The heap's large range (HeapStage.swift)

  /// The page leaves of the range allocations above 64 KiB are placed in,
  /// changed in place by the memory package's aarch64 port (Tarwin §14.4).
  typealias ArchLargeRange = ArmKernelLargeRange

  /// Find the leaves of `[base, base + bytes)` under the kernel's root and
  /// keep the port's view of them at `storage`. Nil unless every page of the
  /// range has a page leaf in tables inside the direct map.
  func archEstablishLargeRange(
    _ storage: UnsafeMutablePointer<ArchLargeRange>, root: UInt64, layout: KernelStartupLayout,
    base: UInt64, bytes: UInt64
  ) -> LargeMappingPlatform? {
    guard let features = processorFeatures()?.features,
      let tables = KernelLargeRangeTables(
        format: Aarch64KernelLeafFormat(), store: KernelEntryStore(context: nil, store: heapLeafStore), root: root,
        directMapBase: UInt(layout.directMapBase), physicalBase: 0,
        physicalEnd: layout.directMapBytes, base: base, length: bytes),
      let range = ArmKernelLargeRange(tables: tables, asidBits: features.asidBits)
    else { return nil }
    storage.initialize(to: range)
    return armLargeMappingPlatform(storage)
  }

  /// Whether every change the heap asked for was taken by the tables and
  /// the processor.
  func archLargeRangeIntact(_ range: UnsafeMutablePointer<ArchLargeRange>) -> Bool {
    range.pointee.refusedInvalidations == 0 && range.pointee.tables.refusedChanges == 0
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
#endif
