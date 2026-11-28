/// SBI 2.0 system-reset (SRST) encodings and call boundary. Firmware owns
/// the terminal transition; device quiescing, rollback and the choice of
/// shutdown or reset are power-composition policy (Tarwin §26.1 and §30.3).
///
/// The extension identifier is the ASCII word `SRST` in the SBI extension
/// namespace. Its one function is `sbi_system_reset`, whose architectural
/// operands are 32-bit enumeration values carried zero-extended in a0/a1.
public enum RvSystemResetABI {
  public static let extensionID: UInt64 = 0x5352_5354
  public static let resetFunctionID: UInt64 = 0
}

/// The architectural `reset_type` operand of `sbi_system_reset`.
public enum RvSystemResetType: UInt64, Equatable, Sendable {
  case shutdown = 0
  case coldReboot = 1
  case warmReboot = 2
}

/// The architectural `reset_reason` operand of `sbi_system_reset`.
public enum RvSystemResetReason: UInt64, Equatable, Sendable {
  case none = 0
  case systemFailure = 1
}

/// SBI error words that `sbi_system_reset` may return. Success does not
/// return, because firmware has accepted the machine's terminal transition.
public enum RvSystemResetError: Int64, Equatable, Sendable {
  case failed = -1
  case notSupported = -2
  case invalidParameter = -3
}

/// What came back from a system-reset request. There is deliberately no
/// success case: a successful request never reaches the instruction after
/// the ECALL as this kernel instance.
public enum RvSystemResetOutcome: Equatable, Sendable {
  case failure(RvSystemResetError)
  /// Firmware returned a word outside the SRST contract. This is never
  /// interpreted as a partial transition: power composition still treats
  /// the kernel instance as running and enters its refusal/recovery path.
  case malformed
}

@_semantics("tarwin.context.any")
public func rvDecodeSystemReset(error rawValue: UInt64) -> RvSystemResetOutcome {
  guard let error = RvSystemResetError(rawValue: Int64(bitPattern: rawValue)) else {
    return .malformed
  }
  return .failure(error)
}

/// Validate and encode the two architectural operands. Values outside the
/// ratified enumerations are never passed to firmware: a reserved type or
/// reason is a caller error before the terminal transition, not something
/// firmware may reinterpret.
@_semantics("tarwin.context.any")
public func rvSystemResetOperands(
  type: RvSystemResetType, reason: RvSystemResetReason
) -> (type: UInt64, reason: UInt64) {
  (type.rawValue, reason.rawValue)
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_sbi_srst_present")
  @_semantics("tarwin.context.any")
  private func systemResetPresent() -> UInt64

  @_extern(c, "tarwin_sbi_system_reset")
  @_semantics("tarwin.context.any")
  private func systemResetCall(_ type: UInt64, _ reason: UInt64) -> Int64

  /// Whether firmware probes the SRST extension as present. Discovery is a
  /// boot fact; this primitive performs exactly the architectural probe and
  /// never retries or substitutes a platform reset mechanism.
  @_semantics("tarwin.context.any")
  public func rvSystemResetAvailable() -> Bool { systemResetPresent() == 1 }

  /// Ask firmware for the machine's terminal shutdown or reset. The caller
  /// has already serialized the power transition, quiesced every device in
  /// dependency order and stopped the other harts. A return is a refusal:
  /// the hart is still running this kernel instance and the power machine
  /// must perform its documented recovery. No timeout or fallback is hidden
  /// here because firmware, not the architecture primitive, owns the latency
  /// of an accepted transition.
  @_semantics("tarwin.context.any")
  public func rvSystemReset(
    _ type: RvSystemResetType, reason: RvSystemResetReason
  ) -> RvSystemResetOutcome {
    let operands = rvSystemResetOperands(type: type, reason: reason)
    let error = systemResetCall(operands.type, operands.reason)
    return rvDecodeSystemReset(error: UInt64(bitPattern: error))
  }
#endif
