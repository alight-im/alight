import TarwinObject

/// Why a requested rights transition cannot be made. The system-call surface
/// folds the capability failures into AccessDenied; keeping them distinct here
/// makes the kernel's no-amplification invariant inspectable and testable.
public enum RightsDenial: UInt8, Equatable, Sendable {
  /// The object kind or one of the right words is outside Tarwin's defined
  /// low-32-bit rights space.
  case invalidRights
  /// `Handle.duplicate` was attempted without the source's Duplicate bit.
  case missingDuplicate
  /// The result would contain a right the source handle did not contain.
  case amplification
  /// The result would exceed the object's immutable maximum rights.
  case objectCeiling
  /// Presence can never carry Duplicate or Transfer.
  case presenceAuthority
  /// RIGHTS_SAME was used outside `Handle.duplicate`, where LibTessera
  /// reserves it.
  case sameOutsideDuplicate
}

/// The result of a valid derivation. `added` is part of the contract and is
/// always zero for the user-visible duplicate/replace operations; the value is
/// exported so a composition can assert the invariant rather than trust the
/// implementation that produced the derivation.
public struct RightsDerivation: Equatable, Sendable {
  public let sourceRights: UInt64
  public let requestedRights: UInt64
  public let effectiveRights: UInt64
  public let removedRights: UInt64
  public let addedRights: UInt64

  @_semantics("tarwin.context.any")
  public init(
    sourceRights: UInt64, requestedRights: UInt64, effectiveRights: UInt64
  ) {
    self.sourceRights = sourceRights
    self.requestedRights = requestedRights
    self.effectiveRights = effectiveRights
    self.removedRights = sourceRights & ~effectiveRights
    self.addedRights = effectiveRights & ~sourceRights
  }
}

public enum RightsDerivationResult: Equatable, Sendable {
  case granted(RightsDerivation)
  case denied(RightsDenial)
}

/// The capability algebra of LibTessera §3.3/§3.5 as Tarwin enforces it at
/// every handle edge. These functions are deliberately independent of a handle
/// table: channel transfer, startup assembly, duplication and replacement all
/// have to prove the same inequalities before a new name can exist.
public enum ObjectRightsAlgebra {
  /// The defined-rights space. Bits 32 through 63 are reserved by LibTessera
  /// and are never accepted, even when both source and destination happen to
  /// carry them because of a composition error.
  @_semantics("tarwin.context.any")
  public static func wellFormedRights(_ rights: UInt64) -> Bool {
    rights & ~TarwinRights.validMask == 0
  }

