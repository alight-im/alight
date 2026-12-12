import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

@_semantics("tarwin.context.any")
private func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

/// What the Memory object owner answers when asked to pin a port's rings.
@safe
public enum PortRingPin {
  /// The range is committed, pinned and mapped in the kernel at these bytes
  /// (exactly the length asked for, at a 64-byte boundary) until
  /// `unpinPortRing` is given `pin`.
  case pinned(UnsafeMutableRawBufferPointer, pin: UInt64)
  /// The range cannot back rings; the status code `Port.create` fails with.
  case refused(UInt32)
}

/// What the port calls need from the kernel besides the call machine: the
/// owners of the operations that complete on ports, the owner of Memory
/// objects, and the backends of the operations a submission ring carries.
/// The event and cancellation hooks run under the port's lock, so each only
/// queues what the owner does about it and never reenters a port.
public protocol PortCallMachine: CallMachine {
  /// The operations a submission ring carries (Tarwin §10.5 rule 2): signal
  /// waits, timers, channel operations and the asynchronous calls of the
  /// other kernel packages. A value is made for one turn of one port.
  associatedtype RingBackend: PortRingBackend & PortNotifications

  /// Pin `length` bytes at the page-aligned `offset` of a Memory object for
  /// a port's rings (Tarwin §10.5 rule 1): commit the pages, keep them
  /// resident and unmovable, and map them in the kernel. The caller resolved
  /// `memory` from a handle with Read and Write and holds a reference for
  /// this call only, so the pin is what keeps the pages alive afterwards,
  /// through a resize and after every handle is closed. A range that lies
  /// outside the object, or that is already pinned for a port, is refused.
  /// No lock of the call layer is held; this may sleep.
  func pinPortRing(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  /// Release a pin `pinPortRing` returned. The port that used it is gone or
  /// was never published, so nothing of the kernel reads the range again.
  /// No lock of the call layer is held; it does not sleep (it may run from
  /// the timer tick).
  @_semantics("tarwin.context.any") func unpinPortRing(_ pin: UInt64)
  /// The backend one turn of a port's rings runs its operations through.
  /// `notifications` is that port's; the backend forwards its
  /// `PortNotifications` half to it. The turn holds the caller's
  /// handle-table lock and the port's lock, so the backend defers whatever
  /// can block (`PortRingChannelBackend`).
  @_semantics("tarwin.context.any")
  func ringBackend(_ notifications: KernelPortNotifications<Self>) -> RingBackend
  /// Ring and rearm traffic of a port (every `PortQueueEvent` but
  /// `readiness`, which the port context delivers itself).
  @_semantics("tarwin.context.any") func portEvent(_ event: PortQueueEvent)
  /// `Port.cancel` reached a pending operation: its backend stops using the
  /// operation's buffers and then finishes the cancellation on the port.
  @_semantics("tarwin.context.any")
  func cancelOperation(port: UInt64, source: UInt64, operation: PortOperation)
  /// The port is being shut: the signal observer that delivers to it through
  /// `operation` is taken off its source object.
  @_semantics("tarwin.context.any")
  func disarmOperation(port: UInt64, source: UInt64, operation: PortOperation)
}

/// The key `Port.wait` sleepers of a port queue under, in the object wait
/// table. They are armed without a signal mask, so a signal publication
/// (which wakes `Object.wait` sleepers by mask) never takes them and a
/// completion wakes exactly one, in arrival order.
@_semantics("tarwin.context.any")
func waitKey(_ koid: UInt64) -> WaitAddress { WaitAddress(frame: koid, offset: 0) }

/// What a port tells the kernel while one call holds its lock.
@safe
public struct KernelPortNotifications<M: PortCallMachine>: PortNotifications {
  let objects: UnsafePointer<KernelObjectSpace>
  let machine: M
  let header: UnsafePointer<ObjectHeader>

  // Invariant: `objects` is the kernel's pinned object space and `header`
  // the live port whose lock the caller holds, for the life of this value.
  @_semantics("tarwin.context.any")
  init(objects: UnsafePointer<KernelObjectSpace>, machine: M, header: UnsafePointer<ObjectHeader>) {
    unsafe self.objects = objects
    self.machine = machine
    unsafe self.header = header
  }

