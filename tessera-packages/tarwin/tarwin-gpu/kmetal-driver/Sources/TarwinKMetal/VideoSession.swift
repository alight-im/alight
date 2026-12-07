/// Whether a video session decodes or encodes (Tarwin.md section 22.11).
/// The two are separate operation classes because KMetal entitles them
/// separately; neither is implied by render, compute or a codec capability.
public enum KMetalVideoSessionKind: UInt8, Equatable {
  case decode = 1
  case encode = 2

  public var operation: UInt64 {
    switch self {
    case .decode: return KMetalOperation.videoDecode
    case .encode: return KMetalOperation.videoEncode
    }
  }
}

/// The exact immutable shape of one video session. Codec, profile, level
/// and output format are family-verified identifiers: the table compares
/// and retains them exactly but never interprets their meaning. The
/// resolution range is part of admission, not a mutable client assertion,
/// because reference frames, reconstruction buffers and output images are
/// sized from it.
public struct KMetalVideoSessionDescriptor: Equatable {
  public let kind: KMetalVideoSessionKind
  public let codec: UInt32
  public let profile: UInt32
  public let level: UInt32
  public let minWidth: UInt32
  public let maxWidth: UInt32
  public let minHeight: UInt32
  public let maxHeight: UInt32
  public let referenceCapacity: UInt32
  public let outputFormat: UInt32
  public let protected: Bool

  public init?(
    kind: KMetalVideoSessionKind, codec: UInt32, profile: UInt32, level: UInt32,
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

  internal var requiredOperations: UInt64 {
    kind.operation | (protected ? KMetalOperation.protected : 0)
  }
}

/// Trusted family hardware evidence for one exact requested session shape,
/// produced by the family from hardware facts before asking the table.
/// `isolated` means the engine keeps this session's memory, references and
/// firmware state separated from other clients; without it creation fails
/// rather than emulating isolation with weaker memory lifetime (Tarwin.md
/// sections 22.6 rule 3 and 22.11 rule 1). `protectedPath` is the hardware's
/// protected path for protected sessions.
public struct KMetalVideoCapability: Equatable {
  public let kind: KMetalVideoSessionKind
  public let codec: UInt32
  public let profile: UInt32
  public let level: UInt32
  public let minWidth: UInt32
  public let maxWidth: UInt32
  public let minHeight: UInt32
  public let maxHeight: UInt32
  public let referenceCapacity: UInt32
  public let outputFormat: UInt32
  public let isolated: Bool
  public let protectedPath: Bool

  public init(
    kind: KMetalVideoSessionKind, codec: UInt32, profile: UInt32, level: UInt32,
    minWidth: UInt32, maxWidth: UInt32, minHeight: UInt32, maxHeight: UInt32,
    referenceCapacity: UInt32, outputFormat: UInt32,
    isolated: Bool, protectedPath: Bool
  ) {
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

  /// Whether the hardware exactly admits the requested shape: same kind,
  /// codec, profile, level and output format, the requested resolution range
  /// inside the hardware's, the requested reference capacity no more than
  /// the hardware's, isolation present, and a protected path for a
  /// protected session.
  public func admits(_ descriptor: KMetalVideoSessionDescriptor) -> Bool {
    isolated && kind == descriptor.kind && codec == descriptor.codec
      && profile == descriptor.profile && level == descriptor.level
      && outputFormat == descriptor.outputFormat
      && descriptor.minWidth >= minWidth && descriptor.maxWidth <= maxWidth
      && descriptor.minHeight >= minHeight && descriptor.maxHeight <= maxHeight
      && descriptor.referenceCapacity <= referenceCapacity
      && (!descriptor.protected || protectedPath)
  }
}

/// A client reference to one admitted video session. It names a slot and a
/// generation of one table; it resolves only in the context that created it.
public struct KMetalVideoSession: Equatable {
  internal let raw: UInt64

  /// The fixed-capacity table index portion of the ticket. Generation
  /// validation remains the session table's work; dependent object tables use
  /// only this index for intrusive per-session ownership state.
  internal var tableIndex: Int { Int(raw & ((1 << 20) - 1)) }
}

/// Caller-owned storage of one video session.
public struct KMetalVideoSessionSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The client's reference is closed; reference, reconstruction, entropy
  /// and firmware drains decide when the slot may leave.
  internal var closed = false
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var kind = KMetalVideoSessionKind.decode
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
  /// Submitted GPU work that names the session and has not completed.
  internal var uses: UInt32 = 0

