/// MosaicDisplay profile 1 wire values and lane ordering (MosaicDisplay.md,
/// "Surface profile 1" and "Transport profile 1"). This file deliberately
/// contains no ring implementation: the shared-memory ring transport only
/// copies opaque fixed slots, while these values are what the guest and the
/// device validate after a slot has been copied into private memory. No wire
/// identifier is authority by itself; the trusted lane/surface registration
/// remains the composition's evidence.
///
/// All multi-byte wire fields are little-endian. The helper accessors avoid
/// typed accesses into transport memory so unaligned storage, endianness and
/// padding rules are the same on every architecture.

private func mosaicStore(
  _ value: UInt64, width: Int, at offset: Int,
  into bytes: UnsafeMutableRawBufferPointer
) {
  for index in 0..<width {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
  }
}

private func mosaicLoad(
  _ bytes: UnsafeRawBufferPointer, at offset: Int, width: Int
) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width {
    value |= UInt64(bytes[offset + index]) << UInt64(8 * index)
  }
  return value
}

/// Fixed wire constants of MosaicDisplay profile 1.
public enum MosaicDisplayWire {
  /// A command is one complete fixed transport slot.
  public static let commandSlotBytes = 64
  /// The semantic completion record is 32 bytes.
  public static let receiptPayloadBytes = 32
  /// A completion record occupies a 64-byte transport slot; bytes 32...63
  /// are reserved zero and are validated before the record is interpreted.
  public static let receiptSlotBytes = 64
  /// Profile 1 admits 1...16,384 pixels on either axis.
  public static let maximumDimension: UInt32 = 16_384

  fileprivate static let commandMagic: UInt64 = 0x3153_4d54 // ASCII TMS1
  fileprivate static let receiptMagic: UInt64 = 0x3143_4d54 // ASCII TMC1
  fileprivate static let version: UInt64 = 1
  fileprivate static let clearOpcode: UInt64 = 1
  fileprivate static let blitOpcode: UInt64 = 2

  public static func validDimension(_ value: UInt32) -> Bool {
    value != 0 && value <= maximumDimension
  }

  /// Whether a ring capacity is inside the transport envelope: a power of
  /// two from 64 through 65,536. Geometry is negotiated trusted state and is
  /// never read back from writable ring memory.
  public static func validRingCapacity(_ capacity: Int) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity.nonzeroBitCount == 1
  }

  /// Exact half-open span overlap. Empty spans have no bytes and therefore no
  /// overlap; callers validate nonzero required spans separately. The
  /// subtraction form never overflows, including for spans ending at
  /// `UInt64.max`.
  public static func spansOverlap(
    firstBase: UInt64, firstBytes: UInt64,
    secondBase: UInt64, secondBytes: UInt64
  ) -> Bool {
    guard firstBytes != 0, secondBytes != 0 else { return false }
    if firstBase <= secondBase {
      return secondBase - firstBase < firstBytes
    }
    return firstBase - secondBase < secondBytes
  }
}

/// Trusted geometry of the two fixed rings of one MosaicDisplay transport.
/// Command and completion slots are both 64 bytes in profile 1. The counts
/// include the two cache-line-separated position words at bytes 0 and 64 and
/// the slots beginning at byte 128.
public struct MosaicDisplayTransportGeometry: Equatable, Sendable {
  public let commandCapacity: Int
  public let receiptCapacity: Int

  public init?(commandCapacity: Int, receiptCapacity: Int) {
    guard MosaicDisplayWire.validRingCapacity(commandCapacity),
      MosaicDisplayWire.validRingCapacity(receiptCapacity)
    else { return nil }
    self.commandCapacity = commandCapacity
    self.receiptCapacity = receiptCapacity
  }

  public var commandBytes: UInt64 {
    UInt64(128 + commandCapacity * MosaicDisplayWire.commandSlotBytes)
  }

  public var receiptBytes: UInt64 {
    UInt64(128 + receiptCapacity * MosaicDisplayWire.receiptSlotBytes)
  }

  /// The one-past-end address of a ring span, or nil when it would pass the
  /// addressable-memory end. A wrapped span is never valid transport memory.
  public func commandEnd(base: UInt64) -> UInt64? {
    commandBytes <= UInt64.max - base ? base + commandBytes : nil
  }

  public func receiptEnd(base: UInt64) -> UInt64? {
    receiptBytes <= UInt64.max - base ? base + receiptBytes : nil
  }

