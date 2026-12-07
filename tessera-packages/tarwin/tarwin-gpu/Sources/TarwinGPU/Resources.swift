import TarwinObject

/// Explicit usage capabilities named by Tarwin.md section 22. A use absent
/// from an object's mask is denied even when the client knows its object ID.
public enum GpuResourceUsage {
  public static let scanout: UInt64 = 1 << 0
  public static let sharing: UInt64 = 1 << 1
  public static let rendering: UInt64 = 1 << 2
  public static let blitSource: UInt64 = 1 << 3
  public static let blitDestination: UInt64 = 1 << 4
  public static let videoReference: UInt64 = 1 << 5
  public static let protected: UInt64 = 1 << 6
  public static let validMask: UInt64 = (1 << 7) - 1

  /// Least operation authority required intrinsically by a usage mask.
  /// Video reference needs one explicit video class, represented here as a
  /// pair that `validClassAuthority` treats as alternatives.
  public static func validClassAuthority(_ usage: UInt64, operations: UInt64) -> Bool {
    guard usage != 0, usage & ~validMask == 0,
      operations != 0, operations & ~GpuOperationClass.validMask == 0
    else { return false }
    if usage & (scanout | rendering | blitSource | blitDestination) != 0,
      operations & GpuOperationClass.render == 0
    { return false }
    if usage & videoReference != 0,
      operations & (GpuOperationClass.videoDecode | GpuOperationClass.videoEncode) == 0
    { return false }
    if usage & protected != 0, operations & GpuOperationClass.protected == 0 { return false }
    return true
  }
}

/// Driver-computed resident memory extent of a texture. Layout, compression
/// and format bits are family-verified before this descriptor reaches the
/// kernel; `memoryBytes` is the exact charged resident extent, not a client
/// estimate. The kernel uses it for object/memory composition and leaves the
/// family-specific encoding to the driver contract.
public struct GpuTextureDescriptor: Equatable {
  public let width: UInt32, height: UInt32, depth: UInt32
  public let layers: UInt32, mipLevels: UInt32, sampleCount: UInt32
  public let format: UInt32, layout: UInt32, compression: UInt32
  public let memoryBytes: UInt64

  public init?(
    width: UInt32, height: UInt32, depth: UInt32 = 1, layers: UInt32 = 1,
    mipLevels: UInt32 = 1, sampleCount: UInt32 = 1,
    format: UInt32, layout: UInt32, compression: UInt32 = 0,
    memoryBytes: UInt64
  ) {
    guard width != 0, height != 0, depth != 0, layers != 0,
      mipLevels != 0, sampleCount != 0, format != 0, layout != 0,
      memoryBytes != 0
    else { return nil }
    self.width = width
    self.height = height
    self.depth = depth
    self.layers = layers
    self.mipLevels = mipLevels
    self.sampleCount = sampleCount
    self.format = format
    self.layout = layout
    self.compression = compression
    self.memoryBytes = memoryBytes
  }
}

/// One caller-owned resource slot. Object tickets are direct index plus
/// generation; no client numerical ID is trusted before this registry proof.
public struct GpuResourceSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var process: ProcessKey?
  internal var context: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var allocation: UInt64 = 0
  internal var memoryObject: UInt64 = 0
  internal var usage: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var texture = false
  internal var offset: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var width: UInt32 = 0
  internal var height: UInt32 = 0
  internal var depth: UInt32 = 0
  internal var layers: UInt32 = 0
  internal var mipLevels: UInt32 = 0
  internal var sampleCount: UInt32 = 0
  internal var format: UInt32 = 0
  internal var layout: UInt32 = 0
  internal var compression: UInt32 = 0

  public init() {}
}

/// Non-owning admission proof for one live resource. Drivers resolve the
/// ticket again at command validation; a stale epoch, removed generation,
/// foreign process/context/device or absent usage never becomes authority.
public struct GpuResourceProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let resource: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let allocation: UInt64
  public let memoryObject: UInt64
  public let usage: UInt64
  public let operations: UInt64
  public let texture: Bool
  public let offset: UInt64
  public let bytes: UInt64
  public let width: UInt32, height: UInt32, depth: UInt32
  public let layers: UInt32, mipLevels: UInt32, sampleCount: UInt32
  public let format: UInt32, layout: UInt32, compression: UInt32

  public func permitsUsage(_ usage: UInt64) -> Bool {
    usage != 0 && usage & ~GpuResourceUsage.validMask == 0 && self.usage & usage == usage
  }
}

