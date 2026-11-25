import TarwinObject

/// Link state of one display connector as the driver reports it (Tarwin.md
/// section 22.10). A protection level is family-neutral and ordered: a higher
/// number is a stronger negotiated protection. Level zero does not exist;
/// an unprotected link is `.unprotected`.
public enum GpuLinkState: Equatable {
  case disconnected
  case unprotected
  case authenticating
  case protected(level: UInt32)

  /// Strength used for downgrade detection. Only a completed negotiation
  /// carries strength; an authentication in progress protects nothing.
  var strength: UInt32 {
    if case .protected(let level) = self { return level }
    return 0
  }

  var wellFormed: Bool {
    if case .protected(let level) = self { return level != 0 }
    return true
  }
}

/// One reported change of a connector's link. The driver reports every
/// change; `downgraded` is true when the negotiated protection became weaker
/// since the last change a reader took.
public struct GpuLinkChange: Equatable {
  public let connector: UInt64
  public let state: GpuLinkState
  public let downgraded: Bool

  public init(connector: UInt64, state: GpuLinkState, downgraded: Bool) {
    self.connector = connector
    self.state = state
    self.downgraded = downgraded
  }
}

/// A path through which content could leave device-only memory.
public enum GpuContentPath: Equatable {
  /// A CPU mapping. `protectedMapping` is true only when the platform proved
  /// the mapping itself is inside the protected world.
  case cpuMapping(read: Bool, protectedMapping: Bool)
  case compression
  case swap
  case capture
  case debugging
}

public enum GpuProtectedContent {
  /// Protected memory is never CPU-readable through an unprotected mapping,
  /// compression, swap, capture or debugging path. Unprotected resources are
  /// not restricted by this rule; their own usage and entitlement checks
  /// apply elsewhere.
  public static func permits(_ path: GpuContentPath, resource: GpuResourceProof) -> Bool {
    guard resource.usage & GpuResourceUsage.protected != 0 else { return true }
    switch path {
    case .cpuMapping(let read, let protectedMapping): return !read || protectedMapping
    case .compression, .swap, .capture, .debugging: return false
    }
  }
}

/// Caller-owned storage of one connector.
public struct GpuConnectorSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var connector: UInt64 = 0
  internal var state = GpuLinkState.disconnected
  /// Advances whenever the negotiated protection becomes weaker.
  internal var protectionGeneration: UInt64 = 0
  internal var changePending = false
  internal var downgradePending = false

  public init() {}
}

/// Evidence that one protected presentation was admitted against one
/// connector's negotiated protection. It is valid for one use and only while
/// the connector has not downgraded since.
public struct GpuProtectedPresentationProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let resource: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let connector: UInt64
  public let requiredLevel: UInt32
  internal let protectionGeneration: UInt64
}

