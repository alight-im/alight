#if arch(x86_64)
  import TarwinArchX64
  import TarwinBoot
  import TarwinImage
  import TarwinPanic

  /// Four-level entries from the architecture package's encoders.
  struct ArchTables: KernelTableEncoding {
    /// Physical address width of this processor (CPUID 8000_0008h).
    let physicalBits: UInt8

    init() {
      var words = InlineArray<4, UInt32>(repeating: 0)
      let read = withUnsafeMutableBytes(of: &words) {
        x64ReadCPUID(leaf: 0x8000_0008, subleaf: 0, into: $0.bindMemory(to: UInt32.self))
      }
      let bits = UInt8(truncatingIfNeeded: words[0])
      // Zero refuses every entry: an unreadable width maps nothing.
      physicalBits = read && bits >= 32 && bits <= 52 ? bits : 0
    }

    var format: KernelTableFormat {
      // Four levels of nine bits over 4 KiB pages; 2 MiB and 1 GiB leaves.
      KernelTableFormat(pageShift: 12, indexBits: 9, levels: 4, largestLeafLevel: 2).unsafelyUnwrapped
    }

    func table(_ physical: UInt64) -> UInt64 {
      guard physicalBits != 0, physical & 4095 == 0, physical < UInt64(1) << UInt64(physicalBits)
      else { return 0 }
      // Present and writable; the leaves carry the permissions.
      return physical | 3
    }

    // Not global: the transition window is dropped by reloading the root,
    // which leaves global translations in place.
    func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64 {
      switch level {
      case 0:
        return x64KernelPageCached(
          physical, paBits: physicalBits, write: protection.writable,
          execute: protection.executable, cachePolicy: .writeBack)
      case 1:
        return x64KernelLargePageCached(
          physical, paBits: physicalBits, write: protection.writable,
          execute: protection.executable, cachePolicy: .writeBack, level: .page2MiB)
      case 2:
        return x64KernelLargePageCached(
          physical, paBits: physicalBits, write: protection.writable,
          execute: protection.executable, cachePolicy: .writeBack, level: .page1GiB)
      default: return 0
      }
    }

    func child(_ entry: UInt64, level: Int) -> UInt64? {
      // Present without the page-size bit names the next table.
      guard entry & 1 != 0, entry & 0x80 == 0 else { return nil }
      return entry & 0x000f_ffff_ffff_f000
    }
  }

  /// One root translates both halves.
  let archTransitionWindowHasOwnRoot = false

  private func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> InlineArray<4, UInt32>? {
    var words = InlineArray<4, UInt32>(repeating: 0)
    let read = withUnsafeMutableBytes(of: &words) {
      x64ReadCPUID(leaf: leaf, subleaf: subleaf, into: $0.bindMemory(to: UInt32.self))
    }
    return read ? words : nil
  }

  /// The processor state the kernel's own code depends on, set before any
  /// other kernel code runs (Tarwin §6.7): no-execute, supervisor execution
  /// and access prevention, user-mode instruction prevention, and the
  /// extended state every machine context saves and restores. A processor
  /// without one of them is refused.
  private func enableProcessorFeatures() -> Bool {
    guard let basic = cpuid(1, 0), let structured = cpuid(7, 0) else { return false }
    let xsave = basic[2] & (1 << 26) != 0
    let avx = basic[2] & (1 << 28) != 0
    let smep = structured[1] & (1 << 7) != 0
    let smap = structured[1] & (1 << 20) != 0
    let umip = structured[2] & (1 << 2) != 0
    let control0 = x64ReadControl0()
    guard xsave, avx, smep, smap, umip,
      control0 & X64CR0.tarwinRequired == X64CR0.tarwinRequired,
      control0 & X64CR0.tarwinForbidden == 0
    else { return false }

    x64WriteMSR(X64MSRNumber.efer, x64MSR(X64MSRNumber.efer) | X64EFER.nxe)
    guard x64MSR(X64MSRNumber.efer) & X64EFER.nxe != 0 else { return false }
    let control4 = X64CR4.osfxsr | X64CR4.osxmmexcpt | X64CR4.osxsave | X64CR4.smep
      | X64CR4.smap | X64CR4.umip
    x64WriteControl4(x64ReadControl4() | control4)
    guard x64ReadControl4() & control4 == control4 else { return false }
    return x64WriteXCR0(X64MachineContextLayout.eagerXSaveMask)
  }

  func archEnableTranslation(root: UInt64, lowRoot: UInt64) -> Bool {
    // The tables mark data no-execute; the bit is reserved until EFER.NXE.
    guard root == lowRoot, root & 4095 == 0, enableProcessorFeatures() else { return false }
    x64WriteControl3(root)
    return x64ReadControl3() & ~0xfff == root
  }

  func archInvalidateAllTranslations() -> Bool {
    // No kernel translation is global yet: reloading the root drops all.
    x64WriteControl3(x64ReadControl3())
    return true
  }

  func archPrepareThread(
    _ storage: BootStorage, entry: UInt64, stackTop: UInt64
  ) -> (save: UInt64, restore: UInt64)? {
    let alignment = UInt64(X64MachineContextLayout.alignment)
    let each = (UInt64(X64MachineContextLayout.size) + alignment - 1) & ~(alignment - 1)
    let save = (storage.contexts + alignment - 1) & ~(alignment - 1)
    let restore = save + each
    // Shadow stacks are not enabled in the boot window: no restore token.
    guard restore + each <= storage.contextsEnd,
      initializeX64MachineContext(
        storage: save, stackTop: stackTop, entry: entry, argument: 0,
        shadowToken: 0),
      initializeX64MachineContext(
        storage: restore, stackTop: stackTop, entry: entry, argument: 0,
        shadowToken: 0)
    else { return nil }
    return (save, restore)
  }

  func archSwitch(save: UInt64, restore: UInt64) {
    switchX64MachineContext(save: save, restore: restore)
  }

  /// The boot processor's descriptor tables, in the pages kernel.ld reserves:
  /// the control block, the GDT, its TSS and the two pseudo-descriptors in
  /// the first page, the 256-entry IDT in the second.
  func archInstallTraps(
    block: UInt64, exceptionStackTop: UInt64, threadStackTop: UInt64, shadowStack: UInt64,
    shadowStackTop: UInt64
  ) -> Bool {
    let gdt = block + 256
    let gdtPointer = block + 512
    let idtPointer = block + 544
    let tss = block + 1024
    let idt = block + 4096
    let top = exceptionStackTop
    // A processor whose user-to-kernel speculation cannot be mitigated is
    // unsupported (Tarwin §5.1): it does not come up.
    guard let evidence = x64ReadSpeculationEvidence(),
      case .mitigated(let speculation) = x64SpeculationAdmission(evidence)
    else { return false }
    x64ApplySpeculationPlan(speculation)
    guard let blockWords = UnsafeMutablePointer<UInt64>(bitPattern: UInt(block)),
      let gdtBytes = UnsafeMutableRawPointer(bitPattern: UInt(gdt)),
      let gdtPointerBytes = UnsafeMutableRawPointer(bitPattern: UInt(gdtPointer)),
      let idtPointerBytes = UnsafeMutableRawPointer(bitPattern: UInt(idtPointer)),
      let tssBytes = UnsafeMutableRawPointer(bitPattern: UInt(tss)),
      let idtWords = UnsafeMutablePointer<UInt64>(bitPattern: UInt(idt)),
      initializeX64PerCPUControlBlock(
        UnsafeMutableBufferPointer(start: blockWords, count: X64PerCPULayout.minimumSize / 8),
        exceptionStackTop: top, syscallStackTop: threadStackTop,
        speculation: speculation.entry),
      // Every gate uses the per-CPU exception stack; the interrupt-stack
      // table names the same stack until dedicated ones exist.
      x64WriteTSS(
        into: UnsafeMutableRawBufferPointer(start: tssBytes, count: 104), rsp0: top,
        ist: (top, top, top, top, top, top, top)),
      x64WriteGDT(
        into: UnsafeMutableRawBufferPointer(start: gdtBytes, count: X64GDTLayout.byteCount),
        tssBase: tss)
    else { return false }
    gdtPointerBytes.storeBytes(
      of: UInt16(X64GDTLayout.byteCount - 1).littleEndian, toByteOffset: 0, as: UInt16.self)
    gdtPointerBytes.storeBytes(of: gdt.littleEndian, toByteOffset: 2, as: UInt64.self)

    let stubs = trapVectorAddress()
    for vector in 0..<256 {
      guard let gate = X64InterruptDescriptor(offset: stubs + UInt64(vector) * 16) else {
        return false
      }
      idtWords[vector * 2] = gate.low
      idtWords[vector * 2 + 1] = gate.high
    }
    guard
      x64WriteIDTPointer(
        into: UnsafeMutableRawBufferPointer(start: idtPointerBytes, count: 16), base: idt,
        entries: 256),
      x64InstallSegmentation(
        gdtPointer: UnsafeRawBufferPointer(start: gdtPointerBytes, count: 16),
        tssSelector: X64GDTLayout.tssSelector),
      // The segment reload clears the GS base; the control block goes in after.
      x64InstallPerCPUBase(block, bytes: X64PerCPULayout.minimumSize)
    else { return false }
    return x64InstallIDT(pointer: UnsafeRawBufferPointer(start: idtPointerBytes, count: 16))
  }

  // The architecture package has no wait primitive, so a stopped processor
  // spins with interrupts masked. Each turn calls into the architecture
  // package: an empty loop would let the optimizer discard the record
  // stores that precede it as unobservable.
  @inline(never)
  func archHalt() -> Never {
    while true { _ = x64ReadControl0() }
  }

  @inline(never)
  func archIdle() -> Never {
    while true { _ = x64ReadControl0() }
  }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff)
  }

  /// Thread work the exception exit runs on the interrupted thread's stack.
  /// Nothing in this composition requests any; a request found pending is
  /// taken so the exit does not come back for it.
  @_cdecl("tarwin_x64_thread_work")
  public func threadWork(_ frameBase: UInt64, _ vector: UInt64) {
    _ = unsafe x64TakeThreadWork()
  }

  /// Every trap this composition can take is a kernel fault: no interrupt
  /// source is enabled and no user thread exists. Classify it the way the
  /// architecture package defines and resume only an expected copy fault.
  @_cdecl("tarwin_x64_exception_dispatch")
  public func exceptionDispatch(_ frameBase: UInt64, _ vector: UInt64) {
    guard let frame = UnsafeMutableRawPointer(bitPattern: UInt(frameBase)) else { archHalt() }
    var words = InlineArray<32, UInt64>(repeating: 0)
    let faults: X64ExpectedUserCopyFaults? = withUnsafeMutableBytes(of: &words) { bytes in
      let buffer = bytes.bindMemory(to: UInt64.self)
      guard x64PopulateExpectedUserCopyFaults(into: buffer) else { return nil }
      return X64ExpectedUserCopyFaults(populatedWords: UnsafeBufferPointer(buffer))
    }
    guard let faults else { archHalt() }
    switch x64ExceptionDisposition(
      vector: vector, errorCode: frame.load(fromByteOffset: X64TrapLayout.error, as: UInt64.self),
      instructionPointer: frame.load(fromByteOffset: X64TrapLayout.rip, as: UInt64.self),
      fromUser: frame.load(fromByteOffset: X64TrapLayout.fromUser, as: UInt64.self) != 0,
      copyFaults: faults)
    {
    case .copyFixup(let resume):
      frame.storeBytes(of: resume, toByteOffset: X64TrapLayout.rip, as: UInt64.self)
    case .interrupt, .systemCall, .machineCheck, .enableExtendedVector, .userFault, .kernelPanic:
      // The vector and the error code are the syndrome.
      panicOnKernelFault(
        frame: frame, pc: frame.load(fromByteOffset: X64TrapLayout.rip, as: UInt64.self),
        address: frame.load(fromByteOffset: X64TrapLayout.cr2, as: UInt64.self),
        syndrome: vector << 32
          | frame.load(fromByteOffset: X64TrapLayout.error, as: UInt64.self) & 0xffff_ffff)
    }
  }

  // MARK: Panic path (Panic.swift)

  @_extern(c, "tarwin_kernel_counter")
  func timeStampCounter() -> UInt64
  @_extern(c, "tarwin_kernel_port_write8")
  func portWrite8(_ port: UInt32, _ value: UInt32)

  /// The trap frame from rax through cr2.
  let archPanicRegisterWords = X64TrapLayout.cr2 / 8 + 1
  let archPanicProgramCounterWord = X64TrapLayout.rip / 8
  let archPanicFramePointerWord = X64TrapLayout.rbp / 8
  let archPanicFrameLayout = FrameRecordLayout.atFramePointer

  func archPanicRegisters(from frame: UnsafeRawPointer, into words: UnsafeMutablePointer<UInt64>) {
    var index = 0
    while index < archPanicRegisterWords {
      words[index] = frame.load(fromByteOffset: index * 8, as: UInt64.self)
      index += 1
    }
  }

  /// The time-stamp counter's frequency as CPUID states it: leaf 15h's
  /// crystal ratio, else leaf 16h's base frequency. Zero when the processor
  /// states neither; calibration against a platform timer is not composed.
  func archCounterFrequency(info: BootInfo, layout: KernelStartupLayout) -> UInt64 {
    var words = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &words) { bytes -> UInt64 in
      let registers = bytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: registers) else { return 0 }
      let highest = registers[0]
      if highest >= 0x15, unsafe x64ReadCPUID(leaf: 0x15, subleaf: 0, into: registers),
        registers[0] != 0, registers[1] != 0, registers[2] != 0
      {
        return UInt64(registers[2]) * UInt64(registers[1]) / UInt64(registers[0])
      }
      if highest >= 0x16, unsafe x64ReadCPUID(leaf: 0x16, subleaf: 0, into: registers),
        registers[0] & 0xffff != 0
      {
        return UInt64(registers[0] & 0xffff) * 1_000_000
      }
      return 0
    }
  }

  func archCounter() -> UInt64 { timeStampCounter() }

  /// The reset control register (a full reset with the processor), then
  /// the keyboard controller's reset line for machines without one.
  func archReset() {
    portWrite8(0xcf9, 0x02)
    portWrite8(0xcf9, 0x06)
    portWrite8(0x64, 0xfe)
  }
#endif