  /// The port's `READABLE` changed: wake the `Object.wait` sleepers the new
  /// word satisfies, then hand the port to its observers (Tarwin §9.6).
  // Invariant: The initializer's promise.
  @_semantics("tarwin.context.any")
  public mutating func portEvent(_ event: PortQueueEvent) {
    guard case .readiness = event else { return machine.portEvent(event) }
    _ = unsafe wakeObjectWaiters(
      objects.pointee.objectWaits, object: header,
      change: { machine.schedule($0, deadline: .max) })
    unsafe machine.signalsChanged(header)
  }

  // Invariant: The initializer's promise; the wait table outlives the space.
  @_semantics("tarwin.context.any")
  public mutating func wakeOne(port: UInt64) {
    _ = unsafe objects.pointee.objectWaits.pointee.wake(
      waitKey(port), count: 1, change: { machine.schedule($0, deadline: .max) })
  }

  @_semantics("tarwin.context.any")
  public mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    machine.cancelOperation(port: port, source: source, operation: operation)
    // Invariant: `objects` is the kernel's pinned object space, alive while
    // calls run.
    unsafe wakeForCancelledCall(objects, machine, port: port, operation)
  }
}

/// A cancelled asynchronous `Channel.call` is parked on its port as work
/// (`CompletionPort.parkWhenCancelled`), which a thread of the caller that
/// enters the port carries out; one of the port's sleepers is woken to do
/// so. The caller holds the port's lock.
// Invariant: `objects` is the kernel's pinned object space.
@_semantics("tarwin.context.any")
func wakeForCancelledCall<M: CallMachine>(
  _ objects: UnsafePointer<KernelObjectSpace>, _ machine: M, port: UInt64,
  _ operation: PortOperation
) {
  guard operation.kind == callCompletionKind else { return }
  _ = unsafe objects.pointee.objectWaits.pointee.wake(
    waitKey(port), count: 1, change: { machine.schedule($0, deadline: .max) })
}

/// The kernel's context for the port calls of one thread: the native call
/// context of its process and the kernel's port space. It is the port
/// providers' namespace, and `waiter()` their scheduler, so they compose
/// over it directly (Tarwin §10.2):
///
///     PortCalls(context: ports)
///     PortWaitCalls(space: ports, memory: ..., scheduler: ports.waiter())
///     PortEnterCalls(context: ports)
///
/// The kernel's `CallMachine` routes a port to the space: `destroy` to
/// `KernelPortSpace.destroy` and `lastHandleClosed` to
/// `KernelPortSpace.lastHandleClosed`. Nothing observes a port's end but
/// the pool, so the pending work is carried out by the next port call and
/// by `settle` from the timer tick.
@safe
public struct KernelPortContext<M: PortCallMachine> {
  public var calls: KernelCallContext<M>
  public let ports: UnsafePointer<KernelPortSpace>
  /// The most pending closes one call carries out before it returns.
  public let settleLimit: Int
  /// The kernel's dedicated ring polling, when it has any: ring ports are
  /// enrolled there as they are made and withdrawn as they are shut.
  public let polling: UnsafePointer<KernelPollSpace>?
  /// Fixed completion-lending table storage shared by this kernel's port,
  /// ring and service compositions, or nil where the machine does not expose
  /// scheduler propagation for port completions (Tarwin §12.2 rule 3,
  /// IP-051). The table is initialized before the context is first used.
  public internal(set) var completionWaits: UnsafeMutablePointer<PortCompletionWaits>?

