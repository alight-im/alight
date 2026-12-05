import KCore

/// The exact reason the rv64 SBI Hart State Management mechanism cannot be
/// admitted as boot evidence. The probe is the base extension's
/// `sbi_probe_extension` for the HSM extension identifier: a nonzero error
/// word is firmware's exact refusal evidence and a successful probe whose
/// value word is zero is firmware's exact evidence the machine has no HSM
/// extension at all, so `hart_start` can never be issued on it. Both are
/// read-only answers: the probe changes no machine state, so unlike the
/// hart-start doorbell itself a corrected or retried probe is legitimate.
public enum RV64SBIHSMProbeFailure: Error, Equatable {
  /// Firmware's error word for the probe ECALL was nonzero. The exact SBI
  /// error is the machine's evidence; `notSupported` here means the base
  /// probe function itself is absent, which no SBI 2.0 machine may be.
  case probeRefusal(RV64SBIReturn)
  /// The probe completed successfully and reported the HSM extension
  /// absent. A machine without HSM has no standard hart-start mechanism,
  /// so composition startup over `.sbiHartStart` can never reach it.
  case hsmExtensionAbsent
}

/// The rv64 SBI HSM presence probe. SBI carries no firmware table and no
/// memory artifact to bind: the mechanism's only evidence is the base
/// extension's `sbi_probe_extension` answer for the HSM extension
/// identifier, read through exactly one ECALL at the point of admission.
/// The probe is read-only machine evidence — it changes no machine state,
/// which is why a refused or absent answer leaves admission unconsumed
/// while a present answer is the artifact publication and startup gate on.
public enum RV64SBIHSMProbe {
  /// The SBI base extension identifier carried in a7 for the probe.
  public static let baseExtensionID: UInt64 = 0x10
  /// The base extension's `sbi_probe_extension` function identifier
  /// carried in a6.
  public static let probeExtensionFunctionID: UInt64 = 3

  /// Probe the machine's firmware for the HSM extension through exactly
  /// one ECALL. `invoke` is the architecture's ECALL primitive taking a0,
  /// a6 and a7 in that order and returning the a0 error word and the a1
  /// value word; it must perform exactly one ECALL per invocation. The
  /// issued probe carries the HSM extension identifier in a0, the probe
  /// function identifier in a6 and the base extension identifier in a7,
  /// because that is the argument order `sbi_probe_extension` defines.
  @_semantics("tarwin.context.any")
  public static func probeHSM(
    invoke: (UInt64, UInt64, UInt64) -> (error: UInt64, value: UInt64)
  ) -> Result<Void, RV64SBIHSMProbeFailure> {
    let answer = invoke(
      RV64SBIHartStartTransaction.hsmExtensionID, probeExtensionFunctionID, baseExtensionID)
    switch RV64SBIReturn(errorWord: answer.error) {
    case .success:
      guard answer.value != 0 else { return .failure(.hsmExtensionAbsent) }
      return .success(())
    case let refusal:
      return .failure(.probeRefusal(refusal))
    }
  }
}
