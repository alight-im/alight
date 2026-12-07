import TarwinObject

/// KMetal operation classes whose use is independently entitled. The bit
/// positions in the upper half of Tarwin's effective entitlement word are
/// kernel-internal and follow the order of the GPU entitlement table of Tarwin.md section 25.4.
public enum GpuOperationClass {
  public static let render: UInt64 = 1 << 0
  public static let compute: UInt64 = 1 << 1
  public static let videoDecode: UInt64 = 1 << 2
  public static let videoEncode: UInt64 = 1 << 3
  public static let protected: UInt64 = 1 << 4
  public static let lowLatencyPresent: UInt64 = 1 << 5
  public static let performance: UInt64 = 1 << 6
  public static let validMask: UInt64 = (1 << 7) - 1

  private static func entitlementIndex(_ operation: UInt64) -> UInt32? {
    switch operation {
    case render: return 0
    case compute: return 1
    case videoDecode: return 2
    case videoEncode: return 3
    case protected: return 4
    case lowLatencyPresent: return 5
    case performance: return 6
    default: return nil
    }
  }

  /// Every requested class contributes its own entitlement. A zero or
  /// unknown request is invalid so an integration cannot omit the query.
  public static func entitlementMask(forOperations operations: UInt64) -> UInt64? {
    guard operations != 0, operations & ~validMask == 0 else { return nil }
    var result: UInt64 = 0
    var bit: UInt64 = 1
    while bit < (1 << 7) {
      if operations & bit != 0 {
        guard let index = entitlementIndex(bit), let entitlement = TarwinEntitlement.kmetal(index)
        else { return nil }
        result |= entitlement
      }
      bit <<= 1
    }
    return result
  }

  /// The current executable/job entitlement intersection for one exact
  /// process. Job ceilings can tighten after context creation, so this query
  /// is repeated at every use rather than treating a creation-time mask or a
  /// copied proof as continuing authority.
  public static func currentlyPermitted(
    _ operations: UInt64, client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> Bool {
    guard let mask = entitlementMask(forOperations: operations) else { return false }
    return client.permitsEntitlement(mask, tree: tree)
  }

  static func liveAndPermitted(
    _ operations: UInt64, client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> Bool {
    guard currentlyPermitted(operations, client: client, tree: tree),
      tree.returnGate(client.member) != .terminate
    else { return false }
    switch client.phase {
    case .created, .running, .suspended: return true
    case .stopping, .cleaning, .terminated: return false
    }
  }
}

/// Trusted adapter facts supplied by the device registry at context setup.
/// `device` is the kernel slot identity used by memory, queue and translation
/// composition; `adapter` is the driver/registry object for counters and
/// family state. Capability bits are family-private, but a client-required
/// bit must be present before the context is published.
public struct GpuAdapterFacts: Equatable {
  public let adapter: UInt64, device: UInt64, slotEpoch: UInt64
  public let supportedOperations: UInt64
  public let capabilities: UInt64
  public let replacing: Bool

  public init?(
    adapter: UInt64, device: UInt64, slotEpoch: UInt64,
    supportedOperations: UInt64, capabilities: UInt64, replacing: Bool
  ) {
    guard adapter != 0, device != 0, slotEpoch != 0,
      supportedOperations != 0,
      supportedOperations & ~GpuOperationClass.validMask == 0
    else { return nil }
    self.adapter = adapter
    self.device = device
    self.slotEpoch = slotEpoch
    self.supportedOperations = supportedOperations
    self.capabilities = capabilities
    self.replacing = replacing
  }
}

/// A non-owning snapshot of one live context. Object-local identifiers are
/// resolved against this proof and the registry lifetime, never numerically.
public struct GpuContextProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let adapter: UInt64, device: UInt64, slotEpoch: UInt64
  public let operations: UInt64
  public let effectiveEntitlements: UInt64

  public func permits(_ operations: UInt64) -> Bool {
    operations != 0 && operations & ~GpuOperationClass.validMask == 0
      && self.operations & operations == operations
  }
}

/// Fixed caller-owned storage for one registry slot. The registry owns its
/// intrusive free link; all other fields are meaningful only while live.
public struct GpuContextSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var process: ProcessKey?
  internal var adapter: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var effectiveEntitlements: UInt64 = 0

  public init() {}
}

