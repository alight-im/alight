import TarwinCallKernel
import TarwinCounterCalls
import TarwinCounters
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTrace

/// The kernel's context for the performance-session calls of one thread
/// (Tarwin §28.3): the native call context and the counter space. It
/// conforms to `PerformanceSessionContext`, so `PerformanceSessionCalls`
/// composes over it directly.
@safe
public struct KernelCounterContext<M: CounterCallMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelCounterSpace>
  /// The memory composition's TPSR-object creation endpoint. Nil in a
  /// kernel composition without performance sampling; a sampling creation
  /// then fails bounded as resource exhaustion rather than producing an
  /// unexportable session.
  public let sampleRingProvider: CounterSampleRingProvider?

  /// `space` is the pinned counter space of the kernel `calls` belongs to.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, space: UnsafePointer<KernelCounterSpace>,
    sampleRingProvider: CounterSampleRingProvider? = nil
  ) {
    self.calls = calls
    unsafe self.space = space
    self.sampleRingProvider = sampleRingProvider
  }

  /// Resolve a handle of the caller to an object of `kind` carrying `need`
  /// and run `body` on its pinned header. The type is checked before the
  /// rights (Tarwin §9.3.2).
  // Invariant: The header handed to `body` is the pinned one.
  private mutating func resolve<R>(
    _ name: UInt64, kind: UInt32, need: UInt64,
    _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> Resolved<R> {
    switch unsafe calls.withObject(named: name, need: 0, { unsafe $0.pointee.kind == kind }) {
    case .invalidHandle: return .refused(.invalidHandle)
    case .wrongType, .accessDenied, .value(false): return .refused(.wrongType)
    case .value(true): break
    }
    let found: ObjectLookup<R?> = unsafe calls.withObject(named: name, need: need) {
      unsafe $0.pointee.kind == kind ? body($0) : nil
    }
    switch found {
    case .invalidHandle: return .refused(.invalidHandle)
    case .wrongType: return .refused(.wrongType)
    case .accessDenied: return .refused(.accessDenied)
    case .value(let value):
      // The name was closed and reused for another type between the looks.
      guard let value else { return .refused(.wrongType) }
      return .value(value)
    }
  }

  /// Make the session object a create call asked for, while the handle
  /// that authorizes it is pinned. The header holds the creator's
  /// reference.
  // Invariant: `space` and `calls.process` are pinned storage the
  // initializers were promised; headers are read while pinned.
  private mutating func make(scope: UInt64, target: UInt64) -> Resolved<Made> {
    let caller = unsafe calls.process.pointee.koid
    let job = unsafe calls.process.pointee.job
    let space = unsafe self.space
    let call = TarwinCall.performanceSessionCreate
    guard scope & ~PerformanceSessionCreateFlags.validMask == 0 else {
      return .refused(.invalidArgument)
    }
    let baseScope = scope & 0xff
    let sampling = scope & PerformanceSessionCreateFlags.sampleRing != 0
    let sampleRingProvider = self.sampleRingProvider
    let machine = calls.machine
    func object(_ session: consuming PerformanceSession?) -> Made {
      guard let session else { return .denied }
      // Allocate the transport only after the target object's type, rights
      // and scope authority have all resolved. A refused target then cannot
      // allocate memory it will never use, and allocation failure is the
      // bounded object-creation resource failure `.limit` already reports.
      var ring: CounterSampleRingAllocation? = nil
      if sampling {
        guard let sampleRingProvider,
          let made = sampleRingProvider.ring(
            ownerJob: job, capacity: unsafe space.pointee.sampleRingCapacity)
        else { return .full }
        ring = made
      }
      guard let header = unsafe space.pointee.create(session, ownerJob: job, sampleRing: ring)
      else {
        if let ring, unsafe ring.header.pointee.release() == .destroy {
          unsafe machine.destroy(ring.header)
        }
        return .full
      }
      return unsafe .made(header, ring)
    }
    switch baseScope {
    case 1:
      // A thread handle never leaves its process, so the thread is the
      // caller's own.
      return unsafe resolve(target, kind: TarwinKind.thread, need: TarwinRights.inspect) {
        unsafe object(
          createOwnedPerformanceSession(call, .thread, $0.pointee.koid, caller, caller))
      }
    case 2:
      // A process the caller manages: itself, or one it launched.
      return unsafe resolve(target, kind: TarwinKind.process, need: TarwinRights.manage) {
        unsafe object(
          createOwnedPerformanceSession(call, .process, $0.pointee.koid, caller, caller))
      }
    case 3:
      let resources = unsafe space.pointee.resources
      return unsafe resolve(target, kind: TarwinKind.resource, need: TarwinRights.inspect) {
        unsafe object(
          createSystemPerformanceSession(
            call, 0, caller, debugResource: $0.pointee, resources: resources.pointee))
      }
    default:
      return .refused(.invalidArgument)
    }
  }

  /// One start, read or stop on the session `name`.
  // Invariant: `space` and `calls.process` are pinned storage the
  // initializers were promised; the header is the pinned one.
  private mutating func use(
    _ name: UInt64, call: UInt64, need: UInt64, selection: CounterSelection?
  ) -> PerformanceSessionOutcome {
    let machine = calls.machine
    let space = unsafe self.space
    unsafe space.pointee.settle(machine: machine)
    let caller = unsafe calls.process.pointee.koid
    let done = unsafe resolve(name, kind: TarwinKind.performanceSession, need: need) {
      header -> PerformanceSessionOutcome in
      let outcome: PerformanceSessionOutcome? = unsafe space.pointee.withSession(header) {
        slot, sampling, session in
        // The creator alone uses a session, whoever holds a handle (OB-010).
        guard session.usable(by: caller) else { return .accessDenied }
        if let selection, !selection.allowed(in: CounterTargetScope(session.scope)) {
          return .accessDenied
        }
        let started = session.hardware != 0
        if call == TarwinCall.performanceSessionStart, started { return .badState }
        if call == TarwinCall.performanceSessionStop, !started { return .badState }
        let answer = machine.withCpuCounters { cpu in
          performanceSessionCall(
            call, &session, caller: caller, selection: selection, on: &cpu,
            elsewhere: { machine.reapCountersElsewhere() },
            publishing: { token in
              !sampling || (unsafe space.pointee.publishSampling(token: token, sessionSlot: slot))
            },
            withdrawing: { token in unsafe space.pointee.withdrawSampling(token: token) })
        }
        // What is left to refuse a start is the counters' table.
        guard let answer else { return .limit }
        return .ok(answer)
      }
      return outcome ?? .busy
    }
    switch done {
    case .refused(let outcome): return outcome
    case .value(let outcome): return outcome
    }
  }
}

