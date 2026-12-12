#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_cpuid")
  @_semantics("tarwin.context.any")
  private func cpuid(_ leaf: UInt64, _ subleaf: UInt64, _ out: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_rdseed_checked") private func readRDSEEDChecked(_ out: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_rdrand_checked") private func readRDRANDChecked(_ out: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_msr") private func readMSR(_ number: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_msr") private func writeMSR(_ number: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_gs_base") private func readGSBase() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_gs_base") private func writeGSBase(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr0") private func readCR0() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr2") private func readCR2() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr3") private func readCR3() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr4") private func readCR4() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_cr3") private func writeCR3(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_cr4") private func writeCR4(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_tsc") private func readTSC() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_xgetbv0") private func xgetbv0() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_xsetbv0") private func xsetbv0(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_invlpg") private func invlpg(_ va: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_invpcid") private func invpcid(_ type: UInt64, _ descriptor: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_invept") private func invept(_ type: UInt64, _ descriptor: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_invvpid") private func invvpid(_ type: UInt64, _ descriptor: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_invlpgb") private func invlpgb(_ rax: UInt64, _ rcx: UInt64, _ rdx: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_tlbsync") private func tlbsync()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_rdssp") private func rdssp() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_wrss") private func wrss(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_setssbsy") private func setssbsy()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_clrssbsy") private func clrssbsy(_ address: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_rstorssp") private func rstorssp(_ address: UInt64)
  @_extern(c, "tarwin_x64_activate_shadow_stack")
  @_semantics("tarwin.context.any")
  private func activateShadowStack(_ token: UInt64, _ supervisorCET: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_saveprevssp") private func saveprevssp()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_incssp") private func incssp(_ count: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_iret_frame") private func iretFrame(
    _ frame: UInt64, _ kernelStackTop: UInt64, _ fsBase: UInt64, _ userSSP: UInt64
  )

  /// Read one CPUID leaf/subleaf as four 32-bit registers in eax, ebx, ecx,
  /// edx order.  The caller owns pinned kernel memory; this primitive performs
  /// no allocation and never treats feature bits as enablement policy.
  // Invariant: Nothing is dereferenced here: the guard proved four aligned
  // words at a non-nil base, and only that address is handed to the assembly
  // routine, which writes exactly those four words. The caller of this
  // `@unsafe` function owns the storage.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ReadCPUID(
    leaf: UInt32, subleaf: UInt32, into words: UnsafeMutableBufferPointer<UInt32>
  ) -> Bool {
    guard words.count >= 4, let base = words.baseAddress, UInt(bitPattern: base) & 3 == 0
    else { return false }
    cpuid(UInt64(leaf), UInt64(subleaf), UInt64(UInt(bitPattern: base)))
    return true
  }

  /// Read one RDSEED word into caller-owned aligned storage. RDSEED is the
  /// seed-grade entropy source named by Tarwin §5.2. The primitive performs
  /// exactly one architectural attempt and returns false for its transient
  /// underflow indication without changing the output word. Machine-wide
  /// x64.v3 admission supplies the feature evidence; retry/backoff policy is
  /// composition work and never hidden in an interrupt-disabled primitive.
  // Invariant: Only the pointer's address is taken, after its alignment was
  // checked; the assembly routine stores at most that one word. The caller of
  // this `@unsafe` function owns the word.
  @_semantics("tarwin.context.any")
  @unsafe public func x64HardwareRandomSeedWord(
    into word: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard UInt(bitPattern: word) & 7 == 0 else { return false }
    return readRDSEEDChecked(UInt64(UInt(bitPattern: word))) != 0
  }

  /// Read one RDRAND word. RDRAND is a conditioned hardware DRBG output, not
  /// seed-grade entropy, so it is suitable for random words but not as the
  /// sole evidence for reseeding another generator.
  // Invariant: Only the pointer's address is taken, after its alignment was
  // checked; the assembly routine stores at most that one word. The caller of
  // this `@unsafe` function owns the word.
  @_semantics("tarwin.context.any")
  @unsafe public func x64HardwareRandomWord(
    into word: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard UInt(bitPattern: word) & 7 == 0 else { return false }
    return readRDRANDChecked(UInt64(UInt(bitPattern: word))) != 0
  }

  @_semantics("tarwin.context.any")
  public func x64MSR(_ number: UInt32) -> UInt64 { readMSR(UInt64(number)) }
  @_semantics("tarwin.context.any")
  public func x64WriteMSR(_ number: UInt32, _ value: UInt64) { writeMSR(UInt64(number), value) }

  /// IA32_PKRS access for the gated writer. The caller must first prove PKS
  /// on every CPU and enable CR4.PKS locally; on hardware without PKS either
  /// operation is an architectural #GP, so these functions intentionally do
  /// not probe or fall back. The write publishes only a representable 32-bit
  /// pair image and verifies the exact post-write machine state before the
  /// writer performs its protected access.
  @_semantics("tarwin.context.any")
  public func x64ReadSupervisorProtectionKeys() -> UInt64 {
    x64MSR(X64SupervisorProtectionKeys.msr)
  }

  @_semantics("tarwin.context.any")
  public func x64WriteSupervisorProtectionKeys(_ value: UInt64) -> Bool {
    guard X64SupervisorProtectionKeys.pkrsTarwinValid(value) else { return false }
    x64WriteMSR(X64SupervisorProtectionKeys.msr, value)
    return x64ReadSupervisorProtectionKeys() == value
  }

  /// IA32_PL0_SSP: the shadow-stack pointer an interrupt gate and SETSSBSY
  /// load when the CPU enters privilege level 0 from user code.
  public let x64SupervisorShadowStackPointerMSR: UInt32 = 0x6a4

  /// GS base is Tarwin's x64 per-CPU base.  The block must satisfy
  /// X64PerCPULayout before IDT or SYSCALL entry is enabled.
  @_semantics("tarwin.context.any")
  public func x64PerCPUBase() -> UInt64 { readGSBase() }
  @_semantics("tarwin.context.any")
  public func x64InstallPerCPUBase(_ base: UInt64, bytes: Int) -> Bool {
    guard X64PerCPULayout.validBlock(address: base, count: bytes) else { return false }
    writeGSBase(base)
    return readGSBase() == base
  }

  // Invariant: The caller of these `@unsafe` functions vouches that GS base
  // holds this CPU's installed control block, at least
  // `X64PerCPULayout.minimumSize` bytes of pinned private kernel memory, and
  // that the thread cannot move to another CPU between the read of the base
  // and the access (it runs in an exception or with interrupts masked). The
  // offset is a field of that layout and the base is 64-byte aligned, so the
  // word is inside the block and aligned.
  @_semantics("tarwin.context.any")
  func perCPUControlWord(_ offset: Int) -> UnsafeMutablePointer<UInt64>? {
    unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(readGSBase()) + UInt(offset))
  }

  /// Ask the exception exit path to run `tarwin_x64_thread_work` on the
  /// current thread's kernel stack before this CPU next returns to user code
  /// or to kernel code that had interrupts on (Tarwin section 12.9). The
  /// dispatcher calls this for work that cannot run on the per-CPU exception
  /// stack: a reschedule an interrupt made due, a system call or a fault
  /// that may sleep.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `perCPUControlWord` needs: GS base holds this CPU's control block and
  // the thread cannot change CPU during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RequestThreadWork() {
    unsafe perCPUControlWord(X64PerCPULayout.threadWork)?.pointee = 1
  }

  /// Take this CPU's thread-work request: true when one was pending. The
  /// thread-work function calls it with interrupts off before it looks for
  /// work, so a request made afterwards is seen by the next exception exit.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `perCPUControlWord` needs: GS base holds this CPU's control block and
  // the thread cannot change CPU during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func x64TakeThreadWork() -> Bool {
    guard let word = unsafe perCPUControlWord(X64PerCPULayout.threadWork) else { return false }
    let pending = unsafe word.pointee != 0
    unsafe word.pointee = 0
    return pending
  }

  /// Publish the kernel stack of the thread this CPU now runs. The scheduler
  /// calls it with interrupts off at every thread switch, before the
  /// incoming thread can return to user code: a system call enters on
  /// `stackTop`, and thread work for a frame taken from user code continues
  /// below it. `supervisorShadowToken` is
  /// the address of the free token at the base of the thread's supervisor
  /// shadow stack, or zero while supervisor shadow stacks are off; an
  /// interrupt or system call from user code loads it from IA32_PL0_SSP, so
  /// the thread enters the kernel on its own shadow stack and may sleep there.
  /// `tss` is this CPU's task state segment, whose RSP0 becomes `stackTop`:
  /// the few words the CPU and the entry push for an entry from user code go
  /// there before the entry moves to the exception stack.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `perCPUControlWord` needs: GS base holds this CPU's control block and
  // the thread cannot change CPU during the call; and that `tss` is this
  // CPU's loaded task state segment, `X64GDTLayout`-sized writable memory.
  @_semantics("tarwin.context.any")
  @unsafe public func x64PublishThreadStack(
    top stackTop: UInt64, supervisorShadowToken: UInt64, tss: UnsafeMutableRawPointer,
    la57: Bool = false, fred: Bool = false
  ) -> Bool {
    guard X64MachineContextLayout.validStackTop(stackTop),
      x64CanonicalKernelAddress(stackTop, la57: la57),
      let word = unsafe perCPUControlWord(X64PerCPULayout.threadStackTop)
    else { return false }
    if supervisorShadowToken != 0 {
      guard supervisorShadowToken & 7 == 0,
        x64CanonicalKernelAddress(supervisorShadowToken, la57: la57)
      else { return false }
      x64WriteMSR(x64SupervisorShadowStackPointerMSR, supervisorShadowToken)
      guard x64MSR(x64SupervisorShadowStackPointerMSR) == supervisorShadowToken else {
        return false
      }
    }
    // RSP0 of this CPU's task state segment, at byte 4: where an interrupt
    // gate without IST puts the frame of an entry from user code. On a FRED
    // machine IA32_FRED_RSP0 is the corresponding ring-3 event stack; both
    // architectural publications name the same incoming thread stack.
    unsafe tss.storeBytes(of: stackTop, toByteOffset: 4, as: UInt64.self)
    if fred {
      x64WriteMSR(X64FREDMSR.rsp0, stackTop)
      guard x64MSR(X64FREDMSR.rsp0) == stackTop else { return false }
    }
    unsafe word.pointee = stackTop
    unsafe perCPUControlWord(X64PerCPULayout.syscallStackTop)?.pointee = stackTop
    return true
  }

  @_semantics("tarwin.context.any")
  public func x64ReadControl0() -> UInt64 { readCR0() }
  @_semantics("tarwin.context.any")
  public func x64ReadControl2() -> UInt64 { readCR2() }
  @_semantics("tarwin.context.any")
  public func x64ReadControl3() -> UInt64 { readCR3() }
  @_semantics("tarwin.context.any")
  public func x64ReadControl4() -> UInt64 { readCR4() }
  @_semantics("tarwin.context.any")
  public func x64WriteControl3(_ value: UInt64) { writeCR3(value) }
  @_semantics("tarwin.context.any")
  public func x64WriteControl4(_ value: UInt64) { writeCR4(value) }

  /// The current architectural timestamp counter. This is one unsynchronized
  /// RDTSC sample with no fence, frequency conversion or cross-CPU ordering
  /// claim; tarwin-time owns those clock proofs. The caller must already have
  /// admitted CPUID.1:EDX[4] on this processor.
  @_semantics("tarwin.context.any")
  public func x64TimestampCounter() -> UInt64 { readTSC() }

  /// The user timestamp-counter grant currently published in CR4.TSD.
  @_semantics("tarwin.context.any")
  public func x64UserCounterAccess() -> X64UserCounterAccess {
    readCR4() & X64CounterControl.timestampDisableBit == 0 ? .timestampCounter : .disabled
  }

  /// Replace exactly CR4.TSD with the requested access and prove the complete
  /// write by readback. Other CR4 controls keep their owners. Refusal happens
  /// before any machine write when the feature evidence does not permit the
  /// grant; a readback mismatch after the write is machine-ownership failure
  /// evidence, never a partial-success result.
  @_semantics("tarwin.context.any")
  public func x64PublishUserCounterAccess(
    _ access: X64UserCounterAccess, features: X64TargetFeatures
  ) -> Bool {
    guard x64UserCounterAccessPermitted(access, features: features) else { return false }
    let write = x64CounterControlWriteValue(current: readCR4(), access: access)
    writeCR4(write)
    return readCR4() == write
  }

  /// XCR0 machine control. Composition must prove every optional component
  /// through CPUID before setting it; this primitive validates only the
  /// architectural baseline shape that can be checked without feature policy.
  @_semantics("tarwin.context.any")
  public func x64ReadXCR0() -> UInt64 { xgetbv0() }
  @_semantics("tarwin.context.any")
  public func x64WriteXCR0(_ value: UInt64) -> Bool {
    guard value & 1 == 1, value & (UInt64(1) << 63) == 0 else { return false }
    xsetbv0(value)
    return xgetbv0() == value
  }

  /// Execute one validated single-page invalidation.  Broadcast/shootdown
  /// coordination is the MM composition's responsibility.
  @_semantics("tarwin.context.any")
  public func x64InvalidatePage(_ va: UInt64, la57: Bool) -> Bool {
    guard let canonical = x64InvlpgCanonical(va, la57: la57) else { return false }
    invlpg(canonical)
    return true
  }

  /// Execute one validated INVPCID type.  `storage` must name a pinned 16-byte
  /// kernel descriptor that remains private for the instruction's duration.
  // Invariant: The guard proved `storage` holds at least 16 bytes at a non-
  // nil 8-byte-aligned base, so both descriptor words are stored in bounds
  // and aligned; the caller of this `@unsafe` function vouches the storage is
  // pinned kernel memory it alone holds while INVPCID reads it.
  @_semantics("tarwin.context.any")
  @unsafe public func x64InvalidatePCID(
    _ type: X64InvpcidType, pcid: UInt16, va: UInt64, la57: Bool,
    storage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let (low, high) = x64InvpcidDescriptor(type, pcid: pcid, va: va, la57: la57),
      storage.count >= 16, let base = storage.baseAddress, UInt(bitPattern: base) & 7 == 0
    else { return false }
    unsafe base.storeBytes(of: low, toByteOffset: 0, as: UInt64.self)
    unsafe base.storeBytes(of: high, toByteOffset: 8, as: UInt64.self)
    invpcid(UInt64(type.rawValue), UInt64(UInt(bitPattern: base)))
    return true
  }

  /// Execute one validated INVEPT form. `storage` must name a pinned 16-byte
  /// kernel descriptor that remains private for the instruction's duration;
  /// false means either the descriptor was not one Tarwin can construct or
  /// hardware reported VMfailInvalid/VMfailValid. The composition must prove
  /// IA32_VMX_EPT_VPID_CAP evidence for the selected form before reaching
  /// this primitive: executing INVEPT without INVEPT support faults rather
  /// than returning false.
  // Invariant: The guard proved `storage` holds at least 16 bytes at a non-
  // nil 8-byte-aligned base, so both descriptor words are stored in bounds
  // and aligned; the caller of this `@unsafe` function vouches the storage
  // is pinned kernel memory it alone holds while INVEPT reads it.
  @_semantics("tarwin.context.any")
  @unsafe public func x64InvalidateEPT(
    _ type: X64InveptType, eptp: UInt64, physicalBits: UInt8,
    storage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let (low, high) = x64InveptDescriptor(type, eptp: eptp, physicalBits: physicalBits),
      storage.count >= 16, let base = storage.baseAddress, UInt(bitPattern: base) & 7 == 0
    else { return false }
    unsafe base.storeBytes(of: low, toByteOffset: 0, as: UInt64.self)
    unsafe base.storeBytes(of: high, toByteOffset: 8, as: UInt64.self)
    return invept(type.rawValue, UInt64(UInt(bitPattern: base))) != 0
  }

  /// Execute one validated INVVPID form. `storage` must name a pinned
  /// 16-byte kernel descriptor private for the instruction's duration; false
  /// means the descriptor was not one Tarwin can construct or hardware
  /// reported VMfailInvalid/VMfailValid. The composition must prove the
  /// selected extent in IA32_VMX_EPT_VPID_CAP before reaching this primitive;
  /// executing INVVPID without instruction support faults rather than
  /// returning false.
  // Invariant: As for `x64InvalidateEPT`.
  @_semantics("tarwin.context.any")
  @unsafe public func x64InvalidateVPID(
    _ type: X64InvvpidType, vpid: UInt16, va: UInt64, la57: Bool,
    storage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let (low, high) = x64InvvpidDescriptor(type, vpid: vpid, va: va, la57: la57),
      storage.count >= 16, let base = storage.baseAddress, UInt(bitPattern: base) & 7 == 0
    else { return false }
    unsafe base.storeBytes(of: low, toByteOffset: 0, as: UInt64.self)
    unsafe base.storeBytes(of: high, toByteOffset: 8, as: UInt64.self)
    return invvpid(type.rawValue, UInt64(UInt(bitPattern: base))) != 0
  }

  /// Execute one caller-serialized INVLPGB broadcast. The composition must
  /// prove CPUID support, keep the logical CPU from migrating before its
  /// matching TLBSYNC, and never use this optional path as a correctness
  /// substitute for the PCID/INVLPG baseline.
  @_semantics("tarwin.context.any")
  public func x64BroadcastInvalidate(rax: UInt64, rcx: UInt64, rdx: UInt64) {
    invlpgb(rax, rcx, rdx)
  }

  @_semantics("tarwin.context.any")
  public func x64TLBSynchronize() { tlbsync() }

  @_semantics("tarwin.context.any")
  public func x64ReadShadowStackPointer() -> UInt64 { rdssp() }
  @_semantics("tarwin.context.any")
  public func x64WriteShadowStackWord(address: UInt64, value: UInt64) -> Bool {
    guard address & 7 == 0 else { return false }
    wrss(address, value)
    return true
  }
  @_semantics("tarwin.context.any")
  public func x64SetSupervisorShadowBusy() { setssbsy() }
  @_semantics("tarwin.context.any")
  public func x64ClearSupervisorShadowBusy(token: UInt64) -> Bool {
    guard token & 7 == 0 else { return false }
    clrssbsy(token)
    return true
  }
  @_semantics("tarwin.context.any")
  public func x64RestoreShadowStack(token: UInt64) -> Bool {
    guard token & 7 == 0 else { return false }
    rstorssp(token)
    return true
  }
  /// Activate the running CPU's supervisor shadow stack (section 6.7) and
  /// return on it. `token` is the address of the top word of a mapped
  /// supervisor shadow-stack page nothing else uses. The boot CPU calls this
  /// once, on the kernel's own tables, with interrupts masked and CR4.CET set
  /// by the kernel entry; frames above the caller are not on the new shadow
  /// stack, so the caller must never return. Refuses a token that
  /// `x64SupervisorShadowToken` would not form.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ActivateSupervisorShadowStack(token: UInt64, la57: Bool) -> Bool {
    guard x64SupervisorShadowToken(address: token, la57: la57) != nil else { return false }
    activateShadowStack(token, X64SupervisorCET.tarwinKernel)
    return true
  }
  @_semantics("tarwin.context.any")
  public func x64SavePreviousShadowStack() { saveprevssp() }
  @_semantics("tarwin.context.any")
  public func x64IncrementShadowStack(count: UInt64) -> Bool {
    guard count <= 255 else { return false }
    incssp(count)
    return true
  }

  /// Enter user execution with a complete validated frame, installing the
  /// user TCB in FS base, arming Tarwin's mandatory user shadow-stack and
  /// indirect-branch controls, and publishing the thread's user shadow-stack
  /// pointer first. The transition is noreturn; a return means the composition
  /// linked a corrupt primitive.
  @_semantics("tarwin.context.any")
  @unsafe public func enterX64UserFrame(
    frame: UInt64, kernelStackTop: UInt64, fsBase: UInt64, userShadowStackPointer: UInt64,
    la57: Bool
  ) -> Never {
    precondition(frame != 0 && frame & UInt64(X64TrapLayout.alignment - 1) == 0)
    precondition(kernelStackTop != 0 && kernelStackTop & 15 == 0)
    precondition(x64CanonicalUserAddress(fsBase, la57: la57))
    precondition(
      x64CanonicalUserAddress(userShadowStackPointer, la57: la57)
        && userShadowStackPointer & 7 == 0)
    iretFrame(frame, kernelStackTop, fsBase, userShadowStackPointer)
    preconditionFailure("tarwin_x64_iret_frame returned")
  }
#endif