/// Fixed allocation-free registry for buffers and textures admitted to live
/// KMetal contexts. The registry composes the process charge, allocation
/// identity, device-local object identity where applicable, live context
/// epoch, explicit usage mask and operation-class entitlement authority.
/// Creation, lookup and exact removal are constant-time; no operation scans
/// unrelated objects or retired history.
public struct GpuResourceRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1

  private let slots: UnsafeMutableBufferPointer<GpuResourceSlot>
  private var freeHead: Int32 = -1
  public private(set) var count: Int = 0

  public init?(slots: UnsafeMutableBufferPointer<GpuResourceSlot>) {
    guard !slots.isEmpty, slots.count <= 4096 else { return nil }
    for index in slots.indices {
      let slot = slots[index]
      guard !slot.live, slot.generation == 0, slot.process == nil,
        slot.context == 0, slot.device == 0, slot.slotEpoch == 0,
        slot.allocation == 0, slot.memoryObject == 0, slot.usage == 0,
        slot.operations == 0, !slot.texture, slot.offset == 0, slot.bytes == 0,
        slot.width == 0, slot.height == 0, slot.depth == 0, slot.layers == 0,
        slot.mipLevels == 0, slot.sampleCount == 0, slot.format == 0,
        slot.layout == 0, slot.compression == 0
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
    0xa000_0000_0000_0000 | generation << 12 | UInt64(index)
  }

  private func unpack(_ ticket: UInt64) -> (index: Int, generation: UInt64)? {
    guard ticket != 0, ticket & 0xf000_0000_0000_0000 == 0xa000_0000_0000_0000
    else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < slots.count else { return nil }
    return (index, (ticket >> 12) & Self.maximumGeneration)
  }

  private func backingValid(
    _ allocation: borrowing GpuAllocation, context: GpuContextProof,
    offset: UInt64, bytes: UInt64
  ) -> UInt64? {
    guard allocation.chargedProcess == context.process,
      offset < allocation.bytes, bytes <= allocation.bytes - offset
    else { return nil }
    switch allocation.backing {
    case .system:
      return 0
    case .deviceLocal:
      guard allocation.deviceMemoryObject != nil, allocation.deviceMemoryBase != nil,
        allocation.deviceMemoryDevice == context.device
      else { return nil }
      return allocation.deviceMemoryObject
    case .firmwareResident:
      return nil
    }
  }

  private mutating func create(
    context: GpuContextProof, allocation: borrowing GpuAllocation,
    usage: UInt64, operations: UInt64, texture: Bool, offset: UInt64, bytes: UInt64,
    descriptor: GpuTextureDescriptor?,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuResourceProof? {
    guard GpuResourceUsage.validClassAuthority(usage, operations: operations),
      context.permits(operations), context.process == client.member,
      GpuOperationClass.liveAndPermitted(operations, client: client, tree: tree),
      let memoryObject = backingValid(allocation, context: context, offset: offset, bytes: bytes),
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
    slots[index].allocation = allocation.id
    slots[index].memoryObject = memoryObject
    slots[index].usage = usage
    slots[index].operations = operations
    slots[index].texture = texture
    slots[index].offset = offset
    slots[index].bytes = bytes
    slots[index].width = descriptor?.width ?? 0
    slots[index].height = descriptor?.height ?? 0
    slots[index].depth = descriptor?.depth ?? 0
    slots[index].layers = descriptor?.layers ?? 0
    slots[index].mipLevels = descriptor?.mipLevels ?? 0
    slots[index].sampleCount = descriptor?.sampleCount ?? 0
    slots[index].format = descriptor?.format ?? 0
    slots[index].layout = descriptor?.layout ?? 0
    slots[index].compression = descriptor?.compression ?? 0
    count += 1
    return proofAt(index, generation: slots[index].generation)
  }

  private func proofAt(_ index: Int, generation: UInt64) -> GpuResourceProof {
    let slot = slots[index]
    return GpuResourceProof(
      process: slot.process!, context: slot.context,
      resource: Self.ticket(generation: generation, index: index),
      device: slot.device, slotEpoch: slot.slotEpoch,
      allocation: slot.allocation, memoryObject: slot.memoryObject,
      usage: slot.usage, operations: slot.operations, texture: slot.texture,
      offset: slot.offset, bytes: slot.bytes,
      width: slot.width, height: slot.height, depth: slot.depth,
      layers: slot.layers, mipLevels: slot.mipLevels, sampleCount: slot.sampleCount,
      format: slot.format, layout: slot.layout, compression: slot.compression)
  }

  /// Admit a linear buffer over an exact subrange of the charged allocation.
  /// `offset` is object-local and overflow-checked; a whole allocation is the
  /// common case, not a special ownerless object.
  public mutating func createBuffer(
    context: GpuContextProof, allocation: borrowing GpuAllocation,
    offset: UInt64, bytes: UInt64, usage: UInt64, operations: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuResourceProof? {
    guard bytes != 0 else { return nil }
    return create(
      context: context, allocation: allocation, usage: usage,
      operations: operations, texture: false, offset: offset, bytes: bytes,
      descriptor: nil, client: client, tree: tree)
  }

  /// Admit a texture whose family-validated resident extent lies entirely in
  /// the charged allocation. The exact metadata is retained in fixed kernel
  /// storage so later command validation compares the admission facts rather
  /// than trusting mutable client memory; interpretation remains family code.
  public mutating func createTexture(
    context: GpuContextProof, allocation: borrowing GpuAllocation,
    descriptor: GpuTextureDescriptor, offset: UInt64,
    usage: UInt64, operations: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuResourceProof? {
    create(
      context: context, allocation: allocation, usage: usage,
      operations: operations, texture: true, offset: offset,
      bytes: descriptor.memoryBytes, descriptor: descriptor,
      client: client, tree: tree)
  }

  /// Resolve an object for one command-validation use. The context proof
  /// supplies identity and epoch, while entitlement authority is queried again
  /// from the live process/job pair. `requiredOperations` names the exact
  /// operation class of this use; for a video reference it chooses decode or
  /// encode rather than treating the other class as interchangeable authority.
  public func proof(
    for ticket: UInt64, context: GpuContextProof, usage requiredUsage: UInt64,
    operations requiredOperations: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuResourceProof? {
    guard requiredUsage != 0, requiredUsage & ~GpuResourceUsage.validMask == 0,
      GpuResourceUsage.validClassAuthority(requiredUsage, operations: requiredOperations),
      context.process == client.member,
      GpuOperationClass.liveAndPermitted(requiredOperations, client: client, tree: tree),
      let unpacked = unpack(ticket)
    else { return nil }
    let slot = slots[unpacked.index]
    guard slot.live, slot.generation == unpacked.generation,
      slot.process == context.process, slot.context == context.context,
      slot.device == context.device, slot.slotEpoch == context.slotEpoch,
      slot.usage & requiredUsage == requiredUsage,
      slot.operations & requiredOperations == requiredOperations
    else { return nil }
    return proofAt(unpacked.index, generation: unpacked.generation)
  }

  /// Exact object removal requires positive evidence that command references,
  /// translations, scanout uses, video sessions and shared exports have
  /// drained. A removed generation never becomes live again. Drain evidence
  /// is polled only after the ticket has resolved to that exact live object
  /// generation, so a malformed or stale ticket cannot consume or perturb
  /// evidence belonging to another lifetime.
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
    slots[index].allocation = 0
    slots[index].memoryObject = 0
    slots[index].usage = 0
    slots[index].operations = 0
    slots[index].texture = false
    slots[index].offset = 0
    slots[index].bytes = 0
    slots[index].width = 0
    slots[index].height = 0
    slots[index].depth = 0
    slots[index].layers = 0
    slots[index].mipLevels = 0
    slots[index].sampleCount = 0
    slots[index].format = 0
    slots[index].layout = 0
    slots[index].compression = 0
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
