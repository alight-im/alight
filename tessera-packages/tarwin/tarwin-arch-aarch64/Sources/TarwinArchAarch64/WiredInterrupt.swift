/// Wired shared-peripheral interrupt routing through a GICv3 distributor.
///
/// A wired SPI is interrupt-controller state, not an MSI translation: its
/// trigger, priority, group, target and enable bit live in GICD registers.
/// This file owns the architectural encoding and the exact programming order.
/// Binding an interrupt object, servicing the device and serializing the
/// distributor against other owners remain composition responsibilities.

/// Whether the distributor evidence implements this wired SPI. Ordinary SPIs
/// are the architectural INTIDs 32...1019 and extended SPIs 4096...5119, but
/// only the ranges GICD_TYPER reports may be programmed.
@_semantics("tarwin.context.any")
public func armGICWiredSPIImplemented(_ id: UInt32, typer: ArmGICDistributorTyper) -> Bool {
  guard let kind = armGICInterruptClass(id) else { return false }
  switch kind {
  case .spi:
    return id - 32 < typer.spiCount
  case .extendedSPI:
    return id - 4096 < typer.extendedSPICount
  case .sgi, .ppi, .extendedPPI, .lpi:
    return false
  }
}

/// The zero-based register bit of one wired SPI. Ordinary SPI distributor
/// registers are indexed by architectural INTID; extended SPI registers are
/// indexed from zero in their own register blocks.
@_semantics("tarwin.context.any")
public func armGICWiredRegisterBit(_ id: UInt32) -> (word: UInt32, mask: UInt32)? {
  guard let kind = armGICInterruptClass(id) else { return nil }
  switch kind {
  case .spi:
    return armGICZeroBasedIndexedBit(id)
  case .extendedSPI:
    return armGICZeroBasedIndexedBit(id - 4096)
  case .sgi, .ppi, .extendedPPI, .lpi:
    return nil
  }
}

/// Byte offset and mask of an indexed wired-SPI field, selecting the ordinary
/// or extended register block by the interrupt's architectural class.
@_semantics("tarwin.context.any")
public func armGICWiredIndexedOffset(
  ordinaryBase: ArmGICDistributorOffset,
  extendedBase: ArmGICDistributorOffset,
  id: UInt32
) -> (offset: UInt64, mask: UInt32)? {
  guard let kind = armGICInterruptClass(id), let bit = armGICWiredRegisterBit(id) else { return nil }
  let base: ArmGICDistributorOffset
  switch kind {
  case .spi: base = ordinaryBase
  case .extendedSPI: base = extendedBase
  case .sgi, .ppi, .extendedPPI, .lpi: return nil
  }
  return (base.rawValue + UInt64(bit.word) * 4, bit.mask)
}

@_semantics("tarwin.context.any")
public func armGICWiredPendingOffset(for id: UInt32, set: Bool) -> (offset: UInt64, mask: UInt32)? {
  armGICWiredIndexedOffset(
    ordinaryBase: set ? .pendingSet : .pendingClear,
    extendedBase: set ? .extendedPendingSet : .extendedPendingClear,
    id: id)
}

@_semantics("tarwin.context.any")
public func armGICWiredActiveOffset(for id: UInt32, set: Bool) -> (offset: UInt64, mask: UInt32)? {
  armGICWiredIndexedOffset(
    ordinaryBase: set ? .activeSet : .activeClear,
    extendedBase: set ? .extendedActiveSet : .extendedActiveClear,
    id: id)
}

@_semantics("tarwin.context.any")
public func armGICWiredGroupOffset(for id: UInt32, modifier: Bool) -> (offset: UInt64, mask: UInt32)? {
  armGICWiredIndexedOffset(
    ordinaryBase: modifier ? .groupModifier : .group,
    extendedBase: modifier ? .extendedGroupModifier : .extendedGroup,
    id: id)
}