  /// Whether two guest-physical ring bases form valid exact disjoint spans
  /// for this geometry. Profile negotiation requires 128-byte alignment and
  /// evaluates overlap before any ring byte is initialized; an overlapping or
  /// wrapping pair is refusal, never a weaker lane.
  public func validDisjointSpans(commandBase: UInt64, receiptBase: UInt64) -> Bool {
    guard commandBase % 128 == 0, receiptBase % 128 == 0,
      commandEnd(base: commandBase) != nil, receiptEnd(base: receiptBase) != nil
    else { return false }
    return !MosaicDisplayWire.spansOverlap(
      firstBase: commandBase, firstBytes: commandBytes,
      secondBase: receiptBase, secondBytes: receiptBytes)
  }
}

/// Trusted linear BGRA8 image geometry of profile 1. When the registered
/// backing is larger than the tightly packed image, only the first
/// `pixelBytes` bytes are image data; later bytes are owner padding and are
/// never pixels.
public struct MosaicDisplayImageGeometry: Equatable, Sendable {
  public let width: UInt32
  public let height: UInt32
  public let backingBytes: UInt64
  public let pixelBytes: UInt64

  public init?(width: UInt32, height: UInt32, backingBytes: UInt64) {
    guard MosaicDisplayWire.validDimension(width), MosaicDisplayWire.validDimension(height)
    else { return nil }
    let pixels = UInt64(width) * UInt64(height) * 4
    guard pixels <= backingBytes else { return nil }
    self.width = width
    self.height = height
    self.backingBytes = backingBytes
    pixelBytes = pixels
  }

  /// Whether this backing registration exactly matches the dimensions a wire
  /// command names. Padding does not alter image geometry.
  public func matches(width: UInt32, height: UInt32) -> Bool {
    self.width == width && self.height == height
  }
}

/// The operation of one MosaicDisplay profile-1 command. A blit source is a
/// context-local registered image identity, never a pointer, handle, GPU
/// address or authority-carrying capability.
public enum MosaicDisplayOperation: Equatable, Sendable {
  /// Linear BGRA8 pixel value, with blue in the low byte.
  case clear(UInt32)
  /// Nonzero context-local source image registration.
  case blit(UInt64)
}

/// One validated profile-1 command record. Construction and decoding both
/// apply the wire invariants: version 1 exactly, exact opcode form, nonzero
/// epoch, serial, surface and deadline, dimensions inside the profile and a
/// zero reserved word. Exact surface geometry and registration authority are
/// checked separately against trusted facts.
public struct MosaicDisplayCommand: Equatable, Sendable {
  public let epoch: UInt64
  public let serial: UInt64
  public let surface: UInt64
  public let deadline: UInt64
  public let width: UInt32
  public let height: UInt32
  public let operation: MosaicDisplayOperation

  public init?(
    epoch: UInt64, serial: UInt64, surface: UInt64, deadline: UInt64,
    width: UInt32, height: UInt32, operation: MosaicDisplayOperation
  ) {
    guard epoch != 0, serial != 0, surface != 0, deadline != 0,
      MosaicDisplayWire.validDimension(width), MosaicDisplayWire.validDimension(height)
    else { return nil }
    if case .blit(let source) = operation, source == 0 { return nil }
    self.epoch = epoch
    self.serial = serial
    self.surface = surface
    self.deadline = deadline
    self.width = width
    self.height = height
    self.operation = operation
  }

  /// Encode exactly one 64-byte command slot. The whole slot is zeroed first
  /// so bytes not defined by the record can never carry prior-generation
  /// information or be interpreted as extension fields.
  @discardableResult
  public func encode(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == MosaicDisplayWire.commandSlotBytes, bytes.baseAddress != nil
    else { return false }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    mosaicStore(MosaicDisplayWire.commandMagic, width: 4, at: 0, into: bytes)
    mosaicStore(MosaicDisplayWire.version, width: 2, at: 4, into: bytes)
    switch operation {
    case .clear(let pixel):
      mosaicStore(MosaicDisplayWire.clearOpcode, width: 2, at: 6, into: bytes)
      mosaicStore(UInt64(pixel), width: 4, at: 48, into: bytes)
    case .blit(let source):
      mosaicStore(MosaicDisplayWire.blitOpcode, width: 2, at: 6, into: bytes)
      mosaicStore(source, width: 8, at: 32, into: bytes)
    }
    mosaicStore(epoch, width: 8, at: 8, into: bytes)
    mosaicStore(serial, width: 8, at: 16, into: bytes)
    mosaicStore(surface, width: 8, at: 24, into: bytes)
    mosaicStore(deadline, width: 8, at: 40, into: bytes)
    mosaicStore(UInt64(width), width: 4, at: 52, into: bytes)
    mosaicStore(UInt64(height), width: 4, at: 56, into: bytes)
    return true
  }

