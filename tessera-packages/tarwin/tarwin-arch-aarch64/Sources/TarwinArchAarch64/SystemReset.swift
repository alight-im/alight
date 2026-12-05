// PSCI system power-off and reset (Tarwin sections 26.1 and 30.3).
//
// SYSTEM_OFF and SYSTEM_RESET take no operands; SYSTEM_RESET2 (architectural
// since PSCI 1.1, which Tarwin section 5.1 makes mandatory) carries a reset
// type and a cookie. Every one of them is terminal: an accepted transition
// never returns to this kernel instance. Device quiescing, stopping the
// other CPUs, rollback and the choice of shutdown or reset are
// power-composition policy; this file owns the architectural call contract,
// operand validation and exact refusal decoding.

/// The validated SYSTEM_RESET2 reset type. Zero is the one architectural
/// type, warm reset; bit 31 set names a vendor reset type whose meaning
/// belongs to explicit platform composition. Reserved nonzero non-vendor
/// types are never passed to firmware.
public enum ArmSystemReset2Kind: Equatable, Sendable {
  /// Architectural warm reset. PSCI defines no cookie for it, so a nonzero
  /// cookie has no architectural meaning and is refused by operand encoding
  /// rather than silently dropped or reinterpreted by firmware.
  case warmReset
  /// A vendor reset type. The raw value must already carry bit 31; anything
  /// else is a reserved architectural encoding, not a vendor type spelled
  /// differently.
  case vendor(type: UInt32)

  /// The exact 32-bit reset-type operand, or nil for a reserved encoding.
  @_semantics("tarwin.context.any")
  public var typeWord: UInt32? {
    switch self {
    case .warmReset: return 0
    case .vendor(let type): return type & 0x8000_0000 != 0 ? type : nil
    }
  }
}

/// What came back from a system power-off or reset request. There is
/// deliberately no success case: an accepted terminal transition does not
/// return, so every return is a refusal and this kernel instance is still
/// running. Power composition owns the recovery path.
public enum ArmSystemTerminalOutcome: Equatable, Sendable {
  case failure(ArmPSCIError)
  /// Firmware returned a word outside the terminal contract — success,
  /// a positive value or bits outside the result width. This is never
  /// interpreted as a partial transition.
  case malformed
}

/// Validate and encode the SYSTEM_RESET2 operands for one calling
/// convention. The SMC32 form carries the cookie in a 32-bit argument, so a
/// cookie that does not fit is refused before the call rather than narrowed
/// into a different vendor meaning.
@_semantics("tarwin.context.any")
public func armSystemReset2Operands(
  kind: ArmSystemReset2Kind, cookie: UInt64, is64Bit: Bool
) -> (type: UInt64, cookie: UInt64)? {
  guard let type = kind.typeWord else { return nil }
  if case .warmReset = kind, cookie != 0 { return nil }
  guard is64Bit || cookie <= UInt64(UInt32.max) else { return nil }
  return (UInt64(type), cookie)
}

/// Decode a return from SYSTEM_OFF, SYSTEM_RESET or SYSTEM_RESET2. Success
/// never returns, so a zero or positive word is malformed firmware evidence
/// and only the negative PSCI errors are exact refusals.
@_semantics("tarwin.context.any")
public func armDecodeSystemTerminalReturn(
  _ word: UInt64, is64Bit: Bool
) -> ArmSystemTerminalOutcome {
  guard let status = armPSCIDecodeStatusReturn(word, is64Bit: is64Bit),
    case let .failure(error) = status
  else { return .malformed }
  return .failure(error)
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_psci_smc")
  @_semantics("tarwin.context.any")
  private func terminalSmc(_ fid: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  extension ArmPSCIClient {
    /// Ask firmware to power the machine off. The caller has already
    /// serialized the power transition, quiesced every device in dependency
    /// order and stopped the other CPUs. A return is a refusal: the machine
    /// is still running this kernel instance and the power machine performs
    /// its documented recovery. No timeout or fallback is hidden here
    /// because firmware, not the architecture primitive, owns the latency of
    /// an accepted transition.
    @_semantics("tarwin.context.any")
    public func powerOff() -> ArmSystemTerminalOutcome {
      armDecodeSystemTerminalReturn(
        terminalSmc(UInt64(ArmPSCIFunctionID.systemOff.rawValue), 0, 0, 0),
        is64Bit: ArmPSCIFunctionID.systemOff.is64Bit)
    }

    /// Ask firmware for the architectural system reset. SYSTEM_RESET has no
    /// reset-type or cookie operands and must not be conflated with
    /// SYSTEM_RESET2's warm-reset type; the same refusal contract applies.
    @_semantics("tarwin.context.any")
    public func systemReset() -> ArmSystemTerminalOutcome {
      armDecodeSystemTerminalReturn(
        terminalSmc(UInt64(ArmPSCIFunctionID.systemReset.rawValue), 0, 0, 0),
        is64Bit: ArmPSCIFunctionID.systemReset.is64Bit)
    }

    /// Ask firmware for a typed reset through SYSTEM_RESET2. Tarwin's PSCI
    /// 1.1 floor makes the function architectural, so no FEATURES probe is
    /// needed; firmware may still refuse with NOT_SUPPORTED and that refusal
    /// is reported exactly. Nil means the operands are outside the contract
    /// and no firmware call was made, the same local-refusal boundary as
    /// `affinityState`. The 64-bit form is used, so the cookie is never
    /// narrowed.
    @_semantics("tarwin.context.any")
    public func systemReset2(
      kind: ArmSystemReset2Kind, cookie: UInt64
    ) -> ArmSystemTerminalOutcome? {
      guard let operands = armSystemReset2Operands(
        kind: kind, cookie: cookie, is64Bit: true)
      else { return nil }
      return armDecodeSystemTerminalReturn(
        terminalSmc(
          UInt64(ArmPSCIFunctionID.systemReset2_64.rawValue),
          operands.type, operands.cookie, 0),
        is64Bit: ArmPSCIFunctionID.systemReset2_64.is64Bit)
    }
  }
#endif
