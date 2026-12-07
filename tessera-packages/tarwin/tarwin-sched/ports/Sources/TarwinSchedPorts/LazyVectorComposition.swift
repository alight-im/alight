import TarwinSched

/// Why fixed lazy-vector composition refused a boot generation. Every case
/// is machine-composition evidence; none is repaired by using partial
/// storage, because a thread whose unit state has nowhere exact to go must
/// never be admitted as if it had lazy-unit support.
public enum LazyVectorCompositionFailure: Equatable, Sendable {
  case malformedInput
  case duplicateUnit(ExtendedVectorUnit)
  case invalidGeometry(ExtendedVectorUnit)
  case overlappingMemory(ExtendedVectorUnit)
  case populationRefused(ExtendedVectorUnit)
  case bankRefused(ExtendedVectorUnit)
}

/// The pinned memory roles of one lazy unit's save-area bank. `backingBase`
/// names a contiguous slab of at least the unit plan's `totalBytes`, aligned
/// to `alignment`; `areas`, `records` and `state` are separate caller-pinned
/// bookkeeping storage. All roles remain pinned and private for the kernel's
/// life. The composition validates that the memory spans are disjoint before
/// it publishes a bank.
@safe
public struct LazyVectorUnitBootStorage {
  public let unit: ExtendedVectorUnit
  public let bytes: Int
  public let alignment: Int
  public let slots: Int
  public let backingBase: UInt64
  public let areas: UnsafeMutableBufferPointer<LazyVectorArea>
  public let records: UnsafeMutableBufferPointer<LazyVectorAreaRecord>
  public let state: UnsafeMutablePointer<LazyVectorAreaBankState>

  // Invariant: the caller of this `@unsafe` initializer keeps every memory
  // role pinned, disjoint and private for the composed bank's life. The
  // composition validates the disjointness it can prove from these spans.
  @_semantics("tarwin.context.any")
  @unsafe public init(
    unit: ExtendedVectorUnit, bytes: Int, alignment: Int, slots: Int,
    backingBase: UInt64,
    areas: UnsafeMutableBufferPointer<LazyVectorArea>,
    records: UnsafeMutableBufferPointer<LazyVectorAreaRecord>,
    state: UnsafeMutablePointer<LazyVectorAreaBankState>
  ) {
    self.unit = unit
    self.bytes = bytes
    self.alignment = alignment
    self.slots = slots
    self.backingBase = backingBase
    unsafe self.areas = areas
    unsafe self.records = records
    unsafe self.state = state
  }
}

/// A composed fixed-memory lazy-vector store. The value owns nothing: it is
/// the validated wiring over caller-pinned boot memory. `areas` is suitable
/// for every per-CPU architecture port of one machine because the banks are
/// shared composition-wide exactly as section 12.10 migration requires.
public struct LazyVectorComposition {
  public let areas: LazyVectorAreas
  public let sveSlots: Int
  public let smeSlots: Int
  public let amxSlots: Int

  @_semantics("tarwin.context.any")
  private init(areas: LazyVectorAreas, sveSlots: Int, smeSlots: Int, amxSlots: Int) {
    self.areas = areas
    self.sveSlots = sveSlots
    self.smeSlots = smeSlots
    self.amxSlots = amxSlots
  }

  private struct Span {
    var base: UInt64
    var end: UInt64
  }

  private struct UnitSpans {
    var backing: Span
    var areas: Span
    var records: Span
    var state: Span
  }

  private struct ValidatedUnit {
    var input: LazyVectorUnitBootStorage
    var plan: LazyVectorAreaPlan
    var spans: UnitSpans
  }

  private enum Validation {
    case success(ValidatedUnit)
    case failure(LazyVectorCompositionFailure)
  }

  /// The outcome of a whole-machine composition. This is a dedicated sum
  /// rather than `Result` because kernel composition must remain usable in
  /// Embedded Swift without dragging the Error existential into fixed boot
  /// plumbing.
  public enum Outcome {
    case success(LazyVectorComposition)
    case failure(LazyVectorCompositionFailure)
  }