  @_semantics("tarwin.context.any")
  private static func wellFormedSource(
    _ source: UInt64, kind: UInt32, objectMaximum: UInt64
  ) -> RightsDenial? {
    guard wellFormedRights(source), wellFormedRights(objectMaximum),
      objectKindAllocated(kind)
    else { return .invalidRights }
    guard (source & objectMaximum) == source else { return .objectCeiling }
    if kind == TarwinKind.presence,
      (source & (TarwinRights.duplicate | TarwinRights.transfer)) != 0
    {
      return .presenceAuthority
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private static func finish(
    source: UInt64, requested: UInt64, effective: UInt64, kind: UInt32,
    objectMaximum: UInt64
  ) -> RightsDerivationResult {
    guard wellFormedRights(effective) else { return .denied(.invalidRights) }
    guard (effective & objectMaximum) == effective else { return .denied(.objectCeiling) }
    if kind == TarwinKind.presence,
      (effective & (TarwinRights.duplicate | TarwinRights.transfer)) != 0
    {
      return .denied(.presenceAuthority)
    }
    guard (effective & ~source) == 0 else { return .denied(.amplification) }
    return .granted(RightsDerivation(
      sourceRights: source, requestedRights: requested, effectiveRights: effective))
  }

  /// Validate an initial installation. There is no source handle here, so the
  /// object's immutable maximum is the entire capability ceiling. RIGHTS_SAME
  /// is a duplicate-only sentinel and never a valid installed mask.
  @_semantics("tarwin.context.any")
  public static func installation(
    requested: UInt64, kind: UInt32, objectMaximum: UInt64
  ) -> RightsDerivationResult {
    guard requested != TarwinRights.same else { return .denied(.sameOutsideDuplicate) }
    guard wellFormedRights(requested), wellFormedRights(objectMaximum),
      objectKindAllocated(kind)
    else { return .denied(.invalidRights) }
    guard (requested & objectMaximum) == requested else { return .denied(.objectCeiling) }
    if kind == TarwinKind.presence,
      (requested & (TarwinRights.duplicate | TarwinRights.transfer)) != 0
    {
      return .denied(.presenceAuthority)
    }
    return .granted(RightsDerivation(
      sourceRights: requested, requestedRights: requested, effectiveRights: requested))
  }

  /// `Handle.duplicate`: requires Duplicate and never amplifies. RIGHTS_SAME
  /// means exactly the source mask, not every defined right.
  @_semantics("tarwin.context.any")
  public static func duplicate(
    source: UInt64, requested: UInt64, kind: UInt32, objectMaximum: UInt64
  ) -> RightsDerivationResult {
    if let denial = wellFormedSource(source, kind: kind, objectMaximum: objectMaximum) {
      return .denied(denial)
    }
    guard source & TarwinRights.duplicate != 0 else { return .denied(.missingDuplicate) }
    let effective = requested == TarwinRights.same ? source : requested
    return finish(
      source: source, requested: requested, effective: effective, kind: kind,
      objectMaximum: objectMaximum)
  }

  /// `Handle.replace`: the atomically substituted handle is a narrowing of
  /// the source. It does not require Duplicate, and RIGHTS_SAME is invalid:
  /// replacing with identical rights would create a second name race without
  /// changing authority, so LibTessera reserves the sentinel for duplicate.
  @_semantics("tarwin.context.any")
  public static func replacement(
    source: UInt64, requested: UInt64, kind: UInt32, objectMaximum: UInt64
  ) -> RightsDerivationResult {
    if let denial = wellFormedSource(source, kind: kind, objectMaximum: objectMaximum) {
      return .denied(denial)
    }
    guard requested != TarwinRights.same else { return .denied(.sameOutsideDuplicate) }
    return finish(
      source: source, requested: requested, effective: requested, kind: kind,
      objectMaximum: objectMaximum)
  }

  /// A startup or parent-specified narrowing of an already proved capability:
  /// the result is the intersection, never a union. `mask` uses the same low
  /// 32-bit rights space; reserved or object-exceeding source rights are
  /// rejected before the intersection is formed by the caller.
  @_semantics("tarwin.context.any")
  public static func narrowedGrant(
    source: UInt64, mask: UInt64, kind: UInt32, objectMaximum: UInt64
  ) -> RightsDerivationResult {
    if let denial = wellFormedSource(source, kind: kind, objectMaximum: objectMaximum) {
      return .denied(denial)
    }
    guard wellFormedRights(mask) else { return .denied(.invalidRights) }
    return finish(
      source: source, requested: mask, effective: source & mask, kind: kind,
      objectMaximum: objectMaximum)
  }

  /// Move installation is not an amplification point. Besides preserving the
  /// no-superset rule, a Resource's receiving capability loses Transfer: the
  /// boot authority may make its one service handoff, and the service cannot
  /// forward the singleton authority onward.
  @_semantics("tarwin.context.any")
  public static func moveInstalledRights(kind: UInt32, rights: UInt64) -> UInt64 {
    guard wellFormedRights(rights), objectKindAllocated(kind) else { return 0 }
    if kind == TarwinKind.resource { return rights & ~TarwinRights.transfer }
    return rights
  }

  /// The exact right dependency removed when `after` replaces `before`.
  /// Callers use this mask to revoke only in-flight operations that depended
  /// on authority the downgrade actually withdrew.
  @_semantics("tarwin.context.any")
  public static func revokedRights(before: UInt64, after: UInt64) -> UInt64 {
    before & ~after & TarwinRights.validMask
  }

  /// A conservative mask for a replacement when the old source mask is no
  /// longer available at the propagation boundary. Legally admitted operations
  /// could only have depended on rights the old handle carried, so the extra
  /// bits in this mask cannot match a lawful admission.
  @_semantics("tarwin.context.any")
  public static func potentiallyRevokedByReplacement(newRights: UInt64) -> UInt64 {
    TarwinRights.validMask & ~newRights
  }

  /// The invariant every user-reachable derivation must preserve.
  @_semantics("tarwin.context.any")
  public static func isNonAmplifying(source: UInt64, derived: UInt64) -> Bool {
    wellFormedRights(derived) && (derived & ~source) == 0
  }
}