  /// Decode one private copy of a complete command slot. Passing memory still
  /// shared with the peer is a transport violation of the caller, not something
  /// this initializer can detect; the type name documents the required copy.
  public init?(decodingCopy bytes: UnsafeRawBufferPointer) {
    guard bytes.count == MosaicDisplayWire.commandSlotBytes,
      mosaicLoad(bytes, at: 0, width: 4) == MosaicDisplayWire.commandMagic,
      mosaicLoad(bytes, at: 4, width: 2) == MosaicDisplayWire.version,
      mosaicLoad(bytes, at: 60, width: 4) == 0
    else { return nil }
    let epoch = mosaicLoad(bytes, at: 8, width: 8)
    let serial = mosaicLoad(bytes, at: 16, width: 8)
    let surface = mosaicLoad(bytes, at: 24, width: 8)
    let source = mosaicLoad(bytes, at: 32, width: 8)
    let deadline = mosaicLoad(bytes, at: 40, width: 8)
    let pixel = UInt32(mosaicLoad(bytes, at: 48, width: 4))
    let width = UInt32(mosaicLoad(bytes, at: 52, width: 4))
    let height = UInt32(mosaicLoad(bytes, at: 56, width: 4))
    let operation: MosaicDisplayOperation
    switch mosaicLoad(bytes, at: 6, width: 2) {
    case MosaicDisplayWire.clearOpcode where source == 0:
      operation = .clear(pixel)
    case MosaicDisplayWire.blitOpcode where source != 0 && pixel == 0:
      operation = .blit(source)
    default:
      return nil
    }
    self.init(
      epoch: epoch, serial: serial, surface: surface, deadline: deadline,
      width: width, height: height, operation: operation)
  }

  /// Whether the wire command exactly names the trusted surface registration
  /// it claims. Width, height, epoch and surface equality are all required;
  /// equality of client/context/compositor is lane state rather than bytes in
  /// the command.
  public func names(_ facts: MosaicDisplaySurfaceFacts) -> Bool {
    epoch == facts.epoch && surface == facts.surface && width == facts.width
      && height == facts.height
  }
}

/// Trusted registration facts beneath one wire surface identity. These are
/// the fields the lane may use to interpret local wire IDs; they are never
/// parsed from the command ring. `client`, `context` and `compositor` are
/// kernel/driver identities of the registration and are not broadcast in the
/// command record.
public struct MosaicDisplaySurfaceFacts: Equatable, Sendable {
  public let client: UInt64
  public let context: UInt64
  public let compositor: UInt64
  public let epoch: UInt64
  public let surface: UInt64
  public let width: UInt32
  public let height: UInt32

  public init?(
    client: UInt64, context: UInt64, compositor: UInt64, epoch: UInt64,
    surface: UInt64, width: UInt32, height: UInt32
  ) {
    guard client != 0, context != 0, compositor != 0, epoch != 0, surface != 0,
      MosaicDisplayWire.validDimension(width), MosaicDisplayWire.validDimension(height)
    else { return nil }
    self.client = client
    self.context = context
    self.compositor = compositor
    self.epoch = epoch
    self.surface = surface
    self.width = width
    self.height = height
  }

  /// Whether a replacement registration is a rebind of this same transport
  /// lane. Surface identity and geometry may change; process, context,
  /// compositor and lane epoch may not. The monotonic serial state is owned
  /// by the lane and deliberately survives such a rebind.
  public func sameLane(as replacement: Self) -> Bool {
    replacement.client == client && replacement.context == context
      && replacement.compositor == compositor && replacement.epoch == epoch
  }
}

/// The completion phases of one frame. `rendered` is exact GPU completion;
/// `released` means the compositor no longer samples the source and may occur
/// only after rendered; `failed` is terminal failure ownership.
public enum MosaicDisplayPhase: UInt16, Equatable, Sendable {
  case rendered = 1
  case released = 2
  case failed = 3
}

