/// What a texture may be used for.
public enum KMetalTextureUsage {
  public static let renderTarget: UInt64 = 1 << 0
  /// May be copied to a drawable by a presentation.
  public static let presentSource: UInt64 = 1 << 1
  public static let all: UInt64 = (1 << 2) - 1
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
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var binding: UInt64 = 0
  internal var width: UInt32 = 0
  internal var height: UInt32 = 0
  internal var usage: UInt64 = 0
  /// Presentations that reference the texture and have not completed on the
  /// GPU.
  internal var uses: UInt32 = 0

  public init() {}
}

public struct KMetalTextureDescription: Equatable {
  /// The local object binding the driver established for this context
  /// (Ember.md section 5). Commands carry it; it is not a handle, pointer or
  /// address.
  public let binding: UInt64
  public let width: UInt32
  public let height: UInt32
  public let usage: UInt64
}

/// The textures of one process's contexts (Ember.md sections 3 and 9).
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
  public mutating func create(
    context: borrowing KMetalContext, binding: UInt64, width: UInt32, height: UInt32,
    usage: UInt64
  ) -> KMetalTexture? {
    guard context.acceptsWork, context.permits(KMetalOperation.render), binding != 0,
      width != 0, height != 0, usage != 0, usage & ~KMetalTextureUsage.all == 0, freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].binding = binding
    slots[index].width = width
    slots[index].height = height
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
    guard context.acceptsWork, let index = unpack(texture),
      slots[index].context == context.id, slots[index].epoch == context.epoch
    else { return nil }
    return KMetalTextureDescription(
      binding: slots[index].binding, width: slots[index].width, height: slots[index].height,
      usage: slots[index].usage)
  }

  internal mutating func retain(_ texture: KMetalTexture) -> Bool {
    guard let index = unpack(texture), slots[index].uses != .max else { return false }
    slots[index].uses += 1
    return true
  }

  internal mutating func release(_ texture: KMetalTexture) {
    guard let index = unpack(texture), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether GPU work still references the texture.
  public func inUse(_ texture: KMetalTexture) -> Bool {
    guard let index = unpack(texture) else { return false }
    return slots[index].uses != 0
  }

  /// Destroy a texture. It is refused while a presentation that copies from
  /// it has not completed on the GPU, and until the caller's evidence that
  /// CPU mappings and compositor sampling drained (Ember.md section 3).
  public mutating func destroy(_ texture: KMetalTexture, drained: () -> Bool) -> Bool {
    guard let index = unpack(texture), slots[index].uses == 0, drained() else { return false }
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
