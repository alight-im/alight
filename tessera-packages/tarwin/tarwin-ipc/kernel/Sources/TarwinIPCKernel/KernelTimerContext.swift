import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

/// What the timer calls need from the kernel besides what ports need.
public protocol TimerCallMachine: PortCallMachine {
  /// True when the calling process holds `tessera.power.wake` within its
  /// job's ceiling (Tarwin §17.2 rule 2, §4.5). Read at each call that arms
  /// a wake source, so a revoked entitlement stops granting at once.
  @_semantics("tarwin.context.any") var wakeEntitled: Bool { get }
  /// Shard `shard` of the timer space now needs firing at the Monotonic
  /// instant `deadline`, sooner than it did. The kernel has the CPU that
  /// owns the shard program its architectural timer again (§17.2 rule 3);
  /// for another CPU that is an interprocessor request, so this only posts
  /// it. No lock of the timer space is held. A timer armed through a port's
  /// ring (`KernelRingTimers`) reports from inside the turn, with the
  /// caller's handle table and the port locked; every other caller holds
  /// no lock of the call layer.
  @_semantics("tarwin.context.any")
  func timerDeadlineChanged(shard: Int, deadline: UInt64)
  /// The calling thread's scheduling class (the numbering of `SchedClass`
  /// in tarwin-sched), for the timer slack cap of §17.2 rule 1 (TS-148).
  /// The machine reads it from the thread the call is running on, so a
  /// reclassification between two armings takes effect at the second.
  /// Nil where the machine does not know the class, which applies no cap.
  var callerSchedulingClass: UInt8? { @_semantics("tarwin.context.any") get }
}

extension TimerCallMachine {
  @_semantics("tarwin.context.any")
  public var callerSchedulingClass: UInt8? { nil }
}

/// The kernel's context for the timer calls of one thread (Tarwin §17.2):
/// the native call context of its process, the kernel's timer space and its
/// port space. `TimerCalls` composes over it directly:
///
///     TimerCalls(context: timers)
///
/// The kernel's machine routes to the timer space what it is told: `destroy`
/// of a timer's header to `KernelTimerSpace.destroy` and `cancelOperation`
/// to `KernelTimerSpace.cancelled`. Those only record; `settle` carries them
/// out, on the way out of every timer call and from the timer tick while
/// the space's `pendingCount` is nonzero. Each CPU's timer interrupt calls
/// `fire(shard:)` for its own shard.
@safe
public struct KernelTimerContext<M: TimerCallMachine> {
  public var calls: KernelCallContext<M>
  public let timers: UnsafePointer<KernelTimerSpace>
  public let ports: UnsafePointer<KernelPortSpace>
  /// The most pending cancellations and destructions one call carries out
  /// before it returns.
  public let settleLimit: Int

  /// `timers` and `ports` are pinned kernel storage that outlives the call,
  /// built over the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, timers: UnsafePointer<KernelTimerSpace>,
    ports: UnsafePointer<KernelPortSpace>, settleLimit: Int = 64
  ) {
    self.calls = calls
    unsafe self.timers = timers
    unsafe self.ports = ports
    self.settleLimit = settleLimit
  }

  /// Carry out what was reported to the timer space, at most `settleLimit`
  /// timers. The caller holds no handle-table, shard or port lock.
  // Invariant: The spaces are the pinned storage the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle() -> Int {
    guard unsafe timers.pointee.pendingCount != 0 else { return 0 }
    let machine = calls.machine
    var reach = unsafe KernelObserverPorts(objects: calls.space, ports: ports, machine: machine)
    return unsafe timers.pointee.settle(
      limit: settleLimit, now: machine.monotonic(), ports: &reach,
      earlier: { machine.timerDeadlineChanged(shard: $0, deadline: $1) })
  }

  /// Fire what is due in `shard` now and return the Monotonic instant the
  /// shard next needs firing, nil when nothing is left armed: what a CPU's
  /// timer interrupt runs for its shard before it programs the timer again.
  /// The caller holds no handle-table or port lock.
  // Invariant: The spaces are the pinned storage the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func fire(shard: Int) -> UInt64? {
    fireBounded(shard: shard, limit: .max).next
  }

  /// Fire at most `limit` due timers of `shard` now and report both the
  /// number considered and the Monotonic instant the shard next needs
  /// firing. A comparator interrupt uses this bounded form: when a backlog
  /// remains, `next` is still due and the lane's final replan asks for one
  /// following bounded pass rather than letting interrupt work grow with the
  /// number of armed timers. The caller holds no handle-table or port lock.
  // Invariant: The spaces are the pinned storage the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func fireBounded(shard: Int, limit: Int) -> (fired: Int, next: UInt64?) {
    let machine = calls.machine
    var reach = unsafe KernelObserverPorts(objects: calls.space, ports: ports, machine: machine)
    return unsafe timers.pointee.fireBounded(
      shard: shard, now: machine.monotonic(), limit: limit, ports: &reach)
  }

  /// Take a timer from the pool for the caller's job and process, giving an
  /// empty pool the chance to take back the timers already destroyed. The
  /// process charge itself is released by `settle`, so a quota answer after
  /// that first settle is final for this call.
  // Invariant: `timers` and the process state are the pinned storage the
  // initializers were promised.
  @_semantics("tarwin.context.any")
  private func take() -> TimerObjectCreation {
    let timers = unsafe self.timers
    let cpu = calls.machine.cpuSlot
    let job = unsafe calls.process.pointee.job
    let owner = unsafe calls.process.pointee.member
    settle()
    let first = unsafe timers.pointee.create(ownerJob: job, owner: owner, cpu: cpu)
    if case .quotaExceeded = first { return first }
    if case .created = first { return first }
    // The pool may only be waiting for readers to leave: one call starts
    // a grace period, the next ends it.
    unsafe timers.pointee.reclaim()
    unsafe timers.pointee.reclaim()
    return unsafe timers.pointee.create(ownerJob: job, owner: owner, cpu: cpu)
  }
}