/// GICD_ICFGR location of one wired SPI. Each word holds sixteen two-bit
/// fields; bit one of the field selects edge trigger and bit zero remains the
/// non-secure bit Tarwin keeps clear.
@_semantics("tarwin.context.any")
public func armGICWiredConfigurationOffset(for id: UInt32) -> (offset: UInt64, indexInWord: UInt8)? {
  guard let kind = armGICInterruptClass(id) else { return nil }
  switch kind {
  case .spi:
    return (
      ArmGICDistributorOffset.configuration.rawValue + UInt64(id / 16) * 4,
      UInt8(id & 15))
  case .extendedSPI:
    let index = id - 4096
    return (
      ArmGICDistributorOffset.extendedConfiguration.rawValue + UInt64(index / 16) * 4,
      UInt8(index & 15))
  case .sgi, .ppi, .extendedPPI, .lpi:
    return nil
  }
}

/// GICD_IROUTER location of one wired SPI, ordinary or extended.
@_semantics("tarwin.context.any")
public func armGICWiredRouterOffset(for id: UInt32) -> UInt64? {
  guard let kind = armGICInterruptClass(id) else { return nil }
  switch kind {
  case .spi: return armGICRouterOffset(forSPI: id)
  case .extendedSPI: return armGICExtendedRouterOffset(forExtendedSPI: id)
  case .sgi, .ppi, .extendedPPI, .lpi: return nil
  }
}

