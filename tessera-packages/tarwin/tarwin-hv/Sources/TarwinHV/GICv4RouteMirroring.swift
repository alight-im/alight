// §23.4 reconciliation of guest ITS translations with physical direct routes.
//
// `VGicv3ITS` owns the guest-visible translation lifecycle and
// `GICv4DirectRoutes` owns physical route keys. Nothing between them may
// drift: a translation hardware still injects after the guest discarded it
// delivers interrupts the virtual model no longer owes, and a translation
// mirrored nowhere forces the host interrupt path to guess which lane owns
// delivery. This type is the serialized reconciliation boundary that keeps
// the two coherent. It is deliberately stateless about translations: the
// machine composition reads the authoritative virtual state after every
// virtual ITS command batch and asks this mirror to make the physical side
// exact for the affected keys, because reconciliation keyed on desired state
// is idempotent where command-event mirroring is not — a retry after a
// clean publication refusal converges instead of duplicating commands.
//
// The lane decision itself is `gicv4Route`: direct injection is a
// performance preference, never a correctness requirement. Correctness is
// that exactly one lane delivers each interrupt. A clean refusal therefore
// never corrupts anything — the lane the route table still shows remains
// the exact one — while lost completion evidence quarantines the key and
// neither lane may deliver, because hardware may or may not still inject.
//
// Physical keys are assignment evidence. The composition supplies the
// physical device/event pair a virtual interrupt source is bound to; the
// mirror never invents one and never outlives the binding, so assignment
// teardown reconciles every event of the device before the binding is
// dropped.

/// The coherence outcome of reconciling one virtual interrupt source.
public enum GICv4RouteMirrorOutcome: Equatable {
  /// The physical mirror now matches the virtual translation's desired
  /// lane: a proven direct route exists exactly when one is wanted.
  case coherent
  /// A clean refusal stopped the transition short of the desired lane.
  /// Nothing became inconsistent: the lane the route table currently shows
  /// (direct while a route record exists, software otherwise) remains the
  /// exact single delivery lane, and repeating the reconciliation after the
  /// physical command queue drains converges without any additional repair.
  case retryPending
  /// Completion evidence was lost for this key. Hardware may or may not
  /// still inject it, so neither lane may deliver and the machine's
  /// direct-injection recovery boundary owns what happens next.
  case inconsistent
}

/// The serialized reconciliation policy binding one machine's virtual
/// translations to its physical route table. Values of this type are cheap
/// evidence carriers; the mutable ownership stays in `GICv4DirectRoutes`
/// and the physical coordinator, both passed at each operation so the
/// machine's serialization boundary remains explicit.
public struct GICv4RouteMirror {
  public let capabilities: GICv4Capabilities?
  /// The vLPI identifier width of the machine's vPE tables, fixed when the
  /// machine owner chose those tables. Construction refuses a width the
  /// architectural VMAPP form cannot encode so no operation of the mirror
  /// can ever produce an invalid-width command.
  public let tableBits: UInt8

  public init?(capabilities: GICv4Capabilities?, tableBits: UInt8) {
    guard tableBits >= 14 && tableBits <= 32 else { return nil }
    self.capabilities = capabilities
    self.tableBits = tableBits
  }

  private func desiredDirect(
    translation: VGicItsTranslation?, assigned: Bool, vpe: GICv4Vpe?
  ) -> Bool {
    guard let translation, let vpe, vpe.residency != .unmapped else { return false }
    return gicv4Route(
      capabilities: capabilities, assignedDevice: assigned, vpeMapped: true,
      translation: translation, tableBits: tableBits) == .direct
  }

