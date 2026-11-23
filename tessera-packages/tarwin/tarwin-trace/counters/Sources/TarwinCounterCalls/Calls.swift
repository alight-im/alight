// §28.3: the `PerformanceSession` calls bound to the counters of the CPU
// the caller runs on. The object (`TarwinTrace`) decides who may use a
// session; the counters (`TarwinCounters`) decide what it counts. A
// session's target is the KOID of its thread or process, the same numbers
// the scheduler hands `CpuCounters.switched`.

import TarwinCounters
import TarwinSyscall
import TarwinTrace

extension CounterTargetScope {
  /// The counting scope of a session object's scope.
  public init(_ scope: CounterScope) {
    switch scope {
    case .thread: self = .thread
    case .process: self = .process
    case .system: self = .system
    }
  }
}

/// One start, read or stop call on a pinned session, on the caller's CPU
/// with interrupts masked. `selection` is what a start counts, decoded from
/// the call's words (`CounterSelection.init(word:raw:period:)`); `elsewhere`
/// makes every other online CPU run `CpuCounters.reap` before it returns
/// and is called only by a stop that other CPUs still count for. A start
/// and a stop answer zero, a read the events counted since the session was
/// first started; nil when the caller is not the session's owner, the call
/// is not one of the three, the session is already in the state asked for,
/// or the selection is refused for its scope or finds no room.
public func performanceSessionCall<Hardware: CounterHardware & ~Copyable>(
  _ call: UInt64, _ session: inout PerformanceSession, caller: UInt64,
  selection: CounterSelection?, on cpu: inout CpuCounters<Hardware>, elsewhere: () -> Void
) -> UInt64? {
  if call == TarwinCall.performanceSessionStart {
    guard let selection else { return nil }
    let scope = CounterTargetScope(session.scope)
    let target = scope == .system ? 0 : session.target
    return session.start(caller: caller) { _ in cpu.start(scope, target: target, selection) }
      ? 0 : nil
  }
  if call == TarwinCall.performanceSessionStop {
    return session.stop(caller: caller) { cpu.stop($0, elsewhere: elsewhere) ?? 0 } ? 0 : nil
  }
  if call != TarwinCall.performanceSessionRead { return nil }
  return session.read(caller: caller) { cpu.read($0) ?? 0 }
}

/// The session object is being destroyed: whatever it still counts is
/// stopped and its counters are freed, whoever holds the last handle.
public func performanceSessionDestroyed<Hardware: CounterHardware & ~Copyable>(
  _ session: inout PerformanceSession, on cpu: inout CpuCounters<Hardware>,
  elsewhere: () -> Void
) -> Bool {
  session.closeForObjectDestruction { cpu.stop($0, elsewhere: elsewhere) ?? 0 }
}
