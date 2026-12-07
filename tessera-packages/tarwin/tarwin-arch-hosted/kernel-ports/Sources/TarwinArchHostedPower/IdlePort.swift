import TarwinArchHostedMachine
import TarwinPower

// Tarwin.md sections 12.7 and 26.1 on the hosted machine: tarwin-power's
// idle-state path owns selection, withdrawal, fallback to the architectural
// wait and residency accounting. This port is only the architecture edge of
// that production path. It converts the target-independent entry and stay
// enumerations member for member and otherwise exposes the hosted machine's
// real firmware-call admission, rejection, one-shot denial, wake and
// context-loss behavior.

/// The hosted-machine entry encoding of one tarwin-power idle entry.
///
/// The two enumerations are intentionally separate: `TarwinArchHostedMachine`
/// remains below every kernel package and cannot depend on tarwin-power. The
/// conversion is total because both forms name the same four architectural
/// entry mechanisms.
public func hostedIdleEntry(_ entry: IdleEntry) -> HostedIdleEntry {
  switch entry {
  case .architectural: return .architectural
  case .firmwareCall(let powerState): return .firmwareCall(powerState)
  case .monitorWait(let hint): return .monitorWait(hint)
  case .portRead(let port): return .portRead(port)
  }
}

/// The tarwin-power stay evidence of one hosted-machine idle answer.
///
/// No answer is collapsed: a host-caller mistake, a one-shot firmware denial
/// and a state power-down refusal all remain `refused`, while an unknown or
/// unsupported entry mechanism remains `rejected`.
public func idleEntryStay(_ stay: HostedIdleEntryStay) -> IdleStay {
  switch stay {
  case .stayed(let contextLost): return .stayed(contextLost: contextLost)
  case .woken: return .woken
  case .refused: return .refused
  case .rejected: return .rejected
  }
}

/// The tarwin-power capabilities of the hosted machine's idle support.
///
/// The conversion is total because both forms name the same two machine
/// promises: a wake outside the processor's own comparator (the hosted
/// machine's wake alarm and the other processors' interrupts) and a port
/// that keeps the kernel's register context around a power-down state.
public func idleCapabilities(_ capabilities: HostedIdleCapabilities) -> IdleCapabilities {
  IdleCapabilities(
    wakesWithoutLocalTimer: capabilities.wakesWithoutLocalTimer,
    restoresContext: capabilities.restoresContext)
}

extension HostedIdleEntryPort: @retroactive IdleEntryPort {
  /// Whether the calling hosted CPU can enter `entry`, answered by the same
  /// machine firmware logic a direct hosted caller uses. In particular the
  /// architectural wait is admitted only on a CPU context, a firmware power
  /// state must belong to that CPU's own table, and the x64-only mechanisms
  /// are not admitted on this machine.
  public func admits(_ entry: IdleEntry) -> Bool {
    admits(hostedIdleEntry(entry))
  }

  /// Enter `entry` through the hosted machine and return its exact stay
  /// evidence in tarwin-power's type. The production caller remains
  /// responsible for masked interrupts and for the fallback policy; this
  /// method adds neither retry nor interpretation.
  public func enter(_ entry: IdleEntry) -> IdleStay {
    idleEntryStay(enter(hostedIdleEntry(entry)))
  }
}
