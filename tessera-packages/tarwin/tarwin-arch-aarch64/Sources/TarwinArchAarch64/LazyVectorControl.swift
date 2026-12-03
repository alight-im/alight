/// CPACR_EL1 lower-exception-level floating-point and vector access control.
///
/// In Tarwin's VHE host regime CPTR_EL2 is the control for EL2 execution;
/// CPACR_EL1 remains the architected control for user EL0 (and the unused EL1
/// privilege level beneath it). CPACR encodes EL0 access as a dependent bit:
/// the EL1-enable bit must also be set. These helpers therefore treat every
/// unit as one exact two-bit pair and never leave the architecturally partial
/// forms to chance. Unrelated CPACR bits are preserved exactly.
public enum ArmUserVectorAccessUnit: UInt8, Sendable {
  case ordinaryFloatingPoint = 0
  case sve = 1
  case sme = 2
}

/// Per-thread vector units admitted for execution. This is the architectural
/// half of the §12.10 switch mask: a first-use trap inserts the corresponding
/// bit, migration carries it with the thread, and publication rewrites CPACR
/// on the incoming CPU. It is evidence about state ownership, not proof that
/// the machine has the optional unit.
public struct ArmUserVectorAccessMask: OptionSet, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let ordinaryFloatingPoint = Self(rawValue: 1 << 0)
  public static let sve = Self(rawValue: 1 << 1)
  public static let sme = Self(rawValue: 1 << 2)

  @_semantics("tarwin.context.any")
  public init?(trap: ArmExtendedVectorTrap) {
    switch trap {
    case .sve: self = .sve
    case .sme: self = .sme
    }
  }

  @_semantics("tarwin.context.any")
  public static var ordinaryUserThread: Self { .ordinaryFloatingPoint }
}

@_semantics("tarwin.context.any")
private func armCPACRPair(for unit: ArmUserVectorAccessUnit) -> UInt64 {
  switch unit {
  case .ordinaryFloatingPoint:
    // FPEN_EL1EN bit 20 and FPEN_EL0EN bit 21.
    return UInt64(0b11) << 20
  case .sve:
    // ZEN_EL1EN bit 16 and ZEN_EL0EN bit 17.
    return UInt64(0b11) << 16
  case .sme:
    // SMEN_EL1EN bit 24 and SMEN_EL0EN bit 25.
    return UInt64(0b11) << 24
  }
}

@_semantics("tarwin.context.any")
private func armCPACRUnitEnabled(_ value: UInt64, _ unit: ArmUserVectorAccessUnit) -> Bool {
  let pair = armCPACRPair(for: unit)
  return value & pair == pair
}

@_semantics("tarwin.context.any")
private func armCPACRUnitHasPartialEncoding(_ value: UInt64, _ unit: ArmUserVectorAccessUnit) -> Bool {
  let pair = armCPACRPair(for: unit)
  let bits = value & pair
  return bits != 0 && bits != pair
}

/// Decode the exact per-thread mask represented by a CPACR value. A partial
/// pair has no Tarwin meaning: because EL0EN is dependent on EL1EN it either
/// fails to provide the requested user access or exposes a control shape that
/// did not come from this composition. Returning nil lets publication fail
/// closed instead of silently normalizing unknown machine state.
@_semantics("tarwin.context.any")
public func armCPACRUserAccessMask(_ value: UInt64) -> ArmUserVectorAccessMask? {
  if armCPACRUnitHasPartialEncoding(value, .ordinaryFloatingPoint)
    || armCPACRUnitHasPartialEncoding(value, .sve)
    || armCPACRUnitHasPartialEncoding(value, .sme)
  {
    return nil
  }
  var result = ArmUserVectorAccessMask()
  if armCPACRUnitEnabled(value, .ordinaryFloatingPoint) { result.insert(.ordinaryFloatingPoint) }
  if armCPACRUnitEnabled(value, .sve) { result.insert(.sve) }
  if armCPACRUnitEnabled(value, .sme) { result.insert(.sme) }
  return result
}

@_semantics("tarwin.context.any")
private func armCPACRMaskContains(_ mask: ArmUserVectorAccessMask, _ unit: ArmUserVectorAccessUnit) -> Bool {
  switch unit {
  case .ordinaryFloatingPoint: mask.contains(.ordinaryFloatingPoint)
  case .sve: mask.contains(.sve)
  case .sme: mask.contains(.sme)
  }
}

@_semantics("tarwin.context.any")
private func armCPACRWriteUnit(
  _ value: inout UInt64, unit: ArmUserVectorAccessUnit, enabled: Bool
) {
  let pair = armCPACRPair(for: unit)
  if enabled {
    value |= pair
  } else {
    value &= ~pair
  }
}

/// Construct the CPACR value for one incoming user thread. Every named pair
/// is either fully enabled or fully disabled; all other register bits are
/// copied without interpretation. The mask does not by itself authorize an
/// optional unit: composition calls this only after machine-wide SVE/SME
/// feature evidence and after choosing the unit's vector-length control.
@_semantics("tarwin.context.any")
public func armCPACRValue(
  current: UInt64, userAccess: ArmUserVectorAccessMask
) -> UInt64 {
  var result = current
  armCPACRWriteUnit(
    &result, unit: .ordinaryFloatingPoint,
    enabled: armCPACRMaskContains(userAccess, .ordinaryFloatingPoint))
  armCPACRWriteUnit(&result, unit: .sve, enabled: armCPACRMaskContains(userAccess, .sve))
  armCPACRWriteUnit(&result, unit: .sme, enabled: armCPACRMaskContains(userAccess, .sme))
  return result
}

/// CPACR state for the initial entry of an ordinary user thread. Section
/// 12.10 makes ordinary floating-point/vector state eager rather than lazy,
/// while SVE and SME remain disabled until their first architectural trap.
@_semantics("tarwin.context.any")
public func armCPACRInitialUserValue(current: UInt64) -> UInt64 {
  armCPACRValue(current: current, userAccess: .ordinaryUserThread)
}

/// Add the unit whose first-use trap was classified by exception dispatch.
/// A second trap for an already-enabled unit is idempotent at the control
/// encoding level; ownership, mask update and state allocation remain the
/// scheduler's serialized lazy-state operation.
@_semantics("tarwin.context.any")
public func armCPACRAfterFirstUseTrap(
  current: UInt64, trap: ArmExtendedVectorTrap
) -> UInt64? {
  guard let existing = armCPACRUserAccessMask(current), let unit = ArmUserVectorAccessMask(trap: trap)
  else { return nil }
  return armCPACRValue(current: current, userAccess: existing.union(unit))
}
