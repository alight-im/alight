import TarwinObject

/// Explicit video session operation class. Decode and encode are separate
/// operations because KMetal entitles them separately; neither is implied by
/// render, compute or a family codec capability.
public enum GpuVideoSessionKind: Equatable {
  case decode
  case encode

  public var operation: UInt64 {
    switch self {
    case .decode: return GpuOperationClass.videoDecode
    case .encode: return GpuOperationClass.videoEncode
    }
  }
}

/// Exact session geometry and format facts. Codec, profile, level and output
/// format values are family-verified identifiers: portable kernel validation
/// compares and retains them exactly but does not interpret their meaning.
/// The resolution range is part of admission, not a mutable client assertion.
public struct GpuVideoSessionDescriptor: Equatable {
  public let kind: GpuVideoSessionKind
  public let codec: UInt32, profile: UInt32, level: UInt32
  public let minWidth: UInt32, maxWidth: UInt32
  public let minHeight: UInt32, maxHeight: UInt32
  public let referenceCapacity: UInt32
  public let outputFormat: UInt32
  public let protected: Bool

  public init?(
    kind: GpuVideoSessionKind, codec: UInt32, profile: UInt32, level: UInt32,
    minWidth: UInt32, maxWidth: UInt32, minHeight: UInt32, maxHeight: UInt32,
    referenceCapacity: UInt32, outputFormat: UInt32, protected: Bool
  ) {
    guard codec != 0, profile != 0, level != 0, outputFormat != 0,
      minWidth != 0, minHeight != 0, minWidth <= maxWidth, minHeight <= maxHeight
    else { return nil }
    self.kind = kind
    self.codec = codec
    self.profile = profile
    self.level = level
    self.minWidth = minWidth
    self.maxWidth = maxWidth
    self.minHeight = minHeight
    self.maxHeight = maxHeight
    self.referenceCapacity = referenceCapacity
    self.outputFormat = outputFormat
    self.protected = protected
  }

  fileprivate var requiredOperations: UInt64 {
    kind.operation | (protected ? GpuOperationClass.protected : 0)
  }
}

/// Trusted family/adapter evidence for one exact requested session shape.
/// The family driver or platform capability database produces this proof from
/// hardware facts before calling the registry. `isolated` means the engine can
/// keep this session's memory, references and firmware state separated from
/// other clients; without it creation fails rather than emulating isolation.
public struct GpuVideoCapabilityProof: Equatable {
  public let kind: GpuVideoSessionKind
  public let codec: UInt32, profile: UInt32, level: UInt32
  public let minWidth: UInt32, maxWidth: UInt32
  public let minHeight: UInt32, maxHeight: UInt32
  public let referenceCapacity: UInt32
  public let outputFormat: UInt32
  public let isolated: Bool
  public let protectedPath: Bool

  public init?(
    kind: GpuVideoSessionKind, codec: UInt32, profile: UInt32, level: UInt32,
    minWidth: UInt32, maxWidth: UInt32, minHeight: UInt32, maxHeight: UInt32,
    referenceCapacity: UInt32, outputFormat: UInt32,
    isolated: Bool, protectedPath: Bool
  ) {
    guard codec != 0, profile != 0, level != 0, outputFormat != 0,
      minWidth != 0, minHeight != 0, minWidth <= maxWidth, minHeight <= maxHeight
    else { return nil }
    self.kind = kind
    self.codec = codec
    self.profile = profile
    self.level = level
    self.minWidth = minWidth
    self.maxWidth = maxWidth
    self.minHeight = minHeight
    self.maxHeight = maxHeight
    self.referenceCapacity = referenceCapacity
    self.outputFormat = outputFormat
    self.isolated = isolated
    self.protectedPath = protectedPath
  }

  public func admits(_ descriptor: GpuVideoSessionDescriptor) -> Bool {
    isolated && kind == descriptor.kind && codec == descriptor.codec
      && profile == descriptor.profile && level == descriptor.level && outputFormat == descriptor.outputFormat
      && descriptor.minWidth >= minWidth && descriptor.maxWidth <= maxWidth
      && descriptor.minHeight >= minHeight && descriptor.maxHeight <= maxHeight
      && descriptor.referenceCapacity <= referenceCapacity
      && (!descriptor.protected || protectedPath)
  }
}

