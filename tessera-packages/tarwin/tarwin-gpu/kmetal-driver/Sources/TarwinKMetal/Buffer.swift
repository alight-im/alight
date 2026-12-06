/// How the device may reach a buffer through its GPU translation (Tarwin.md
/// section 22.7 rule 3). The direction is the device's, not the CPU's.
public enum KMetalBufferAccess {
  public static let deviceRead: UInt64 = 1 << 0
  public static let deviceWrite: UInt64 = 1 << 1
  /// The device fetches what it executes from the buffer.
  public static let deviceExecute: UInt64 = 1 << 2
  public static let all: UInt64 = (1 << 3) - 1

  /// Whether a translation may carry `access`: something, nothing unknown,
  /// never both writable and executable, and device-read access wherever the
  /// device fetches executables (Tarwin.md section 22.7 rule 3).
  public static func permitted(_ access: UInt64) -> Bool {
    access != 0 && access & ~all == 0
      && (access & (deviceWrite | deviceExecute)) != (deviceWrite | deviceExecute)
      && (access & deviceExecute == 0 || access & deviceRead != 0)
  }
}

/// A client reference to one buffer. It names a slot and a generation of one
/// table; it resolves only in the context that created it.
public struct KMetalBuffer: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one buffer.
public struct KMetalBufferSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The client's reference is closed; the memory waits for its drains.
  internal var closed = false
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var binding: UInt64 = 0
  internal var address: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var access: UInt64 = 0
  /// Submitted GPU work or object admissions that name the buffer and have
  /// not completed.
  internal var uses: UInt32 = 0

  public init() {}
}

public struct KMetalBufferDescription: Equatable {
  /// The local object binding the driver established for this context
  /// (Tarwin.md section 22); it is not a handle, pointer or physical address.
  public let binding: UInt64
  /// The buffer's first GPU address in its address space.
  public let address: UInt64
  public let bytes: UInt64
  public let access: UInt64
}

/// The exact translation a buffer creation is about to publish. The family
/// validates this whole composition and installs its device/IOMMU translation
/// before the object can resolve in any command; a refusal publishes nothing.
public struct KMetalBufferTranslation: Equatable {
  /// The local object binding the translation serves.
  public let binding: UInt64
  /// First GPU address of the exact linear range.
  public let address: UInt64
  /// Exact byte count of the translation.
  public let bytes: UInt64
  /// Device access, with the device direction of Tarwin.md section 22.7 rule 3.
  public let access: UInt64

  public init(binding: UInt64, address: UInt64, bytes: UInt64, access: UInt64) {
    self.binding = binding
    self.address = address
    self.bytes = bytes
    self.access = access
  }
}

/// A validated range of one buffer, as a command may name it.
public struct KMetalBufferRange: Equatable {
  public let buffer: KMetalBuffer
  public let binding: UInt64
  /// Offset of the range in the buffer.
  public let offset: UInt64
  /// GPU address of the range's first byte.
  public let address: UInt64
  public let bytes: UInt64
}

/// What closing a buffer came to.
public enum KMetalBufferRelease: Equatable {
  /// The buffer is gone and its GPU addresses are free for another
  /// allocation.
  case released
  /// The reference is closed and names nothing any more, but GPU work, a
  /// mapping or a translation of the range has not drained: the memory and
  /// its addresses stay. Ask again.
  case draining
  /// Not a buffer of this table in this address space.
  case refused
}

