/// The explicit role one object plays in one video session (Tarwin.md
/// section 22.11 rule 1). Roles are admission facts, not strings or
/// positions in a client-supplied array. The family still decides which
/// roles a particular codec command needs; this table refuses compositions
/// the portable contract can already prove impossible.
public enum KMetalVideoObjectRole: UInt8, Equatable {
  /// A compressed bitstream input. Bitstreams are explicit input buffers;
  /// the driver never scans ambient memory for headers or frames.
  case bitstreamInput = 1
  /// A compressed bitstream produced by an encode. It is just as explicit as
  /// a decode input: the device may write only the admitted buffer object.
  case bitstreamOutput = 2
  /// A decoded frame the operation reads as reference evidence.
  case referenceFrame = 3
  /// Codec-owned reconstruction state or scratch image memory the operation
  /// names explicitly.
  case reconstructionBuffer = 4
  /// Codec entropy, probability or parser state the device reads and writes.
  case entropyState = 5
  /// The reconstructed image a decode operation writes.
  case outputImage = 6
  /// An uncompressed image presented to an encoder. Encode output is a
  /// bitstream, so this input image is an explicit object of its own rather
  /// than being implicit ambient memory.
  case inputImage = 7

  internal var usesBuffer: Bool {
    self == .bitstreamInput || self == .bitstreamOutput || self == .entropyState
  }

  internal var requiredBufferAccess: UInt64 {
    switch self {
    case .bitstreamInput: return KMetalBufferAccess.deviceRead
    case .bitstreamOutput: return KMetalBufferAccess.deviceWrite
    case .entropyState: return KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite
    case .referenceFrame, .reconstructionBuffer, .outputImage, .inputImage: return 0
    }
  }
}

/// Whether the object admitted to a video session is a linear buffer or a
/// texture image.
public enum KMetalVideoObjectStorage: UInt8, Equatable {
  case buffer = 1
  case texture = 2
}

/// A client reference to one explicit video object admission. It names a
/// slot and generation of one object table and resolves only for the live
/// session, context and device epoch that admitted it.
public struct KMetalVideoObject: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one explicit video object admission.
public struct KMetalVideoObjectSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The object's own reference is closed. Device execution and family
  /// references decide when the underlying memory use can be released.
  internal var closed = false
  internal var sessionRaw: UInt64 = 0
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var role = KMetalVideoObjectRole.bitstreamInput
  internal var storage = KMetalVideoObjectStorage.buffer
  internal var buffer = KMetalBuffer(raw: 0)
  internal var texture = KMetalTexture(raw: 0)
  internal var binding: UInt64 = 0
  /// First GPU address of a buffer; zero for a texture.
  internal var address: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var access: UInt64 = 0
  internal var width: UInt32 = 0
  internal var height: UInt32 = 0
  internal var format: UInt32 = 0
  internal var usage: UInt64 = 0
  internal var protectedMemory = false
  /// Submitted work that names this object and has not completed.
  internal var uses: UInt32 = 0
  internal var previousInSession: Int32 = -1
  internal var nextInSession: Int32 = -1

  public init() {}
}

/// Caller-owned per-session indexing state. Allocate exactly one cell for
/// every slot of the session table whose objects this table may admit. The
/// index in a session ticket selects its cell directly; object operations
/// never scan the object table to find the objects of one session.
public struct KMetalVideoObjectSessionSlot {
  internal var liveObjects: UInt32 = 0
  /// Open reference-frame admissions. A closed admission stops consuming
  /// reference capacity at once even while its memory drains behind device
  /// execution.
  internal var activeReferences: UInt32 = 0
  internal var head: Int32 = -1

  public init() {}
}

/// The frozen facts a validated video object admission carries into family
/// command validation. Values not meaningful for the storage kind are zero:
/// `address`, `access` and `bytes` describe buffers, while dimensions,
/// format and usage describe textures. `binding` is the local object binding
/// established at resource creation, never a pointer, GPU physical address
/// or capability. The resource tickets are retained object identities for
/// exact lifetime composition; they are not authority independent of this
/// validated admission.
public struct KMetalVideoObjectDescription: Equatable {
  public let session: KMetalVideoSession
  public let role: KMetalVideoObjectRole
  public let storage: KMetalVideoObjectStorage
  public let buffer: KMetalBuffer
  public let texture: KMetalTexture
  public let binding: UInt64
  /// First GPU address of a buffer; zero for a texture.
  public let address: UInt64
  public let bytes: UInt64
  public let access: UInt64
  public let width: UInt32
  public let height: UInt32
  public let format: UInt32
  public let usage: UInt64
  public let protectedMemory: Bool
}

