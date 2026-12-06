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
  selection: CounterSelection?, on cpu: inout CpuCounters<Hardware>, elsewhere: () -> Void,
  publishing: (UInt64) -> Bool = { _ in true }, withdrawing: (UInt64) -> Void = { _ in }
) -> UInt64? {
  if call == TarwinCall.performanceSessionStart {
    guard let selection else { return nil }
    let scope = CounterTargetScope(session.scope)
    let target = scope == .system ? 0 : session.target
    return session.start(caller: caller) { _ in
      cpu.start(scope, target: target, selection, publishing: publishing)
    } ? 0 : nil
  }
  if call == TarwinCall.performanceSessionStop {
    let token = session.hardware
    let stopped = session.stop(caller: caller) { cpu.stop($0, elsewhere: elsewhere) ?? 0 }
    if stopped { withdrawing(token) }
    return stopped ? 0 : nil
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

extension PerformanceSampleBackend {
  /// The record backend of the extension that recorded a sample.
  public init(_ source: PreciseSource) {
    switch source {
    case .armSPE: self = .armSPE
    case .intelPEBS: self = .intelPEBS
    case .amdIBS: self = .amdIBS
    }
  }
}

/// What one sample `CpuCounters.overflow` delivered is made of, for the
/// record writer (`writePerformanceSessionSample`): the source that took
/// it, as the capabilities the writer checks the backend against, and the
/// instruction that leads the record's chain. A sample a statistical
/// profiling extension recorded (§28.3) names that extension and the
/// sampled operation's own address. One the counter's interrupt took (the
/// CPU has no extension, or the extension cannot sample this session's
/// event or is sampling for another session) names the frame-pointer
/// chain, or the shadow stack where there are no frame pointers, and the
/// interrupted instruction.
public func performanceSampleSource(
  _ precise: PreciseSample?, interruptedPC: UInt64, framePointer: Bool, shadowStack: Bool
) -> (
  backend: PerformanceSampleBackend, capabilities: PerformanceSamplingCapabilities,
  sampledPC: UInt64
)? {
  if let precise {
    let backend = PerformanceSampleBackend(precise.source)
    return (
      backend,
      PerformanceSamplingCapabilities(
        framePointer: framePointer, shadowStack: shadowStack, armSPE: backend == .armSPE,
        intelPEBS: backend == .intelPEBS, amdIBS: backend == .amdIBS),
      precise.pc
    )
  }
  let capabilities = PerformanceSamplingCapabilities(
    framePointer: framePointer, shadowStack: shadowStack)
  guard let backend = preferredPerformanceSampleBackend(capabilities) else { return nil }
  return (backend, capabilities, interruptedPC)
}