extension KernelTimerContext: TimerCaller {
  public typealias Ports = KernelObserverPorts<M>

  public var wakeEntitled: Bool { calls.machine.wakeEntitled }

  public var callerSchedulingClass: UInt8? { calls.machine.callerSchedulingClass }

  /// Timer.create: a pooled timer charged to the caller's job and counted
  /// against the calling process's §32 quota of live timers it created. The
  /// table lock and the lock of the timer's shard are held across `body`,
  /// which registers the object and installs the handle; the creator's
  /// reference ends after it, so the handle then keeps the timer alive and a
  /// timer `body` did not install is destroyed. An empty fixed object pool is
  /// OutOfMemory and a full per-process count is QuotaExceeded.
  // Invariant: `timers` is the pinned space the initializer was promised; a
  // fresh slot is the caller's alone until its handle is installed.
  public mutating func withNewTimer(
    clock: UInt64,
    _ body: (UnsafePointer<ObjectHeader>, inout TimerTable, inout HandleTable) -> CallResult
  ) -> CallResult {
    let slot: Int
    switch take() {
    case .created(let created): slot = created
    case .exhausted: return CallResult(status: syscallStatus(30, 1))
    case .quotaExceeded: return CallResult(status: syscallStatus(32, 1))
    }
    let timers = unsafe self.timers
    let machine = calls.machine
    let header = unsafe timers.pointee.header(of: slot)
    // A slot `create` returned is always in a shard.
    let shard = unsafe timers.pointee.shard(of: header) ?? 0
    let result = calls.withWriter { table, lifecycle in
      let result = unsafe timers.pointee.withShard(
        shard, earlier: { machine.timerDeadlineChanged(shard: $0, deadline: $1) }
      ) { unsafe body(header, &$0, &table) }
      unsafe timers.pointee.publish(slot, retire: { unsafe lifecycle.retire($0) })
      return result
    }
    settle()
    return result
  }

  /// Timer.set, Timer.setPeriodic and Timer.cancel: run `body` on the timer
  /// table that holds the timer `source` names, under the table lock and
  /// then the shard's. `body` resolves the name again for the rights and
  /// kind it needs; a name that is no timer of this space runs it on the
  /// first shard, where it finds nothing and reports the name's error.
  // Invariant: The header comes from a name the locked table holds, so it
  // is alive while it is located; the spaces are the initializer's.
  public mutating func withTimers<R>(
    source: UInt64,
    _ body: (UInt64, borrowing HandleTable, inout TimerTable, inout Ports, UInt64) -> R
  ) -> R {
    let timers = unsafe self.timers
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    var reach = unsafe KernelObserverPorts(objects: calls.space, ports: ports, machine: machine)
    let result = calls.withWriter { table, lifecycle -> R in
      var shard = 0
      if case .found(let grant) = table.reader.pinWithinEpoch(source, kind: 0, need: 0) {
        shard = unsafe timers.pointee.shard(of: grant.header) ?? 0
        // The table's own reference stays under its lock.
        unsafe grant.drop { unsafe lifecycle.retire($0) }
      }
      return unsafe timers.pointee.withShard(
        shard, earlier: { machine.timerDeadlineChanged(shard: $0, deadline: $1) }
      ) { body(process, table, &$0, &reach, machine.monotonic()) }
    }
    settle()
    return result
  }
}
