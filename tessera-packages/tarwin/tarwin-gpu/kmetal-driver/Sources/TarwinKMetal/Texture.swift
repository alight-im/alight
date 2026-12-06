/// What a texture may be used for. The bit positions are the resource usage
/// bits of Tarwin.md section 22.7 rule 4, so the driver object and Tarwin's
/// registry proof name the same authority. `renderTarget` and
/// `presentSource` remain the KMetal-facing names of rendering and blit-source
/// authority.
public enum KMetalTextureUsage {
  public static let scanout: UInt64 = 1 << 0
  public static let sharing: UInt64 = 1 << 1
  public static let rendering: UInt64 = 1 << 2
  public static let blitSource: UInt64 = 1 << 3
  public static let blitDestination: UInt64 = 1 << 4
  public static let videoReference: UInt64 = 1 << 5
  public static let protected: UInt64 = 1 << 6
  public static let all: UInt64 = (1 << 7) - 1

  public static let renderTarget = rendering
  public static let presentSource = blitSource

  /// Whether the exact usage mask is representable and the context's
  /// operation classes are enough authority for it. Sharing is not itself a
  /// render operation; scanout, rendering and blit uses are. A video reference
  /// needs one explicit video class, and protected content the protected
  /// class. Family feature support is checked separately.
  public static func validClassAuthority(_ usage: UInt64, operations: UInt64) -> Bool {
    guard usage != 0, usage & ~all == 0,
      operations != 0, operations & ~KMetalOperation.all == 0
    else { return false }
    if usage & (scanout | rendering | blitSource | blitDestination) != 0,
      operations & KMetalOperation.render == 0
    { return false }
    if usage & videoReference != 0,
      operations & (KMetalOperation.videoDecode | KMetalOperation.videoEncode) == 0
    { return false }
    if usage & protected != 0, operations & KMetalOperation.protected == 0 { return false }
    return true
  }

  /// Whether one command use is present in a texture's explicit usage set.
  public static func permits(_ usage: UInt64, objectUsage: UInt64) -> Bool {
    usage != 0 && usage & ~all == 0 && objectUsage & usage == usage
  }
}

/// A client reference to one texture. It names a slot and a generation of
/// one table; it resolves only in the context that created it.
public struct KMetalTexture: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one texture.
public struct KMetalTextureSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The client's reference is closed; the memory waits for its drains.
  internal var closed = false
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var binding: UInt64 = 0
  internal var width: UInt32 = 0
  internal var height: UInt32 = 0
  internal var depth: UInt32 = 0
  internal var layers: UInt32 = 0
  internal var mipLevels: UInt32 = 0
  internal var sampleCount: UInt32 = 0
  internal var format: UInt32 = 0
  internal var layout: UInt32 = 0
  internal var compression: UInt32 = 0
  internal var usage: UInt64 = 0
  /// Presentations that reference the texture and have not completed on the
  /// GPU.
  internal var uses: UInt32 = 0

  public init() {}
}

public struct KMetalTextureDescription: Equatable {
  /// The local object binding the driver established for this context
  /// (Tarwin.md section 22). Commands carry it; it is not a handle, pointer or
  /// address.
  public let binding: UInt64
  public let width: UInt32
  public let height: UInt32
  public let depth: UInt32
  public let layers: UInt32
  public let mipLevels: UInt32
  public let sampleCount: UInt32
  /// Exact nonzero family/KMetal format and memory-layout tokens. The table
  /// compares and preserves them; the family that admitted the texture is
  /// responsible for their meaning and support.
  public let format: UInt32
  public let layout: UInt32
  /// Zero is uncompressed. A nonzero token is the exact compression metadata
  /// admitted by the family.
  public let compression: UInt32
  public let usage: UInt64

  public func permitsUsage(_ usage: UInt64) -> Bool {
    KMetalTextureUsage.permits(usage, objectUsage: self.usage)
  }
}

/// The exact object a texture creation is about to publish. The family uses
/// this complete admission to validate support and install any device-private
/// texture state before the object can resolve in a command. A refusal leaves
/// the table unchanged and publishes no partial family state.
public struct KMetalTextureAdmission: Equatable {
  public let binding: UInt64
  public let width: UInt32
  public let height: UInt32
  public let depth: UInt32
  public let layers: UInt32
  public let mipLevels: UInt32
  public let sampleCount: UInt32
  public let format: UInt32
  public let layout: UInt32
  public let compression: UInt32
  public let usage: UInt64

  public init(
    binding: UInt64, width: UInt32, height: UInt32, depth: UInt32, layers: UInt32,
    mipLevels: UInt32, sampleCount: UInt32, format: UInt32, layout: UInt32,
    compression: UInt32, usage: UInt64
  ) {
    self.binding = binding
    self.width = width
    self.height = height
    self.depth = depth
    self.layers = layers
    self.mipLevels = mipLevels
    self.sampleCount = sampleCount
    self.format = format
    self.layout = layout
    self.compression = compression
    self.usage = usage
  }
}

