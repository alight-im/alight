import TarwinObject

/// Structural decoding of Tarwin §9.3's handle name. The type exists so every
/// edge path applies exactly the same zero, generation, index and salt rules;
/// user code never sees the fields as separately authoritative integers.
public struct HandleName: Equatable, Sendable {
  public let value: UInt64
  public let salt: UInt8
  public let generation: UInt64
  public let index: UInt32

  /// A nonzero value always has an in-range index because the layout's index
  /// field is exactly 20 bits. Generation zero is the internal retired state,
  /// never a live user name.
  @_semantics("tarwin.context.any")
  public init?(value: UInt64) {
    guard value != 0 else { return nil }
    let generation = (value >> 20) & HandleLayout.lastGeneration
    guard generation != 0 else { return nil }
    self.value = value
    self.salt = UInt8(truncatingIfNeeded: value >> 56)
    self.generation = generation
    self.index = UInt32(truncatingIfNeeded: value & HandleLayout.indexMask)
  }

  @_semantics("tarwin.context.any")
  public init?(salt: UInt8, generation: UInt64, index: UInt32) {
    guard generation != 0, generation <= HandleLayout.lastGeneration,
      index < HandleLayout.maximumSlots
    else { return nil }
    let value = (UInt64(salt) << 56) | (generation << 20) | UInt64(index)
    self.value = value
    self.salt = salt
    self.generation = generation
    self.index = index
  }

  @_semantics("tarwin.context.any")
  public func matches(value: UInt64, salt: UInt8) -> Bool {
    value != 0 && value == self.value && self.salt == salt
  }
}

public enum HandleNameRejection: UInt8, Equatable, Sendable {
  case zero
  case generationZero
  case generationOutOfRange
  case indexOutOfRange
  case saltMismatch
  case notThisName
}

/// What becomes of a table slot when a live name is invalidated. Generation
/// 2^36-1 is the last generation: recycling it would make an old user-supplied
/// bit pattern valid again, so the slot is retired rather than reused.
public enum HandleSlotAfterInvalidation: Equatable, Sendable {
  case reusable(generation: UInt64)
  case retired
  case invalidInternalGeneration
}

public enum HandleEdge {
  /// Validate the numeric edge conditions before indexing a table. This does
  /// not prove publication; it is the cheap rejection layer every lookup and
  /// mutation shares.
  @_semantics("tarwin.context.any")
  public static func structuralRejection(
    _ value: UInt64, salt: UInt8, slotCount: UInt32
  ) -> HandleNameRejection? {
    if value == 0 { return .zero }
    guard let name = HandleName(value: value) else { return .generationZero }
    if name.salt != salt { return .saltMismatch }
    if name.index >= min(slotCount, HandleLayout.maximumSlots) { return .indexOutOfRange }
    return nil
  }

  @_semantics("tarwin.context.any")
  public static func makeName(salt: UInt8, generation: UInt64, index: UInt32) -> UInt64 {
    HandleName(salt: salt, generation: generation, index: index)?.value ?? 0
  }

  /// Advance the internal generation after publishing invalidation. A slot
  /// starts at generation one. Every reuse advances it exactly once; at the
  /// terminal generation the slot leaves both the live and free populations.
  @_semantics("tarwin.context.any")
  public static func afterInvalidation(generation: UInt64) -> HandleSlotAfterInvalidation {
    guard generation != 0, generation <= HandleLayout.lastGeneration else {
      return .invalidInternalGeneration
    }
    if generation == HandleLayout.lastGeneration { return .retired }
    return .reusable(generation: generation + 1)
  }

  /// Whether a candidate internal generation may ever be published.
  @_semantics("tarwin.context.any")
  public static func publishableGeneration(_ generation: UInt64) -> Bool {
    generation != 0 && generation <= HandleLayout.lastGeneration
  }

  /// The architectural capacity edge of §9.3. Job policy can tighten but can
  /// never widen beyond 1,048,576 slots; zero storage is not a table.
  @_semantics("tarwin.context.any")
  public static func clampedTableLimit(storageSlots: UInt32, policyLimit: UInt32) -> UInt32 {
    min(min(storageSlots, policyLimit), HandleLayout.maximumSlots)
  }

  /// A process's initial generation one name at slot zero. This is not random:
  /// the process-random salt is what keeps cross-process and cross-boot values
  /// unpredictable, while generation/index remain structural table state.
  @_semantics("tarwin.context.any")
  public static func firstName(salt: UInt8) -> UInt64 {
    (UInt64(salt) << 56) | (1 << 20)
  }
}
