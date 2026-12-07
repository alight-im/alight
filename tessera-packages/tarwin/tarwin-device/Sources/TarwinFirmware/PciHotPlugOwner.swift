// Composition of one PCI Express hot-plug port's owner (Tarwin.md §19.1):
// slot control, post-arrival resource assignment and complete machine
// inventory construction as one serialized evidence path.
//
// The register state machine and the address allocator already have their
// own precise boundaries. This file joins them without taking authority away
// from the kernel: the owner produces a complete inventory; admission
// freezing, registry staging and teardown remain the kernel publication
// boundary's work. The owner never sleeps and never performs driver removal
// itself.

import TarwinDevice

/// Mediated configuration access of one PCI hot-plug owner.
///
/// `PciEnumerationAccess` names dword configuration access because bus
/// enumeration is dword-sized. Slot control is not: Slot Control and the
/// RW1C Slot Status half-word have independent write semantics, so the
/// platform endpoint must also provide an exact 16-bit configuration write.
/// Implementations are reference endpoints because the slot controller and
/// the enumeration pass intentionally share one mediated transaction
/// authority. `AnyObject` is an ownership requirement, not permission to
/// allocate in an access method.
///
/// All methods are synchronous, naturally aligned configuration operations.
/// A read of a function that does not complete answers `0xffff_ffff`, as PCI
/// enumeration already requires. The caller serializes every method with the
/// machine's hotplug/configuration lock.
public protocol PciHotPlugAccess: PciEnumerationAccess, AnyObject {
  /// The monotonic clock used by the slot state machine, in nanoseconds.
  func hotPlugNow() -> UInt64
  /// One exact 16-bit configuration write. Read-modify-write of the
  /// containing dword is not a conforming implementation for offsets whose
  /// other half is RW1C or otherwise write-sensitive.
  func write16(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt16)
}

extension PciHotPlugAccess {
  /// Dword read through this reference endpoint. The variable copy is only
  /// the class reference; it does not fork endpoint state.
  public func hotPlugRead32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    var access = self
    return access.read32(segment: segment, requester: requester, offset: offset)
  }

  /// Dword write through this reference endpoint.
  public func hotPlugWrite32(
    segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32
  ) {
    var access = self
    access.write32(segment: segment, requester: requester, offset: offset, value: value)
  }
}

/// The `PciResetBus` view of one hot-plug port over `PciHotPlugAccess`.
///
/// `.bridge` is the port itself. `.function` is function 0 of the bus
/// currently written in the port's Secondary Bus Number field, exactly the
/// addressing contract `PciHotPlugSlot` states. A completion of all ones is
/// converted to nil because `PciResetBus` distinguishes absence from a real
/// register value.
public struct PciHotPlugConfigAccess<Access: PciHotPlugAccess>: PciResetBus {
  public let access: Access
  public let segment: UInt16
  public let port: UInt16

  public init(access: Access, segment: UInt16, port: UInt16) {
    self.access = access
    self.segment = segment
    self.port = port
  }

  public func now() -> UInt64 { access.hotPlugNow() }

  private var functionZero: UInt16 {
    let buses = access.hotPlugRead32(segment: segment, requester: port, offset: 0x18)
    let secondary = UInt16((buses >> 8) & 0xff)
    return secondary << 8
  }

  private func requester(_ target: PciResetTarget) -> UInt16 {
    switch target {
    case .bridge: port
    case .function: functionZero
    }
  }

  public mutating func read32(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
    let value = access.hotPlugRead32(
      segment: segment, requester: requester(target), offset: offset)
    return value == 0xffff_ffff ? nil : value
  }

  public mutating func write32(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32) {
    access.hotPlugWrite32(
      segment: segment, requester: requester(target), offset: offset, value: value)
  }

  public mutating func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16) {
    access.write16(segment: segment, requester: requester(target), offset: offset, value: value)
  }
}

/// The firmware and topology input needed to construct the complete machine
/// inventory after a hot-plug event.
///
/// These values are machine evidence, not per-event answers. `hosts` must
/// describe every PCI host in the machine and `firmware` every firmware
/// device, because registry reconciliation is a complete-machine comparison.
/// Passing a subtree here would make the rest of the machine disappear. The
/// owner stores the input by value; callers update it only by constructing a
/// new owner when firmware evidence itself is replaced.
public struct PciHotPlugMachineInput: Sendable {
  public var firmware: [MachineFirmwareDevice]
  public var hosts: [MachinePciHost]
  public var routing: [UInt64: MachinePciRouting]
  public var reserved: [DeviceRange]
  public var deviceTreeIommus: FirmwareIommuSet?
  public var limit: Int

  public init(
    firmware: [MachineFirmwareDevice], hosts: [MachinePciHost],
    routing: [UInt64: MachinePciRouting] = [:], reserved: [DeviceRange] = [],
    deviceTreeIommus: FirmwareIommuSet? = nil,
    limit: Int = HardwareRegistry.maximumLimit
  ) {
    self.firmware = firmware
    self.hosts = hosts
    self.routing = routing
    self.reserved = reserved
    self.deviceTreeIommus = deviceTreeIommus
    self.limit = limit
  }
}

