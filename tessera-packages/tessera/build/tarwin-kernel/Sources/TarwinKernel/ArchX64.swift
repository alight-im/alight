#if arch(x86_64)
  import TarwinMM
  import TarwinMMPorts
  import TarwinArchX64
  import TarwinBoot
  import TarwinImage
  import TarwinPanic
  import TarwinKernelFirmware
  import KCore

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

  @_semantics("tarwin.context.any")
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
    // Leaf 7 is architectural evidence only when the processor's highest
    // basic leaf reaches it; an out-of-range CPUID leaf must never be read
    // as feature evidence.
    guard let highest = cpuid(0, 0), highest[0] >= 7,
      let basic = cpuid(1, 0), let structured = cpuid(7, 0)
    else { return false }
    let xsave = basic[2] & (1 << 26) != 0
    let avx = basic[2] & (1 << 28) != 0
    let smep = structured[1] & (1 << 7) != 0
    let smap = structured[1] & (1 << 20) != 0
    let umip = structured[2] & (1 << 2) != 0
    let cetShadow = structured[2] & (1 << 7) != 0
    let cetTracking = structured[3] & (1 << 20) != 0
    let control0 = x64ReadControl0()
    // CPUID and the VMX capability MSRs are read on the processor being
    // enabled, never paired across processors. The whole x64.v3 baseline,
    // CET, SMEP/SMAP/UMIP, x2APIC, the invariant counter and one exact
    // VMX/EPT or SVM/NPT interface are Tarwin admission, not optional boot
    // conveniences (Tarwin §5.1).
    guard let target = targetFeatures(), xsave, avx, smep, smap, umip, cetShadow, cetTracking,
      target.mandatoryComplete(hypervisor: hypervisorEvidence(target)),
      control0 & X64CR0.tarwinRequired == X64CR0.tarwinRequired,
      control0 & X64CR0.tarwinForbidden == 0
    else { return false }

    x64WriteMSR(X64MSRNumber.efer, x64MSR(X64MSRNumber.efer) | X64EFER.nxe)
    guard x64MSR(X64MSRNumber.efer) & X64EFER.nxe != 0 else { return false }
    let control4 = X64CR4.osfxsr | X64CR4.osxmmexcpt | X64CR4.osxsave | X64CR4.smep
      | X64CR4.smap | X64CR4.umip | X64CR4.cet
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
    _ storage: BootStorage, entry: UInt64, stackTop: UInt64, shadowEnd: UInt64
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

  // A stopped processor: interrupts masked, halted.
  @_semantics("tarwin.context.any")
  @inline(never)
  func archHalt() -> Never {
    _ = x64MaskInterrupts()
    while true { x64WaitForInterrupt() }
  }

  /// Device registers: present, writable, never executable, uncached
  /// (PCD and PWT select the uncacheable entry of the reset PAT).
  func archDeviceLeaf(_ physical: UInt64) -> UInt64 {
    guard physical & 4095 == 0, physical >> 52 == 0 else { return 0 }
    return physical | 1 | 1 << 1 | 1 << 3 | 1 << 4 | 1 << 63
  }

  /// A supervisor shadow-stack page: CET's Write=0/Dirty=1 leaf, never
  /// executable. Ordinary reads remain valid for capture and diagnostics;
  /// ordinary stores fault (Tarwin §25.2).
  func archShadowLeaf(_ physical: UInt64) -> UInt64 {
    let tables = ArchTables()
    guard tables.physicalBits != 0 else { return 0 }
    return x64SupervisorShadowStackPage(physical, paBits: tables.physicalBits)
  }

  // MARK: Scheduler stage (Scheduler.swift)

  func archContextBytes() -> UInt64? { UInt64(X64MachineContextLayout.size) }
  let archContextAlignment = UInt64(X64MachineContextLayout.alignment)

  /// A first, inactive thread context carries the restore token two words
  /// below the end of its shadow storage. The architecture package's
  /// context initializer places the thread-entry trampoline at the first
  /// word below the ordinary stack top; the same continuation is written
  /// after the restore token. Both shadow writes use WRSS: ordinary stores
  /// fault through the CET leaf (Tarwin §8.3, §25.2).
  func archInitializeContext(
    _ context: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowBase: UInt64,
    shadowEnd: UInt64
  ) -> Bool {
    guard shadowEnd & 7 == 0, shadowEnd >= shadowBase + 16 else { return false }
    let token = shadowEnd - 16
    // Invariant: the caller supplies pinned, private machine-context storage
    // and the ordinary and shadow stack ranges of one thread not yet running;
    // the context initializer writes only the storage and ordinary-stack word.
    guard
      unsafe initializeX64MachineContext(
        storage: context, stackTop: stackTop, entry: entry, argument: argument,
        shadowToken: token),
      let continuationWord = UnsafePointer<UInt64>(bitPattern: UInt(stackTop - 8))
    else { return false }
    // Invariant: the successful architecture context initialization above
    // has just written its thread-entry continuation at this word of the
    // thread's pinned, private ordinary stack.
    let continuation = continuationWord.pointee
    guard let initial = x64InitialSupervisorShadowStack(
      tokenAddress: token, threadEntry: continuation),
      x64WriteShadowStackWord(address: token, value: initial.restoreToken),
      x64WriteShadowStackWord(address: token + 8, value: initial.returnAddress)
    else { return false }
    return true
  }

  /// The task state segment follows the control block in the boot
  /// processor's block (archInstallTraps).
  func archPublishThreadStackTop(_ stackTop: UInt64) -> Bool {
    guard let tss = UnsafeMutableRawPointer(bitPattern: UInt(x64PerCPUBase() + 1024)) else {
      return false
    }
    return unsafe x64PublishThreadStack(top: stackTop, supervisorShadowToken: 0, tss: tss)
  }

  /// The local timer's vector and the spurious vector: the first vector
  /// above the exceptions, and the last.
  private let timerVector: UInt8 = 32
  private let spuriousVector: UInt8 = 255

  /// What the processor states about itself, in the architecture package's
  /// snapshot order: CPUID leaves 0, 80000000h, 1, 7, 80000001h, 80000007h,
  /// Dh and 8000000Ah. The virtualization capability words stay zero:
  /// nothing here launches a guest.
  /// The fixed eight-leaf CPUID snapshot of the calling processor, in the
  /// order `X64TargetFeatures` decodes. Secondary processors are compared
  /// against the boot processor's snapshot: a machine whose processors
  /// differ in a feature the kernel uses is unsupported (IM-039).
  private func targetFeatureWords() -> InlineArray<36, UInt64>? {
    var words = InlineArray<36, UInt64>(repeating: 0)
    let leaves: InlineArray<8, UInt32> = [
      0, 0x8000_0000, 1, 7, 0x8000_0001, 0x8000_0007, 0xd, 0x8000_000a,
    ]
    guard let basic = cpuid(0, 0), let extended = cpuid(0x8000_0000, 0) else { return nil }
    for index in 0..<8 {
      let leaf = leaves[index]
      // A leaf above the highest the processor states reads as absent.
      guard leaf <= (leaf < 0x8000_0000 ? basic[0] : extended[0]), let row = cpuid(leaf, 0)
      else { continue }
      for register in 0..<4 { words[index * 4 + register] = UInt64(row[register]) }
    }
    return words
  }

  private func targetFeatures() -> X64TargetFeatures? {
    guard var words = targetFeatureWords() else { return nil }
    return withUnsafeBytes(of: &words) { bytes in
      X64TargetFeatures(bytes.bindMemory(to: UInt64.self))
    }
  }

  /// Hypervisor admission evidence of the calling processor. VMX capability
  /// MSRs are architectural when CPUID enumerates VMX; without that bit they
  /// are never read. SVM's NPT and AVIC facts are CPUID leaf 8000000Ah:EDX,
  /// zero when the leaf is absent. A processor with neither complete interface
  /// does not satisfy §5.1 even though the kernel itself never launches a VM.
  private func hypervisorEvidence(_ target: X64TargetFeatures) -> X64HypervisorEvidence {
    var pinBased: UInt64 = 0
    var primary: UInt64 = 0
    var secondary: UInt64 = 0
    var eptVPID: UInt64 = 0
    if target.vmx {
      pinBased = x64MSR(X64MSRNumber.vmxPinBasedControls)
      primary = x64MSR(X64MSRNumber.vmxPrimaryControls)
      secondary = x64MSR(X64MSRNumber.vmxSecondaryControls)
      eptVPID = x64MSR(X64MSRNumber.vmxEPTVPIDCapability)
    }
    var svmEDX: UInt64 = 0
    if target.svm, let svm = cpuid(0x8000_000a, 0) { svmEDX = UInt64(svm[3]) }
    return X64HypervisorEvidence(
      vmxCPUID: target.vmx, pinBasedControls: pinBased, primaryControls: primary,
      secondaryControls: secondary, eptVpidCapability: eptVPID,
      svmCPUID: target.svm, svmFeaturesEDX: svmEDX)
  }

  /// The local APIC in x2APIC mode with every local input masked except the
  /// timer, which is in TSC-deadline mode and disarmed. There is no fallback
  /// to another timer: a processor without an invariant counter, x2APIC or
  /// the deadline timer is refused.
  func archStartTimer(info: BootInfo, layout: KernelStartupLayout) -> Bool {
    guard let features = targetFeatures(), features.hasX2APICAndTSC, features.invariantCounter,
      features.deadlineTimer, x64EnableX2APIC(),
      let masked = x64LVTEntry(vector: spuriousVector),
      let timer = x64LVTimerEntry(vector: timerVector, mode: .tscDeadline, masked: false)
    else { return false }
    // The version register's bits 16 to 23 hold the last local-vector entry.
    let last = x64MSR(X64X2APICMSR.version) >> 16 & 0xff
    x64WriteMSR(X64X2APICMSR.lvtLINT0, masked)
    x64WriteMSR(X64X2APICMSR.lvtLINT1, masked)
    x64WriteMSR(X64X2APICMSR.lvtError, masked)
    if last >= 4 { x64WriteMSR(X64X2APICMSR.lvtPerformance, masked) }
    if last >= 5 { x64WriteMSR(X64X2APICMSR.lvtThermal, masked) }
    x64WriteMSR(X64X2APICMSR.lvtTimer, timer)
    x64WriteMSR(X64X2APICMSR.taskPriority, 0)
    guard x64InstallSpuriousVector(spuriousVector) else { return false }
    // The architecture package's own check of the state just programmed.
    var registers = X64LocalDeadlineRegisters()
    return applyX64Deadline(nil, features: features, vector: timerVector, registers: &registers)
  }

  /// Program the deadline in time-stamp counter units; nil, like the zero
  /// the register reads once a deadline has fired, disarms the timer.
  /// archStartTimer proved the processor and the local APIC state.
  func archSetTimer(_ counter: UInt64?) -> Bool {
    x64WriteMSR(X64X2APICMSR.tscDeadline, counter.map { max($0, 1) } ?? 0)
    return true
  }

  @_semantics("tarwin.context.any")
  func archMaskInterrupts() -> UInt64 { x64MaskInterrupts() }
  @_semantics("tarwin.context.any")
  func archRestoreInterrupts(_ token: UInt64) { x64RestoreInterrupts(token) }
  func archUnmaskInterrupts() { x64UnmaskInterrupts() }
  func archWaitForInterrupt() { x64WaitForInterrupt() }

  /// The processor's pause in a spin loop.
  @_semantics("tarwin.context.any")
  func archSpinHint() { x64SpinPause() }

  /// The target processor's x2APIC identifier. `KernelProcessorTable` keeps
  /// architecture hardware identifiers in words; on x64 they are the local
  /// or x2APIC identifiers the MADT states.
  private func processorAPICID(_ index: Int) -> UInt32? {
    guard let record = bootRecord(),
      let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      index >= 0, index < memory.pointee.processors.count
    else { return nil }
    let hardwareID = memory.pointee.processors.hardwareIDs[index]
    guard hardwareID <= UInt64(UInt32.max) else { return nil }
    return UInt32(hardwareID)
  }

  /// No other processor is started on this architecture yet (Processors.swift);
  /// these are the fixed x2APIC requests one takes when it is.
  func archRequestReschedule(_ index: Int) -> Bool {
    guard let target = processorAPICID(index) else { return false }
    return x64SendKernelIPI(.reschedule, to: target)
  }

  func archRequestRemoteCall(_ index: Int) -> Bool {
    guard let target = processorAPICID(index) else { return false }
    return x64SendKernelIPI(.remoteCall, to: target)
  }

  /// Run the kernel-half shootdown request of a remote call on this CPU.
  /// The request names no user PCID, so the local instruction sequence needs
  /// no per-processor PCID record.
  @_semantics("tarwin.context.any")
  func archServeTranslationShootdown(_ argument: UInt64) -> Bool {
    guard let request = unsafe UnsafePointer<X64Shootdown>(bitPattern: UInt(argument)),
      request.pointee.addressSpace == nil
    else { return false }
    var invpcid = false
    if let structured = cpuid(7, 0) { invpcid = structured[1] & (1 << 10) != 0 }
    _ = x64InvalidateLocally(unsafe request.pointee, invpcid: invpcid)
    return true
  }

  func archRequestThreadWork() { unsafe x64RequestThreadWork() }
  func archTakeThreadWork() -> Bool { unsafe x64TakeThreadWork() }

  @_cdecl("tarwin_kernel_bootstrap")
  public func kernelBootstrap(_ handoff: UInt64) {
    rebaseGlobalOffsetsToPlacement()
    bootstrapAtPhysicalPlacement(handoff: handoff)
  }

  /// Thread work the exception exit runs on the interrupted thread's stack.
  @_cdecl("tarwin_x64_thread_work")
  public func threadWork(_ frameBase: UInt64, _ vector: UInt64) {
    runThreadWork()
  }

  /// The one interrupt this composition enables is the local timer's; no
  /// user thread exists, so every other trap is a kernel fault. Classify it
  /// the way the architecture package defines and resume only an expected
  /// copy fault.
  @_cdecl("tarwin_x64_exception_dispatch")
  @_semantics("tarwin.context.any")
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
    case .interrupt where vector == UInt64(timerVector):
      watchdogTimerDuty(frame: UnsafeRawPointer(frame))
      timerInterrupt(number: vector)
      x64EndOfInterrupt()
    case .interrupt where vector == UInt64(X64KernelIPI.remoteCall.vector.unsafelyUnwrapped):
      remoteCallInterrupt(number: vector)
      x64EndOfInterrupt()
    case .interrupt where vector == UInt64(X64KernelIPI.reschedule.vector.unsafelyUnwrapped):
      rescheduleInterrupt(number: vector)
      x64EndOfInterrupt()
    case .interrupt where vector == UInt64(spuriousVector):
      // A spurious interrupt sets no in-service bit and takes no end of
      // interrupt.
      break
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
  @_extern(c, "tarwin_kernel_store8")
  func store8(_ address: UInt64, _ value: UInt32)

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

  @_semantics("tarwin.context.any")
  func archCounter() -> UInt64 { timeStampCounter() }

  /// The reset control register (a full reset with the processor), then
  /// the keyboard controller's reset line for machines without one. A
  /// validated ACPI reset register is written before this fallback
  /// (Panic.swift), through the device mapping the memory stage gave it.
  func archReset() {
    portWrite8(0xcf9, 0x02)
    portWrite8(0xcf9, 0x06)
    portWrite8(0x64, 0xfe)
  }

  // MARK: The heap's large range (HeapStage.swift)

  /// The page leaves of the range allocations above 64 KiB are placed in,
  /// changed in place by the memory package's x64 port (Tarwin §14.4).
  typealias ArchLargeRange = X64KernelLargeRange

  /// INVLPGB/TLBSYNC where this machine has them (§18.3); nil where it
  /// does not, so the caller uses remote calls.
  private func broadcastShootdown(_ shootdown: X64Shootdown) -> Bool? {
    guard let extended = cpuid(0x8000_0000, 0), extended[0] >= 0x8000_0008,
      let leaf = cpuid(0x8000_0008, 0),
      x64InvlpgbSupported(cpuid80000008EBX: leaf[1])
    else { return nil }
    return x64BroadcastShootdown(
      shootdown, maximumPages: x64InvlpgbMaximumPages(cpuid80000008EDX: leaf[3]))
  }

  /// Removes cached translations of kernel addresses on every processor
  /// the composition runs. Broadcast invalidation reaches them directly;
  /// without it each processor runs the pinned request as a remote call.
  /// Each CPU detects its own INVPCID support when it serves the request.
  private let largeRangeCarrier: KernelRangeCarrier.Run = { _, start, end in
    guard let shootdown = x64KernelRangeShootdown(start: start, end: end, la57: false)
    else { return false }
    if broadcastShootdown(shootdown) == true { return true }
    var pinned = shootdown
    withUnsafePointer(to: &pinned) { request in
      runOnEveryProcessor(
        .invalidateTranslations, argument: UInt64(UInt(bitPattern: request)))
    }
    return true
  }

  /// Find the leaves of `[base, base + bytes)` under the kernel's root and
  /// keep the port's view of them at `storage`. Nil unless every page of the
  /// range has a page leaf in tables inside the direct map.
  func archEstablishLargeRange(
    _ storage: UnsafeMutablePointer<ArchLargeRange>, root: UInt64, layout: KernelStartupLayout,
    base: UInt64, bytes: UInt64
  ) -> LargeMappingPlatform? {
    guard let structured = cpuid(7, 0),
      let tables = KernelLargeRangeTables(
        format: X64KernelLeafFormat(la57: false), store: KernelEntryStore(context: nil, store: heapLeafStore), root: root,
        directMapBase: UInt(layout.directMapBase), physicalBase: 0,
        physicalEnd: layout.directMapBytes, base: base, length: bytes)
    else { return nil }
    let invpcid = structured[1] & (1 << 10) != 0
    storage.initialize(
      to: X64KernelLargeRange(
        tables: tables,
        carrier: KernelRangeCarrier(
          context: UnsafeRawPointer(bitPattern: invpcid ? 1 : 0), run: largeRangeCarrier),
        invpcid: invpcid))
    return x64LargeMappingPlatform(storage)
  }

  /// Whether every change the heap asked for was taken by the tables and
  /// the processors.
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

  /// Publish this processor's admission evidence. x64 has no memory tagging,
  /// but the evidence point is still the machine-wide processor gate: the
  /// exact x64.v3/CET/x2APIC/counter/hypervisor closure is validated on the
  /// processor itself, and a processor below it never publishes or comes
  /// online. SMP feature uniformity is the exact 36-word CPUID comparison of
  /// `kernelSecondaryStart`, so no optional intersection is needed here.
  func archPublishProcessorEvidence(_ index: Int) -> Bool {
    guard index >= 0, index < composedProcessorLimit,
      let target = targetFeatures(), target.mandatoryComplete(hypervisor: hypervisorEvidence(target)),
      let machine = kernelScheduler(), index < machine.pointee.count
    else { return false }
    (machine.pointee.processors + index).pointee.featureEvidence.storeRelease(1)
    return true
  }

  /// x64 has no memory tagging. The machine-wide point still proves every
  /// online processor published its own admission evidence before the heap
  /// exists; nothing may run on a processor whose evidence is absent.
  func archPrepareMemoryTagging() -> Bool {
    guard let machine = kernelScheduler() else { return false }
    for index in 0..<machine.pointee.count {
      guard (machine.pointee.processors + index).pointee.featureEvidence.loadAcquire() != 0
      else { return false }
    }
    return true
  }

  // MARK: The processors stage (Processors.swift, Tarwin §6.7)

  /// The control block this processor's traps use.
  @_semantics("tarwin.context.any")
  func archControlBlock() -> UInt64 { x64PerCPUBase() }

  /// The boot processor's own x2APIC identifier: leaf 0xB's or 1F's EDX
  /// where the processor enumerates the leaf, leaf 1's initial APIC
  /// identifier otherwise. Nil when neither is available — a machine the
  /// kernel cannot enumerate processors of degrades to its boot processor
  /// (IM-039).
  @_semantics("tarwin.context.any")
  private func bootProcessorAPICID() -> UInt64? {
    guard let basic = cpuid(0, 0) else { return nil }
    if basic[0] >= 0x1f, let leaf = cpuid(0x1f, 0), leaf[1] != 0 { return UInt64(leaf[3]) }
    if basic[0] >= 0xb, let leaf = cpuid(0xb, 0), leaf[1] != 0 { return UInt64(leaf[3]) }
    guard basic[0] >= 1, let leaf = cpuid(1, 0) else { return nil }
    return UInt64((leaf[1] >> 24) & 0xff)
  }

  /// Physical memory read through the direct map, indexed by physical
  /// address. ACPI tables are read this way exactly as the device tree is
  /// on the other architectures (IM-050).
  private struct PhysicalBytes: ByteSource {
    let base: UInt64
    let count: UInt64
    @_semantics("tarwin.context.any")
    func byteCount() -> UInt64 { count }
    @_semantics("tarwin.context.any")
    func byteAt(_ offset: UInt64) -> UInt8 {
      // Invariant: the caller reads only through the direct map, which the
      // memory stage sized to cover every extent of the firmware memory
      // map, so an offset within `count` is backed by physical memory.
      guard offset < count, let byte = UnsafePointer<UInt8>(bitPattern: UInt(base &+ offset))
      else { return 0 }
      return byte.pointee
    }
  }

  /// Whether the ACPI multiprocessor wakeup mailbox at `physical` is memory
  /// firmware owns: one ACPI NVS extent of the handed-off memory map covers
  /// its whole page. A mailbox anywhere else is never written (IM-056).
  private func wakeupMailboxIsNVSMemory(
    info: BootInfo, layout: KernelStartupLayout, physical: UInt64
  ) -> Bool {
    guard let direct = layout.directMapAddress(physical: 0) else { return false }
    let memory = PhysicalBytes(base: direct, count: layout.directMapBytes)
    return physicalMemoryMapCovers(
      memory, mapAddress: info.mapAddress, mapCount: info.mapCount,
      kind: PhysicalMemoryMapKind.acpiNVS.rawValue, physical: physical,
      width: UInt64(X64ACPIWakeupMailbox.bytes))
  }

  /// Whether the mailbox is at Noop before the kernel's first use. ACPI
  /// permits a next command only then; a nonzero boot-time command is not
  /// evidence of a usable mechanism, so the composition uses the other
  /// doorbell rather than overwriting firmware state (IM-056).
  private func wakeupMailboxIsIdle(layout: KernelStartupLayout, physical: UInt64) -> Bool {
    guard let virtual = layout.directMapAddress(physical: physical),
      let command = x64MMIORead16(
        address: virtual + UInt64(X64ACPIWakeupMailbox.commandOffset), la57: false)
    else { return false }
    return command == 0
  }

  /// The processors the MADT describes, the boot processor first. The
  /// table keeps the boot processor alone when firmware names none this
  /// kernel can start: more than the composition holds, a list that omits
  /// the boot processor, or no low memory for the trampoline and secondary
  /// root both start mechanisms share (IM-051, IM-056).
  func archEnumerateProcessors(
    info: BootInfo, layout: KernelStartupLayout, into table: inout KernelProcessorTable
  ) {
    guard let boot = bootProcessorAPICID() else { return }
    table.count = 1
    table.hardwareIDs[0] = boot
    guard info.rsdp != 0,
      let direct = layout.directMapAddress(physical: 0)
    else {
      table.count = 1
      return
    }
    let memory = PhysicalBytes(base: direct, count: layout.directMapBytes)
    guard let madt = acpiMADT(rsdp: info.rsdp, in: memory),
      let madtVirtual = layout.directMapAddress(physical: madt.physical),
      madt.length <= layout.directMapBytes - madt.physical
    else { return }
    var wakeupMailbox: UInt64 = 0
    if let mailbox = acpiWakeupMailbox(madt: madt, in: memory),
      wakeupMailboxIsNVSMemory(info: info, layout: layout, physical: mailbox.physical),
      wakeupMailboxIsIdle(layout: layout, physical: mailbox.physical)
    {
      wakeupMailbox = mailbox.physical
    }
    // The copied trampoline and secondary root are the same transition
    // mechanism whichever doorbell starts the processor; without their
    // architecturally constrained frames there is no start to offer the
    // mailbox (IM-051).
    guard table.x64TrampolinePhysical != 0, table.x64SecondaryRootPhysical != 0
    else { return }
    let window = PhysicalBytes(base: madtVirtual, count: madt.length)
    var scratch = InlineArray<64, FirmwareProcessor>(repeating: .empty)
    withUnsafeMutableBytes(of: &scratch) { bytes in
      let storage = bytes.bindMemory(to: FirmwareProcessor.self)
      guard let found = madtProcessors(window, family: .x64, into: storage), found > 1,
        found <= composedProcessorLimit
      else { return }
      var holdsBoot = false
      for index in 0..<found where storage[index].hardwareID == boot { holdsBoot = true }
      guard holdsBoot else { return }
      var next = 1
      for index in 0..<found where storage[index].hardwareID != boot {
        table.hardwareIDs[next] = storage[index].hardwareID
        next += 1
      }
      table.count = found
      table.x64WakeupMailboxPhysical = wakeupMailbox
      guard let bootWords = targetFeatureWords() else {
        table.count = 1
        return
      }
      for word in 0..<36 { table.x64BootFeatures[word] = bootWords[word] }
    }
  }

  /// The secondary root: one frame below 4 GiB holding a copy of the
  /// kernel root's upper half and an identity mapping of the trampoline
  /// page in its lower half. A started processor runs the trampoline's
  /// transition under it and switches to the kernel's real root with its
  /// first upper-half instruction, so the copy is rebuilt before every
  /// start and never outlives the boot it serves (IM-052).
  /// Returns false when the frames or tables cannot be established.
  private func buildSecondaryRoot(
    _ record: UnsafeMutablePointer<BootRecord>, memory: UnsafeMutablePointer<KernelMemory>,
    layout: KernelStartupLayout
  ) -> Bool {
    let page = layout.architecture.pageBytes
    let rootFrame = memory.pointee.processors.x64SecondaryRootPhysical
    let trampoline = memory.pointee.processors.x64TrampolinePhysical
    guard rootFrame != 0, trampoline != 0, rootFrame & (page - 1) == 0,
      rootFrame < UInt64(1) << 32, trampoline < UInt64(1) << 20, trampoline & (page - 1) == 0,
      let rootVirtual = layout.directMapAddress(physical: rootFrame),
      let rootWords = UnsafeMutablePointer<UInt64>(bitPattern: UInt(rootVirtual)),
      let realVirtual = layout.directMapAddress(physical: record.pointee.root),
      let realWords = UnsafePointer<UInt64>(bitPattern: UInt(realVirtual))
    else { return false }
    rootWords.initialize(repeating: 0, count: 512)
    // The kernel half is the boot root's own upper entries: the direct
    // map, the startup ranges and the image are exactly as the boot
    // processor translates them.
    for index in 256..<512 { rootWords[index] = realWords[index] }
    // The lower half holds only the trampoline's identity mapping. The
    // chain is PML4 slot, PDPT slot, PD slot, PT leaf, each intermediate
    // frame one zeroed page of the ordinary allocator; the leaf is
    // present, writable and executable, as the real-mode transition
    // demands (IM-052).
    let tables = ArchTables()
    let shifts: InlineArray<4, UInt64> = [39, 30, 21, 12]
    var tablePhysical = rootFrame
    var level = 0
    while level < 3 {
      guard let tableVirtual = layout.directMapAddress(physical: tablePhysical),
        let tableWords = UnsafeMutablePointer<UInt64>(bitPattern: UInt(tableVirtual))
      else { return false }
      let slot = Int((trampoline >> shifts[level]) & 0x1ff)
      guard tableWords[slot] & 1 == 0,
        let frame = allocateTableFrame(memory)
      else { return false }
      // Zero the frame before it is linked: no stale translation ever
      // names memory it does not own.
      guard let frameVirtual = layout.directMapAddress(physical: frame),
        let frameWords = UnsafeMutablePointer<UInt64>(bitPattern: UInt(frameVirtual))
      else { return false }
      frameWords.initialize(repeating: 0, count: 512)
      tableWords[slot] = tables.table(frame)
      tablePhysical = frame
      level += 1
    }
    guard let ptVirtual = layout.directMapAddress(physical: tablePhysical),
      let ptWords = UnsafeMutablePointer<UInt64>(bitPattern: UInt(ptVirtual))
    else { return false }
    let slot = Int((trampoline >> shifts[3]) & 0x1ff)
    guard ptWords[slot] & 1 == 0 else { return false }
    ptWords[slot] = trampoline | 1 | (1 << 1)
    return true
  }

  /// One zeroed frame for the transition tables, through the ordinary
  /// buddy. Called with interrupts masked, as every use of the memory
  /// authorities is.
  private func allocateTableFrame(_ memory: UnsafeMutablePointer<KernelMemory>) -> UInt64? {
    let frame = memory.pointee.frames.allocate(cpu: 0, order: 0)
    guard frame.ok else { return nil }
    return frame.address
  }

  /// The kernel's own CR0, CR4 and EFER as the boot processor runs them:
  /// what the trampoline programs before paging, so the started processor
  /// never executes a byte in a regime the kernel did not choose (IM-052).
  private func processorStartControls() -> (cr0: UInt64, cr4: UInt64, efer: UInt64)? {
    let cr0 = x64ReadControl0()
    let cr4 = x64ReadControl4()
    // The long-mode-enable bit is set; the active bit is hardware's alone:
    // the trampoline writes EFER before it enables paging, and LMA may not
    // be written.
    let efer = x64MSR(X64MSRNumber.efer) & ~X64EFER.lma
    guard cr0 & X64CR0.tarwinRequired == X64CR0.tarwinRequired,
      cr0 & X64CR0.tarwinForbidden == 0,
      cr4 & X64CR4.osfxsr != 0, efer & X64EFER.lme != 0, efer & X64EFER.lma == 0
    else { return nil }
    return (cr0, cr4, efer)
  }

  /// Nothing is mapped at its physical address for an x64 start beyond
  /// what the trampoline's own copy and the secondary root carry: the
  /// whole transition runs inside the copied page, so there is no window
  /// to open or close (IM-052). The reservation frames are checked here
  /// instead: a machine without them degrades in enumeration, so reaching
  /// this point without them is a boot refusal.
  func archBeginProcessorStart(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> Bool {
    guard let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      memory.pointee.processors.x64TrampolinePhysical != 0,
      memory.pointee.processors.x64SecondaryRootPhysical != 0,
      x64APTrampolineTemplate().bytes == 4096
    else { return false }
    return true
  }

  func archEndProcessorStart(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout
  ) -> Bool {
    // The trampoline page and the secondary root stay allocated out of
    // every allocator for the boot's lifetime; nothing was mapped at a
    // physical address, so nothing is removed.
    true
  }

  /// Nanoseconds the INIT-SIPI-SIPI protocol waits: 10 ms after INIT and
  /// 200 microseconds after each SIPI, the MP-specification handshake.
  private func busyWait(nanoseconds ns: UInt64) {
    let started = schedulerMonotonicNow()
    while schedulerMonotonicNow() &- started < ns { relaxProcessor() }
  }

  /// Ask firmware to wake one processor through the ACPI mailbox at
  /// `mailboxPhysical`. True means firmware acknowledged the request by
  /// zeroing its command; false before the request is written means it was
  /// never sent, while false after it means the machine is in an unknown
  /// state and the caller must refuse the boot rather than try the other
  /// mechanism (IM-056).
  private func requestACPIWakeup(
    layout: KernelStartupLayout, mailboxPhysical: UInt64, apicID: UInt32,
    trampolinePhysical: UInt64, acpiEntryOffset: UInt64
  ) -> Bool {
    // ACPI's constraint is that the wakeup vector's code be contained in
    // one physical page below 1 MiB (or in the mailbox's OS area), not that
    // the entry itself be page aligned. The trampoline's ACPI entry is
    // inside its copied page by construction; the architecture package's
    // optional serializer is stricter than ACPI here, so the composition
    // writes the layout's architectural fields directly.
    guard trampolinePhysical != 0, trampolinePhysical & 4095 == 0,
      trampolinePhysical < 1 << 20, acpiEntryOffset < 4096,
      let mailboxVirtual = layout.directMapAddress(physical: mailboxPhysical)
    else { return false }
    let entryPhysical = trampolinePhysical + acpiEntryOffset
    let commandAddress = mailboxVirtual + UInt64(X64ACPIWakeupMailbox.commandOffset)
    // Only a mailbox already at Noop may be written. Each scalar store is
    // the architecture's volatile MMIO instruction, so firmware sees the
    // fields exactly in this order and the command indisputably last.
    guard let initial = x64MMIORead16(address: commandAddress, la57: false),
      initial == 0,
      x64MMIOWrite16(address: mailboxVirtual + 2, value: 0, la57: false),
      x64MMIOWrite32(
        address: mailboxVirtual + UInt64(X64ACPIWakeupMailbox.apicIDOffset),
        value: apicID, la57: false),
      x64MMIOWrite64(
        address: mailboxVirtual + UInt64(X64ACPIWakeupMailbox.wakeupVectorOffset),
        value: entryPhysical, la57: false),
      x64MMIOWrite16(
        address: commandAddress, value: X64ACPIWakeupMailbox.commandWake, la57: false)
    else { return false }
    x64MMIOOrder()
    let started = schedulerMonotonicNow()
    while true {
      guard let command = x64MMIORead16(address: commandAddress, la57: false)
      else { return false }
      if command == 0 { return true }
      guard schedulerMonotonicNow() &- started < processorStartNanoseconds else { return false }
      relaxProcessor()
    }
  }

  /// Copy the trampoline template into the processor's start page, publish
  /// the boot fields and start the processor through the machine's ACPI
  /// mailbox when it has one, INIT-SIPI-SIPI otherwise. True means the
  /// request was accepted, not that the processor is online; the caller's
  /// wait for the online report is the protocol's proof (IM-052, IM-056).
  func archStartProcessor(
    _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
    _ placement: ProcessorPlacement
  ) -> Bool {
    guard let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let controls = processorStartControls(), placement.hardwareID <= UInt64(UInt32.max)
    else { return false }
    let page = layout.architecture.pageBytes
    let trampolinePhysical = memory.pointee.processors.x64TrampolinePhysical
    let templateDescription = x64APTrampolineTemplate()
    guard trampolinePhysical != 0,
      let trampolineVirtual = layout.directMapAddress(physical: trampolinePhysical),
      let target = UnsafeMutableRawPointer(bitPattern: UInt(trampolineVirtual)),
      let template = UnsafeRawPointer(bitPattern: UInt(templateDescription.imageVirtualAddress))
    else { return false }
    let token = archMaskInterrupts()
    // The secondary root is rebuilt for every start: it copies the
    // kernel half as it stands now.
    guard buildSecondaryRoot(record, memory: memory, layout: layout) else {
      archRestoreInterrupts(token)
      return false
    }
    target.copyMemory(from: template, byteCount: Int(page))
    let shadowToken = placement.threadStackTop + page - 16
    let published = X64APTrampoline.encode(
      into: UnsafeMutableRawBufferPointer(start: target, count: X64APTrampoline.bytes),
      cr0: controls.cr0, cr3: memory.pointee.processors.x64SecondaryRootPhysical,
      cr4: controls.cr4, efer: controls.efer,
      supervisorCET: X64SupervisorCET.tarwinKernel, shadowToken: shadowToken,
      stackTop: placement.threadStackTop, perCPUBase: placement.controlBlock,
      entry: secondaryEntryAddress(kernelSecondaryStart), cpuID: placement.hardwareID, la57: false,
      secondaryEntry: x64SecondaryHighHalfEntry())
    guard published else {
      archRestoreInterrupts(token)
      return false
    }
    // The publication is a release: the target reads the page only after
    // firmware or the SIPI reaches it.
    memory.pointee.processors.x64ThreadStackTops[placement.index] = placement.threadStackTop
    memory.pointee.processors.x64ExceptionStackTops[placement.index] = placement.exceptionStackTop
    memory.pointee.processors.x64ShadowTokens[placement.index] = shadowToken
    // The mask was the memory authorities': the page tables and the buddy
    // are published, and either handshake waits, which no processor holds
    // its interrupts masked for.
    archRestoreInterrupts(token)
    let mailbox = memory.pointee.processors.x64WakeupMailboxPhysical
    if mailbox != 0 {
      return requestACPIWakeup(
        layout: layout, mailboxPhysical: mailbox,
        apicID: UInt32(truncatingIfNeeded: placement.hardwareID),
        trampolinePhysical: trampolinePhysical, acpiEntryOffset: templateDescription.acpiEntryOffset)
    }
    guard
      let startup = X64StartupIPIs(
        trampolinePhysical: trampolinePhysical, destination: UInt32(truncatingIfNeeded: placement.hardwareID))
    else { return false }
    x64SendInterruptCommand(startup.initAssertCommand)
    busyWait(nanoseconds: 10_000_000)
    x64SendInterruptCommand(startup.startupCommand)
    busyWait(nanoseconds: 200_000)
    x64SendInterruptCommand(startup.startupCommand)
    busyWait(nanoseconds: 200_000)
    return true
  }

  private typealias SecondaryEntry = @convention(c) (UInt64) -> Void
  private func secondaryEntryAddress(_ entry: SecondaryEntry) -> UInt64 {
    UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  }

  /// A started processor's first composition code, entered from the
  /// architecture's high-half entry with its published x2APIC identifier
  /// in `cpu`, on its idle stack, interrupts masked and its control block
  /// in the GS base. It switches to the kernel's own root before anything
  /// else: the secondary root it arrived on is a transition artifact
  /// (IM-052).
  @_cdecl("tarwin_kernel_secondary_start")
  public func kernelSecondaryStart(_ cpu: UInt64) {
    guard let record = bootRecord() else { archHalt() }
    x64WriteControl3(record.pointee.root)
    guard let memory = UnsafeMutablePointer<KernelMemory>(bitPattern: UInt(record.pointee.memory)),
      let layout = record.pointee.layout
    else { archHalt() }
    var index = 0
    var probe = 1
    while probe < memory.pointee.processors.count {
      if memory.pointee.processors.hardwareIDs[probe] == cpu { index = probe }
      probe += 1
    }
    guard index != 0,
      archControlBlock() == layout.base(.perCPU) + UInt64(index) * perCPUSlotBytes,
      memory.pointee.processors.x64ThreadStackTops[index] != 0,
      let ownWords = targetFeatureWords()
    else { archHalt() }
    // A secondary that differs from the boot processor in a feature the
    // kernel uses never comes online: the boot processor's wait for it
    // refuses the boot, as the spec's unsupported-processor rule demands
    // (IM-039).
    var featureMatch = true
    for word in 0..<36 where memory.pointee.processors.x64BootFeatures[word] != ownWords[word] {
      featureMatch = false
    }
    guard featureMatch,
      enableProcessorFeatures(),
      archInstallTraps(
        block: archControlBlock(),
        exceptionStackTop: memory.pointee.processors.x64ExceptionStackTops[index],
        threadStackTop: memory.pointee.processors.x64ThreadStackTops[index],
        shadowStack: 0, shadowStackTop: 0),
      archStartTimer(info: record.pointee.info, layout: layout),
      archPublishProcessorEvidence(index),
      reportProcessorOnline(index)
    else { archHalt() }
    // This code becomes the idle thread of the processor's own run
    // queue; a queue that cannot start leaves the processor stopped and
    // the boot processor's wait for its first thread refuses the boot.
    runProcessorScheduler()
    archHalt()
  }

  /// Ask every other processor to stop (the panic path, Panic.swift): the
  /// broadcast NMI, which a processor takes however it masked interrupts.
  @_semantics("tarwin.context.any")
  func archRequestStop() { _ = x64BroadcastStop() }

#endif
