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
    private let physicalAddressBits: UInt8

    /// `sv57` is the machine's translation mode and `physicalAddressBits`
    /// the width this composition has proved it may encode, never wider than
    /// the narrowest implemented width of the harts this port serves. The
    /// width is machine evidence in Tarwin's inclusive 32...56-bit rv64
    /// range, not an assumption from the architectural PPN field. Nil for
    /// malformed evidence: an alias port that cannot encode its frames
    /// exactly must not exist.
    public init?(cpus: CPUs, sv57: Bool, physicalAddressBits: UInt8) {
      guard physicalAddressBits >= 32, physicalAddressBits <= 56 else { return nil }
      self.cpus = cpus
      self.sv57 = sv57
      self.physicalAddressBits = physicalAddressBits
    }

    public var cpuCount: Int { cpus.cpuCount }
    public func currentCPU() -> Int? { cpus.currentCPU() }
    public func maskInterrupts() -> UInt64 { mask.maskInterrupts() }
    public func restoreInterrupts(_ state: UInt64) { mask.restoreInterrupts(state) }
    public func spinPause() { rv64SpinPause() }

    /// Zero, an invalid entry, when the frame is not wholly representable in
    /// the composition's proved physical width or in the page-table entry's
    /// architectural physical field. The field is the same width in every
    /// translation mode — Sv48 and Sv57 differ in walk depth, not in leaf
    /// encoding — but bits above the implemented width are reserved rather
    /// than spare address space, and bits outside a deliberately narrower
    /// composition profile are not memory the owner named. A writable leaf
    /// that crosses the end of the admitted width would give its tail an
    /// address outside that ownership, so the complete 4 KiB extent is
    /// proved before the leaf is encoded.
    public func writableLeaf(physical: UInt64) -> UInt64 {
      let limit = UInt64(1) << UInt64(physicalAddressBits)
      guard physical < limit, UInt64(4_096) <= limit - physical else { return 0 }
      return rvKernelPage(physical, write: true, execute: false)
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