/// Per-connector output protection for one adapter. The driver reports link
/// state; the kernel side admits protected presentation only end to end: a
/// protected context, protected memory and a connector whose negotiated
/// protection is at least what the content requires. A downgrade fails new
/// protected presentation at once, invalidates every proof admitted before
/// it and is reported once. Lookup is a direct index plus generation, so the
/// cost does not depend on the number of connectors or on link history.
public struct GpuOutputProtectionRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1
  private static let tag: UInt64 = 0x9000_0000_0000_0000

  private let slots: UnsafeMutableBufferPointer<GpuConnectorSlot>
  private var freeHead: Int32 = -1
  public private(set) var count: Int = 0

  public init?(slots: UnsafeMutableBufferPointer<GpuConnectorSlot>) {
    guard !slots.isEmpty, slots.count <= 4096 else { return nil }
    for index in slots.indices {
      let slot = slots[index]
      guard !slot.live, slot.generation == 0, slot.device == 0, slot.slotEpoch == 0,
        slot.connector == 0, slot.state == .disconnected, slot.protectionGeneration == 0,
        !slot.changePending, !slot.downgradePending
      else { return nil }
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    freeHead = 0
  }

  private func unpack(_ ticket: UInt64) -> Int? {
    guard ticket & 0xf000_0000_0000_0000 == Self.tag else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == (ticket >> 12) & Self.maximumGeneration
    else { return nil }
    return index
  }

  /// Register one connector of a live adapter epoch. It starts disconnected.
  /// `connector` is the driver's nonzero connector identity, reported back in
  /// link changes; it is not authority.
  public mutating func register(adapter: GpuAdapterFacts, connector: UInt64) -> UInt64? {
    guard !adapter.replacing, connector != 0, freeHead >= 0 else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].device = adapter.device
    slots[index].slotEpoch = adapter.slotEpoch
    slots[index].connector = connector
    slots[index].state = .disconnected
    slots[index].protectionGeneration = 0
    slots[index].changePending = false
    slots[index].downgradePending = false
    count += 1
    return Self.tag | slots[index].generation << 12 | UInt64(index)
  }

  /// The driver's link report for one connector of its own device epoch. A
  /// report equal to the current state changes nothing. A weaker protection
  /// than before invalidates every outstanding protected presentation proof
  /// for this connector before the call returns.
  public mutating func report(
    _ ticket: UInt64, device: UInt64, slotEpoch: UInt64, state: GpuLinkState
  ) -> Bool {
    guard state.wellFormed, let index = unpack(ticket), slots[index].device == device,
      slots[index].slotEpoch == slotEpoch
    else { return false }
    let old = slots[index].state
    guard old != state else { return true }
    if state.strength < old.strength {
      slots[index].protectionGeneration &+= 1
      slots[index].downgradePending = true
    }
    slots[index].state = state
    slots[index].changePending = true
    return true
  }

  public func state(_ ticket: UInt64) -> GpuLinkState? {
    guard let index = unpack(ticket) else { return nil }
    return slots[index].state
  }

  /// Take the pending change report of one connector, once. Several changes
  /// between two reads fold into the latest state; a downgrade anywhere among
  /// them is preserved in the report.
  public mutating func takeChange(_ ticket: UInt64) -> GpuLinkChange? {
    guard let index = unpack(ticket), slots[index].changePending else { return nil }
    let change = GpuLinkChange(
      connector: slots[index].connector, state: slots[index].state,
      downgraded: slots[index].downgradePending)
    slots[index].changePending = false
    slots[index].downgradePending = false
    return change
  }

  /// Admit one protected presentation. Every part of the path is required:
  /// the context was created with the protected class, the process still
  /// holds render and protected authority, the image is protected memory of
  /// this exact context that may be scanned out or copied to scanout, and the
  /// connector currently negotiates at least `requiredLevel`.
  public func admit(
    connector ticket: UInt64, context: GpuContextProof, resource: GpuResourceProof,
    requiredLevel: UInt32, client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuProtectedPresentationProof? {
    let operations = GpuOperationClass.render | GpuOperationClass.protected
    guard requiredLevel != 0, let index = unpack(ticket),
      context.permits(operations), context.process == client.member,
      GpuOperationClass.liveAndPermitted(operations, client: client, tree: tree),
      resource.process == context.process, resource.context == context.context,
      resource.device == context.device, resource.slotEpoch == context.slotEpoch,
      resource.usage & GpuResourceUsage.protected != 0,
      resource.usage & (GpuResourceUsage.scanout | GpuResourceUsage.blitSource) != 0,
      resource.operations & operations == operations,
      slots[index].device == context.device, slots[index].slotEpoch == context.slotEpoch,
      slots[index].state.strength >= requiredLevel
    else { return nil }
    return GpuProtectedPresentationProof(
      process: context.process, context: context.context, resource: resource.resource,
      device: context.device, slotEpoch: context.slotEpoch, connector: ticket,
      requiredLevel: requiredLevel,
      protectionGeneration: slots[index].protectionGeneration)
  }

  /// Checked again immediately before the image reaches the link (copy to
  /// scanout storage, latch). False after any downgrade since admission, even
  /// when the link has since renegotiated: the frame was admitted against a
  /// negotiation that no longer exists and fails explicitly.
  public func stillProtected(_ proof: GpuProtectedPresentationProof) -> Bool {
    guard let index = unpack(proof.connector) else { return false }
    return slots[index].device == proof.device && slots[index].slotEpoch == proof.slotEpoch
      && slots[index].protectionGeneration == proof.protectionGeneration
      && slots[index].state.strength >= proof.requiredLevel
  }

  /// Remove a connector after its scanout uses drained. A removed ticket is
  /// never resolved again.
  public mutating func remove(_ ticket: UInt64, scanoutDrained: () -> Bool) -> Bool {
    guard let index = unpack(ticket), scanoutDrained() else { return false }
    let generation = slots[index].generation
    slots[index] = GpuConnectorSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return true
  }
}