/// One complete inventory produced after the slot owner's hardware event.
public struct PciHotPlugInventoryPublication: Equatable {
  /// The slot event whose evidence caused this publication.
  public let event: PciHotPlugEvent
  /// The exact address assignment performed after arrival. Removal needs no
  /// assignment and therefore carries nil.
  public let assignment: PciHotPlugAssignment?
  /// The complete parent-first machine inventory. This is publication
  /// evidence only: the kernel still owns admission freezing, staging and
  /// restart-aware commit.
  public let inventory: MachineInventory
  /// The port's downstream bus window captured at the generation boundary
  /// of this event: after arrival resource assignment, or before the slot
  /// service that reported a removal could power the hierarchy down or
  /// rewrite its bus numbers. The kernel hot-plug publication buffer uses
  /// it for replacement-generation evidence; nil means no representable
  /// downstream hierarchy existed at that boundary.
  public let downstreamWindow: PciHotPlugDownstreamWindow?

  public init(
    event: PciHotPlugEvent, assignment: PciHotPlugAssignment?, inventory: MachineInventory,
    downstreamWindow: PciHotPlugDownstreamWindow?
  ) {
    self.event = event
    self.assignment = assignment
    self.inventory = inventory
    self.downstreamWindow = downstreamWindow
  }
}

/// What one serialized service call of a hot-plug port owner produced.
public enum PciHotPlugOwnerOutcome: Equatable {
  /// The slot state machine had no event for the registry owner.
  case none
  /// The attention button or software eject committed to orderly removal.
  /// DeviceKit must stop the driver and then call `release`; no inventory is
  /// published merely because removal was requested.
  case removalRequested
  /// The slot failed before a new card became trustworthy enumeration
  /// evidence. No inventory is synthesized from a failed arrival.
  case failed(PciHotPlugFault)
  /// Address assignment and complete-machine enumeration both finished.
  case published(PciHotPlugInventoryPublication)
  /// Resource assignment failed before enumeration. `.noCard` means the card
  /// disappeared between arrival and assignment; the next slot service that
  /// observes the loss publishes that removal. The other cases are exact
  /// composition or topology evidence failures.
  case assignmentFailed(PciHotPlugAssignmentError)
  /// Complete-machine enumeration refused its evidence. Nothing is staged;
  /// the kernel's publication boundary keeps admission frozen until a
  /// repaired inventory is offered.
  case enumerationFailed(MachineEnumerationError, event: PciHotPlugEvent)
}

/// The serialized owner of one PCI Express hot-plug port.
///
/// This type closes the composition gap between three mechanisms that are
/// incorrect when used independently:
///
/// 1. `PciHotPlugSlot` decides when a physical slot event is real;
/// 2. `assignHotPluggedBars` gives a newly arrived hierarchy exact bus
///    resources inside firmware-reserved windows; and
/// 3. `enumerateMachine` constructs the complete inventory the kernel must
///    stage.
///
/// Arrival performs all three in that order in one serialized service call.
/// Orderly or surprise removal performs complete enumeration without first
/// touching the departed card. Removal requests are returned to DeviceKit;
/// the owner powers the slot down only when `release` is called after the
/// driver stop path has finished.
///
/// The owner is deliberately not the kernel registry boundary. Its caller
/// still invokes `KernelDeviceSpace.publishHotplug` with admission frozen —
/// the DMA/doorbell-aware overload on a machine whose slots carry those
/// objects — and copies the returned publication into that boundary's
/// caller-pinned fixed buffers. In the kernel the enumeration closure must be
/// bounded to the publication call; this owner is the cold machine-composition
/// object that makes the correct sequence available to that closure.
///
/// `Access` is a reference endpoint because the slot and enumeration accesses
/// must be the same mediated authority. Serialize the whole owner with the
/// hotplug/configuration lock. Methods do not sleep; enumeration and resource
/// assignment are bounded by PCI topology and by `input.limit`.
public struct PciHotPlugPortOwner<Access: PciHotPlugAccess>: ~Copyable {
  public let access: Access
  public let segment: UInt16
  public let port: UInt16
  public let granule: UInt64
  public let input: PciHotPlugMachineInput
  private var slot: PciHotPlugSlot<PciHotPlugConfigAccess<Access>>

  /// Construct the owner from long-lived enumeration facts for the port.
  /// Nil when no host in `input` covers the bus on which `port` itself
  /// resides: such an inventory could never represent the port hierarchy
  /// completely and must not be published as machine truth.
  public init?(
    access: Access, segment: UInt16, port: UInt16, facts: PciHotPlugSlotFacts,
    input: PciHotPlugMachineInput, granule: UInt64 = 4096
  ) {
    let portBus = UInt8(truncatingIfNeeded: port >> 8)
    guard input.hosts.contains(where: {
      $0.segment == segment && $0.firstBus <= portBus && portBus <= $0.lastBus
    }) else { return nil }
    self.access = access
    self.segment = segment
    self.port = port
    self.granule = granule
    self.input = input
    self.slot = PciHotPlugSlot(
      bus: PciHotPlugConfigAccess(access: access, segment: segment, port: port), facts: facts)
  }

