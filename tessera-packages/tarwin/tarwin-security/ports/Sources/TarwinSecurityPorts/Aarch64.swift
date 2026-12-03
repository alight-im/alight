#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import KCore
  import TarwinArchAarch64
  import TarwinSecurityKernel

  /// The per-CPU writable alias on aarch64 (Tarwin.md section 25.2.1): a
  /// privileged read-write, never-executable page descriptor with the
  /// attributes of the kernel's direct map, and a last-level TLBI by
  /// address. `Mask` is the kernel's interrupt mask: the GIC priority mask
  /// where pseudo-NMIs are in use, so the watchdog stays signalable.
  ///
  /// FEAT_S1POE overlays are not used: the architecture package keeps POE
  /// off, so the alias is the mechanism on every aarch64 machine.
  public struct Aarch64ProtectedAlias<CPUs: ProtectedPortCPUs, Mask: KernelInterruptMask>:
    ProtectedAliasHardware
  {
    private let cpus: CPUs
    private let mask: Mask
    private let asidBits: UInt8

    /// `asidBits` is the machine's ASID width, which the TLBI operand is
    /// checked against.
    public init(cpus: CPUs, mask: Mask, asidBits: UInt8) {
      self.cpus = cpus
      self.mask = mask
      self.asidBits = asidBits
    }

    public var cpuCount: Int { cpus.cpuCount }
    public func currentCPU() -> Int? { cpus.currentCPU() }
    public func maskInterrupts() -> Mask.Token { mask.maskInterrupts() }
    public func restoreInterrupts(_ state: Mask.Token) { mask.restoreInterrupts(state) }
    public func spinPause() { armSpinPause() }

    /// The direct map's attributes (access flag, inner shareable, global,
    /// privileged read-write, PXN and UXN) on a page descriptor. Zero when
    /// the frame is outside the 48-bit output range or not page-aligned.
    public func writableLeaf(physical: UInt64) -> UInt64 {
      guard physical & 0x3fff == 0, physical < UInt64(1) << 48 else { return 0 }
      return armKernelDirectMapBlock32MiB(0) | 2 | physical
    }

    public func aliasPublished(address: UInt) -> Bool {
      // Invalid descriptors are never cached, but the last close may have
      // been refused after it cleared the entry.
      armInvalidateStage1(.vale1is, va: UInt64(address), asid: 0, asidBits: asidBits)
    }

    public func aliasWithdrawn(address: UInt) -> Bool {
      armInvalidateStage1(.vale1is, va: UInt64(address), asid: 0, asidBits: asidBits)
    }
  }
#endif