/// One validated completion record. Nonzero epoch, serial and surface are
/// required even though their authority still comes from matching an active
/// frame of the lane.
public struct MosaicDisplayReceipt: Equatable, Sendable {
  public let phase: MosaicDisplayPhase
  public let epoch: UInt64
  public let serial: UInt64
  public let surface: UInt64

  public init?(phase: MosaicDisplayPhase, epoch: UInt64, serial: UInt64, surface: UInt64) {
    guard epoch != 0, serial != 0, surface != 0 else { return nil }
    self.phase = phase
    self.epoch = epoch
    self.serial = serial
    self.surface = surface
  }

  /// Encode the semantic 32-byte completion record, not a whole transport
  /// slot. Most transport callers should use `encodeSlot(into:)`.
  @discardableResult
  public func encodePayload(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == MosaicDisplayWire.receiptPayloadBytes, bytes.baseAddress != nil
    else { return false }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    mosaicStore(MosaicDisplayWire.receiptMagic, width: 4, at: 0, into: bytes)
    mosaicStore(MosaicDisplayWire.version, width: 2, at: 4, into: bytes)
    mosaicStore(UInt64(phase.rawValue), width: 2, at: 6, into: bytes)
    mosaicStore(epoch, width: 8, at: 8, into: bytes)
    mosaicStore(serial, width: 8, at: 16, into: bytes)
    mosaicStore(surface, width: 8, at: 24, into: bytes)
    return true
  }

  /// Encode one zero-padded 64-byte transport slot.
  @discardableResult
  public func encodeSlot(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == MosaicDisplayWire.receiptSlotBytes, let base = bytes.baseAddress
    else { return false }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    return encodePayload(
      into: UnsafeMutableRawBufferPointer(
        start: base, count: MosaicDisplayWire.receiptPayloadBytes))
  }

  /// Decode one private copy of the semantic 32-byte completion record.
  public init?(decodingPayloadCopy bytes: UnsafeRawBufferPointer) {
    guard bytes.count == MosaicDisplayWire.receiptPayloadBytes,
      mosaicLoad(bytes, at: 0, width: 4) == MosaicDisplayWire.receiptMagic,
      mosaicLoad(bytes, at: 4, width: 2) == MosaicDisplayWire.version,
      let phase = MosaicDisplayPhase(rawValue: UInt16(mosaicLoad(bytes, at: 6, width: 2)))
    else { return nil }
    self.init(
      phase: phase,
      epoch: mosaicLoad(bytes, at: 8, width: 8),
      serial: mosaicLoad(bytes, at: 16, width: 8),
      surface: mosaicLoad(bytes, at: 24, width: 8))
  }

  /// Decode one private copy of a complete transport slot. Nonzero bytes in
  /// the reserved second half are malformed wire input, never an extension.
  public init?(decodingSlotCopy bytes: UnsafeRawBufferPointer) {
    guard bytes.count == MosaicDisplayWire.receiptSlotBytes, let base = bytes.baseAddress
    else { return nil }
    for index in MosaicDisplayWire.receiptPayloadBytes..<MosaicDisplayWire.receiptSlotBytes
    where bytes[index] != 0 {
      return nil
    }
    self.init(
      decodingPayloadCopy: UnsafeRawBufferPointer(
        start: base, count: MosaicDisplayWire.receiptPayloadBytes))
  }
}

/// Admission of one command into a serial MosaicDisplay surface lane.
public enum MosaicDisplaySubmissionState: Equatable, Sendable {
  case admitted
  /// The command does not exactly name the lane's live trusted registration.
  case foreignSurface
  /// A blit named its destination surface as its source. Backing overlap is
  /// normally proved from registrations, but exact identity equality is
  /// already enough to refuse the copy at the lane boundary.
  case aliasingSource
  /// Serials are monotonic and nonzero; equal or older values cannot become
  /// a new frame even though gaps are legal.
  case staleSerial
  /// Profile 1 has one outstanding frame per surface. The current frame is
  /// outstanding until release or terminal failure ownership.
  case frameOutstanding
  /// The supplied current time is not before the command's deadline.
  case expiredDeadline
  /// The lane was retired or terminally failed.
  case retired
}

