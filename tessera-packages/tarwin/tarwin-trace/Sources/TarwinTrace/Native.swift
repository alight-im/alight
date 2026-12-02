import TarwinSyscall

/// Create the §28.3 kernel object. The system-wide form requires the Debug
/// resource; thread and process forms are bound to their creating owner. The
/// returned object itself retains that ownership because handle transfer must
/// not silently transfer access to another owner's PMU data.
public func createPerformanceSession(
  _ call: UInt64, _ scope: CounterScope, _ target: UInt64, _ targetOwner: UInt64,
  _ caller: UInt64, _ debugResource: Bool
) -> PerformanceSession? {
  if call != TarwinCall.performanceSessionCreate
    || !counterAccess(scope, targetOwner, caller, debugResource)
  {
    return nil
  }
  return PerformanceSession(target: target, scope: scope, owner: caller)
}

/// Perform one operation on a pinned PerformanceSession object after the
/// handle operation itself has been validated. The owner comparison is inside
/// the object operation as well, so a transferred handle cannot become a
/// confused-deputy path to the creator's counters.
public func usePerformanceSession(
  _ call: UInt64, _ session: inout PerformanceSession, caller: UInt64,
  _ program: (UInt64) -> UInt64, _ read: (UInt64) -> UInt64,
  _ stopAndRelease: (UInt64) -> UInt64
) -> UInt64? {
  if call == TarwinCall.performanceSessionStart {
    if !session.start(caller: caller, program) { return nil }
    return 0
  }
  if call == TarwinCall.performanceSessionStop {
    if !session.stop(caller: caller, stopAndRelease) { return nil }
    return 0
  }
  if call != TarwinCall.performanceSessionRead { return nil }
  return session.read(caller: caller, read)
}