  public init() {}
}

/// What a session resolves to for a family executor: the immutable shape it
/// was admitted with. Bitstream parsing, firmware commands and the role of
/// each explicit object remain the family's work; the table never scans
/// memory for headers or frames.
public struct KMetalVideoSessionDescription: Equatable {
  public let kind: KMetalVideoSessionKind
  public let codec: UInt32
  public let profile: UInt32
  public let level: UInt32
  public let minWidth: UInt32
  public let maxWidth: UInt32
  public let minHeight: UInt32
  public let maxHeight: UInt32
  public let referenceCapacity: UInt32
  public let outputFormat: UInt32
  public let protected: Bool
}

/// What closing a session came to.
public enum KMetalVideoSessionRelease: Equatable {
  /// The session is gone and its slot can be reused.
  case released
  /// The reference is closed and names nothing any more, but submitted work
  /// or a reference, reconstruction, entropy or firmware reference has not
  /// drained. Ask again.
  case draining
  /// Not a session of this table.
  case refused
}

/// The explicit video sessions of one KMetal driver context set (Tarwin.md
/// sections 22.6 and 22.11).
///
/// A session is admitted only when trusted hardware capability evidence
/// exactly admits its shape, the hardware reports session isolation and a
/// protected path where the session is protected, and the live context
/// holds the matching video operation class plus the protected class where
/// required. Hardware without the codec, isolation or protected path fails
/// creation rather than emulating it. Every use resolves the generation
/// ticket again against the live context and epoch. Closing ends the client
/// reference at once while the slot drains behind submitted uses and the
/// family's drain evidence for reference frames, reconstruction buffers,
/// entropy state and firmware execution references. Every operation is a
/// direct index plus a generation.
public struct KMetalVideoSessionTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalVideoSessionSlot>
  private var freeHead: Int32 = -1
  /// Sessions whose shape evidence is held, closed ones included.
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<KMetalVideoSessionSlot>) {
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

  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> Self.indexBits
    else { return nil }
    return index
  }

  private func open(_ raw: UInt64, context: borrowing KMetalContext) -> Int? {
    guard context.acceptsWork, let index = held(raw), !slots[index].closed,
      slots[index].context == context.id, slots[index].epoch == context.epoch
    else { return nil }
    return index
  }

  private static func description(
    of slot: KMetalVideoSessionSlot
  ) -> KMetalVideoSessionDescription {
    KMetalVideoSessionDescription(
      kind: slot.kind, codec: slot.codec, profile: slot.profile, level: slot.level,
      minWidth: slot.minWidth, maxWidth: slot.maxWidth,
      minHeight: slot.minHeight, maxHeight: slot.maxHeight,
      referenceCapacity: slot.referenceCapacity, outputFormat: slot.outputFormat,
      protected: slot.protected)
  }

  /// Admit one session of `descriptor` in `context` when `capability`, the
  /// family's trusted hardware evidence, exactly admits it. nil when the
  /// shape, isolation, protected path or operation authority does not
  /// compose; nothing is kept then.
  public mutating func create(
    context: borrowing KMetalContext, capability: KMetalVideoCapability,
    descriptor: KMetalVideoSessionDescriptor
  ) -> KMetalVideoSession? {
    guard context.acceptsWork, capability.admits(descriptor),
      context.permits(descriptor.requiredOperations), freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].context = context.id
    slots[index].epoch = context.epoch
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
    slots[index].uses = 0
    count += 1
    return KMetalVideoSession(raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  /// Resolve a session for use in `context`. A session of another context,
  /// of an ended epoch or with a closed reference does not resolve.
  public func resolve(
    _ session: KMetalVideoSession, context: borrowing KMetalContext
  ) -> KMetalVideoSessionDescription? {
    guard let index = open(session.raw, context: context) else { return nil }
    return Self.description(of: slots[index])
  }

  /// Whether `texture` may enter `session` as an explicit image object of
  /// one command — a reference frame, reconstruction buffer, encoder input
  /// image or decoder output image (Tarwin.md section 22.11 rule 1). The
  /// object must resolve in the session's own live context, carry the
  /// video-reference usage and sit on the correct side of the protected
  /// boundary: protected memory never enters an unprotected session and a
  /// protected session never uses unprotected memory. Which role the object
  /// plays remains the family's command validation.
  public func validate(
    texture: KMetalTexture, in session: KMetalVideoSession,
    context: borrowing KMetalContext, textures: borrowing KMetalTextureTable
  ) -> Bool {
    guard let index = open(session.raw, context: context),
      let description = textures.resolve(texture, context: context),
      description.permitsUsage(KMetalTextureUsage.videoReference)
    else { return false }
    let textureProtected = description.usage & KMetalTextureUsage.protected != 0
    return textureProtected == slots[index].protected
  }

  /// Count submitted GPU work that names the session. The family backend
  /// calls it for every session of a command it publishes, and `endUse`
  /// when that work completed or was discarded. false when the session is
  /// closed or not this context's.
  public mutating func beginUse(
    _ session: KMetalVideoSession, context: borrowing KMetalContext
  ) -> Bool {
    guard let index = open(session.raw, context: context), slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// One use ended. It is counted for a closed session too, since work
  /// submitted before the close still completes.
  public mutating func endUse(_ session: KMetalVideoSession) {
    guard let index = held(session.raw), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether submitted GPU work still names the session.
  public func inUse(_ session: KMetalVideoSession) -> Bool {
    guard let index = held(session.raw) else { return false }
    return slots[index].uses != 0
  }

  /// Close the client's reference and retire the session when it can be
  /// (Tarwin.md section 22.6 rule 1). From the first call the session names
  /// nothing in new work, whatever the answer. The slot leaves once no
  /// submitted work names it and `referencesDrained` says the reference
  /// frames, reconstruction buffers, entropy state and firmware execution
  /// references the session owned are gone, so a stale or reused generation
  /// cannot admit new work and session memory is not reused while the
  /// device may still read it.
  public mutating func close(
    _ session: KMetalVideoSession, referencesDrained: () -> Bool
  ) -> KMetalVideoSessionRelease {
    guard let index = held(session.raw) else { return .refused }
    slots[index].closed = true
    guard slots[index].uses == 0, referencesDrained() else { return .draining }
    let generation = slots[index].generation
    slots[index] = KMetalVideoSessionSlot()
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