  // Invariant: arithmetic is overflow-checked before `end` is formed.
  @_semantics("tarwin.context.any")
  private static func span(base: UInt64, bytes: Int) -> Span? {
    guard base != 0, bytes > 0, base <= UInt64.max - UInt64(bytes) else { return nil }
    return Span(base: base, end: base + UInt64(bytes))
  }

  // Invariant: `T` is used only for its layout stride; no element is read.
  @_semantics("tarwin.context.any")
  private static func bufferSpan<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Span? {
    guard let baseAddress = buffer.baseAddress else { return nil }
    let (bytes, overflow) = buffer.count.multipliedReportingOverflow(by: MemoryLayout<T>.stride)
    guard !overflow else { return nil }
    return span(base: UInt64(UInt(bitPattern: baseAddress)), bytes: bytes)
  }

  // Invariant: both spans were formed with overflow-checked ends.
  @_semantics("tarwin.context.any")
  private static func overlaps(_ first: Span, _ second: Span) -> Bool {
    first.base < second.end && second.base < first.end
  }

  // Invariant: span comparisons inspect addresses only and never dereference
  // either memory role.
  @_semantics("tarwin.context.any")
  private static func overlapsWithin(_ spans: UnitSpans) -> Bool {
    overlaps(spans.backing, spans.areas) || overlaps(spans.backing, spans.records)
      || overlaps(spans.backing, spans.state) || overlaps(spans.areas, spans.records)
      || overlaps(spans.areas, spans.state) || overlaps(spans.records, spans.state)
  }

  // Invariant: as `overlapsWithin`; the four roles of each unit are disjoint
  // memory roles, making every cross-product comparison necessary.
  @_semantics("tarwin.context.any")
  private static func overlapsAcross(_ first: UnitSpans, _ second: UnitSpans) -> Bool {
    overlaps(first.backing, second.backing) || overlaps(first.backing, second.areas)
      || overlaps(first.backing, second.records) || overlaps(first.backing, second.state)
      || overlaps(first.areas, second.backing) || overlaps(first.areas, second.areas)
      || overlaps(first.areas, second.records) || overlaps(first.areas, second.state)
      || overlaps(first.records, second.backing) || overlaps(first.records, second.areas)
      || overlaps(first.records, second.records) || overlaps(first.records, second.state)
      || overlaps(first.state, second.backing) || overlaps(first.state, second.areas)
      || overlaps(first.state, second.records) || overlaps(first.state, second.state)
  }

  // Invariant: every span returned names bytes in exactly one memory role of
  // `input`; no memory is accessed through them.
  @_semantics("tarwin.context.any")
  private static func validate(
    _ input: LazyVectorUnitBootStorage
  ) -> Validation {
    guard input.bytes > 0, input.slots > 0,
      unsafe input.areas.count == input.slots, unsafe input.records.count == input.slots,
      let plan = LazyVectorAreaPlan(
        bytes: input.bytes, alignment: input.alignment, slots: input.slots)
    else { return .failure(.invalidGeometry(input.unit)) }
    guard let backing = span(base: input.backingBase, bytes: plan.totalBytes),
      let areas = unsafe bufferSpan(input.areas),
      let records = unsafe bufferSpan(input.records),
      let state = span(
        base: UInt64(UInt(bitPattern: unsafe input.state)),
        bytes: MemoryLayout<LazyVectorAreaBankState>.size)
    else { return .failure(.invalidGeometry(input.unit)) }
    let spans = UnitSpans(backing: backing, areas: areas, records: records, state: state)
    guard !overlapsWithin(spans) else { return .failure(.overlappingMemory(input.unit)) }
    return .success(ValidatedUnit(input: input, plan: plan, spans: spans))
  }

  // Invariant: the three optional values are the complete fixed validation
  // state of a maximum of three architecture units.
  @_semantics("tarwin.context.any")
  private static func validatedUnit(
    _ unit: ExtendedVectorUnit, first: ValidatedUnit?, second: ValidatedUnit?,
    third: ValidatedUnit?
  ) -> ValidatedUnit? {
    if first?.input.unit == unit { return first }
    if second?.input.unit == unit { return second }
    if third?.input.unit == unit { return third }
    return nil
  }