/// The buffers of one driver-managed GPU address space (Tarwin.md section 22,
/// 8 and 9; Tarwin.md section 22.1 rule 3).
///
/// A buffer is a linear byte range. Its GPU address comes from the driver's
/// allocator of the space, which records the buffer as the range's owner, so
/// a command can name memory either way Tarwin.md section 22 allows: as a
/// local object with an offset (`range(of:offset:bytes:access:context:)`),
/// or as a GPU virtual address (`range(at:bytes:access:context:space:)`).
/// Both answer only for whole ranges inside one live buffer of the asking
/// context's epoch whose access covers the use; an address past the bytes
/// the buffer was created with does not resolve even where the allocator's
/// granule rounded the allocation up.
///
/// Closing a buffer ends the reference at once and the memory later: the
/// addresses return to the allocator only when no submitted work or object
/// admission names the buffer, the caller's evidence says CPU and DMA
/// mappings drained, and the device and its IOMMU hold no translation of the
/// range.
///
/// Every operation is a direct index plus a generation, and the address
/// form one descent of the allocator's tree; nothing grows with the buffers
/// that exist or existed. All buffers placed in one space belong to one
/// table.
public struct KMetalBufferTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalBufferSlot>
  private var freeHead: Int32 = -1
  /// Buffers whose memory is not released, closed ones included.
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<KMetalBufferSlot>) {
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

  /// The slot of a buffer whose memory is held, closed or not.
  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> Self.indexBits
    else { return nil }
    return index
  }

  /// Whether this table still holds the buffer's memory, closed or not. A
  /// true answer is lifetime evidence only inside the driver's serialization;
  /// it is not resolution authority for new work.
  public func holds(_ buffer: KMetalBuffer) -> Bool { held(buffer.raw) != nil }

  /// The slot of a buffer `context` may name in new work.
  private func open(_ raw: UInt64, context: borrowing KMetalContext) -> Int? {
    guard context.acceptsWork, let index = held(raw), !slots[index].closed,
      slots[index].context == context.id, slots[index].epoch == context.epoch
    else { return nil }
    return index
  }

  /// Create a buffer of `bytes` over a binding the driver established in
  /// `context`, at an address of `space`. nil when the context takes no
  /// work, the access could not be a translation's, or the table or the
  /// space has no room; nothing is kept then.
  public mutating func create(
    context: borrowing KMetalContext, space: inout KMetalAddressAllocator, binding: UInt64,
    bytes: UInt64, access: UInt64
  ) -> KMetalBuffer? {
    create(
      context: context, space: &space, binding: binding, bytes: bytes, access: access,
      installTranslation: { _ in true })
  }

  /// Create a buffer only after the family validates and installs its exact
  /// device-visible translation. The table chooses the GPU address first so
  /// `installTranslation` sees the whole binding/address/byte-count/access
  /// composition of Tarwin.md section 22.7 rule 6. The closure runs before
  /// publication and is serialized with the table and allocator: false means
  /// it accepts no device reference and has already torn down any partial
  /// family-private install attempt. In that case the address returns without
  /// ever having been visible to a command. True must mean the translation is
  /// installed atomically with respect to device execution; publication after
  /// it cannot fail.
  public mutating func create(
    context: borrowing KMetalContext, space: inout KMetalAddressAllocator, binding: UInt64,
    bytes: UInt64, access: UInt64,
    installTranslation: (KMetalBufferTranslation) -> Bool
  ) -> KMetalBuffer? {
    guard context.acceptsWork, binding != 0, bytes != 0, KMetalBufferAccess.permitted(access),
      freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    let raw = slots[index].generation << Self.indexBits | UInt64(index)
    guard let address = space.allocate(bytes: bytes, owner: raw) else { return nil }
    let translation = KMetalBufferTranslation(
      binding: binding, address: address, bytes: bytes, access: access)
    guard installTranslation(translation) else {
      _ = space.free(address, invalidated: { true })
      return nil
    }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].binding = binding
    slots[index].address = address
    slots[index].bytes = bytes
    slots[index].access = access
    slots[index].uses = 0
    count += 1
    return KMetalBuffer(raw: raw)
  }

  /// Resolve a buffer for use in `context`. A buffer of another context, of
  /// an ended epoch or with a closed reference does not resolve.
  public func resolve(
    _ buffer: KMetalBuffer, context: borrowing KMetalContext
  ) -> KMetalBufferDescription? {
    guard let index = open(buffer.raw, context: context) else { return nil }
    return KMetalBufferDescription(
      binding: slots[index].binding, address: slots[index].address, bytes: slots[index].bytes,
      access: slots[index].access)
  }

  /// Validate the range a command names as a local object and an offset:
  /// `bytes` from `offset` of `buffer`, used with `access`. nil when the
  /// range is empty, leaves the buffer, or asks for access the buffer was
  /// not created with.
  public func range(
    of buffer: KMetalBuffer, offset: UInt64, bytes: UInt64, access: UInt64,
    context: borrowing KMetalContext
  ) -> KMetalBufferRange? {
    guard let index = open(buffer.raw, context: context) else { return nil }
    let slot = slots[index]
    guard bytes != 0, offset < slot.bytes, bytes <= slot.bytes - offset, access != 0,
      access & ~slot.access == 0
    else { return nil }
    return KMetalBufferRange(
      buffer: buffer, binding: slot.binding, offset: offset, address: slot.address + offset,
      bytes: bytes)
  }

  /// Validate the range a command names as a GPU virtual address of `space`
  /// (Tarwin.md section 22.7: every virtual address is validated against the
  /// context's live bindings before execution). nil when no one buffer of
  /// `context` holds all of it with that access.
  public func range(
    at address: UInt64, bytes: UInt64, access: UInt64, context: borrowing KMetalContext,
    space: borrowing KMetalAddressAllocator
  ) -> KMetalBufferRange? {
    guard let holder = space.holder(of: address, bytes: bytes),
      let index = open(holder.owner, context: context), slots[index].address == holder.base
    else { return nil }
    return range(
      of: KMetalBuffer(raw: holder.owner), offset: address - holder.base, bytes: bytes,
      access: access, context: context)
  }

  /// Count one use whose completion must precede memory release. Submission
  /// paths count every buffer of a command they publish, and object
  /// admission that depends on the memory (a verified program's binary, for
  /// instance) holds one for the admission's life. `endUse` answers each
  /// when the work or dependent admission ended. false when the buffer is
  /// closed or not this context's.
  public mutating func beginUse(
    _ buffer: KMetalBuffer, context: borrowing KMetalContext
  ) -> Bool {
    guard let index = open(buffer.raw, context: context), slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// One use ended. It is counted for a closed buffer too, since work
  /// submitted or admissions made before the close still drain.
  public mutating func endUse(_ buffer: KMetalBuffer) {
    guard let index = held(buffer.raw), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether submitted work or an object admission still names the buffer.
  public func inUse(_ buffer: KMetalBuffer) -> Bool {
    guard let index = held(buffer.raw) else { return false }
    return slots[index].uses != 0
  }

  /// Close the client's reference and release the memory when it can be
  /// (Tarwin.md section 22). From the first call on the buffer names nothing
  /// in new work, whatever the answer. The memory goes, and the addresses
  /// return to `space`, once no submitted work names the buffer, `drained`
  /// says its CPU and DMA mappings are gone, and `invalidated` says the
  /// device and its IOMMU hold no translation of the range; each is asked
  /// only after the one before held. It needs no context, so buffers of an
  /// ended epoch are released the same way.
  public mutating func close(
    _ buffer: KMetalBuffer, space: inout KMetalAddressAllocator, drained: () -> Bool,
    invalidated: () -> Bool
  ) -> KMetalBufferRelease {
    guard let index = held(buffer.raw),
      let holder = space.holder(of: slots[index].address, bytes: 1),
      holder.base == slots[index].address, holder.owner == buffer.raw
    else { return .refused }
    slots[index].closed = true
    guard slots[index].uses == 0, drained(),
      space.free(slots[index].address, invalidated: invalidated)
    else { return .draining }
    let generation = slots[index].generation
    slots[index] = KMetalBufferSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return .released
  }
}