  /// The slot controller's externally visible phase.
  public var phase: PciHotPlugSlot<PciHotPlugConfigAccess<Access>>.Phase { slot.phase }

  /// When `service` must run if no port interrupt arrives first.
  public var wake: UInt64? { slot.wake }

  /// The downstream bus window of the port as its Secondary/Subordinate Bus
  /// Number registers currently bound it, for the replacement-generation
  /// rule of `KernelHotplugInventory.markReplaced`. Read it under the same
  /// serialized service as the event being published: after arrival
  /// assignment it is the new hierarchy, and a removal publication must
  /// capture it before slot power release or re-enumeration rewrites the
  /// registers. Nil when the registers describe no enumerated card or the
  /// port does not complete the read — both correct publication evidence for
  /// a removal, because no trustworthy downstream hierarchy survives to need
  /// a generation boundary.
  public func downstreamWindow() -> PciHotPlugDownstreamWindow? {
    let buses = access.hotPlugRead32(segment: segment, requester: port, offset: 0x18)
    // This access layer reports configuration non-completion as all ones,
    // PCI enumeration's absence convention. That value is not accepted as a
    // programmed bus window, because a vanished or inaccessible port must not
    // manufacture replacement evidence for bus 255.
    guard buses != 0xffff_ffff else { return nil }
    return PciHotPlugDownstreamWindow(
      segment: segment,
      secondary: UInt8(truncatingIfNeeded: buses >> 8),
      subordinate: UInt8(truncatingIfNeeded: buses >> 16))
  }

  /// Take the slot over and enable its events. False when the port did not
  /// answer. No inventory is published by adoption itself: a card firmware
  /// left running is already part of the boot inventory, while a card being
  /// brought up is published when the slot reports `arrived`.
  public mutating func start() -> Bool { slot.start() }

  /// Stop listening to the slot without changing card power.
  public mutating func quiesce() { slot.quiesce() }

  /// Complete the orderly removal handshake after DeviceKit has stopped the
  /// card's driver. True only when the slot was waiting for this exact edge.
  public mutating func release() -> Bool { slot.release() }

  /// Ask for orderly removal as software. True means DeviceKit must stop the
  /// driver and then call `release`.
  public mutating func eject() -> Bool { slot.eject() }

  private func enumerate(
    event: PciHotPlugEvent, assignment: PciHotPlugAssignment?,
    downstreamWindow: PciHotPlugDownstreamWindow?,
    access: inout Access, stableIdentity: ([UInt8]) -> StableDeviceID?
  ) -> PciHotPlugOwnerOutcome {
    do throws(MachineEnumerationError) {
      let inventory = try enumerateMachine(
        firmware: input.firmware, hosts: input.hosts, routing: input.routing,
        reserved: input.reserved, deviceTreeIommus: input.deviceTreeIommus,
        limit: input.limit, access: &access, stableIdentity: stableIdentity)
      return .published(
        PciHotPlugInventoryPublication(
          event: event, assignment: assignment, inventory: inventory,
          downstreamWindow: downstreamWindow))
    } catch {
      return .enumerationFailed(error, event: event)
    }
  }

  /// Advance the slot once and perform the publication work of the event it
  /// returns. Call on the port interrupt and at `wake`, then again while the
  /// outcome is not `.none`, matching `PciHotPlugSlot.service`'s one-event-
  /// per-call rule.
  ///
  /// The stable-identity closure is the machine identity owner's unchanged
  /// derivation. It is passed on every call rather than stored so identity
  /// rotation or replacement of the identity owner cannot make old hardware
  /// generations and new publications use different salts by accident.
  public mutating func service(
    stableIdentity: ([UInt8]) -> StableDeviceID?
  ) -> PciHotPlugOwnerOutcome {
    // Removal evidence must be captured before the slot state machine acts on
    // the event: the same service call may power the hierarchy down, and a
    // later bridge re-enumeration may rewrite the bus window. Arrival uses
    // the post-assignment window below instead, because the pre-arrival
    // window can describe an empty or stale hierarchy.
    let removalBoundaryWindow = downstreamWindow()
    let event = slot.service()
    switch event {
    case .none:
      return .none
    case .removalRequested:
      return .removalRequested
    case .failed(let fault):
      return .failed(fault)
    case .arrived:
      var access = self.access
      switch assignHotPluggedBars(
        segment: segment, port: port, granule: granule, access: &access)
      {
      case .failure(let error):
        return .assignmentFailed(error)
      case .success(let assignment):
        return enumerate(
          event: event, assignment: assignment, downstreamWindow: downstreamWindow(),
          access: &access, stableIdentity: stableIdentity)
      }
    case .removed:
      var access = self.access
      return enumerate(
        event: event, assignment: nil, downstreamWindow: removalBoundaryWindow,
        access: &access, stableIdentity: stableIdentity)
    }
  }
}
