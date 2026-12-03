/// The exact translation extent whose reuse is gated by one shootdown.
/// `context` means every translation of the revoked ASID/PCID; `pages` is a
/// page-aligned byte extent in that context. The architecture layer decides
/// whether the extent uses one instruction per page or a wider exact form.
public enum MemoryTranslationRevocationScope: Equatable, Sendable {
  case context
  case pages(base: UInt64, size: UInt64)
}

/// Memory/architecture composition boundary for TLB maintenance. One value
/// belongs to one translation-context identity (ASID/PCID). The caller owns
/// the context identity, the CPU-residency snapshot and the pinned global
/// shootdown coordinator; this type composes them so every architecture
/// operation receives exactly the validated scope and generation ticket.
///
/// `residentContext` is the scheduler/platform snapshot of the context
/// currently installed on each CPU. It must be produced under the same
/// ordering that prevents a CPU from entering the revoked context after its
/// snapshot without either becoming a target or first performing the required
/// invalidation. Nil means the CPU cannot hold this context.
///
/// The invalidation closures are architecture supplied. Broadcast and local
/// closures return true only after their required instruction and barrier
/// ordering is complete. `sendIpi` returns true when delivery was accepted;
/// completion still comes only from the target CPU's shootdown acknowledgment.
@safe
public struct MemoryTranslationRevocation: ~Copyable, @unchecked Sendable {
  private let coordinator: UnsafePointer<TranslationShootdown>
  public let contextID: UInt16

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(coordinator: UnsafePointer<TranslationShootdown>, contextID: UInt16) {
    unsafe self.coordinator = coordinator
    self.contextID = contextID
  }

  private func validPages(base: UInt64, size: UInt64, pageSize: UInt64) -> Bool {
    size != 0 && pageSize != 0 && base % pageSize == 0 && size % pageSize == 0
      && base <= UInt64.max - size
  }

  /// Begin invalidation of a page extent. False validation returns `.invalid`
  /// before any target is published or architecture operation is attempted.
  public borrowing func beginPages(
    base: UInt64, size: UInt64, pageSize: UInt64,
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    residentContext: (Int) -> UInt16?,
    broadcastInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    localInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    sendIpi: (Int, UInt64, UInt64, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    guard validPages(base: base, size: size, pageSize: pageSize) else { return .invalid }
    return begin(
      scope: .pages(base: base, size: size), initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable, residentContext: residentContext,
      broadcastInvalidate: broadcastInvalidate, localInvalidate: localInvalidate,
      sendIpi: sendIpi)
  }

  /// Begin invalidation of the entire context, the exact operation required
  /// before its ASID/PCID may be released for reuse.
  public borrowing func beginContext(
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    residentContext: (Int) -> UInt16?,
    broadcastInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    localInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    sendIpi: (Int, UInt64, UInt64, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    begin(
      scope: .context, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable, residentContext: residentContext,
      broadcastInvalidate: broadcastInvalidate, localInvalidate: localInvalidate,
      sendIpi: sendIpi)
  }

  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  private borrowing func begin(
    scope: MemoryTranslationRevocationScope,
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    residentContext: (Int) -> UInt16?,
    broadcastInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    localInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    sendIpi: (Int, UInt64, UInt64, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    let base: UInt64
    let size: UInt64
    switch scope {
    case .context:
      base = 0
      size = 0
    case .pages(let pageBase, let pageSize):
      base = pageBase
      size = pageSize
    }
    return unsafe coordinator.pointee.begin(
      initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      isTarget: { residentContext($0) == contextID },
      broadcastInvalidate: { ticket in broadcastInvalidate(base, size, ticket) },
      localInvalidate: { ticket in localInvalidate(base, size, ticket) },
      sendIpi: { cpu, ticket in sendIpi(cpu, base, size, ticket) })
  }

  /// Completion evidence for the active generation. Backing memory or a
  /// context identity may be reused only for `.complete`; `.pending`, `.busy`
  /// through a later begin, `.invalid` and `.failed` never authorize reuse.
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  public borrowing func completion() -> TranslationShootdownCompletion {
    unsafe coordinator.pointee.completion()
  }
}
