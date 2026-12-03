import TarwinTime

/// QoS-implied timer tolerance used when the caller does not state explicit
/// slack. Explicit slack still tightens the cap inside OneShotTimers; this is
/// only the scheduler's class default. Section 17.2 names UserInteractive,
/// Default and Background exactly; the remaining classes are clamped to the
/// nearest specified band rather than inventing a looser contract.
@_semantics("tarwin.context.any")
public func timerTolerance(forSchedulingClass qos: UInt8) -> TimerTolerance {
  switch qos {
  case SchedClass.deadline:
    return .strict
  case SchedClass.interactive:
    return .interactive
  case SchedClass.background, SchedClass.idle:
    return .background
  default:
    return .standard
  }
}
