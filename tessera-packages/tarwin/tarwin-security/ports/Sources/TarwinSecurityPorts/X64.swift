#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import KCore
  import TarwinArchX64
  import TarwinSecurityKernel

  /// The per-CPU writable alias on x64 (Tarwin.md section 25.2.1): a
  /// supervisor, writable, never-executable 4 KiB leaf, and INVLPG on this
  /// CPU. Only this CPU uses its alias address, and it does so with
  /// interrupts masked, so no other CPU holds a translation to shoot down.
  public struct X64ProtectedAlias<CPUs: ProtectedPortCPUs>: ProtectedAliasHardware {
    private let cpus: CPUs
    private let mask = X64InterruptFlagMask()
    private let la57: Bool
    private let physicalAddressBits: UInt8

    /// `la57` and `physicalAddressBits` are the machine's paging mode and
    /// MAXPHYADDR, as the memory manager's kernel tables use them.
    public init(cpus: CPUs, la57: Bool, physicalAddressBits: UInt8) {
      self.cpus = cpus
      self.la57 = la57
      self.physicalAddressBits = physicalAddressBits
    }

    public var cpuCount: Int { cpus.cpuCount }
    public func currentCPU() -> Int? { cpus.currentCPU() }
    public func maskInterrupts() -> UInt64 { mask.maskInterrupts() }
    public func restoreInterrupts(_ state: UInt64) { mask.restoreInterrupts(state) }
    public func spinPause() { x64SpinPause() }

    /// Zero, a leaf that is not present, when the frame is not one the
    /// machine can address: the alias then translates nothing.
    public func writableLeaf(physical: UInt64) -> UInt64 {
      x64KernelPageCached(
        physical, paBits: physicalAddressBits, write: true, execute: false,
        cachePolicy: .writeBack)
    }

    public func aliasPublished(address: UInt) -> Bool {
      // A translation that was not present is never cached, but the last
      // close may have been refused after it cleared the entry.
      x64InvalidatePage(UInt64(address), la57: la57)
    }

    public func aliasWithdrawn(address: UInt) -> Bool {
      x64InvalidatePage(UInt64(address), la57: la57)
    }
  }

  /// The supervisor shadow stack on x64 (Tarwin.md sections 8.3 and 25.2,
  /// "Backward-edge integrity"). This port deliberately does not wrap the
  /// architectural activation primitive in a returning call: activation
  /// rewrites only the direct caller's return edge, so every frame above
  /// that caller must be nonreturning. It instead supplies the two proof
  /// halves a nonreturning boot frame composes around the primitive's
  /// architectural entry point: `bootActivationOperands` proves the exact
  /// preactivation machine state and produces the validated token and control
  /// value, and `activatedShadowStackMatches` proves the exact postactivation
  /// state in the same nonreturning frame.
  ///
  /// The boot CPU uses this pair once on its first thread storage. Secondary
  /// CPUs activate their shadow stacks in the architecture's AP trampoline
  /// before the first kernel-half jump; their kernel admission can use the
  /// same postactivation proof because every frame it returns through was
  /// entered after activation.
  public struct X64SupervisorShadowStack<CPUs: ProtectedPortCPUs> {
    private let cpus: CPUs
    private let la57: Bool

    /// Nil without proof that supervisor shadow stacks and indirect branch
    /// tracking exist on every CPU. Both are mandatory for Tarwin's x64
    /// machine admission, but keeping the evidence explicit prevents this
    /// type from becoming a way to probe unsupported control state.
    public init?(
      cpus: CPUs, la57: Bool, shadowStackOnEveryCPU: Bool,
      indirectBranchTrackingOnEveryCPU: Bool
    ) {
      guard shadowStackOnEveryCPU, indirectBranchTrackingOnEveryCPU else { return nil }
      self.cpus = cpus
      self.la57 = la57
    }

    /// The token and complete IA32_S_CET value the boot CPU's nonreturning
    /// activation frame passes to `tarwin_x64_activate_shadow_stack`, or nil
    /// when the machine is not in the exact preactivation state. Interrupts
    /// must already be masked and must stay masked through activation; this
    /// refuses an unmasked caller rather than creating a short mask/unmask
    /// hole between proof and activation.
    ///
    /// The activation token is the upper end's final qword. That differs
    /// from `X64KernelThreadStack.initialShadowTokenAddress`, which is the
    /// continuation layout of a thread first entered through a later context
    /// switch; boot-CPU activation instead abandons every frame above its
    /// nonreturning continuation. `stack` carries the memory proof: its
    /// ordinary stack and shadow extents are disjoint, contiguous and mapped
    /// with the exact leaf forms before activation.
    public func bootActivationOperands(for stack: X64KernelThreadStack)
      -> (token: UInt64, supervisorCET: UInt64)?
    {
      guard cpus.currentCPU() != nil, stack.shadow.count >= 8 else { return nil }
      let token = stack.shadow.upperBound - 8
      guard !x64InterruptsUnmasked(),
        !x64ShadowStackActive(rdsspResult: x64ReadShadowStackPointer()),
        x64ReadControl4() & X64CR4.cet != 0,
        x64MSR(X64ArchitecturalMSR.supervisorCET)
          == X64SupervisorCET.indirectBranchTrackingEnable,
        x64SupervisorShadowToken(address: token, la57: la57) != nil
      else { return nil }
      return (token, X64SupervisorCET.tarwinKernel)
    }

    /// Whether this CPU now runs on `stack`'s shadow storage under exactly
    /// Tarwin's supervisor CET state. Call this only in the nonreturning
    /// boot-CPU frame that invoked the activation primitive, or during a
    /// secondary CPU's admission after its trampoline activation. False is
    /// security-initialization failure, never permission to admit a degraded
    /// CPU. Interrupts must still be masked so no interrupt can consume or
    /// alter the control-flow state before the proof completes.
    public func activatedShadowStackMatches(_ stack: X64KernelThreadStack) -> Bool {
      guard cpus.currentCPU() != nil, !x64InterruptsUnmasked(),
        x64ReadControl4() & X64CR4.cet != 0,
        x64MSR(X64ArchitecturalMSR.supervisorCET) == X64SupervisorCET.tarwinKernel
      else { return false }
      let pointer = x64ReadShadowStackPointer()
      return x64ShadowStackActive(rdsspResult: pointer)
        && pointer >= stack.shadow.lowerBound && pointer <= stack.shadow.upperBound
    }
  }

  /// The supervisor protection key on x64 (Tarwin.md sections 25.2 and
  /// 25.2.1, "with PKS where present"). The memory manager maps the
  /// protected run writable under `key`, and every CPU's IA32_PKRS disables
  /// writes for that key; opening clears the key's pair on this CPU and
  /// closing sets write-disable again. No translation changes, so nothing
  /// is invalidated.
  ///
  /// The caller has proved PKS on every CPU before constructing this port.
  /// `install()` enables CR4.PKS on the calling CPU and leaves this key
  /// closed. It is part of per-CPU security initialization before user code
  /// runs, not a runtime operation.
  public struct X64ProtectionKey<CPUs: ProtectedPortCPUs>: ProtectionKeyActivationHardware {
    private let cpus: CPUs
    private let mask = X64InterruptFlagMask()
    private let key: UInt8

    /// Nil unless `key` is one a leaf can carry and is not key zero, which
    /// guards all other kernel memory and stays open. Construction alone
    /// changes no machine state: `install()` is the per-CPU activation.
    public init?(cpus: CPUs, key: UInt8) {
      guard key != 0, X64SupervisorProtectionKeys.validKey(key) else { return nil }
      self.cpus = cpus
      self.key = key
    }

    public var cpuCount: Int { cpus.cpuCount }
    public func currentCPU() -> Int? { cpus.currentCPU() }
    public func maskInterrupts() -> UInt64 { mask.maskInterrupts() }
    public func restoreInterrupts(_ state: UInt64) { mask.restoreInterrupts(state) }
    public func spinPause() { x64SpinPause() }

    private var writeDisable: UInt64 { UInt64(2) << (UInt64(key) * 2) }

    /// The value of IA32_PKRS that keeps this key's pages read-only: what a
    /// CPU loads before it first reads protected data.
    public func closedKeys(_ value: UInt64) -> UInt64 {
      value & ~(UInt64(3) << (UInt64(key) * 2)) | writeDisable
    }

    /// Enable the key mechanism on this CPU and leave this key's pages
    /// read-only. False, after restoring the interrupt state exactly as it
    /// was found, when the caller runs on no CPU of the machine, the control
    /// register did not take or the key cannot be closed. A false return is
    /// security-initialization failure: the CPU must not be admitted to run
    /// user code.
    ///
    /// IA32_PKRS is not architecturally accessible while CR4.PKS is clear,
    /// so the control bit must be written before the register can be closed.
    /// Interrupts stay masked across that ordered pair, keeping the window in
    /// which the key may still be open to this one CPU's boot initialization;
    /// it ends before user code or another interrupt handler can run there.
    public func install() -> Bool {
      guard currentCPU() != nil else { return false }
      let interruptState = maskInterrupts()
      defer { restoreInterrupts(interruptState) }
      let control = x64ReadControl4()
      if control & X64CR4.pks == 0 {
        let enabled = control | X64CR4.pks
        x64WriteControl4(enabled)
        guard x64ReadControl4() == enabled else { return false }
      }
      return closeWrites()
    }

    /// The activation operation of `ProtectionKeyActivationHardware`: the
    /// same ordered CR4.PKS enablement and key-closing proof as `install`.
    public func installWritesClosed() -> Bool { install() }

    public func openWrites() -> Bool {
      guard
        let opened = X64SupervisorProtectionKeys.pkrsOpeningKeyForWrite(
          x64ReadSupervisorProtectionKeys(), key: key)
      else { return false }
      return x64WriteSupervisorProtectionKeys(opened)
    }

    public func closeWrites() -> Bool {
      x64WriteSupervisorProtectionKeys(closedKeys(x64ReadSupervisorProtectionKeys()))
    }
  }
#endif
