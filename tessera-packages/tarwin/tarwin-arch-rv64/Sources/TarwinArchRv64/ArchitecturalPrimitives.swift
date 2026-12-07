#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_context_init")
  @_semantics("tarwin.context.any")
  private func contextInit(_ context: UInt64, _ stackTop: UInt64, _ entry: UInt64, _ argument: UInt64, _ shadowSP: UInt64)
  @_extern(c, "tarwin_rv64_supervisor_cfi_state")
  @_semantics("tarwin.context.any")
  private func supervisorControlFlowState() -> UInt64
  @_extern(c, "tarwin_rv64_context_switch")
  @_semantics("tarwin.context.any")
  private func contextSwitch(_ save: UInt64, _ restore: UInt64)
  @_extern(c, "tarwin_rv64_sret_frame")
  @_semantics("tarwin.context.any")
  private func sretFrame(_ frame: UInt64, _ exceptionTop: UInt64)
  @_extern(c, "tarwin_rv64_write_satp")
  @_semantics("tarwin.context.any")
  private func writeSatp(_ value: UInt64)
  @_extern(c, "tarwin_rv64_write_stvec")
  @_semantics("tarwin.context.any")
  private func writeStvec(_ value: UInt64)
  @_extern(c, "tarwin_rv64_install_percpu_base")
  @_semantics("tarwin.context.any")
  private func installPerCPUBaseAssembly(_ value: UInt64)
  @_extern(c, "tarwin_rv64_read_tp")
  @_semantics("tarwin.context.any")
  private func readThreadPointer() -> UInt64
  @_extern(c, "tarwin_rv64_sfence_vma")
  @_semantics("tarwin.context.any")
  private func sfenceVma(_ rs1: UInt64, _ rs2: UInt64, _ everyASID: UInt64)
  @_extern(c, "tarwin_rv64_sinval_vma")
  @_semantics("tarwin.context.any")
  private func sinvalVma(_ rs1: UInt64, _ rs2: UInt64, _ everyASID: UInt64)
  @_extern(c, "tarwin_rv64_hfence_gvma")
  @_semantics("tarwin.context.any")
  private func hfenceGvma(_ rs1: UInt64, _ rs2: UInt64)
  @_extern(c, "tarwin_rv64_hfence_vvma")
  @_semantics("tarwin.context.any")
  private func hfenceVvma(_ rs1: UInt64, _ rs2: UInt64)
  @_extern(c, "tarwin_rv64_read_satp")
  @_semantics("tarwin.context.any")
  private func readSatp() -> UInt64
  @_extern(c, "tarwin_rv64_enter_translation")
  @_semantics("tarwin.context.any")
  private func enterTranslation(
    _ satp: UInt64, _ continuation: UInt64, _ stackTop: UInt64, _ argument: UInt64
  ) -> UInt64
  @_extern(c, "tarwin_rv64_enter_translation_start_address")
  @_semantics("tarwin.context.any")
  private func enterTranslationStart() -> UInt64
  @_extern(c, "tarwin_rv64_enter_translation_end_address")
  @_semantics("tarwin.context.any")
  private func enterTranslationEnd() -> UInt64
  @_extern(c, "tarwin_rv64_retire_transition_root")
  @_semantics("tarwin.context.any")
  private func retireTransitionRoot(_ kernelSatp: UInt64, _ transitionSatp: UInt64) -> UInt64
  @_extern(c, "tarwin_rv64_read_time")
  @_semantics("tarwin.context.any")
  private func readTime() -> UInt64
  @_extern(c, "tarwin_rv64_read_vlenb")
  @_semantics("tarwin.context.any")
  private func readVectorLengthBytes() -> UInt64
  @_extern(c, "tarwin_rv64_write_stimecmp")
  @_semantics("tarwin.context.any")
  private func writeSupervisorTimeCompare(_ value: UInt64)
  @_extern(c, "tarwin_rv64_ssrdp")
  @_semantics("tarwin.context.any")
  private func readShadowStackPointer() -> UInt64
  @_extern(c, "tarwin_rv64_write_ssp")
  @_semantics("tarwin.context.any")
  private func writeShadowStackPointer(_ value: UInt64)
  @_extern(c, "tarwin_rv64_sspush")
  @_semantics("tarwin.context.any")
  private func pushShadowStack(_ value: UInt64)
  @_extern(c, "tarwin_rv64_sspopchk")
  @_semantics("tarwin.context.any")
  private func popCheckShadowStack(_ value: UInt64)
  @_extern(c, "tarwin_rv64_ssamoswapd")
  @_semantics("tarwin.context.any")
  private func shadowStackAtomicSwapDoubleword(_ address: UInt64, _ value: UInt64) -> UInt64

  /// `shadowSP` names the last word of the thread's shadow stack
  /// (`rvInitialSupervisorShadowStackPointer`), already mapped: the
  /// initialization writes the thread's first return address there with
  /// `ssamoswap.d`, and the first switch to the context pops and checks it.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeRv64MachineContext(
    _ context: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowSP: UInt64
  ) {
    precondition(context != 0 && context & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
    precondition(stackTop != 0 && stackTop & 15 == 0)
    precondition(entry != 0)
    precondition(shadowSP != 0 && shadowSP & 7 == 0)
    contextInit(context, stackTop, entry, argument, shadowSP)
  }

  @_semantics("tarwin.context.any")
  @unsafe public func switchRv64MachineContext(save: UInt64, restore: UInt64) {
    precondition(save != 0 && save & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
    precondition(restore != 0 && restore & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
    contextSwitch(save, restore)
  }

  @_semantics("tarwin.context.any")
  @unsafe public func enterRv64UserFrame(frame: UInt64, exceptionTop: UInt64) -> Never {
    precondition(frame != 0 && frame & UInt64(Rv64TrapLayout.alignment - 1) == 0)
    precondition(exceptionTop != 0 && exceptionTop & 15 == 0)
    sretFrame(frame, exceptionTop)
    preconditionFailure("tarwin_rv64_sret_frame returned")
  }

  @_semantics("tarwin.context.any")
  @unsafe public func activateRv64UserRoot(
    rootPhysical: UInt64, asid: UInt16, sv57: Bool = false
  ) -> Bool {
    let encoded = sv57
      ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: asid)
      : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: asid)
    guard let satp = encoded else { return false }
    writeSatp(satp)
    return true
  }

  /// Activate a finished root in the Sv48/Sv57 mode selected when its tables
  /// were built. The composition owns ASID allocation, root lifetime and the
  /// invalidation evidence required before reuse.
  @_semantics("tarwin.context.any")
  @unsafe public func activateRv64UserRoot(
    _ root: borrowing RvFinishedUserRoot, asid: UInt16
  ) -> Bool {
    guard let satp = root.satp(asid: asid) else { return false }
    writeSatp(satp)
    return true
  }

  @_semantics("tarwin.context.any")
  @unsafe public func installRv64TrapVector(address: UInt64, sv57: Bool = false) -> Bool {
    guard rvTrapVectorValid(address, sv57: sv57) else { return false }
    writeStvec(address)
    return true
  }

  /// Install the kernel-mode per-CPU discipline of §8.4: `tp` names the
  /// block and `sscratch` is zero while any kernel text can trap. The user
  /// transition primitive publishes the same base in `sscratch` itself.
  @_semantics("tarwin.context.any")
  @unsafe public func installRv64PerCPUBase(_ address: UInt64) -> Bool {
    guard address != 0, address & 15 == 0 else { return false }
    installPerCPUBaseAssembly(address)
    return readThreadPointer() == address
  }

  /// This hart's per-CPU base: `tp` while the hart runs kernel code.
  @_semantics("tarwin.context.any")
  public func rv64PerCPUBase() -> UInt64 { readThreadPointer() }

  // Invariant: The caller of these `@unsafe` functions vouches that tp holds
  // this hart's installed control block, at least
  // `Rv64PerCPULayout.minimumSize` bytes of pinned private kernel memory, and
  // that the thread cannot move to another hart between the read of the base
  // and the access (it runs in a trap or with interrupts off). The offset is
  // a field of that layout and the base is 16-byte aligned, so the word is
  // inside the block and aligned.
  @_semantics("tarwin.context.any")
  func perCPUControlWord(_ offset: Int) -> UnsafeMutablePointer<UInt64>? {
    unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(readThreadPointer()) + UInt(offset))
  }

  /// Ask the trap exit path to run `tarwin_rv64_thread_work` on the current
  /// thread's kernel stack before this hart next returns to user code or to
  /// kernel code that had interrupts on (Tarwin §12.9). The dispatcher calls
  /// this for work that cannot run on the per-CPU exception stack: a
  /// reschedule an interrupt made due, a system call or a fault that may sleep.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `perCPUControlWord` needs: tp holds this hart's control block and the
  // thread cannot change hart during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64RequestThreadWork() {
    unsafe perCPUControlWord(Rv64PerCPULayout.threadWork)?.pointee = 1
  }

  /// Take this hart's thread-work request: true when one was pending. The
  /// thread-work function calls it with interrupts off before it looks for
  /// work, so a request made afterwards is seen by the next trap exit.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `perCPUControlWord` needs: tp holds this hart's control block and the
  // thread cannot change hart during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64TakeThreadWork() -> Bool {
    guard let word = unsafe perCPUControlWord(Rv64PerCPULayout.threadWork) else {
      return false
    }
    let pending = unsafe word.pointee != 0
    unsafe word.pointee = 0
    return pending
  }

  /// Publish the kernel stack top of the thread this hart now runs. The
  /// scheduler calls it with interrupts off at every thread switch, before
  /// the incoming thread can return to user code: thread work for a frame
  /// taken from user code continues on this stack.
  // Invariant: The caller of this `@unsafe` function vouches for what
  // `perCPUControlWord` needs: tp holds this hart's control block and the
  // thread cannot change hart during the call.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64PublishThreadStackTop(_ stackTop: UInt64, sv57: Bool = false) -> Bool {
    guard stackTop != 0, stackTop & UInt64(Rv64KernelStack.alignment - 1) == 0,
      rvCanonicalKernelAddress(stackTop, sv57: sv57),
      let word = unsafe perCPUControlWord(Rv64PerCPULayout.threadStackTop)
    else { return false }
    unsafe word.pointee = stackTop
    return true
  }

  /// Whole-address-space or whole-ASID invalidation is SFENCE.VMA even on a
  /// Svinval machine: SINVAL.VMA covers leaf translations only.
  @_semantics("tarwin.context.any")
  @unsafe public func invalidateRv64Translations(
    va: UInt64, asid: UInt16, sv57: Bool = false
  ) -> Bool {
    guard let operands = rvSfenceVmaOperands(va: va, asid: asid, sv57: sv57) else { return false }
    sfenceVma(operands.rs1, operands.rs2, 0)
    return true
  }

  /// Invalidate in every address space, global translations included: one
  /// page, or everything when `va` is zero. This is the form kernel-half
  /// edits need, since a fence that names an ASID leaves global
  /// translations cached.
  @_semantics("tarwin.context.any")
  @unsafe public func invalidateRv64GlobalTranslations(va: UInt64, sv57: Bool = false) -> Bool {
    guard let operands = rvSfenceVmaOperands(va: va, asid: 0, sv57: sv57) else { return false }
    sfenceVma(operands.rs1, 0, 1)
    return true
  }

  /// The live satp value.
  @_semantics("tarwin.context.any")
  public func rv64Satp() -> UInt64 { readSatp() }

  /// Identity-map the pages of the entry trampoline in `transition`. Call
  /// before translation is on, when the routine's addresses are physical.
  @_semantics("tarwin.context.any")
  public func rvMapEnterTrampoline(into transition: inout RvTransitionTranslation) -> Bool {
    let start = enterTranslationStart() & ~4095
    let end = enterTranslationEnd()
    guard start != 0, end > start else { return false }
    var page = start
    while page < end {
      if !transition.mapsIdentityCode(page) {
        guard transition.insertIdentityCode(physical: page) else { return false }
      }
      page += 4096
    }
    return true
  }

  /// Turn translation on with the transition root and continue at
  /// `continuation` on `stackTop` with `argument`, all upper-half addresses
  /// the root's kernel half maps. Returns false, with satp still zero, when
  /// the trampoline refuses; does not return otherwise. The continuation
  /// begins with a landing pad and never returns. The caller vouches that
  /// the kernel half maps the continuation executable and the stack
  /// writable.
  @_semantics("tarwin.context.any")
  @unsafe public func enterRv64KernelTranslation(
    transition: borrowing RvFinishedTransitionRoot, continuation: UInt64, stackTop: UInt64,
    argument: UInt64
  ) -> Bool {
    guard let satp = rvKernelSatp(rootPhysical: transition.physical, sv57: transition.sv57),
      rvCanonicalKernelAddress(continuation, sv57: transition.sv57),
      stackTop & 15 == 0, stackTop != 0,
      rvCanonicalKernelAddress(stackTop - 16, sv57: transition.sv57)
    else { return false }
    _ = enterTranslation(satp, continuation, stackTop, argument)
    return false
  }

  /// Replace the live transition root with the kernel root and drop every
  /// cached translation, the identity ones with them. False, with nothing
  /// changed, unless the transition root is live and the caller, its stack
  /// and the trap vector are in the upper half. The caller vouches that
  /// `kernelRoot` is the frozen template the transition root imported.
  @_semantics("tarwin.context.any")
  @unsafe public func retireRv64TransitionRoot(
    transitionRoot: UInt64, kernelRoot: UInt64, sv57: Bool = false
  ) -> Bool {
    guard let transition = rvKernelSatp(rootPhysical: transitionRoot, sv57: sv57),
      let kernel = rvKernelSatp(rootPhysical: kernelRoot, sv57: sv57)
    else { return false }
    return retireTransitionRoot(kernel, transition) == 1
  }

  /// Invalidate exactly one published leaf using mandatory Svinval when the
  /// machine supplies it. Shootdown coordination remains composition work.
  /// `sv57` must carry the active translation mode: without it an otherwise
  /// valid Sv57 user address above the Sv48 low half would be rejected here.
  @_semantics("tarwin.context.any")
  @unsafe public func invalidateRv64LeafTranslation(
    va: UInt64, asid: UInt16, svinval: Bool = true, sv57: Bool = false
  ) -> Bool {
    guard let invalidation = rvLeafVmaInvalidation(
      va: va, asid: asid, svinval: svinval, sv57: sv57)
    else { return false }
    switch invalidation.operation {
    case .sinvalVma: sinvalVma(invalidation.rs1, invalidation.rs2, 0)
    case .sfenceVma: sfenceVma(invalidation.rs1, invalidation.rs2, 0)
    }
    return true
  }

  /// Invalidate G-stage translations of one guest-physical page, every such
  /// page of one VMID, or every VM when both inputs are zero. The caller owns
  /// VMID selection and cross-hart coordination; this is the architected
  /// fence on the executing hart only. `mode` is the VM's x4 translation
  /// mode because the same guest-physical address is outside the operand's
  /// architectural width on narrower modes.
  @_semantics("tarwin.context.any")
  @unsafe public func invalidateRv64GuestPhysicalTranslations(
    gpa: UInt64,
    vmid: UInt16,
    mode: Rv64GuestTranslationMode = .sv48x4
  ) -> Bool {
    guard let operands = rvHfenceGvmaOperands(gpa: gpa, vmid: vmid, mode: mode)
    else { return false }
    hfenceGvma(operands.rs1, operands.rs2)
    return true
  }

  /// Invalidate VS-stage translations of one guest virtual page, every such
  /// page of one ASID, or every ASID when both inputs are zero. The fence
  /// applies to the VMID installed in hgatp on this hart. The caller owns
  /// guest-table publication ordering and cross-hart coordination.
  @_semantics("tarwin.context.any")
  @unsafe public func invalidateRv64GuestVirtualTranslations(
    va: UInt64, asid: UInt16, sv57: Bool = false
  ) -> Bool {
    guard let operands = rvHfenceVvmaOperands(va: va, asid: asid, sv57: sv57) else { return false }
    hfenceVvma(operands.rs1, operands.rs2)
    return true
  }

  @_semantics("tarwin.context.any")
  public func rv64TimeCounter() -> UInt64 { readTime() }

  /// Architectural bytes in one vector register on this hart. The SMP boot
  /// composition reads this on every hart and rejects a non-uniform or
  /// malformed value before threads can migrate (decision AR-022).
  @_semantics("tarwin.context.any")
  public func rv64VectorLengthBytes() -> UInt64 { readVectorLengthBytes() }

  /// Program the Sstc supervisor timer comparator with one architectural
  /// time-counter value. Deadline policy and tickless accounting belong to
  /// the scheduler composition; the CSR accepts the raw counter domain.
  @_semantics("tarwin.context.any")
  public func rv64WriteSupervisorTimeCompare(_ value: UInt64) {
    writeSupervisorTimeCompare(value)
  }

  /// Exact Zicfiss SSP access for trap, context, panic and debug paths that
  /// already own this hart. These primitives deliberately carry no thread or
  /// scheduler policy; writing SSP incorrectly is a control-flow-integrity
  /// violation by construction.
  @_semantics("tarwin.context.any")
  public func rv64ShadowStackPointer() -> UInt64 { readShadowStackPointer() }

  @_semantics("tarwin.context.any")
  public func rv64WriteShadowStackPointer(_ value: UInt64) -> Bool {
    guard value != 0, value & 7 == 0 else { return false }
    writeShadowStackPointer(value)
    return true
  }

  /// Push one return continuation on the active supervisor shadow stack. The
  /// caller must know the active SSP names the kernel lane being initialized;
  /// do not use this to prepare another inactive thread's stack.
  @_semantics("tarwin.context.any")
  public func rv64PushShadowStack(_ value: UInt64) -> Bool {
    guard value != 0, value & 1 == 0 else { return false }
    pushShadowStack(value)
    return true
  }

  /// Architectural pop-and-check primitive. A mismatch faults as required by
  /// Zicfiss rather than returning an error, so callers use this only at a
  /// control-transfer boundary whose expected continuation is exact.
  @_semantics("tarwin.context.any")
  public func rv64PopCheckShadowStack(_ value: UInt64) -> Bool {
    guard value != 0, value & 1 == 0 else { return false }
    popCheckShadowStack(value)
    return true
  }

  /// Write one 64-bit word in inactive shadow-stack memory with the dedicated
  /// Zicfiss atomic shadow-store instruction. Ordinary stores fault on the
  /// write-only encoding. Returns the prior architectural word so composition
  /// can audit reuse; fresh shadow memory starts zeroed by allocation policy.
  @_semantics("tarwin.context.any")
  public func rv64ShadowStackAtomicSwapDoubleword(address: UInt64, value: UInt64) -> UInt64? {
    guard address != 0, address & 7 == 0 else { return nil }
    return shadowStackAtomicSwapDoubleword(address, value)
  }

  /// What this hart enforces in supervisor mode, observed rather than read
  /// from firmware's answer: `landingPads` when an indirect jump to an
  /// instruction that is not a landing pad traps, `shadowStacks` when
  /// menvcfg.SSE is set. Nil when interrupts are on; the observation borrows
  /// stvec for two instructions. Section 5.1 makes both mandatory, so the
  /// composition refuses a hart that reports either one false.
  @_semantics("tarwin.context.any")
  public func rv64SupervisorControlFlowIntegrity() -> (landingPads: Bool, shadowStacks: Bool)? {
    let state = supervisorControlFlowState()
    guard state != UInt64.max else { return nil }
    return (state & 1 != 0, state & 2 != 0)
  }
#endif
