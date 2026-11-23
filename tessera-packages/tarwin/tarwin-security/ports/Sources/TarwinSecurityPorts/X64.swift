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
  public struct X64ProtectionKey<CPUs: ProtectedPortCPUs>: ProtectionKeyHardware {
    private let cpus: CPUs
    private let mask = X64InterruptFlagMask()
    private let key: UInt8

    /// Nil unless `key` is one a leaf can carry and is not key zero, which
    /// guards all other kernel memory and stays open. The caller has proved
    /// PKS on every CPU and set CR4.PKS: without it IA32_PKRS does not
    /// exist and the key in a leaf guards nothing.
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
