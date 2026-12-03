#if arch(riscv64)
  import TarwinArchRv64
  import KCore
  import TarwinBoot
  import TarwinImage
  import TarwinPanic

  /// Sv48 entries from the architecture package's encoders.
  struct ArchTables: KernelTableEncoding {
    var format: KernelTableFormat {
      // Sv48: four levels of nine bits over 4 KiB pages; 2 MiB and 1 GiB leaves.
      KernelTableFormat(pageShift: 12, indexBits: 9, levels: 4, largestLeafLevel: 2).unsafelyUnwrapped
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
        return rvKernelPage(
          physical, write: protection.writable, execute: protection.executable)
      case 1:
        return rvKernelLargePage(
          physical, write: protection.writable, execute: protection.executable, level: .page2MiB)
      case 2:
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
    _ storage: BootStorage, entry: UInt64, stackTop: UInt64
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
    let quarter = (storage.shadowStackTop - storage.shadowStack) / 4
    let upper = storage.shadowStackTop - quarter
    let live = rv64ShadowStackPointer()
    let onUpperLane = live > upper && live <= storage.shadowStackTop
    let shadowSP = (onUpperLane ? upper : storage.shadowStackTop) - 8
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
  @inline(never)
  func archHalt() -> Never {
    _ = rv64MaskInterrupts()
    while true { rv64WaitForInterrupt() }
  }

  /// Device registers: read and write, never executable.
  func archDeviceLeaf(_ physical: UInt64) -> UInt64 {
    rvKernelPage(physical, write: true, execute: false)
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

  /// The supervisor timer comparator (Sstc, part of the rv64 baseline of
  /// §5.1): disarmed, then its interrupt enabled.
  func archStartTimer(info: BootInfo, layout: KernelStartupLayout) -> Bool {
    rv64WriteSupervisorTimeCompare(.max)
    rv64EnableInterruptSources(Rv64InterruptEnable.timer)
    return true
  }

  /// Program the comparator in units of `time`; nil disarms it. A
  /// comparator above the counter also withdraws a pending timer interrupt.
  func archSetTimer(_ counter: UInt64?) -> Bool {
    rv64WriteSupervisorTimeCompare(counter ?? .max)
    return true
  }

  func archMaskInterrupts() -> UInt64 { rv64MaskInterrupts() }
  func archRestoreInterrupts(_ token: UInt64) { rv64RestoreInterrupts(token) }
  func archUnmaskInterrupts() { rv64UnmaskInterrupts() }
  func archWaitForInterrupt() { rv64WaitForInterrupt() }
  func archRequestThreadWork() { rv64RequestThreadWork() }
  func archTakeThreadWork() -> Bool { rv64TakeThreadWork() }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ hart: UInt64, _ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff)
  }

  /// Thread work the trap exit runs on the interrupted thread's stack.
  @_cdecl("tarwin_rv64_thread_work")
  public func threadWork(_ frameBase: UInt64) {
    runThreadWork()
  }

  /// The one interrupt source this composition enables is the supervisor
  /// timer; no user thread exists, so every other trap is a kernel fault.
  /// Classify it the way the architecture package defines and resume only
  /// an expected copy fault.
  @_cdecl("tarwin_rv64_exception_dispatch")
  public func exceptionDispatch(_ frameBase: UInt64) {
    guard var frame = Rv64TrapFrame(base: frameBase) else { archHalt() }
    var words = InlineArray<32, UInt64>(repeating: 0)
    let faults: RvExpectedUserCopyFaults? = withUnsafeMutableBytes(of: &words) { bytes in
      let buffer = bytes.bindMemory(to: UInt64.self)
      guard rvPopulateExpectedUserCopyFaults(into: buffer) else { return nil }
      return RvExpectedUserCopyFaults(populatedWords: UnsafeBufferPointer(buffer))
    }
    guard let faults else { archHalt() }
    switch rvExceptionDisposition(
      cause: frame.cause, trapValue: frame.trapValue,
      exceptionPC: frame.loadWord(Rv64TrapLayout.sepc), fromUser: frame.isUser, copyFaults: faults)
    {
    case .copyFixup(let resume):
      frame.storeWord(Rv64TrapLayout.sepc, resume)
    case .interrupt where frame.cause == RvTrapCause.supervisorTimerInterrupt:
      timerInterrupt(number: frame.cause.code)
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

  func archCounter() -> UInt64 { rv64TimeCounter() }

  /// The SBI system-reset extension: a warm reboot.
  func archReset() {
    _ = firmwareCall(0x5352_5354, 0, 2, 0)
  }
#endif
