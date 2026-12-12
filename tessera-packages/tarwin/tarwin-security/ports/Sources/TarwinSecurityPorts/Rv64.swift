#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import KCore
  import TarwinArchRv64
  import TarwinSecurityKernel

  /// The per-CPU writable alias on rv64 (Tarwin.md section 25.2.1): a
  /// supervisor read-write leaf with A and D set, and SFENCE.VMA for the
  /// address in every address space on this hart. Only this hart uses its
  /// alias address, and it does so with interrupts masked, so no other hart
  /// holds a translation to shoot down.
  public struct Rv64ProtectedAlias<CPUs: ProtectedPortCPUs>: ProtectedAliasHardware {
    private let cpus: CPUs
    private let mask = Rv64InterruptEnableMask()
    private let sv57: Bool

    /// `sv57` is the machine's translation mode.
    public init(cpus: CPUs, sv57: Bool) {
      self.cpus = cpus
      self.sv57 = sv57
    }

    public var cpuCount: Int { cpus.cpuCount }
    public func currentCPU() -> Int? { cpus.currentCPU() }
    public func maskInterrupts() -> UInt64 { mask.maskInterrupts() }
    public func restoreInterrupts(_ state: UInt64) { mask.restoreInterrupts(state) }
    public func spinPause() { rv64SpinPause() }

    /// Zero, an invalid entry, when the frame is not one the page-table
    /// entry's physical field can name. The field is the same width in
    /// every translation mode — Sv48 and Sv57 differ in walk depth, not in
    /// leaf encoding — so the mode evidence the constructor carries decides
    /// only the invalidation form, and the architecture package's leaf
    /// constructor alone judges the frame.
    public func writableLeaf(physical: UInt64) -> UInt64 {
      rvKernelPage(physical, write: true, execute: false)
    }

    // Invariant (both fences): `address` is this hart's alias page, a
    // kernel-half address the port was built over; the fence changes no
    // memory and names no address space.
    public func aliasPublished(address: UInt) -> Bool {
      // An implementation may cache an invalid entry, so the fence is
      // needed before the first store as well as after the last.
      unsafe invalidateRv64GlobalTranslations(va: UInt64(address), sv57: sv57)
    }

    public func aliasWithdrawn(address: UInt) -> Bool {
      unsafe invalidateRv64GlobalTranslations(va: UInt64(address), sv57: sv57)
    }
  }
#endif