/// What closing an explicit video object came to.
public enum KMetalVideoObjectRelease: Equatable {
  /// The admission is gone, its resource retention was released and its slot
  /// can be reused.
  case released
  /// The reference is closed and names nothing in new work, but submitted
  /// device work or family-owned reference/reconstruction/entropy state has
  /// not drained. Ask again.
  case draining
  /// Not an object admission of this table.
  case refused
}

/// The explicit objects of video sessions in one KMetal driver context set
/// (Tarwin.md sections 22.6 and 22.11).
///
/// A bitstream input, bitstream output or entropy-state object is a buffer;
/// a reference frame, reconstruction buffer, input image or output image is a
/// texture. Admission composes
/// the live session generation, the same authenticated context and epoch,
/// exact buffer access or texture usage, dimensions inside the session's
/// resolution range, exact output format for an output image, reference
/// capacity and the protected boundary in one serialized operation. The
/// resource is retained before publication, so closing the client's buffer
/// or texture reference cannot free memory the video object still names.
///
/// Closing the video object ends resolution immediately. The underlying
/// resource retention is released only after submitted uses and the family's
/// reference/reconstruction/entropy/firmware evidence drain. Per-session
/// lists are intrusive and doubly linked, so ending one session costs in
/// proportion to that session's live objects and never scans unrelated
/// objects or sessions.
public struct KMetalVideoObjectTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalVideoObjectSlot>
  private let sessionSlots: UnsafeMutableBufferPointer<KMetalVideoObjectSessionSlot>
  private var freeHead: Int32 = -1
  /// Admissions whose resource retention has not been released.
  public private(set) var count = 0

  /// Construct the table over fixed pristine object and per-session storage.
  /// `sessionSlots` must have one cell for every slot of the video-session
  /// table in use. Nothing is allocated here or by any operation.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalVideoObjectSlot>,
    sessionSlots: UnsafeMutableBufferPointer<KMetalVideoObjectSessionSlot>
  ) {
    guard !slots.isEmpty, slots.count <= 1 << 20,
      !sessionSlots.isEmpty, sessionSlots.count <= 1 << 20
    else { return nil }
    for index in slots.indices where slots[index].live || slots[index].generation != 0 {
      return nil
    }
    for index in sessionSlots.indices {
      let state = sessionSlots[index]
      guard state.liveObjects == 0, state.activeReferences == 0, state.head == -1
      else { return nil }
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    self.sessionSlots = sessionSlots
    freeHead = 0
  }

  private static func ticket(generation: UInt64, index: Int) -> UInt64 {
    generation << indexBits | UInt64(index)
  }

  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> Self.indexBits
    else { return nil }
    return index
  }

  private func sessionIndex(_ session: KMetalVideoSession) -> Int? {
    let index = session.tableIndex
    return index < sessionSlots.count ? index : nil
  }

  private func open(
    _ object: KMetalVideoObject, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable
  ) -> Int? {
    guard context.acceptsWork, let index = held(object.raw), !slots[index].closed,
      slots[index].context == context.id, slots[index].epoch == context.epoch,
      sessions.resolve(
        KMetalVideoSession(raw: slots[index].sessionRaw), context: context) != nil
    else { return nil }
    return index
  }

  private func link(_ index: Int, session: KMetalVideoSession) {
    guard let sessionIndex = sessionIndex(session) else { return }
    let oldHead = sessionSlots[sessionIndex].head
    slots[index].previousInSession = -1
    slots[index].nextInSession = oldHead
    if oldHead >= 0 { slots[Int(oldHead)].previousInSession = Int32(index) }
    sessionSlots[sessionIndex].head = Int32(index)
    sessionSlots[sessionIndex].liveObjects += 1
  }

  private func unlink(_ index: Int) {
    let sessionIndex = KMetalVideoSession(raw: slots[index].sessionRaw).tableIndex
    guard sessionIndex < sessionSlots.count else { return }
    let previous = slots[index].previousInSession
    let next = slots[index].nextInSession
    if previous >= 0 {
      slots[Int(previous)].nextInSession = next
    } else {
      sessionSlots[sessionIndex].head = next
    }
    if next >= 0 { slots[Int(next)].previousInSession = previous }
    slots[index].previousInSession = -1
    slots[index].nextInSession = -1
    if sessionSlots[sessionIndex].liveObjects != 0 {
      sessionSlots[sessionIndex].liveObjects -= 1
    }
  }

  private mutating func publish(
    session: KMetalVideoSession, context: borrowing KMetalContext,
    role: KMetalVideoObjectRole, storage: KMetalVideoObjectStorage,
    buffer: KMetalBuffer, texture: KMetalTexture,
    binding: UInt64, address: UInt64, bytes: UInt64, access: UInt64,
    width: UInt32, height: UInt32, format: UInt32, usage: UInt64,
    protectedMemory: Bool, description: KMetalVideoSessionDescription
  ) -> KMetalVideoObject? {
    guard freeHead >= 0, let sessionIndex = sessionIndex(session) else { return nil }
    if role == .referenceFrame,
      sessionSlots[sessionIndex].activeReferences >= description.referenceCapacity
    { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].sessionRaw = session.raw
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].role = role
    slots[index].storage = storage
    slots[index].buffer = buffer
    slots[index].texture = texture
    slots[index].binding = binding
    slots[index].address = address
    slots[index].bytes = bytes
    slots[index].access = access
    slots[index].width = width
    slots[index].height = height
    slots[index].format = format
    slots[index].usage = usage
    slots[index].protectedMemory = protectedMemory
    slots[index].uses = 0
    link(index, session: session)
    if role == .referenceFrame { sessionSlots[sessionIndex].activeReferences += 1 }
    count += 1
    return KMetalVideoObject(raw: Self.ticket(generation: slots[index].generation, index: index))
  }

  /// Admit a linear buffer as a bitstream input, bitstream output or
  /// entropy-state object.
  /// `protectedMemory` is trusted memory-composition evidence supplied by the
  /// driver, never client input. It must exactly match the session's
  /// protectedness. Bitstream input requires device-read access; entropy
  /// state requires device-read and device-write access. nil publishes
  /// nothing and retains nothing.
  public mutating func createBuffer(
    session: KMetalVideoSession, role: KMetalVideoObjectRole,
    buffer: KMetalBuffer, protectedMemory: Bool,
    context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    buffers: inout KMetalBufferTable
  ) -> KMetalVideoObject? {
    guard role.usesBuffer,
      let sessionDescription = sessions.resolve(session, context: context),
      protectedMemory == sessionDescription.protected,
      let resource = buffers.resolve(buffer, context: context),
      resource.access & role.requiredBufferAccess == role.requiredBufferAccess
    else { return nil }
    guard buffers.beginUse(buffer, context: context) else { return nil }
    guard let object = publish(
      session: session, context: context, role: role, storage: .buffer,
      buffer: buffer, texture: KMetalTexture(raw: 0),
      binding: resource.binding, address: resource.address, bytes: resource.bytes,
      access: resource.access, width: 0, height: 0, format: 0, usage: 0,
      protectedMemory: protectedMemory, description: sessionDescription)
    else {
      buffers.endUse(buffer)
      return nil
    }
    return object
  }

  /// Admit a texture as a reference frame, reconstruction buffer or output
  /// image. The texture must carry the explicit video-reference usage, match
  /// the session's protected boundary exactly and have dimensions inside the
  /// session's admitted resolution range. An output image additionally uses
  /// exactly the session's output format. nil publishes nothing and retains
  /// nothing.
  public mutating func createTexture(
    session: KMetalVideoSession, role: KMetalVideoObjectRole,
    texture: KMetalTexture, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    textures: inout KMetalTextureTable
  ) -> KMetalVideoObject? {
    guard !role.usesBuffer,
      let sessionDescription = sessions.resolve(session, context: context),
      let resource = textures.resolve(texture, context: context),
      resource.permitsUsage(KMetalTextureUsage.videoReference),
      resource.width >= sessionDescription.minWidth,
      resource.width <= sessionDescription.maxWidth,
      resource.height >= sessionDescription.minHeight,
      resource.height <= sessionDescription.maxHeight
    else { return nil }
    let protectedMemory = resource.usage & KMetalTextureUsage.protected != 0
    guard protectedMemory == sessionDescription.protected,
      role != .outputImage || resource.format == sessionDescription.outputFormat
    else { return nil }
    guard textures.retain(texture) else { return nil }
    guard let object = publish(
      session: session, context: context, role: role, storage: .texture,
      buffer: KMetalBuffer(raw: 0), texture: texture,
      binding: resource.binding, address: 0, bytes: 0, access: 0,
      width: resource.width, height: resource.height,
      format: resource.format, usage: resource.usage,
      protectedMemory: protectedMemory, description: sessionDescription)
    else {
      textures.release(texture)
      return nil
    }
    return object
  }

  private func description(of slot: KMetalVideoObjectSlot) -> KMetalVideoObjectDescription {
    KMetalVideoObjectDescription(
      session: KMetalVideoSession(raw: slot.sessionRaw), role: slot.role,
      storage: slot.storage, buffer: slot.buffer, texture: slot.texture,
      binding: slot.binding, address: slot.address, bytes: slot.bytes,
      access: slot.access, width: slot.width, height: slot.height,
      format: slot.format, usage: slot.usage, protectedMemory: slot.protectedMemory)
  }

  /// Resolve an object admission for new work in `context`. Resolution
  /// revalidates the live session and context epoch; the resource facts
  /// returned are the immutable private facts captured at admission, not
  /// mutable client memory or a numerical ID alone.
  public func resolve(
    _ object: KMetalVideoObject, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable
  ) -> KMetalVideoObjectDescription? {
    guard let index = open(object, context: context, sessions: sessions) else { return nil }
    return description(of: slots[index])
  }

  /// Count submitted device work that names the object. false when the
  /// object reference is closed, the session ended, or this is not the
  /// admitting context and epoch.
  public mutating func beginUse(
    _ object: KMetalVideoObject, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable
  ) -> Bool {
    guard let index = open(object, context: context, sessions: sessions),
      slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// One use ended. Uses submitted before close still count here.
  public mutating func endUse(_ object: KMetalVideoObject) {
    guard let index = held(object.raw), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether submitted device work still names the object.
  public func inUse(_ object: KMetalVideoObject) -> Bool {
    guard let index = held(object.raw) else { return false }
    return slots[index].uses != 0
  }

  /// Whether admissions of `session` still retain resource memory. This is
  /// the exact drain evidence a session close must compose; it remains false
  /// even after object references close until device execution and family
  /// references have drained and the resource retention was released.
  public func referencesDrained(for session: KMetalVideoSession) -> Bool {
    guard let index = sessionIndex(session) else { return false }
    return sessionSlots[index].liveObjects == 0
  }

  /// The number of open reference-frame admissions of `session`. Capacity is
  /// enforced at admission, and closing a reference releases its capacity at
  /// once even though its memory may drain later.
  public func activeReferences(for session: KMetalVideoSession) -> UInt32 {
    guard let index = sessionIndex(session) else { return 0 }
    return sessionSlots[index].activeReferences
  }

  /// Close the object's own reference and release the retained resource when
  /// its exact lifetime has drained. The first call ends resolution at once.
  /// `referencesDrained` is trusted family evidence that reference frames,
  /// reconstruction buffers, entropy state and firmware execution references
  /// for this object are gone; it is consulted only after submitted uses
  /// drain. Releasing the object also releases the one buffer or texture use
  /// the admission itself held.
  public mutating func close(
    _ object: KMetalVideoObject,
    sessions: borrowing KMetalVideoSessionTable,
    buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable,
    referencesDrained: () -> Bool
  ) -> KMetalVideoObjectRelease {
    guard let index = held(object.raw) else { return .refused }
    if !slots[index].closed {
      slots[index].closed = true
      if slots[index].role == .referenceFrame {
        let sessionIndex = KMetalVideoSession(raw: slots[index].sessionRaw).tableIndex
        if sessionIndex < sessionSlots.count,
          sessionSlots[sessionIndex].activeReferences != 0
        { sessionSlots[sessionIndex].activeReferences -= 1 }
      }
    }
    guard slots[index].uses == 0, referencesDrained() else { return .draining }
    let buffer = slots[index].buffer
    let texture = slots[index].texture
    let storage = slots[index].storage
    unlink(index)
    let generation = slots[index].generation
    slots[index] = KMetalVideoObjectSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    switch storage {
    case .buffer: buffers.endUse(buffer)
    case .texture: textures.release(texture)
    }
    return .released
  }

  /// End every object admission of one session without scanning unrelated
  /// objects. Objects already draining remain linked and are revisited on a
  /// later call. The cost is proportional to this session's live admissions.
  /// True means every admission released its resource retention; false means
  /// at least one is honestly draining.
  public mutating func closeSession(
    _ session: KMetalVideoSession,
    sessions: borrowing KMetalVideoSessionTable,
    buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable,
    referencesDrained: (KMetalVideoObject) -> Bool
  ) -> Bool {
    guard let sessionIndex = sessionIndex(session) else { return false }
    var cursor = sessionSlots[sessionIndex].head
    var allReleased = true
    while cursor >= 0 {
      let index = Int(cursor)
      let next = slots[index].nextInSession
      let object = KMetalVideoObject(
        raw: Self.ticket(generation: slots[index].generation, index: index))
      let result = close(
        object, sessions: sessions, buffers: &buffers, textures: &textures,
        referencesDrained: { referencesDrained(object) })
      if result != .released { allReleased = false }
      cursor = next
    }
    return allReleased
  }
}
