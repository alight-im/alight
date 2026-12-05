/// How the machine answered a frequency-ceiling change. `applied` means
/// the cluster governor accepted the ceiling and its actuator accepted the
/// programmed maximum; `actuatorRefused` is fail-closed, so the governor
/// admits no new dispatch slices until a later programming succeeds.
public enum PowerFrequencyCeilingApplication: Equatable, Sendable {
  case applied
  case noSuchCluster
  /// No certified control point is low enough to satisfy the ceiling.
  case unsatisfiable
  case actuatorRefused
}

/// How the power service's synchronous sleep call ended. `blocked` is a
/// temporary inhibitor found at admission (a wake lock, a wake timer already
/// due or one that cannot be preserved); `busy` is another power transition
/// or the terminal state after an accepted shutdown; `unsupported` is a mode
/// or machine composition the kernel does not have. The remaining cases are
/// the cycle's own exit, with `.recovering` the degraded answer when its
/// rollback or wake-source drain has not finished.
public enum PowerSleepTransition: Equatable, Sendable {
  case blocked, busy, unsupported
  case wake(WakeCause)
  case armingFailed, deviceRefused, platformRefused, platformReturned
  case recovering
}