/// Non-owning admission proof for one live video session. Command validation
/// resolves the session ticket again; this value is evidence for one use, not
/// a capability that survives reset, removal or tightened job entitlements.
public struct GpuVideoSessionProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let session: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let descriptor: GpuVideoSessionDescriptor
}

/// One caller-owned session registry slot. Tickets are direct index plus a
/// generation; payload fields are meaningful only while live.
public struct GpuVideoSessionSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var process: ProcessKey?
  internal var context: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var kind: GpuVideoSessionKind?
  internal var codec: UInt32 = 0
  internal var profile: UInt32 = 0
  internal var level: UInt32 = 0
  internal var minWidth: UInt32 = 0
  internal var maxWidth: UInt32 = 0
  internal var minHeight: UInt32 = 0
  internal var maxHeight: UInt32 = 0
  internal var referenceCapacity: UInt32 = 0
  internal var outputFormat: UInt32 = 0
  internal var protected = false

  public init() {}
}

/// Fixed allocation-free registry for explicit video sessions. The kernel
/// side proves context/epoch, current entitlement intersection, immutable
/// session shape, hardware isolation evidence and exact object/session
/// composition. It does not parse bitstreams, firmware commands or codec
/// payload; those remain family driver operations over explicit objects.
public struct GpuVideoSessionRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1
  private static let tag: UInt64 = 0x6000_0000_0000_0000

  private let slots: UnsafeMutableBufferPointer<GpuVideoSessionSlot>
  private var freeHead: Int32 = -1
  public private(set) var count: Int = 0

  public init?(slots: UnsafeMutableBufferPointer<GpuVideoSessionSlot>) {
    guard !slots.isEmpty, slots.count <= 4096 else { return nil }
    for index in slots.indices {
      let slot = slots[index]
      guard !slot.live, slot.generation == 0, slot.process == nil,
        slot.context == 0, slot.device == 0, slot.slotEpoch == 0,
        slot.kind == nil, slot.codec == 0, slot.profile == 0, slot.level == 0,
        slot.minWidth == 0, slot.maxWidth == 0, slot.minHeight == 0,
        slot.maxHeight == 0, slot.referenceCapacity == 0, slot.outputFormat == 0,
        !slot.protected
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
    tag | generation << 12 | UInt64(index)
  }

  private func unpack(_ ticket: UInt64) -> (index: Int, generation: UInt64)? {
    guard ticket != 0, ticket & 0xf000_0000_0000_0000 == Self.tag else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < slots.count else { return nil }
    return (index, (ticket >> 12) & Self.maximumGeneration)
  }

  private static func descriptor(
    kind: GpuVideoSessionKind, slot: GpuVideoSessionSlot
  ) -> GpuVideoSessionDescriptor? {
    GpuVideoSessionDescriptor(
      kind: kind, codec: slot.codec, profile: slot.profile, level: slot.level,
      minWidth: slot.minWidth, maxWidth: slot.maxWidth,
      minHeight: slot.minHeight, maxHeight: slot.maxHeight,
      referenceCapacity: slot.referenceCapacity, outputFormat: slot.outputFormat,
      protected: slot.protected)
  }

  private func proofAt(
    _ index: Int, generation: UInt64, slot: GpuVideoSessionSlot, kind: GpuVideoSessionKind
  ) -> GpuVideoSessionProof? {
    guard let process = slot.process,
      let descriptor = Self.descriptor(kind: kind, slot: slot)
    else { return nil }
    return GpuVideoSessionProof(
      process: process, context: slot.context,
      session: Self.ticket(generation: generation, index: index),
      device: slot.device, slotEpoch: slot.slotEpoch, descriptor: descriptor)
  }

  /// Create a session only when the exact family capability proof admits the
  /// requested codec/profile/level, resolution range, reference capacity,
  /// output format and protected path. Hardware isolation is mandatory. The
  /// current executable/job entitlement intersection must include the session
  /// operation and, for protected sessions, the protected operation class.
  public mutating func create(
    context: GpuContextProof,
    descriptor: GpuVideoSessionDescriptor,
    capability: GpuVideoCapabilityProof,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree
  ) -> GpuVideoSessionProof? {
    let required = descriptor.requiredOperations
    guard capability.admits(descriptor), context.permits(required),
      context.process == client.member,
      GpuOperationClass.liveAndPermitted(required, client: client, tree: tree),
      freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].process = context.process
    slots[index].context = context.context
    slots[index].device = context.device
    slots[index].slotEpoch = context.slotEpoch
    slots[index].kind = descriptor.kind
    slots[index].codec = descriptor.codec
    slots[index].profile = descriptor.profile
    slots[index].level = descriptor.level
    slots[index].minWidth = descriptor.minWidth
    slots[index].maxWidth = descriptor.maxWidth
    slots[index].minHeight = descriptor.minHeight
    slots[index].maxHeight = descriptor.maxHeight
    slots[index].referenceCapacity = descriptor.referenceCapacity
    slots[index].outputFormat = descriptor.outputFormat
    slots[index].protected = descriptor.protected
    count += 1
    return proofAt(
      index, generation: slots[index].generation, slot: slots[index], kind: descriptor.kind)
  }

  /// Resolve one exact live session ticket for one use. The context proof is
  /// composed rather than trusting a numerical session ID, and entitlement
  /// authority is queried again so a tightened job ceiling cannot leave an
  /// old session usable.
  public func proof(
    for ticket: UInt64,
    context: GpuContextProof,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree
  ) -> GpuVideoSessionProof? {
    guard let unpacked = unpack(ticket) else { return nil }
    let slot = slots[unpacked.index]
    guard slot.live, slot.generation == unpacked.generation, let kind = slot.kind,
      slot.process == client.member, slot.context == context.context,
      slot.device == context.device, slot.slotEpoch == context.slotEpoch,
      let descriptor = Self.descriptor(kind: kind, slot: slot)
    else { return nil }
    let required = descriptor.requiredOperations
    guard context.permits(required), context.process == client.member,
      GpuOperationClass.liveAndPermitted(required, client: client, tree: tree),
      let proof = proofAt(
        unpacked.index, generation: unpacked.generation, slot: slot, kind: kind)
    else { return nil }
    return proof
  }

  /// Validate that an admitted resource is an explicit object of this exact
  /// session context. Family command validation still decides the object's
  /// role (bitstream, reference, reconstruction, entropy state or output);
  /// this kernel boundary proves shared context/epoch/lifetime and prevents a
  /// protected allocation from entering an unprotected session or a protected
  /// session from using unprotected memory. The resource must also have been
  /// admitted with the matching video operation class.
  public func validateObject(
    _ resource: GpuResourceProof, session: GpuVideoSessionProof
  ) -> Bool {
    guard resource.process == session.process, resource.context == session.context,
      resource.device == session.device, resource.slotEpoch == session.slotEpoch,
      resource.operations & session.descriptor.kind.operation != 0
    else { return false }
    let objectProtected = resource.usage & GpuResourceUsage.protected != 0
    return objectProtected == session.descriptor.protected
  }

  /// Exact removal requires positive drain evidence for input/output images,
  /// reference and reconstruction buffers, entropy state, firmware execution
  /// references, mappings and completions. A false answer leaves the session
  /// live; a removed generation is never resurrected.
  public mutating func remove(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    guard let unpacked = unpack(ticket) else { return false }
    let index = unpacked.index
    guard slots[index].live, slots[index].generation == unpacked.generation,
      referencesDrained()
    else { return false }
    slots[index].live = false
    slots[index].process = nil
    slots[index].context = 0
    slots[index].device = 0
    slots[index].slotEpoch = 0
    slots[index].kind = nil
    slots[index].codec = 0
    slots[index].profile = 0
    slots[index].level = 0
    slots[index].minWidth = 0
    slots[index].maxWidth = 0
    slots[index].minHeight = 0
    slots[index].maxHeight = 0
    slots[index].referenceCapacity = 0
    slots[index].outputFormat = 0
    slots[index].protected = false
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
