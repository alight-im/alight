#if arch(arm64)
  import TarwinArchAarch64
  import TarwinBoot
  import TarwinImage
  import TarwinPanic

  /// Stage-one descriptors of the EL2&0 host regime under the 16 KiB granule
  /// and the direct permission layout. Every descriptor is the architecture
  /// package's (AA-058): this type only maps the image builder's levels,
  /// counted from the leaf, and its protection classes onto them.
  struct ArchTables: KernelTableEncoding {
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
      switch level {
      case 0: return armKernelPage(physical, access: access)
      case 1: return armKernelBlock32MiB(physical, access: access)
      default: return 0
      }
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
    // column is not supported. This composition starts no other processor,
    // so the one running here is the whole set; a composition that starts
    // more folds each of them into the set before it is put to work.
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

  /// The interrupt controller as far as this processor's timer needs it:
  /// the distributor enabled with affinity routing, this processor's
  /// redistributor awake, its CPU interface initialized with Tarwin's
  /// priorities, and the EL2 physical timer's interrupt enabled, disarmed.
  func archStartTimer(info: BootInfo, layout: KernelStartupLayout) -> Bool {
    guard
      let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record)),
      let found = interruptControllerRegisters(info: info, layout: layout),
      found.redistributorBytes >= 2 * 65536,
      let distributorAt = mapDeviceRegisters(record, physical: found.distributor, bytes: 65536),
      let framesAt = mapDeviceRegisters(
        record, physical: found.redistributors, bytes: found.redistributorBytes),
      let distributor = ArmGICDistributorMMIO(base: distributorAt)
    else { return false }

    // This processor's redistributor: the frame whose affinity is its own.
    let affinity = armProcessorAffinity()
    let own = UInt32(truncatingIfNeeded: affinity & 0xff_ffff | (affinity >> 32 & 0xff) << 24)
    var offset: UInt64 = 0
    var frameAt: UInt64 = 0
    while offset + 2 * 65536 <= found.redistributorBytes {
      guard let frame = ArmGICRedistributorMMIO(rdBase: framesAt + offset) else { return false }
      let typer = ArmGICRedistributorTyper(rawValue: frame.read64(.typer))
      if UInt32(truncatingIfNeeded: typer.rawValue >> 32) == own {
        frameAt = framesAt + offset
        break
      }
      if typer.isLastRedistributor { break }
      offset += typer.supportsVirtualLPIs ? 4 * 65536 : 2 * 65536
    }
    guard frameAt != 0, let redistributor = ArmGICRedistributorMMIO(rdBase: frameAt) else {
      return false
    }

    distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
    var polls = 0
    while !distributor.waitForRegisterWriteComplete() {
      polls += 1
      guard polls < controllerPolls else { return false }
    }
    redistributor.wakeWrite()
    polls = 0
    while !redistributor.wakeReadComplete() {
      polls += 1
      guard polls < controllerPolls else { return false }
    }

    // The system-register interface, before any other ICC register is read.
    ArmGICCPUInterface.writeSystemRegisterEnable(
      ArmGICCPUInterface.readSystemRegisterEnable() | 1 | 1 << 3)
    guard ArmGICCPUInterface.readSystemRegisterEnable() & 1 != 0,
      let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
      let policy = armGICTarwinPseudoNMIPolicy(space: space),
      ArmGICCPUInterface.initializeForTarwin(policy: policy),
      archSetTimer(nil),
      redistributor.assignPrivateToGroup1(timerInterruptID),
      redistributor.writePrivatePriority(timerInterruptID, policy.ordinaryPriority),
      redistributor.setPrivateEnabled(timerInterruptID, enabled: true)
    else { return false }
    return true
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

  func archMaskInterrupts() -> UInt64 { armMaskArchitectedExceptions() }
  func archRestoreInterrupts(_ token: UInt64) { armRestoreArchitectedExceptionMask(token) }
  /// Clears PSTATE.I and leaves the other exception masks as they are.
  func archUnmaskInterrupts() {
    armRestoreArchitectedExceptionMask(armArchitectedExceptionMask() & ~(UInt64(1) << 7))
  }
  func archWaitForInterrupt() { armWaitForInterrupt() }
  func archRequestThreadWork() { armRequestThreadWork() }
  func archTakeThreadWork() -> Bool { armTakeThreadWork() }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff)
  }

  /// A secondary processor's entry. This composition starts none (PSCI
  /// CPU_ON is never issued by it), so a processor arriving here was not
  /// started by this kernel and stays offline.
  @_cdecl("tarwin_kernel_secondary_bootstrap")
  public func kernelSecondaryBootstrap(_ context: UInt64, _ affinity: UInt64, _ handoff: UInt64) {
    archHalt()
  }

  /// Thread work the exception exit runs on the interrupted thread's stack.
  @_cdecl("tarwin_aarch64_thread_work")
  public func threadWork(_ frameBase: UInt64, _ kind: UInt64) {
    runThreadWork()
  }

  /// The one interrupt this composition enables is the EL2 physical
  /// timer's; no user thread exists, so every other exception is a kernel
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

  func archCounter() -> UInt64 { armPhysicalCounter() }

  /// PSCI SYSTEM_RESET over the secure-monitor conduit, the firmware
  /// interface of a kernel that runs at EL2.
  func archReset() {
    _ = firmwareCall(UInt64(ArmPSCIFunctionID.systemReset.rawValue), 0, 0, 0)
  }
#endif
