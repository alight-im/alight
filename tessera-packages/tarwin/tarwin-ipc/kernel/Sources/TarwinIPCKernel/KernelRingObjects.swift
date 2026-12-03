import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync
import TarwinSyscall

// A ring turn resolves a submission's handle in the table it holds locked.
// The table keeps its own reference to the object for as long as that lock
// is held, so neither the reference a lookup adds nor the one an observer
// list gives back is ever the object's last, and there is nothing to retire.
@_semantics("tarwin.context.any")
private func tableStillHolds(_ header: UnsafePointer<ObjectHeader>) {}

/// The signal waits a port's submission ring carries, in the native kernel
/// (Tarwin §10.5 rule 2, §9.6): the `waitSignal` half of the machine's
/// `PortRingBackend`. A wait armed here is an observer of
/// `KernelObserverSpace` like one `Object.waitAsync` arms, completing on the
/// ring's own port, and is delivered, rearmed, cancelled and dropped with
/// its port through the same reports.
///
/// The turn holds the caller's handle-table lock and the port's lock. An
/// observer list's lock is ordered before a port's, so the list is taken
/// only without waiting: when a delivery holds it the answer is `busy`, the
/// interpreter leaves the record in the ring and asks for another turn.
@safe
public struct KernelRingSignals {
  let observers: UnsafePointer<KernelObserverSpace>

  /// `observers` is the kernel's pinned observer space, alive while calls
  /// run.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(observers: UnsafePointer<KernelObserverSpace>) {
    unsafe self.observers = observers
  }

  /// `PortRingBackend.waitSignal`: `table` is the submitting process's, held
  /// locked; `queue` is the ring's port, `port` its koid.
  // Invariant: The header comes from a name the locked table holds, so it
  // stays referenced for the whole use.
  @_semantics("tarwin.context.any")
  public func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    guard mask != 0 else { return SignalRingArmResult(status: .invalidArgument, wake: 0) }
    let header: UnsafePointer<ObjectHeader>
    switch table.reader.pinWithinEpoch(object, kind: 0, need: 0) {
    case .invalidHandle: return SignalRingArmResult(status: .invalidHandle, wake: 0)
    case .wrongType: return SignalRingArmResult(status: .wrongType, wake: 0)
    case .accessDenied: return SignalRingArmResult(status: .denied, wake: 0)
    case .found(let grant):
      unsafe header = grant.header
      unsafe grant.drop { unsafe tableStillHolds($0) }
    }
    let attempt = unsafe observers.pointee.tryWithList(
      for: header, retire: { unsafe tableStillHolds($0) }
    ) { list in
      list.armInPort(
        process: process, source: object, mask: mask, mode: mode, key: key,
        table: table, at: now, port: port, queue: &queue)
    }
    switch attempt {
    case .ran(let result): return result
    case .exhausted: return SignalRingArmResult(status: .limit, wake: 0)
    case .busy: return SignalRingArmResult(status: .busy, wake: 0)
    }
  }
}

/// How a timer armed in a ring turn reaches ports. The turn replaces an
/// arming only on its own port, through the queue it holds, so no other
/// port is ever asked for; the sleepers of its own are woken as a post
/// wakes them.
@safe
struct RingTurnPorts<M: PortCallMachine>: SignalPorts {
  let objects: UnsafePointer<KernelObjectSpace>
  let machine: M

  // Invariant: `objects` is the kernel's pinned object space.
  @_semantics("tarwin.context.any")
  init(objects: UnsafePointer<KernelObjectSpace>, machine: M) {
    unsafe self.objects = objects
    self.machine = machine
  }

  @_semantics("tarwin.context.any")
  mutating func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? { nil }

  // Invariant: The wait table is the object space's pinned storage.
  @_semantics("tarwin.context.any")
  mutating func wake(port: UInt64, count: Int) {
    let machine = self.machine
    _ = unsafe objects.pointee.objectWaits.pointee.wake(
      waitKey(port), count: UInt32(clamping: count),
      change: { machine.schedule($0, deadline: .max) })
  }
}

/// The timers a port's submission ring arms, in the native kernel (Tarwin
/// §10.5 rule 2, §17.2): the `setTimer` half of the machine's
/// `PortRingBackend`. A timer armed here is an arming in its shard of
/// `KernelTimerSpace` like one `Timer.set` makes, completing on the ring's
/// own port.
///
/// The turn holds the caller's handle-table lock and the port's lock. A
/// shard's lock is ordered before a port's, so the shard is taken only
/// without waiting, and the answer is `busy` when a fire holds it. A timer
/// that is armed on another port is busy as well: that arming is owed its
/// Cancelled completion on a port this turn cannot lock, so it is handed to
/// `KernelTimerSpace.superseded` and the timer is armed on the turn after
/// `settle` has withdrawn it. Either way the record stays in the ring and
/// the interpreter asks for another turn.
///
/// `timerDeadlineChanged` is called from here with the handle-table lock
/// and the port's lock held; it only posts.
@safe
public struct KernelRingTimers<M: TimerCallMachine> {
  let objects: UnsafePointer<KernelObjectSpace>
  let timers: UnsafePointer<KernelTimerSpace>
  let machine: M

  /// `timers` is the kernel's pinned timer space, alive while calls run.
  // Invariant: The caller's promise above, taken once; the timer space's
  // object space is the pinned one it was built over.
  @_semantics("tarwin.context.any")
  public init(timers: UnsafePointer<KernelTimerSpace>, machine: M) {
    unsafe self.timers = timers
    unsafe self.objects = timers.pointee.objects
    self.machine = machine
  }

  /// `PortRingBackend.setTimer`: `table` is the submitting process's, held
  /// locked; `queue` is the ring's port, `port` its koid.
  // Invariant: The header comes from a name the locked table holds, so it
  // stays referenced while it is located.
  @_semantics("tarwin.context.any")
  public func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult {
    let entitled = machine.wakeEntitled
    guard !wake || entitled else { return .notEntitled }
    // The checks `TimerTable.armInPort` makes before it touches an arming:
    // a name without them must not disturb one.
    let timers = unsafe self.timers
    let shard: Int
    let koid: UInt64
    switch table.reader.pinWithinEpoch(object, kind: TarwinKind.timer, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let grant):
      unsafe koid = grant.header.pointee.koid
      let found = unsafe timers.pointee.shard(of: grant.header)
      unsafe grant.drop { unsafe tableStillHolds($0) }
      // A timer object of another owner is in no shard here.
      guard let found else { return .invalidHandle }
      shard = found
    }
    let machine = self.machine
    var reach = unsafe RingTurnPorts(objects: objects, machine: machine)
    let result = unsafe timers.pointee.tryWithShard(
      shard, earlier: { machine.timerDeadlineChanged(shard: $0, deadline: $1) }
    ) { armings -> TimerArmResult in
      if let arming = armings.arming(of: koid), arming.port != port {
        unsafe timers.pointee.superseded(arming.operation)
        return .busy
      }
      return armings.armInPort(
        process: process, source: object, first: first, period: period, slack: slack,
        wake: wake, wakeEntitled: entitled, key: key, table: table, at: now,
        port: port, queue: &queue, ports: &reach)
    }
    return result ?? .busy
  }
}