/// One wired SPI assigned to this kernel. The value carries the firmware or
/// composition facts needed for every later mask/unmask operation; routing
/// target and routing mode are installation and retargeting inputs because a
/// live interrupt's CPU placement is composition policy.
public struct ArmGICWiredSPI: Equatable, Sendable {
  public let interruptID: UInt32
  public let trigger: ArmGICTrigger
  public let priority: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    interruptID: UInt32,
    trigger: ArmGICTrigger,
    priority: UInt8,
    distributorTyper: ArmGICDistributorTyper,
    prioritySpace: ArmGICPrioritySpace
  ) {
    guard armGICWiredSPIImplemented(interruptID, typer: distributorTyper),
      prioritySpace.canonicalPriority(priority) != nil
    else { return nil }
    self.interruptID = interruptID
    self.trigger = trigger
    self.priority = priority
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load8") private func wiredMMIORead8(_ address: UInt64) -> UInt8
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load32") private func wiredMMIORead32(_ address: UInt64) -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load64") private func wiredMMIORead64(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store8") private func wiredMMIOWrite8(_ address: UInt64, _ value: UInt8)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store32") private func wiredMMIOWrite32(_ address: UInt64, _ value: UInt32)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store64") private func wiredMMIOWrite64(_ address: UInt64, _ value: UInt64)

  extension ArmGICDistributorMMIO {
    @_semantics("tarwin.context.any")
    private func configurationBits(for id: UInt32) -> UInt32? {
      guard let field = armGICWiredConfigurationOffset(for: id) else { return nil }
      let shift = UInt32(field.indexInWord) * 2
      return (wiredMMIORead32(base + field.offset) >> shift) & 3
    }

    /// Current enable state as read from the set-enable register, nil for a
    /// non-wired interrupt. ISENABLER reads back state; writing it never
    /// clears an interrupt.
    @_semantics("tarwin.context.any")
    public func wiredSPIEnabled(_ id: UInt32) -> Bool? {
      guard let field = armGICEnableOffset(for: id, enabled: true) else { return nil }
      return wiredMMIORead32(base + field.offset) & field.mask != 0
    }

    @_semantics("tarwin.context.any")
    public func wiredSPIPending(_ id: UInt32) -> Bool? {
      guard let field = armGICWiredPendingOffset(for: id, set: true) else { return nil }
      return wiredMMIORead32(base + field.offset) & field.mask != 0
    }

    @_semantics("tarwin.context.any")
    public func wiredSPIActive(_ id: UInt32) -> Bool? {
      guard let field = armGICWiredActiveOffset(for: id, set: true) else { return nil }
      return wiredMMIORead32(base + field.offset) & field.mask != 0
    }

    /// Group state as (non-secure Group 1, group modifier). Tarwin uses the
    /// former set and the latter clear.
    @_semantics("tarwin.context.any")
    public func wiredSPIGroupState(_ id: UInt32) -> (group1: Bool, modifier: Bool)? {
      guard let group = armGICWiredGroupOffset(for: id, modifier: false),
        let modifier = armGICWiredGroupOffset(for: id, modifier: true)
      else { return nil }
      return (
        wiredMMIORead32(base + group.offset) & group.mask != 0,
        wiredMMIORead32(base + modifier.offset) & modifier.mask != 0)
    }

    @_semantics("tarwin.context.any")
    public func wiredSPIPriority(_ id: UInt32) -> UInt8? {
      guard let offset = armGICDistributorPriorityOffset(for: id) else { return nil }
      return wiredMMIORead8(base + offset)
    }

    @_semantics("tarwin.context.any")
    public func wiredSPIRouterValue(_ id: UInt32) -> UInt64? {
      guard let offset = armGICWiredRouterOffset(for: id) else { return nil }
      return wiredMMIORead64(base + offset)
    }

    /// True when the interrupt's two-bit ICFGR field is exactly Tarwin's
    /// non-secure encoding of `trigger`.
    @_semantics("tarwin.context.any")
    public func wiredSPITriggerIs(_ id: UInt32, _ trigger: ArmGICTrigger) -> Bool {
      guard let bits = configurationBits(for: id) else { return false }
      return bits == (trigger == .edge ? 2 : 0)
    }

    /// Program the two-bit trigger field with a read-modify-write of the
    /// shared ICFGR word. The caller serializes distributor programming.
    @_semantics("tarwin.context.any")
    public func writeWiredSPITrigger(_ id: UInt32, _ trigger: ArmGICTrigger) -> Bool {
      guard let field = armGICWiredConfigurationOffset(for: id) else { return false }
      let address = base + field.offset
      guard
        let updated = armGICConfigurationWrite(
          current: wiredMMIORead32(address), indexInWord: field.indexInWord, trigger: trigger)
      else { return false }
      wiredMMIOWrite32(address, updated)
      return wiredSPITriggerIs(id, trigger)
    }

    /// Make one ordinary or extended SPI a non-secure Group 1 interrupt.
    /// These registers are shared by thirty-two interrupts and have no
    /// set/clear form; the caller serializes distributor programming.
    @_semantics("tarwin.context.any")
    public func assignWiredSPIToGroup1(_ id: UInt32) -> Bool {
      guard let group = armGICWiredGroupOffset(for: id, modifier: false),
        let modifier = armGICWiredGroupOffset(for: id, modifier: true)
      else { return false }
      let modifierAddress = base + modifier.offset
      let groupAddress = base + group.offset
      wiredMMIOWrite32(modifierAddress, wiredMMIORead32(modifierAddress) & ~modifier.mask)
      wiredMMIOWrite32(groupAddress, wiredMMIORead32(groupAddress) | group.mask)
      guard let state = wiredSPIGroupState(id) else { return false }
      return state.group1 && !state.modifier
    }

    @_semantics("tarwin.context.any")
    public func writeWiredSPIPriority(_ id: UInt32, _ priority: UInt8) -> Bool {
      guard let offset = armGICDistributorPriorityOffset(for: id) else { return false }
      wiredMMIOWrite8(base + offset, priority)
      return wiredSPIPriority(id) == priority
    }

    /// Write and read back the architectural routing register. Implementations
    /// that do not hold the requested routing mode answer false rather than
    /// silently keeping another route.
    @_semantics("tarwin.context.any")
    public func routeWiredSPI(_ id: UInt32, affinity: ArmGICAffinity, mode: ArmGICSPIMode) -> Bool {
      guard let offset = armGICWiredRouterOffset(for: id) else { return false }
      let value = armGICRouterValue(affinity, mode: mode)
      wiredMMIOWrite64(base + offset, value)
      return wiredSPIRouterValue(id) == value
    }

    @_semantics("tarwin.context.any")
    public func setWiredSPIEnabled(_ id: UInt32, enabled: Bool) -> Bool {
      guard let field = armGICEnableOffset(for: id, enabled: enabled) else { return false }
      wiredMMIOWrite32(base + field.offset, field.mask)
      return true
    }

    /// Set or clear the distributor pending latch of one valid wired SPI.
    /// Level inputs also follow their physical line; software pending control
    /// is exact for edge-triggered wires and for the architecture's binding
    /// test path.
    @_semantics("tarwin.context.any")
    public func setWiredSPIPending(_ id: UInt32, pending: Bool) -> Bool {
      guard let field = armGICWiredPendingOffset(for: id, set: pending) else { return false }
      wiredMMIOWrite32(base + field.offset, field.mask)
      return true
    }
  }

  /// One bounded read of GICD_CTLR.RWP after distributor programming. The
  /// caller chooses the bound so this remains usable in interrupt-owning
  /// contexts; false means the controller never completed a write.
  @_semantics("tarwin.context.any")
  private func armGICDistributorWritesSettled(
    _ distributor: borrowing ArmGICDistributorMMIO, polls: UInt32
  ) -> Bool {
    var remaining = polls
    while !distributor.waitForRegisterWriteComplete() {
      guard remaining != 0 else { return false }
      remaining -= 1
      armSpinPause()
    }
    return true
  }

  extension ArmGICWiredSPI {
    /// Cold-install this wire with its enable bit clear. The install refuses
    /// evidence of another owner: enabled or active state, a nonzero group,
    /// priority, trigger or router field. It then programs group, priority,
    /// trigger and route while masked, clears the stale edge latch and proves
    /// every field by readback after bounded GICD completion. A level line
    /// that is already asserted may legitimately remain pending; servicing it
    /// is the device driver's first act before publication.
    @_semantics("tarwin.context.any")
    public func installMasked(
      on distributor: borrowing ArmGICDistributorMMIO,
      affinity: ArmGICAffinity,
      mode: ArmGICSPIMode,
      registerWritePolls: UInt32
    ) -> Bool {
      guard let enabled = distributor.wiredSPIEnabled(interruptID), !enabled,
        let active = distributor.wiredSPIActive(interruptID), !active,
        let group = distributor.wiredSPIGroupState(interruptID),
        !group.group1, !group.modifier,
        distributor.wiredSPIPriority(interruptID) == 0,
        distributor.wiredSPITriggerIs(interruptID, .level),
        distributor.wiredSPIRouterValue(interruptID) == 0
      else { return false }
      guard distributor.assignWiredSPIToGroup1(interruptID),
        distributor.writeWiredSPIPriority(interruptID, priority),
        distributor.writeWiredSPITrigger(interruptID, trigger),
        distributor.routeWiredSPI(interruptID, affinity: affinity, mode: mode),
        distributor.setWiredSPIPending(interruptID, pending: false)
      else { return false }
      distributor.synchronize()
      guard armGICDistributorWritesSettled(distributor, polls: registerWritePolls),
        distributor.wiredSPIEnabled(interruptID) == false,
        distributor.wiredSPIActive(interruptID) == false,
        distributor.wiredSPIPriority(interruptID) == priority,
        distributor.wiredSPITriggerIs(interruptID, trigger),
        distributor.wiredSPIRouterValue(interruptID)
          == armGICRouterValue(affinity, mode: mode)
      else { return false }
      if trigger == .edge, distributor.wiredSPIPending(interruptID) != false { return false }
      return true
    }

    /// Mask this wire at the distributor. This is the controller half of the
    /// acknowledge/mask step and is valid in the interrupt handler.
    @_semantics("tarwin.context.any")
    public func mask(on distributor: borrowing ArmGICDistributorMMIO) {
      _ = distributor.setWiredSPIEnabled(interruptID, enabled: false)
    }

    /// Unmask this wire without touching its pending latch. Interrupt
    /// completion uses this exact operation: an edge that arrived while the
    /// wire was masked remains pending and is not dropped.
    @_semantics("tarwin.context.any")
    public func unmask(on distributor: borrowing ArmGICDistributorMMIO) {
      _ = distributor.setWiredSPIEnabled(interruptID, enabled: true)
    }

    /// Retarget an already installed wire. The composition masks it and
    /// accounts for any in-flight acknowledgement before changing the route;
    /// this primitive performs only the exact register update and readback.
    @_semantics("tarwin.context.any")
    public func retarget(
      on distributor: borrowing ArmGICDistributorMMIO,
      affinity: ArmGICAffinity,
      mode: ArmGICSPIMode,
      registerWritePolls: UInt32
    ) -> Bool {
      guard distributor.routeWiredSPI(interruptID, affinity: affinity, mode: mode) else {
        return false
      }
      distributor.synchronize()
      return armGICDistributorWritesSettled(distributor, polls: registerWritePolls)
        && distributor.wiredSPIRouterValue(interruptID) == armGICRouterValue(affinity, mode: mode)
    }
  }
#endif