  /// Compose the machine-wide pinned save-area store for the lazy units a
  /// kernel target actually has. `inputs` contains at most one entry for
  /// each unit; omitting a unit is the exact representation of a machine
  /// without it, so an empty input composes a machine with no lazy units. The byte size and alignment are architecture evidence:
  /// aarch64 derives SVE/SME sizes from `ArmLazyVectorLengths`, and x64
  /// derives AMX storage from `X64LazyAMXStorageLayout`. This operation does
  /// not know or reinterpret those layouts.
  ///
  /// Validation is whole-machine and fail-closed. Duplicate units, invalid
  /// geometry, undersized bookkeeping storage, misaligned or overflowing
  /// backing and any overlap among backing, descriptor, record or state
  /// memory reject the generation. Only after those proofs are complete are
  /// descriptors populated and banks initialized. On refusal every output
  /// byte written so far is initialization scratch and the caller discards
  /// the generation whole.
  ///
  /// The operation is linear in pinned slot capacity because descriptor and
  /// free-list memory must be initialized once. It is independent of CPU
  /// count and performs no work per thread at runtime. The implementation
  /// itself allocates nothing: there are at most three architecture units,
  /// so validation state is fixed and entirely on the caller's stack.
  // Invariant: all buffer indexes are checked against counts before writes.
  // Memory-span comparison uses addresses only; no foreign memory is read.
  @_semantics("tarwin.context.any")
  @unsafe public static func build(
    units inputStorage: UnsafeBufferPointer<LazyVectorUnitBootStorage>
  ) -> Outcome {
    guard inputStorage.count <= 3 else { return .failure(.malformedInput) }

    var seen: UInt8 = 0
    var first: ValidatedUnit?
    var second: ValidatedUnit?
    var third: ValidatedUnit?
    for inputIndex in 0..<inputStorage.count {
      let input = unsafe inputStorage[inputIndex]
      let bit = input.unit.bit
      guard seen & bit == 0 else { return .failure(.duplicateUnit(input.unit)) }
      seen |= bit
      let validated = validate(input)
      guard case let .success(unit) = validated else {
        guard case let .failure(error) = validated else { return .failure(.malformedInput) }
        return .failure(error)
      }
      if let existing = first, overlapsAcross(existing.spans, unit.spans) {
        return .failure(.overlappingMemory(input.unit))
      }
      if let existing = second, overlapsAcross(existing.spans, unit.spans) {
        return .failure(.overlappingMemory(input.unit))
      }
      if first == nil {
        first = unit
      } else if second == nil {
        second = unit
      } else {
        third = unit
      }
    }

    var sve: LazyVectorUnitBank?
    var sme: LazyVectorUnitBank?
    var amx: LazyVectorUnitBank?
    var sveSlots = 0
    var smeSlots = 0
    var amxSlots = 0
    for inputIndex in 0..<inputStorage.count {
      let input = unsafe inputStorage[inputIndex]
      let validated = validatedUnit(input.unit, first: first, second: second, third: third)
      guard let unit = validated, unit.input.unit == input.unit else {
        return .failure(.malformedInput)
      }
      let populated = unsafe unit.plan.populate(base: input.backingBase, into: input.areas)
      guard populated else { return .failure(.populationRefused(input.unit)) }
      guard let bank = unsafe LazyVectorUnitBank(
        state: input.state, areas: UnsafeBufferPointer(input.areas),
        records: input.records, minimumBytes: input.bytes, alignment: input.alignment)
      else { return .failure(.bankRefused(input.unit)) }
      switch input.unit {
      case .sve:
        sve = bank
        sveSlots = input.slots
      case .sme:
        sme = bank
        smeSlots = input.slots
      case .amx:
        amx = bank
        amxSlots = input.slots
      }
    }

    return .success(LazyVectorComposition(
      areas: LazyVectorAreas(sve: sve, sme: sme, amx: amx),
      sveSlots: sveSlots, smeSlots: smeSlots, amxSlots: amxSlots))
  }
}