  /// `ports` and `polling` are pinned kernel storage that outlives the
  /// call, built over the object space `calls` uses. `completionWaits` is
  /// pinned storage initialized as a `PortCompletionWaits` and touched only
  /// under the machine's scheduler propagation lock.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, ports: UnsafePointer<KernelPortSpace>, settleLimit: Int = 64,
    polling: UnsafePointer<KernelPollSpace>? = nil,
    completionWaits: UnsafeMutablePointer<PortCompletionWaits>? = nil
  ) {
    self.calls = calls
    unsafe self.ports = ports
    self.settleLimit = settleLimit
    unsafe self.polling = polling
    unsafe self.completionWaits = completionWaits
  }

  /// The scheduler `Port.wait` sleeps through, including completion lending
  /// when this context was given the fixed table for it.
  @_semantics("tarwin.context.any")
  public func waiter() -> KernelPortWaiter<M> {
    unsafe KernelPortWaiter(calls: calls, completionWaits: completionWaits)
  }

  /// Carry out pending port closes and destructions and the cancellations
  /// owed for closed handle names, at most `settleLimit` of them. The caller
  /// holds no handle-table or port lock.
  // Invariant: `ports` and the object space are the pinned storage the
  // initializers were promised. A notified header is a live port whose lock
  // is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle() -> Int {
    unsafe settlePorts(
      ports, objects: calls.space, machine: calls.machine, limit: settleLimit, polling: polling)
  }

  /// Take a port from the pool for the caller's job, giving an empty pool
  /// the chance to take back the ports already closed.
  // Invariant: `ports` and the process state are the pinned storage the
  // initializers were promised.
  @_semantics("tarwin.context.any")
  private func take(ringPin: UInt64?) -> Int? {
    let ports = unsafe self.ports
    settle()
    if let slot = unsafe ports.pointee.create(ownerJob: calls.process.pointee.job, ringPin: ringPin)
    {
      return slot
    }
    // The pool may only be waiting for readers to leave: one call starts
    // a grace period, the next ends it.
    unsafe ports.pointee.reclaim()
    unsafe ports.pointee.reclaim()
    return unsafe ports.pointee.create(ownerJob: calls.process.pointee.job, ringPin: ringPin)
  }

  /// Run `body` on a fresh port under the table lock and the port's, then
  /// end the creator's reference: a port `body` installed lives on through
  /// its handle, any other is destroyed (and its ring pin returned by the
  /// settling that follows).
  // Invariant: `slot` came from `take`, so it is the caller's alone until
  // its handle is installed.
  private mutating func commit(
    _ slot: Int, _ body: (inout PortObject, inout HandleTable) -> CallResult
  ) -> CallResult {
    let ports = unsafe self.ports
    let header = unsafe ports.pointee.header(of: slot)
    let result = calls.withWriter { table, lifecycle in
      let result =
        unsafe ports.pointee.withPort(header) { port in body(&port, &table) } ?? failure(23)
      unsafe ports.pointee.publish(slot, retire: { unsafe lifecycle.retire($0) })
      return result
    }
    settle()
    return result
  }
}

extension KernelPortContext: PortNamespace {
  public var userRange: Range<UInt64> { calls.userRange }