/// Allocation-free context registry. Creation and exact removal use the
/// intrusive free list in constant time. Lookup is direct-index plus
/// generation, so cost is independent of other processes, adapters and
/// retired history. Device reset does not rewrite every context: callers pass
/// the device's current slot epoch to `proof`, and every old-epoch proof is
/// invalid before it can affect a replacement context.
public struct GpuContextRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1

  private let slots: UnsafeMutableBufferPointer<GpuContextSlot>
  private var freeHead: Int32 = -1
  public private(set) var count: Int = 0

  public init?(slots: UnsafeMutableBufferPointer<GpuContextSlot>) {
    guard !slots.isEmpty, slots.count <= 4096 else { return nil }
    for index in slots.indices {
      let slot = slots[index]
      guard !slot.live, slot.generation == 0, slot.process == nil,
        slot.adapter == 0, slot.device == 0, slot.slotEpoch == 0,
        slot.operations == 0, slot.effectiveEntitlements == 0
      else { return nil }
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    freeHead = 0
  }

  private static func ticket(generation: UInt64, index: Int) -> UInt64 {
    0x5000_0000_0000_0000 | generation << 12 | UInt64(index)
  }

  private func unpack(_ ticket: UInt64) -> (index: Int, generation: UInt64)? {
    guard ticket != 0, ticket & 0xf000_0000_0000_0000 == 0x5000_0000_0000_0000
    else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < slots.count else { return nil }
    return (index, (ticket >> 12) & Self.maximumGeneration)
  }

  /// Create a context for one authenticated process and adapter. The kernel
  /// entitlement input is the process's signed-executable bits intersected
  /// with its job ceiling by `ProcessExecution`; no numerical process ID or
  /// client assertion is consulted. Creation fails for a replacement slot,
  /// unsupported operation or feature, dead process, missing entitlement or
  /// exhausted fixed storage without publishing partial state.
  public mutating func create(
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    adapter: GpuAdapterFacts,
    operations: UInt64,
    requiredFeatures: UInt64 = 0
  ) -> GpuContextProof? {
    guard !adapter.replacing,
      operations != 0, operations & ~GpuOperationClass.validMask == 0,
      adapter.supportedOperations & operations == operations,
      adapter.capabilities & requiredFeatures == requiredFeatures,
      GpuOperationClass.liveAndPermitted(operations, client: client, tree: tree)
    else { return nil }
    guard freeHead >= 0, let effective = client.effectiveEntitlements(tree: tree) else {
      return nil
    }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].process = client.member
    slots[index].adapter = adapter.adapter
    slots[index].device = adapter.device
    slots[index].slotEpoch = adapter.slotEpoch
    slots[index].operations = operations
    slots[index].effectiveEntitlements = effective
    count += 1
    return GpuContextProof(
      process: client.member, context: Self.ticket(generation: slots[index].generation, index: index),
      adapter: adapter.adapter, device: adapter.device, slotEpoch: adapter.slotEpoch,
      operations: operations, effectiveEntitlements: effective)
  }

  /// Resolve one exact live context ticket for one use. Passing the device's
  /// current epoch is mandatory: reset, restart and removal advance that
  /// epoch, so a stale ticket cannot be used against replacement state even
  /// before its storage is drained. `requiredOperations` re-checks both the
  /// context's admitted class mask and the process's current executable/job
  /// entitlement intersection; a proof must never be cached as continuing
  /// entitlement authority because a job ceiling can tighten afterwards.
  public func proof(
    for ticket: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    device: UInt64,
    slotEpoch currentEpoch: UInt64,
    requiredOperations: UInt64
  ) -> GpuContextProof? {
    guard requiredOperations != 0,
      requiredOperations & ~GpuOperationClass.validMask == 0,
      GpuOperationClass.liveAndPermitted(requiredOperations, client: client, tree: tree),
      let unpacked = unpack(ticket),
      let effective = client.effectiveEntitlements(tree: tree)
    else { return nil }
    let slot = slots[unpacked.index]
    guard slot.live, slot.generation == unpacked.generation,
      slot.process == client.member, slot.device == device, slot.slotEpoch == currentEpoch,
      slot.operations & requiredOperations == requiredOperations
    else { return nil }
    return GpuContextProof(
      process: client.member, context: ticket, adapter: slot.adapter, device: device,
      slotEpoch: currentEpoch, operations: slot.operations,
      effectiveEntitlements: effective)
  }

  /// Exact removal happens only after positive drain evidence for commands,
  /// translations, mappings, scanout uses and object registry references. A
  /// false answer leaves the context live; a removed generation is never
  /// resurrected. Slots whose tag space would wrap retire permanently rather
  /// than reusing a ticket. The evidence callback is not polled for a
  /// malformed, stale or already removed ticket: drain evidence belongs only
  /// to the exact live generation it would retire.
  public mutating func remove(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    guard let unpacked = unpack(ticket) else { return false }
    let index = unpacked.index
    guard slots[index].live, slots[index].generation == unpacked.generation,
      referencesDrained()
    else { return false }
    slots[index].live = false
    slots[index].process = nil
    slots[index].adapter = 0
    slots[index].device = 0
    slots[index].slotEpoch = 0
    slots[index].operations = 0
    slots[index].effectiveEntitlements = 0
    count -= 1
    if slots[index].generation < Self.maximumGeneration {
      slots[index].generation += 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return true
  }
}
