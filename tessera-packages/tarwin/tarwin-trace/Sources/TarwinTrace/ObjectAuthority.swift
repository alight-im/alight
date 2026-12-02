import TarwinObject

/// Create a thread- or process-scoped §28.3 session whose authority is the
/// caller's ownership of the target. System-wide access is deliberately absent
/// from this entry point: no boolean or omitted argument can widen it.
public func createOwnedPerformanceSession(
  _ call: UInt64, _ scope: CounterScope, _ target: UInt64, _ targetOwner: UInt64,
  _ caller: UInt64
) -> PerformanceSession? {
  guard scope != .system else { return nil }
  return createPerformanceSession(call, scope, target, targetOwner, caller, false)
}

/// Create the system-wide §28.3 session through the exact registered Debug
/// resource object. The resource must already be pinned by handle resolution;
/// the directory's singleton kernel-object identity is the authority, not a
/// scalar claim supplied with the syscall arguments.
public func createSystemPerformanceSession(
  _ call: UInt64, _ target: UInt64, _ caller: UInt64,
  debugResource: borrowing ObjectHeader, resources: borrowing ResourceDirectory
) -> PerformanceSession? {
  guard resources.authorizes(debugResource, kind: .debug) else { return nil }
  return createPerformanceSession(call, .system, target, 0, caller, true)
}
