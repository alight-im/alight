public enum ProtectedWriteTarget {
  case pageTableEntry
  case codeSigningState
  case entitlementRecord
  case handleRights
}

public enum GatedWriteOutcome: Equatable, Sendable {
  case written
  case busy
  case invalid
  case aliasOpenFailed
  case writeFailed
  case aliasCloseFailed
}

/// Validate a protected write before the writable alias is used. Page-table
/// validation uses the page's protected role, never the requested mapping.
/// Handle rights and entitlements may only narrow through this path; initial
/// minting is a different protected operation. Code-signing state has no
/// generic layout here, so its owner supplies exact validation.
public func protectedWriteAllowed(
  _ target: ProtectedWriteTarget, role: PageRole, mapping: MappingRights,
  oldRights: UInt64 = 0, newRights: UInt64 = 0, codeStateValid: Bool = false
) -> Bool {
  switch target {
  case .pageTableEntry:
    return mappingAllowed(role, mapping)
  case .handleRights, .entitlementRecord:
    return protectedRightsMayNarrow(oldRights, newRights)
  case .codeSigningState:
    return codeStateValid
  }
}

/// One non-reentrant writer. The architecture supplies the interrupt mask,
/// per-CPU writable alias and its close. Interrupts are masked before the
/// reentrancy state is inspected: testing `busy` first would leave a same-CPU
/// interrupt window in which a nested writer could observe it clear. One
/// writer value belongs to one CPU (or is serialized by the caller across
/// CPUs); validation and the write happen only after masking and opening the
/// alias. Failure to close the alias is never reported as a successful write;
/// the platform must treat that as fatal and keep the page quarantined.
public struct GatedWriter {
  private var busy = false

  public init() {}

  /// `maskInterrupts` returns the architecture's prior-interrupt-state token
  /// and `unmaskInterrupts` restores exactly that token. This pairing matters
  /// even for a rejected nested write: the nested restore returns the CPU to
  /// the outer writer's still-masked state rather than re-enabling interrupts
  /// underneath it.
  public mutating func write<InterruptState>(
    validate: () -> Bool,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    writeBytes: () -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    let interruptState = maskInterrupts()
    if busy {
      unmaskInterrupts(interruptState)
      return .busy
    }
    busy = true
    var outcome: GatedWriteOutcome
    if !openAlias() {
      outcome = .aliasOpenFailed
    } else {
      if !validate() {
        outcome = .invalid
      } else if !writeBytes() {
        outcome = .writeFailed
      } else {
        outcome = .written
      }
      if !closeAlias() {
        outcome = .aliasCloseFailed
        // A close failure can leave a writable alias to protected data
        // published. Never restore interrupts in that state: the platform
        // treats the CPU as fatal while it is still masked, rather than
        // letting ordinary kernel execution continue beside the open alias.
        // Keep the writer busy as well: if a caller erroneously continues
        // after this fatal outcome, no further protected write can race the
        // unknown alias state.
        return outcome
      }
    }
    busy = false
    unmaskInterrupts(interruptState)
    return outcome
  }
}
