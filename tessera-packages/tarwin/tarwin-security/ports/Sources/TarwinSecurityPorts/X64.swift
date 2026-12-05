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
  public struct X64ProtectionKey<CPUs: ProtectedPortCPUs>: ProtectionKeyHardware {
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