  /// Reconcile the physical mirroring of one virtual interrupt source.
  ///
  /// `translation` is the current authoritative virtual translation of the
  /// source, or nil when the source is unmapped, discarded or targetless.
  /// `physicalDevice`/`physicalEvent` are the assignment binding of the
  /// source, or nil when its device is not assigned to this machine; the
  /// binding must be stable for the assignment's lifetime because the route
  /// table keys on it. `vpeSlot` and `vpe` are the machine slot and live
  /// snapshot of the target vCPU's vPE; pass nil for both when that vCPU
  /// has no vPE. A negative slot is not valid target evidence and is
  /// treated as the absence of a usable vPE rather than as a direct target.
  ///
  /// Retargeting with the same vLPI uses VMOVI; a changed vLPI cannot be
  /// retargeted architecturally, so the old route is discarded and the new
  /// one mapped. That mirrors the virtual operation exactly: a rewritten
  /// virtual translation does not carry the old pending state either.
  public func reconcile<Queue: GICv4PhysicalCommandQueue>(
    translation: VGicItsTranslation?,
    physicalDevice: UInt32?, physicalEvent: UInt32?,
    vpeSlot: Int?, vpe: GICv4Vpe?,
    routes: inout GICv4DirectRoutes,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> GICv4RouteMirrorOutcome {
    guard let physicalDevice, let physicalEvent else { return .coherent }
    let validTargetEvidence: Bool = if let vpeSlot {
      vpeSlot >= 0 && UInt64(vpeSlot) <= UInt64(UInt32.max)
    } else { false }
    let target = validTargetEvidence ? vpeSlot : nil
    let direct = desiredDirect(
      translation: translation, assigned: true, vpe: validTargetEvidence ? vpe : nil)
    guard let existing = routes.route(device: physicalDevice, event: physicalEvent) else {
      // No physical ownership for this key. Software delivery is exact as
      // it stands; only a wanted direct route needs a transaction.
      guard direct, let translation, let slot = target, let vpe else { return .coherent }
      switch routes.mapRoute(
        device: physicalDevice, event: physicalEvent, vpeSlot: slot, vpe: vpe,
        intid: translation.intid, tableBits: tableBits, coordinator: &coordinator)
      {
      case .mapped: return .coherent
      case .quarantined: return .inconsistent
      // A clean refusal publishes nothing, so the software lane remains
      // exact; capacity and target aliases converge only after other
      // reconciliation, which the same retry reaches.
      case .rejected, .full, .targetInUse, .invalid, .duplicate: return .retryPending
      }
    }

    // A quarantined key is unknown hardware state regardless of what the
    // virtual side now wants; reconciliation may not touch it.
    guard existing.state == .direct else { return .inconsistent }

    guard direct, let translation, let slot = target, let vpe else {
      // Software is wanted but hardware still owns the route.
      return discardExisting(
        physicalDevice: physicalDevice, physicalEvent: physicalEvent,
        routes: &routes, coordinator: &coordinator)
    }

    if existing.vpeID == vpe.id, existing.intid == translation.intid {
      // The machine slot is stable for the lifetime of a vPE, so matching
      // hardware identity and vLPI is the complete coherence test.
      return .coherent
    }
    if existing.intid == translation.intid {
      switch routes.moveRoute(
        device: physicalDevice, event: physicalEvent, vpeSlot: slot, vpe: vpe,
        coordinator: &coordinator)
      {
      case .moved: return .coherent
      case .quarantined: return .inconsistent
      case .rejected, .missing, .invalid, .targetInUse: return .retryPending
      }
    }
    // A changed vLPI cannot be retargeted: discard the stale route, then
    // map the desired one. The clean-refusal boundary leaves exactly one
    // lane in either order because the discard must complete before the
    // replacement is published.
    switch discardExisting(
      physicalDevice: physicalDevice, physicalEvent: physicalEvent,
      routes: &routes, coordinator: &coordinator)
    {
    case .coherent: break
    case .retryPending: return .retryPending
    case .inconsistent: return .inconsistent
    }
    switch routes.mapRoute(
      device: physicalDevice, event: physicalEvent, vpeSlot: slot, vpe: vpe,
      intid: translation.intid, tableBits: tableBits, coordinator: &coordinator)
    {
    case .mapped: return .coherent
    case .quarantined: return .inconsistent
    case .rejected, .full, .targetInUse, .invalid, .duplicate: return .retryPending
    }
  }

  private func discardExisting<Queue: GICv4PhysicalCommandQueue>(
    physicalDevice: UInt32, physicalEvent: UInt32,
    routes: inout GICv4DirectRoutes,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> GICv4RouteMirrorOutcome {
    switch routes.discardRoute(
      device: physicalDevice, event: physicalEvent, coordinator: &coordinator)
    {
    case .discarded, .missing: return .coherent
    case .quarantined: return .inconsistent
    // A clean refusal leaves the physical route published. That is wrong
    // end state but not corruption: delivery stays single-laned through
    // hardware until the retried discard completes, and a vLPI injected in
    // that window is one the guest already tolerates because real
    // retargeting hardware is never atomic either.
    case .rejected: return .retryPending
    }
  }

  /// The physical half of one guest configuration-cache invalidation, in
  /// the exact order the architecture requires: the newer byte must be
  /// visible in the vPE's physical configuration table before any hardware
  /// reload is ordered, because the reload reads that memory. False fails
  /// the virtual invalidation rather than letting hardware retain stale
  /// configuration.
  ///
  /// Publication is unconditional when the target vCPU has a vPE at all —
  /// not only while a direct route exists — because a route reconciled
  /// later must find the current byte already in the table it makes live.
  /// The invalidating transaction itself is needed only while hardware may
  /// have cached the byte, which is exactly while a direct route names this
  /// target interrupt. This lane is the redistributor-register form; on a
  /// machine whose redistributors lack direct LPI invalidation the caller
  /// uses the coordinator's physical ITS INV/VSYNC lane through
  /// `GICv4DirectRoutes.invalidateRoute` instead, with the same publication
  /// ordering.
  public func publishConfiguration<Memory: GICv4VpeConfigurationMemory>(
    intid: UInt32, configuration: VGicv3LpiConfigurationByte,
    table: GICv4VpeConfigurationTable, memory: inout Memory
  ) -> Bool {
    table.publish(intid: intid, configuration: configuration, memory: &memory)
  }

  /// The exact ordered transaction of one guest configuration-cache
  /// invalidation for a direct-injected target: publish the newer byte into
  /// the vPE's physical configuration table, then order the hardware reload
  /// of any route that may have cached the stale one. The order is not
  /// commutative — a reload ordered before publication rereads the stale
  /// byte it exists to drop — so the composition performs both halves
  /// through this one boundary rather than spacing them across separate
  /// evidence. False fails the virtual invalidation command; see the two
  /// halves for their individual contracts.
  public func synchronizeDirectRoute<Memory: GICv4VpeConfigurationMemory, Queue: GICv4PhysicalCommandQueue>(
    intid: UInt32, configuration: VGicv3LpiConfigurationByte,
    table: GICv4VpeConfigurationTable, memory: inout Memory, vpeSlot: Int,
    routes: inout GICv4DirectRoutes,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> Bool {
    guard publishConfiguration(intid: intid, configuration: configuration, table: table, memory: &memory)
    else { return false }
    return invalidateDirectRoute(
      vpeSlot: vpeSlot, intid: intid, routes: &routes, coordinator: &coordinator)
  }

  /// Invalidate the physical route of one target interrupt after its newer
  /// configuration byte has been published. True includes the case where no
  /// direct route exists for the target: software delivery reads the
  /// coherent virtual cache, so the physical invalidation is already a
  /// completed no-op. False means hardware may retain the stale byte; the
  /// virtual invalidation must fail rather than report a synchronization
  /// point that did not happen.
  public func invalidateDirectRoute<Queue: GICv4PhysicalCommandQueue>(
    vpeSlot: Int, intid: UInt32,
    routes: inout GICv4DirectRoutes,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> Bool {
    guard let route = routes.route(vpeSlot: vpeSlot, intid: intid) else { return true }
    guard route.state == .direct else { return false }
    switch routes.invalidateRoute(
      device: route.device, event: route.event, coordinator: &coordinator)
    {
    case .invalidated, .missing: return true
    case .rejected, .quarantined: return false
    }
  }

  /// Discard one physical route at assignment teardown, when the
  /// composition is about to drop the binding. Teardown is not a
  /// reconciliation against desired state — the desired end state is simply
  /// no hardware ownership — so the outcome collapses to whether the key is
  /// released. A clean refusal is retriable by repeating the teardown call;
  /// a quarantined key is never released by this lane and remains owned
  /// until the physical ITS reset boundary.
  public func discardRouteAtTeardown<Queue: GICv4PhysicalCommandQueue>(
    physicalDevice: UInt32, physicalEvent: UInt32,
    routes: inout GICv4DirectRoutes,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> Bool {
    switch routes.discardRoute(
      device: physicalDevice, event: physicalEvent, coordinator: &coordinator)
    {
    case .discarded, .missing: return true
    case .rejected, .quarantined: return false
    }
  }
}
