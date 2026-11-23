#if arch(riscv64)
  import TarwinArchRv64
  import TarwinImage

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

  // The architecture package has no wait primitive, so a stopped processor
  // spins with interrupts masked. Each turn calls into the architecture
  // package: an empty loop would let the optimizer discard the record
  // stores that precede it as unobservable.
  @inline(never)
  func archHalt() -> Never {
    while true { _ = rv64VectorLengthBytes() }
  }

  @inline(never)
  func archIdle() -> Never {
    while true { _ = rv64VectorLengthBytes() }
  }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ hart: UInt64, _ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff)
  }

  /// Thread work the trap exit runs on the interrupted thread's stack.
  /// Nothing in this composition requests any; a request found pending is
  /// taken so the exit does not come back for it.
  @_cdecl("tarwin_rv64_thread_work")
  public func threadWork(_ frameBase: UInt64) {
    _ = unsafe rv64TakeThreadWork()
  }

  /// Every trap this composition can take is a kernel fault: no interrupt
  /// source is enabled and no user thread exists. Classify it the way the
  /// architecture package defines and resume only an expected copy fault.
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
    case .interrupt, .systemCall, .machineCheck, .userFault, .kernelPanic:
      archHalt()
    }
  }
#endif