  // Invariant: `destination` is the provider's kernel scratch, handed on.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe calls.readWords(from: address, into: destination)
  }

  /// Port.create: a pooled port charged to the caller's job. The table lock
  /// and the port's are held across `body`, which installs the handle; the
  /// creator's reference ends after it, so the handle then keeps the port
  /// alive and a port `body` did not install is destroyed. An empty pool is
  /// first given the chance to take back the ports already closed.
  // Invariant: `ports` and the process state are the pinned storage the
  // initializers were promised; a fresh slot is the caller's alone until its
  // handle is installed.
  public mutating func withNewPort(
    _ body: (inout PortObject, inout HandleTable) -> CallResult
  ) -> CallResult {
    guard let slot = take(ringPin: nil) else { return failure(30) }
    return commit(slot, body)
  }

  /// Port.create with rings (Tarwin §10.5 rule 1). The Memory handle is
  /// resolved in the caller's table, its type before its rights (§9.3.2),
  /// and needs Read and Write: the kernel reads submissions from the range
  /// and writes completions to it. The range is pinned before any lock is
  /// taken; the ring header is then written and the port's handle installed
  /// under the table lock and the port's. The pin belongs to the port from
  /// the moment it has a slot, and is returned when the port is destroyed,
  /// which is also what undoes a creation that failed after that point.
  // Invariant: The header given to the machine is the pinned one of the
  // lookup, alive for the body. The bytes a pin names stay mapped until the
  // pin is returned, which the port space does only after shutting the port.
  public mutating func createRingPort(_ request: PortRingCreate) -> CallResult {
    var lookup = calls
    let typed = unsafe lookup.withObject(named: request.memory, need: 0) {
      unsafe $0.pointee.kind == TarwinKind.memory
    }
    switch typed {
    case .invalidHandle: return failure(2)
    case .wrongType, .value(false): return failure(3)
    case .accessDenied: return failure(4)
    case .value(true): break
    }
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    let made = unsafe lookup.withObject(
      named: request.memory, need: TarwinRights.read | TarwinRights.write
    ) { memory -> CallResult in
      // The name may have been closed and reused between the two lookups.
      guard unsafe memory.pointee.kind == TarwinKind.memory else { return failure(3) }
      let bytes: UnsafeMutableRawBufferPointer
      let pin: UInt64
      switch unsafe machine.pinPortRing(
        memory: memory, offset: request.offset, length: request.length)
      {
      case .refused(let code): return failure(code)
      case .pinned(let mapped, let token):
        unsafe bytes = mapped
        pin = token
      }
      guard UInt64(bytes.count) == request.length, let slot = take(ringPin: pin) else {
        machine.unpinPortRing(pin)
        return failure(30)
      }
      // The directory of polled rings learns of the port under the port's
      // lock, before the rings exist and before any handle names it, so a
      // polling turn finds either nothing or the finished port. A port that
      // is refused or not installed is shut by the settling that follows
      // and leaves the directory there.
      let polling = unsafe self.polling
      let koid = unsafe self.ports.pointee.header(of: slot).pointee.koid
      return commit(slot) { port, table in
        if let polling = unsafe polling,
          unsafe polling.pointee.enroll(port: koid, process: process) != .enrolled
        {
          return failure(30)
        }
        return unsafe port.publishWithFreshRing(
          process: process, memory: bytes, count: request.count, stride: request.stride,
          in: &table)
      }
    }
    switch made {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .value(let result): return result
    }
  }

  /// Resolve `name` to one of the space's ports and run `body` on it,
  /// holding the caller's table lock and then the port's lock. The providers
  /// check the name's rights themselves, under both.
  // Invariant: `ports`, the object space and the process state are the
  // pinned storage the initializers were promised. The header comes from a
  // name the locked table holds, so it stays referenced for the whole use.
  public mutating func withPort(
    named name: UInt64,
    _ body: (inout PortObject, borrowing HandleTable, inout KernelPortNotifications<M>, UInt64) ->
      CallResult
  ) -> CallResult {
    let ports = unsafe self.ports
    let objects = unsafe calls.space
    let machine = calls.machine
    let result = calls.withWriter { table, lifecycle -> CallResult in
      let header: UnsafePointer<ObjectHeader>
      switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
      case .invalidHandle: return failure(2)
      case .wrongType: return failure(3)
      case .accessDenied: return failure(4)
      case .found(let grant):
        unsafe header = grant.header
        // The table's own reference stays under its lock.
        unsafe grant.drop { unsafe lifecycle.retire($0) }
      }
      var work = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
      return unsafe ports.pointee.withPort(header) { port in
        body(&port, table, &work, machine.monotonic())
      } ?? failure(3)
    }
    settle()
    return result
  }
}

extension KernelPortContext: PortEnterCaller {
  public typealias Work = CorePortRingWork<M.RingBackend>
  public typealias Scheduler = KernelPortWaiter<M>

  /// Port.enter (Tarwin §10.5 rule 2): resolve `name` to one of the space's
  /// ports and run one turn of its rings under the caller's table lock and
  /// the port's. The operations the turn consumes go to the machine's ring
  /// backend, which resolves their handles in the same locked table.
  // Invariant: `ports`, the object space and the process state are the
  // pinned storage the initializers were promised. The header comes from a
  // name the locked table holds, so it stays referenced for the whole use.
  public mutating func withPort(
    named name: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Work, inout Scheduler, UInt64
    ) -> PortEnterOutcome<KernelPortWaitTicket>
  ) -> PortEnterOutcome<KernelPortWaitTicket> {
    let ports = unsafe self.ports
    let objects = unsafe calls.space
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    var scheduler = waiter()
    var outcome: PortEnterOutcome<KernelPortWaitTicket>? = nil
    // Open the wait pin before taking the handle-table and port locks. If
    // the turn parks, `withWaitObject` revalidates that publication only
    // after both locks have been dropped; a close concurrent with the turn
    // therefore cancels the sleep without reversing the lock order.
    let wait = unsafe calls.withWaitObject(name: name, mask: UInt32(TarwinRights.wait)) { pinned in
      let result = calls.withWriter { table, lifecycle -> PortEnterOutcome<KernelPortWaitTicket> in
        let header: UnsafePointer<ObjectHeader>
        switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
        case .invalidHandle: return .completed(failure(2))
        case .wrongType: return .completed(failure(3))
        case .accessDenied: return .completed(failure(4))
        case .found(let grant):
          unsafe header = grant.header
          // The table's own reference stays under its lock.
          unsafe grant.drop { unsafe lifecycle.retire($0) }
        }
        guard unsafe pinned == header else { return .completed(failure(2)) }
        var work = unsafe CorePortRingWork(
          backend: machine.ringBackend(
            KernelPortNotifications(objects: objects, machine: machine, header: header)))
        return unsafe ports.pointee.withPort(header) { port in
          body(&port, &table, process, &work, &scheduler, machine.monotonic())
        } ?? .completed(failure(3))
      }
      outcome = result
      switch result {
      case .completed(let result): return .completed(result)
      case .blocked(let ticket): return .blocked(ticket.sleep)
      }
    }
    settle()
    if let outcome { return outcome }
    switch wait {
    case .completed(let result): return .completed(result)
    case .blocked:
      // A blocked outcome is always produced by `body` and therefore also
      // fills `outcome`; this is only the fail-closed impossible remainder.
      return .completed(failure(23))
    }
  }

  public mutating func park(_ ticket: KernelPortWaitTicket) -> PortWaitEnd {
    var scheduler = waiter()
    return scheduler.parkWaiter(ticket)
  }
}