/// The textures of one process's contexts (Tarwin.md section 22).
/// Create, resolve and destroy are a direct index plus a generation, so their
/// cost does not depend on how many textures exist or existed.
public struct KMetalTextureTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalTextureSlot>
  private var freeHead: Int32 = -1
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<KMetalTextureSlot>) {
    guard !slots.isEmpty, slots.count <= 1 << 20 else { return nil }
    for index in slots.indices where slots[index].live || slots[index].generation != 0 {
      return nil
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    freeHead = 0
  }

  private func unpack(_ texture: KMetalTexture) -> Int? {
    let index = Int(texture.raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == texture.raw >> Self.indexBits
    else { return nil }
    return index
  }

  /// Create a texture over a binding the driver established in `context`.
  /// Every dimension, sample count, exact format, memory layout, compression
  /// token and usage capability is stated by the family after it validates
  /// support; none is inferred later from mutable client memory.
  public mutating func create(
    context: borrowing KMetalContext, binding: UInt64, width: UInt32, height: UInt32,
    depth: UInt32, layers: UInt32, mipLevels: UInt32, sampleCount: UInt32,
    format: UInt32, layout: UInt32, compression: UInt32, usage: UInt64
  ) -> KMetalTexture? {
    create(
      context: context, binding: binding, width: width, height: height, depth: depth,
      layers: layers, mipLevels: mipLevels, sampleCount: sampleCount, format: format,
      layout: layout, compression: compression, usage: usage, admit: { _ in true })
  }

  /// Create a texture only after the family validates and installs the exact
  /// admission. `admit` runs after context, metadata, entitlement-class and
  /// table-capacity validation but before publication. False means the family
  /// accepts no device reference and has already dismantled any partial
  /// device-private install attempt; the table remains unchanged. True must
  /// mean the texture state is atomically visible to device execution with
  /// exactly these facts, after which publication cannot fail.
  public mutating func create(
    context: borrowing KMetalContext, binding: UInt64, width: UInt32, height: UInt32,
    depth: UInt32, layers: UInt32, mipLevels: UInt32, sampleCount: UInt32,
    format: UInt32, layout: UInt32, compression: UInt32, usage: UInt64,
    admit: (KMetalTextureAdmission) -> Bool
  ) -> KMetalTexture? {
    guard context.acceptsWork, binding != 0,
      width != 0, height != 0, depth != 0, layers != 0,
      mipLevels != 0, sampleCount != 0, format != 0, layout != 0,
      KMetalTextureUsage.validClassAuthority(usage, operations: context.operations),
      freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    let admission = KMetalTextureAdmission(
      binding: binding, width: width, height: height, depth: depth, layers: layers,
      mipLevels: mipLevels, sampleCount: sampleCount, format: format, layout: layout,
      compression: compression, usage: usage)
    guard admit(admission) else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].binding = binding
    slots[index].width = width
    slots[index].height = height
    slots[index].depth = depth
    slots[index].layers = layers
    slots[index].mipLevels = mipLevels
    slots[index].sampleCount = sampleCount
    slots[index].format = format
    slots[index].layout = layout
    slots[index].compression = compression
    slots[index].usage = usage
    slots[index].uses = 0
    count += 1
    return KMetalTexture(raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  /// Resolve a texture for use in `context`. A texture of another context or
  /// of an ended epoch does not resolve.
  public func resolve(
    _ texture: KMetalTexture, context: borrowing KMetalContext
  ) -> KMetalTextureDescription? {
    guard context.acceptsWork, let index = unpack(texture), !slots[index].closed,
      slots[index].context == context.id, slots[index].epoch == context.epoch
    else { return nil }
    return KMetalTextureDescription(
      binding: slots[index].binding,
      width: slots[index].width, height: slots[index].height, depth: slots[index].depth,
      layers: slots[index].layers, mipLevels: slots[index].mipLevels,
      sampleCount: slots[index].sampleCount, format: slots[index].format,
      layout: slots[index].layout, compression: slots[index].compression,
      usage: slots[index].usage)
  }

  internal mutating func retain(_ texture: KMetalTexture) -> Bool {
    guard let index = unpack(texture), !slots[index].closed, slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  internal mutating func release(_ texture: KMetalTexture) {
    guard let index = unpack(texture), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether this table still holds the texture's object memory, closed or
  /// not. This is drain evidence inside the driver's serialization, never
  /// authority to use the object in new work.
  public func holds(_ texture: KMetalTexture) -> Bool { unpack(texture) != nil }

  /// Whether GPU work still references the texture.
  public func inUse(_ texture: KMetalTexture) -> Bool {
    guard let index = unpack(texture) else { return false }
    return slots[index].uses != 0
  }

  /// Destroy the client's reference to a texture. From the first call it
  /// resolves to nothing in new work, whatever the answer. The memory and
  /// this table slot stay until submitted GPU work that already names the
  /// texture completed and the caller's evidence says CPU mappings and
  /// compositor sampling drained; call again to finish a drain that was not
  /// complete (Tarwin.md section 22.6 rule 1). True means the memory is
  /// released and the slot can be reused.
  public mutating func destroy(_ texture: KMetalTexture, drained: () -> Bool) -> Bool {
    guard let index = unpack(texture) else { return false }
    slots[index].closed = true
    guard slots[index].uses == 0, drained() else { return false }
    let generation = slots[index].generation
    slots[index] = KMetalTextureSlot()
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