extension KernelCounterContext: PerformanceSessionContext {
  // Invariant: `space` and `calls.process` are pinned storage the
  // initializers were promised; the new header is this call's alone until
  // the handle is installed, and its reference is dropped exactly once.
  public mutating func createSession(scope: UInt64, target: UInt64) -> PerformanceSessionOutcome {
    let machine = calls.machine
    let space = unsafe self.space
    unsafe space.pointee.settle(machine: machine)
    let header: UnsafePointer<ObjectHeader>
    var ring: CounterSampleRingAllocation? = nil
    switch make(scope: scope, target: target) {
    case .refused(let outcome): return outcome
    case .value(.denied): return .accessDenied
    case .value(.full): return .limit
    case .value(.made(let made, let ringAllocation)): unsafe header = made; ring = ringAllocation
    }
    // Install the owner-visible Memory handle before the session handle. If
    // the session table entry cannot be made, the unpublished ring handle is
    // closed again inside the same table write, so user space can never
    // observe half of the pair. The kernel reference stays in the session
    // record and is released by object destruction.
    let installed: (session: UInt64, ring: UInt64?)? = calls.withWriter { table, lifecycle in
      var failed = false
      var ringName: UInt64? = nil
      if let ring {
        // The record's kernel reference pins the input here; installation
        // takes its own reference only when it succeeds.
        if case .installed(let name) = unsafe table.install(
          ring.header, rights: KernelCounterSpace.sampleRingRights)
        {
          ringName = name
        } else {
          failed = true
        }
      }
      var sessionName: UInt64? = nil
      if !failed, case .installed(let name) = unsafe table.install(
        header, rights: KernelCounterSpace.sessionRights)
      {
        sessionName = name
      } else if !failed {
        failed = true
      }
      if failed, let ringName {
        _ = unsafe table.close(ringName, retire: { unsafe lifecycle.retire($0) })
      }
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
      guard let sessionName, !failed else { return nil }
      return (sessionName, ringName)
    }
    guard let installed else {
      unsafe space.pointee.settle(machine: machine)
      return .limit
    }
    if let ringName = installed.ring {
      return .okWithSampleRing(installed.session, ringName)
    }
    return .ok(installed.session)
  }


  public mutating func startSession(_ session: UInt64, word: UInt64, raw: UInt64, period: UInt64)
    -> PerformanceSessionOutcome
  {
    guard let selection = CounterSelection(word: word, raw: raw, period: period) else {
      return .invalidArgument
    }
    return use(
      session, call: TarwinCall.performanceSessionStart, need: TarwinRights.write,
      selection: selection)
  }

  public mutating func readSession(_ session: UInt64) -> PerformanceSessionOutcome {
    use(session, call: TarwinCall.performanceSessionRead, need: TarwinRights.read, selection: nil)
  }

  public mutating func stopSession(_ session: UInt64) -> PerformanceSessionOutcome {
    use(session, call: TarwinCall.performanceSessionStop, need: TarwinRights.write, selection: nil)
  }
}

/// A handle resolved, or why the call is refused.
private enum Resolved<R> {
  case value(R)
  case refused(PerformanceSessionOutcome)
}

/// What became of a create call whose handle resolved.
@safe
private enum Made {
  /// The handle does not give the authority the scope needs.
  case denied
  /// No session object is free.
  case full
  case made(UnsafePointer<ObjectHeader>, CounterSampleRingAllocation?)
}