/// A thread's place among the `Port.wait` sleepers of a port.
public struct KernelPortWaitTicket {
  let sleep: SleepTicket
  let port: UInt64
  /// Scheduler identity enrolled in completion lending, zero when lending is
  /// not composed. Kept in the ticket so exactly one terminal park removes it.
  let waiter: UInt64
}

/// How a thread sleeps in `Port.wait` (Tarwin §16.3). The sleeper is pinned
/// to the handle name it waits through, as an `Object.wait` is, so closing
/// that name completes the wait with `Cancelled` (Tarwin §9.1) and the port
/// outlives the sleep. Each completion wakes one sleeper, the longest
/// waiting; a sleeper woken for a completion it then cannot take passes the
/// wake to the next.
@safe
public struct KernelPortWaiter<M: PortCallMachine>: PortWaitScheduler {
  public typealias Ticket = KernelPortWaitTicket
  var calls: KernelCallContext<M>
  let completionWaits: UnsafeMutablePointer<PortCompletionWaits>?

  @_semantics("tarwin.context.any")
  init(
    calls: KernelCallContext<M>, completionWaits: UnsafeMutablePointer<PortCompletionWaits>? = nil
  ) {
    self.calls = calls
    unsafe self.completionWaits = completionWaits
  }

  /// Remove the lending record of a waiter after a refused sleep enrollment
  /// or a terminal park. `.absent` is intentionally as good as removal here:
  /// duplicate terminal paths must not disturb another waiter's record.
  // Invariant: `completionWaits` is the pinned initialized table the context
  // was promised. This runs under no lock the propagation lock cannot sit
  // beneath; enrollment removal is still under the port lock by the caller.
  @_semantics("tarwin.context.any")
  private func unblockCompletion(waiter: UInt64) {
    guard waiter != 0, let waits = unsafe completionWaits,
      let boundary = calls.machine as? any PortCompletionLendingMachine
    else { return }
    _ = boundary.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.unblock(
        waiter: waiter, graph: &graph, baseClass: baseClass, apply: apply)
    }
  }

  /// A sleeper is always pinned to a name; `Port.wait` and `Port.enter`
  /// enroll by name, so nothing reaches this form.
  public mutating func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? { nil }

  /// Admit this waiter to completion lending, when the kernel composes it.
  /// The waiter number in the result is zero when lending is absent.
  // Invariant: `completionWaits` is the pinned initialized table the context
  // was promised; propagation is entered only through the machine boundary.
  @_semantics("tarwin.context.any")
  private func lendCompletion(port koid: UInt64) -> UInt64? {
    guard let waits = unsafe completionWaits,
      let boundary = calls.machine as? any PortCompletionLendingMachine
    else { return 0 }
    let waiter = boundary.thread
    // A composition that promised completion lending cannot represent an
    // anonymous waiter. Fail closed before consuming a sleep-ticket slot.
    guard waiter != 0 else { return nil }
    let admission = boundary.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.block(
        port: koid, waiter: waiter, graph: &graph, baseClass: baseClass, apply: apply)
    }
    switch admission {
    case .done, .inconsistent: return waiter
    case .invalid, .duplicate, .noSpace, .absent: return nil
    }
  }

  /// Arm a waiter whose handle-name pin has already been opened. The caller
  /// holds the port's lock and has found the queue empty under it, which is
  /// what the sleeper is armed on.
  // Invariant: `port` is the live port whose lock the caller holds; the wait
  // table is the object space's pinned storage.
  @_semantics("tarwin.context.any")
  private func enrollPreparedWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    let calls = self.calls
    let koid = unsafe port.pointee.koid
    guard let lendingWaiter = lendCompletion(port: koid) else { return nil }
    let armed = unsafe calls.objectWaits.pointee.arm(
      slot: calls.threadSlot, key: waitKey(koid), width: 4, expected: 0, deadline: deadline,
      // The caller found the queue empty under the port's lock, and a
      // completion wakes by key under that lock, so nothing is compared:
      // `READABLE` may be set for parked work this thread goes on to
      // carry out, or that is another process's.
      load: { 0 }, now: { now },
      change: { calls.change($0, deadline: deadline) })
    guard case .blocked(let ticket) = armed else {
      unblockCompletion(waiter: lendingWaiter)
      return nil
    }
    return Ticket(sleep: ticket, port: koid, waiter: lendingWaiter)
  }

  /// The caller holds the table lock and the port's lock and has found the
  /// queue empty under them, which is what the sleeper is armed on. In the
  /// kernel composition the caller has also opened the exact handle-name pin
  /// around the whole locked attempt (`withPinnedWaiter` for `Port.wait`,
  /// the `Port.enter` resolution for that call). Opening a second pin here
  /// would reacquire the handle-table lock beneath the port lock, reversing
  /// the kernel's lock order.
  // Invariant: `port` is the live port whose lock the caller holds; its
  // object is pinned through `name` by the caller. The wait table is the
  // object space's pinned storage.
  public mutating func enrollWaiter(
    named name: UInt64, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    unsafe enrollPreparedWaiter(on: port, deadline: deadline, now: now)
  }

  /// Open the exact handle-name pin before the port and table locks of a
  /// `Port.wait` attempt. The enrollment closure runs inside those locks but
  /// only arms the wait; publication revalidation in `withWaitObject` then
  /// happens after they have been dropped, preserving the kernel's lock
  /// order (handle table, port, wait table).
  // Invariant: `body` is nonescaping and its enrollment closure is used only
  // inside it. The pinned object is the one `body` compares with the port it
  // resolved; no reference escapes this method.
  public mutating func withPinnedWaiter<Outcome>(
    named name: UInt64,
    _ body: (
      UnsafePointer<ObjectHeader>?,
      (UnsafePointer<ObjectHeader>, UInt64, UInt64) -> Ticket?
    ) -> Outcome
  ) -> PortWaitPin<Outcome> {
    let calls = self.calls
    var outcome: Outcome? = nil
    var enrolled: Ticket? = nil
    let result = unsafe calls.withWaitObject(name: name, mask: UInt32(TarwinRights.wait)) { object in
      let enroll: (UnsafePointer<ObjectHeader>, UInt64, UInt64) -> Ticket? = {
        port, deadline, now in
        guard let ticket = unsafe enrollPreparedWaiter(on: port, deadline: deadline, now: now)
        else { return nil }
        enrolled = ticket
        return ticket
      }
      outcome = unsafe body(object, enroll)
      if let enrolled { return .blocked(enrolled.sleep) }
      return .completed(CallResult())
    }
    if let outcome { return .pinned(outcome) }
    switch result {
    case .completed(let result): return .refused(result)
    case .blocked:
      // `withWaitObject` can produce a blocked result only after `body` has
      // enrolled, which also fills `outcome`. This is the fail-closed form
      // of the impossible remainder.
      return .refused(failure(23))
    }
  }

  public mutating func parkWaiter(_ ticket: Ticket) -> PortWaitEnd {
    let waitEnd = calls.park(ticket.sleep)
    // The shared parking primitive only performs the thread switch. The
    // object-wait pin belongs to this terminal completion edge and is
    // released by the thread that waited, outside the wait-table and object
    // locks.
    calls.finishedObjectWait(ticket.sleep, reason: waitEnd)
    let end: PortWaitEnd
    switch waitEnd {
    case .woken: end = .woken
    case .timeout: end = .timeout
    case .cancelled: end = .cancelled
    }
    unblockCompletion(waiter: ticket.waiter)
    return end
  }

  // Invariant: The wait table is the object space's pinned storage. Only the
  // port's koid is used: the port itself may be gone.
  public mutating func passWake(_ ticket: Ticket) {
    let machine = calls.machine
    _ = unsafe calls.objectWaits.pointee.wake(
      waitKey(ticket.port), count: 1, change: { machine.schedule($0, deadline: .max) })
  }
}
