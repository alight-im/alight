/// Cold activation of legacy VT-d DMA translation.
///
/// Interrupt remapping has its own table and command path in
/// `VtdRemapping.swift`. This file owns the separate root-table pointer and
/// translation-enable transition that makes validated device contexts visible
/// to a unit. The transition is deliberately cold-start only: an already
/// active root pointer or translation engine belongs to firmware or another
/// kernel and is refusal evidence, never state adopted by Tarwin.
///
/// The primitives are one MMIO operation at a time because completion is
/// asynchronous unit state. Boot composition performs the bounded polling and
/// decides whether a timed-out unit is terminal machine evidence; polling
/// policy does not belong in the encoding layer.

/// Encode RTADDR for one legacy root table. The register is the 4 KiB-aligned
/// physical base of the 256-entry table; the complete table extent must fit
/// the unit's host-address-width evidence. Scalable-mode root/table-type
/// extensions are outside Tarwin's legacy profile and are never set here.
@_semantics("tarwin.context.any")
public func x64VtdRootTablePointer(
  physical: UInt64, hostAddressBits: UInt8
) -> UInt64? {
  x64VtdTablePageValid(physical, hostAddressBits: hostAddressBits) ? physical : nil
}

/// Whether a global-status image admits cold translation activation. The two
/// ownership-significant states are an active root-table-pointer operation and
/// an enabled translation engine. Queued invalidation, fault logging and
/// interrupt-remapping state are independently owned and do not by themselves
/// prevent DMA-translation activation.
@_semantics("tarwin.context.any")
public func x64VtdColdTranslationStatus(_ status: UInt32) -> Bool {
  status & (X64VtdGlobalControl.translationEnable
    | X64VtdGlobalControl.setRootTablePointer) == 0
}

/// Global-command requests of the DMA-translation activation path. Values are
/// architectural bit positions in GCMD/GSTS. Completion of the set-root-table
/// request is asynchronous: the bit remains set in GSTS until the transition
/// completes, while translation-enable is persistent unit state once accepted.
public enum X64VtdTranslationRequest: UInt32, Sendable {
  case setRootTablePointer = 0x4000_0000
  case enableTranslation = 0x8000_0000
}

/// Compose one GCMD write for a translation request. As with interrupt
/// remapping, persistent control bits are preserved exactly as observed in
/// status and every completed one-shot bit is dropped before adding the new
/// request. This prevents polling state from being replayed as a command.
@_semantics("tarwin.context.any")
public func x64VtdTranslationCommand(
  status: UInt32, request: X64VtdTranslationRequest
) -> UInt32 {
  (status & ~X64VtdGlobalControl.oneShotRequests) | request.rawValue
}

/// The exact ordered evidence states of cold DMA-translation activation.
/// This type carries no timer and performs no MMIO. It exists so composition
/// cannot accidentally enable translation before proving the root-table
/// transition, or treat an MMIO store as asynchronous completion.
public enum X64VtdTranslationActivationState: UInt8, Equatable, Sendable {
  /// RTADDR must be written and read back.
  case writeRootTablePointer
  /// GCMD.SRTP must be issued.
  case requestRootTablePointer
  /// GSTS.SRTP must become set. Hardware uses the bit as command completion
  /// evidence for this one-shot transition.
  case awaitRootTablePointer
  /// GCMD.TE must be issued.
  case requestTranslationEnable
  /// GSTS.TE must become set.
  case awaitTranslationEnable
  /// The unit is translating through the validated root table.
  case activated

  /// Advance after the evidence for this state succeeded. Nil in the final
  /// state means the operation is already complete; completion is not a
  /// state that can be advanced further.
  @_semantics("tarwin.context.any")
  public var next: Self? {
    switch self {
    case .writeRootTablePointer: return .requestRootTablePointer
    case .requestRootTablePointer: return .awaitRootTablePointer
    case .awaitRootTablePointer: return .requestTranslationEnable
    case .requestTranslationEnable: return .awaitTranslationEnable
    case .awaitTranslationEnable: return .activated
    case .activated: return nil
    }
  }
}

