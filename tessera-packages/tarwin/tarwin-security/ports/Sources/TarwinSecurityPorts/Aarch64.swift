#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import KCore
  import TarwinArchAarch64
  import TarwinSecurity
  import TarwinSecurityKernel

  @_extern(c, "tarwin_security_aarch64_read_por") private func readPermissionOverlay() -> UInt64
  @_extern(c, "tarwin_security_aarch64_write_por") private func writePermissionOverlay(_ value: UInt64)

  /// The per-CPU writable alias on aarch64 (Tarwin.md section 25.2.1): a
  /// privileged read-write, never-executable page descriptor with the
  /// attributes of the kernel's direct map, and a last-level TLBI by
  /// address. `Mask` is the kernel's interrupt mask: the GIC priority mask
  /// where pseudo-NMIs are in use, so the watchdog stays signalable.
  ///
  /// The alias is the fallback where FEAT_S1POE is absent; on hardware with
  /// the feature the overlay port below is the required mechanism.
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

  /// The FEAT_S1POE permission overlay on aarch64 (Tarwin.md sections 25.2
  /// and 25.2.1, "with FEAT_S1POE permission overlays where present"). The
  /// memory manager maps the protected run writable, never executable, with
  /// the leaf POIndex `index`; every CPU's POR_EL2 gives that index read-only
  /// permission while closed. Opening changes only this CPU's register to
  /// read-write and closing restores read-only. No translation changes, so
  /// nothing is invalidated.
  ///
  /// The caller has proved FEAT_S1POE on every CPU before constructing this
  /// port: without it POR_EL2 is not architected. `install()` enables
  /// TCR2_EL2.POE on the calling CPU and leaves the overlay closed. It is
  /// part of per-CPU security initialization before user code runs, not a
  /// runtime operation.
  public struct Aarch64PermissionOverlay<CPUs: ProtectedPortCPUs, Mask: KernelInterruptMask>:
    ProtectionKeyActivationHardware
  {
    private let cpus: CPUs
    private let mask: Mask
    public let index: UInt8

    /// Nil unless `index` is a stage-one overlay index other than zero,
    /// which ordinary memory uses and which therefore cannot be a protected
    /// data key.
    public init?(cpus: CPUs, mask: Mask, index: UInt8) {
      guard index != 0, index < ArmStage1PermissionOverlay.indexCount else { return nil }
      self.cpus = cpus
      self.mask = mask
      self.index = index
    }

    public var cpuCount: Int { cpus.cpuCount }
    public func currentCPU() -> Int? { cpus.currentCPU() }
    public func maskInterrupts() -> Mask.Token { mask.maskInterrupts() }
    public func restoreInterrupts(_ state: Mask.Token) { mask.restoreInterrupts(state) }
    public func spinPause() { armSpinPause() }

    /// The leaf with exactly this overlay's POIndex, preserving its other
    /// descriptor bits. Zero is the port's refusal value.
    public func leafWithOverlayIndex(_ leaf: UInt64) -> UInt64 {
      ArmStage1PermissionOverlay.leaf(leaf, index: index) ?? 0
    }

    /// Enable the overlay on this CPU and leave writes refused. False when
    /// the permission register did not take, the control register did not
    /// take or the overlay cannot be closed.
    ///
    /// POR_EL2's reset value is not architected, so enabling POE before the
    /// register is initialized risks closing index zero — the overlay index
    /// of every ordinary page — and with it all unindexed memory. The
    /// register is therefore written first, with every index unrestricted
    /// except this port's, before the control bit turns the mechanism on.
    /// Unrestricted reads, writes and executes: the overlay masks the
    /// leaf's permissions, so anything less would strip execution from
    /// ordinary memory the moment the mechanism turns on.
    public func install() -> Bool {
      var initial: UInt64 = 0
      for entry in 0..<UInt64(ArmStage1PermissionOverlay.indexCount) {
        let permission =
          entry == UInt64(index)
          ? ArmStage1PermissionOverlay.closedPermission
          : ArmStage1PermissionOverlay.unrestrictedPermission
        initial |= permission << (entry * 4)
      }
      writePermissionOverlay(initial)
      for entry in 0..<UInt64(ArmStage1PermissionOverlay.indexCount) {
        let expected =
          entry == UInt64(index)
          ? ArmStage1PermissionOverlay.closedPermission
          : ArmStage1PermissionOverlay.unrestrictedPermission
        guard
          ArmStage1PermissionOverlay.permission(
            in: readPermissionOverlay(), index: UInt8(entry)) == expected
        else { return false }
      }
      let current = armReadEL2TranslationControl2()
      if !ArmStage1PermissionOverlay.translationControlHasOverlay(current) {
        let enabled = ArmStage1PermissionOverlay.translationControlEnablingOverlay(current)
        armWriteEL2TranslationControl2(enabled)
        guard armReadEL2TranslationControl2() == enabled else { return false }
      }
      return closeWrites()
    }

    private func writeOverlayPermission(_ permission: UInt64) -> Bool {
      guard
        let next = ArmStage1PermissionOverlay.permissionRegister(
          readPermissionOverlay(), index: index, permission: permission)
      else { return false }
      writePermissionOverlay(next)
      return ArmStage1PermissionOverlay.permission(in: readPermissionOverlay(), index: index)
        == permission
    }

    /// The activation operation of `ProtectionKeyActivationHardware`: the
    /// same ordered POR/TCR2 proof and overlay-closing proof as `install`.
    public func installWritesClosed() -> Bool { install() }

    public func openWrites() -> Bool {
      writeOverlayPermission(ArmStage1PermissionOverlay.openPermission)
    }

    public func closeWrites() -> Bool {
      writeOverlayPermission(ArmStage1PermissionOverlay.closedPermission)
    }
  }
#endif
