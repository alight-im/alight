#if arch(arm64)
  import TarwinArchAarch64
  import TarwinBoot
  import TarwinImage
  import TarwinPanic

  /// Stage-one descriptors of the EL2&0 host regime under the 16 KiB granule
  /// and the direct permission layout. The architecture package encodes user
  /// leaves and the 64 GiB direct-map block; it has no encoder for a kernel
  /// page, a 32 MiB kernel block or a table descriptor, so those are here.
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

    private static let outputMask: UInt64 = (1 << 48) - 1

    func table(_ physical: UInt64) -> UInt64 {
      guard physical & 16383 == 0, physical & ~Self.outputMask == 0 else { return 0 }
      return physical | 3
    }

    func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
      let type: UInt64
      let alignment: UInt64
      switch level {
      case 0:
        type = 3
        alignment = 1 << 14
      case 1:
        type = 1
        alignment = armBlock32MiBSize
      default: return 0
      }
      guard physical & (alignment - 1) == 0, physical & ~Self.outputMask == 0,
        !(protection.writable && protection.executable)
      else { return 0 }
      var entry = physical | type
      // AttrIndx 0 is normal write-back memory in `armCacheMair`.
      entry |= armCacheAttrIndex(.writeBack) << 2
      // AP[2:1]: privileged only; read-only unless the class is writable.
      if !protection.writable { entry |= 1 << 7 }
      entry |= 3 << 8  // inner shareable
      entry |= 1 << 10  // access flag: no hardware or software access tracking
      // Not global (nG): the transition window is dropped per address space.
      entry |= 1 << 54  // UXN: never executable from EL0
      if protection.executable {
        // GP: a guarded page. With SCTLR_EL2.BT set by the entry shim, an
        // indirect branch into kernel code must land on a BTI instruction
        // (Tarwin §13.14); the build compiles every module with them.
        entry |= 1 << 50
      } else {
        entry |= 1 << 53  // PXN
      }
      return entry
    }

    func child(_ entry: UInt64, level: Int) -> UInt64? {
      // Bits [1:0] = 3 above the last level names the next table.
      guard level > 0, entry & 3 == 3 else { return nil }
      return entry & Self.outputMask & ~16383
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
        shadowStackPointer: storage.shadowStackTop),
      initializeArmMachineContext(
        storage: restore, stackTop: stackTop, entry: entry, argument: 0,
        shadowStackPointer: storage.shadowStackTop)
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

  @inline(never)
  func archHalt() -> Never {
    while true { armWaitForInterrupt() }
  }

  @inline(never)
  func archIdle() -> Never {
    while true { armWaitForInterrupt() }
  }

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
  /// Nothing in this composition requests any; a request found pending is
  /// taken so the exit does not come back for it.
  @_cdecl("tarwin_aarch64_thread_work")
  public func threadWork(_ frameBase: UInt64, _ kind: UInt64) {
    _ = armTakeThreadWork()
  }

  /// Every exception this composition can take is a kernel fault: no
  /// interrupt source is enabled and no user thread exists. Classify it the
  /// way the architecture package defines and resume only an expected copy
  /// fault.
  @_cdecl("tarwin_aarch64_exception_dispatch")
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
    case .interrupt, .systemCall, .machineCheck, .enableExtendedVector, .userFault, .kernelPanic:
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