/// Admission of one copied receipt against the active frame of a lane.
public enum MosaicDisplayReceiptState: Equatable, Sendable {
  case rendered
  case released
  case failed
  /// No frame is outstanding, so even an otherwise well-formed receipt has
  /// nothing it can complete.
  case inactive
  /// Epoch or surface does not name this lane's active registration.
  case foreignSurface
  /// The serial is older than the active frame.
  case staleSerial
  /// The serial is newer than the frame the lane actually owns.
  case futureSerial
  /// Rendered may happen once, and release may happen once after it.
  case duplicatePhase
  /// Release before rendered is reordered evidence, not a completion.
  case reorderedPhase
  /// The lane is terminal. Its outstanding identity remains readable for
  /// drain, but further wire evidence cannot alter ownership.
  case retired
}

/// The serial wire-order owner of one MosaicDisplay surface. It is move-only
/// because copying monotonic serial or frame ownership state would create two
/// competing answers to whether a serial or receipt was already seen.
///
/// The type validates only the transport/profile ordering: exact trusted
/// surface geometry, nonzero monotonic serials, one outstanding frame and the
/// rendered/released/failed phase order. Ring copying, source-image retention,
/// backing disjointness, scanout ownership and resource draining remain the
/// surrounding driver or device composition. In particular `.failed` retires
/// the lane while preserving ``outstandingSerial`` so the owner can drain the
/// exact frame's references instead of losing them behind a successful-looking
/// empty state.
public struct MosaicDisplaySurfaceLane: ~Copyable {
  private var facts: MosaicDisplaySurfaceFacts
  private var highestSerial: UInt64 = 0
  private var activeSerial: UInt64 = 0
  private var rendered = false
  private var retired = false

  public init(facts: MosaicDisplaySurfaceFacts) {
    self.facts = facts
  }

  public var currentFacts: MosaicDisplaySurfaceFacts { facts }
  public var isRetired: Bool { retired }
  public var isReusable: Bool { !retired && activeSerial == 0 }
  public var outstandingSerial: UInt64? { activeSerial == 0 ? nil : activeSerial }
  public var outstandingRendered: Bool { activeSerial != 0 && rendered }

  /// Rebind this lane to a fresh registration of the same client, context,
  /// compositor and lane epoch. Rebind is refused while a frame is
  /// outstanding because receipts carry no registration generation; accepting
  /// one would make older evidence indistinguishable from evidence for the
  /// replacement surface.
  @discardableResult
  public mutating func rebind(to replacement: MosaicDisplaySurfaceFacts) -> Bool {
    guard isReusable, facts.sameLane(as: replacement) else { return false }
    facts = replacement
    return true
  }

  /// Admit a validated command at the instant the transport accepted its
  /// complete copy. The caller supplies the trusted current time because the
  /// deadline belongs to the scheduler work interval rather than to this lane.
  /// Ring full/non-submission must be handled before this call: a command
  /// that never reached the transport is never admitted and does not consume
  /// its serial.
  public mutating func submit(
    _ command: MosaicDisplayCommand, at now: UInt64
  ) -> MosaicDisplaySubmissionState {
    guard !retired else { return .retired }
    guard command.names(facts) else { return .foreignSurface }
    if case .blit(let source) = command.operation, source == facts.surface {
      return .aliasingSource
    }
    guard command.serial > highestSerial else { return .staleSerial }
    guard activeSerial == 0 else { return .frameOutstanding }
    guard now < command.deadline else { return .expiredDeadline }
    highestSerial = command.serial
    activeSerial = command.serial
    rendered = false
    return .admitted
  }

  /// Admit one receipt copied from the completion ring. Positive phase
  /// transitions are returned exactly once. Stale, future, reordered or
  /// duplicate evidence never clears the active frame and therefore cannot
  /// free another frame's backing.
  public mutating func complete(
    _ receipt: MosaicDisplayReceipt
  ) -> MosaicDisplayReceiptState {
    guard !retired else { return .retired }
    guard activeSerial != 0 else { return .inactive }
    guard receipt.epoch == facts.epoch, receipt.surface == facts.surface else {
      return .foreignSurface
    }
    guard receipt.serial >= activeSerial else { return .staleSerial }
    guard receipt.serial == activeSerial else { return .futureSerial }
    switch receipt.phase {
    case .rendered:
      guard !rendered else { return .duplicatePhase }
      rendered = true
      return .rendered
    case .released:
      guard rendered else { return .reorderedPhase }
      activeSerial = 0
      rendered = false
      return .released
    case .failed:
      retired = true
      return .failed
    }
  }

  /// Stop new submissions while retaining the exact outstanding frame
  /// identity for the owner's drain. Retirement is terminal for this lane
  /// generation; a fresh epoch and lane state are required for reuse.
  public mutating func retire() {
    retired = true
  }
}
