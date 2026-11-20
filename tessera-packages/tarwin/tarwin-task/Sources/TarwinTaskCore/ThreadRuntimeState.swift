public enum ExtendedVectorUnit: UInt8, Equatable, Sendable {
  case sve, sme, amx
}

public enum ExtendedFirstUse: Equatable, Sendable {
  case trapOnceAndEnable
  /// x64 AMX first use is an XFD trap; the handler enables the unit once and
  /// then records it in this thread's lazy save mask.
  case trapOnceAndEnableXFD
  case alreadyEnabled
  case unsupported
}

public struct ThreadStateSaveMask: Equatable, Sendable {
  public let baseFloatingPointAndVector: Bool
  public let sve: Bool
  public let sme: Bool
  public let amx: Bool

  public init(baseFloatingPointAndVector: Bool, sve: Bool, sme: Bool, amx: Bool) {
    self.baseFloatingPointAndVector = baseFloatingPointAndVector
    self.sve = sve
    self.sme = sme
    self.amx = amx
  }
}

/// Lazy extended-unit ownership for one thread. Ordinary floating-point and
/// vector state is not optional: every context switch saves it eagerly.
/// SVE, SME and AMX exist in the switch frame only after first use enabled
/// the unit; the first use itself is a trap, and on x64 the trap is XFD.
public struct ThreadRuntimeState: Equatable, Sendable {
  public let isa: TaskISA
  public let tcb: UInt64
  private var sveEnabled = false
  private var smeEnabled = false
  private var amxEnabled = false

  public init?(isa: TaskISA, tcb: UInt64) {
    guard tcb % 64 == 0 else { return nil }
    self.isa = isa
    self.tcb = tcb
  }

  private func supports(_ unit: ExtendedVectorUnit) -> Bool {
    switch (isa, unit) {
    case (.aarch64, .sve), (.aarch64, .sme), (.x64, .amx): true
    default: false
    }
  }

  private func enabled(_ unit: ExtendedVectorUnit) -> Bool {
    switch unit {
    case .sve: sveEnabled
    case .sme: smeEnabled
    case .amx: amxEnabled
    }
  }

  public mutating func firstUse(_ unit: ExtendedVectorUnit) -> ExtendedFirstUse {
    guard supports(unit) else { return .unsupported }
    if enabled(unit) { return .alreadyEnabled }
    switch unit {
    case .sve: sveEnabled = true
    case .sme: smeEnabled = true
    case .amx: amxEnabled = true
    }
    return isa == .x64 && unit == .amx ? .trapOnceAndEnableXFD : .trapOnceAndEnable
  }

  /// The architecture must copy the exact mask returned here at every switch.
  /// Enabling an extended unit does not make base FP/vector state lazy.
  public func saveMaskForSwitch() -> ThreadStateSaveMask {
    ThreadStateSaveMask(
      baseFloatingPointAndVector: true,
      sve: sveEnabled,
      sme: smeEnabled,
      amx: amxEnabled)
  }

  /// The TCB value is part of the per-thread register state. A context
  /// switch to this thread restores exactly this value to the thread-pointer
  /// register; it is never inherited from another thread.
  public func threadPointerValue() -> UInt64 { tcb }
}
