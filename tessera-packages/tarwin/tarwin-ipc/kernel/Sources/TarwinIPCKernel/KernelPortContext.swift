import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

@_semantics("tarwin.context.any")
private func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

/// What the port calls need from the kernel besides the call machine: the
/// owners of the operations that complete on ports. Each hook runs under the
/// port's lock, so it only queues what the owner does about it and never
/// reenters a port.
public protocol PortCallMachine: CallMachine {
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
private func waitKey(_ koid: UInt64) -> WaitAddress { WaitAddress(frame: koid, offset: 0) }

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
  }
}

/// The kernel's context for the port calls of one thread: the native call
/// context of its process and the kernel's port space. It is the port
/// providers' namespace, and `waiter()` their scheduler, so they compose
/// over it directly (Tarwin §10.2):
///
///     PortCalls(context: ports)
///     PortWaitCalls(space: ports, memory: ..., scheduler: ports.waiter())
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

  /// `ports` is pinned kernel storage that outlives the call, built over
  /// the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, ports: UnsafePointer<KernelPortSpace>, settleLimit: Int = 64
  ) {
    self.calls = calls
    unsafe self.ports = ports
    self.settleLimit = settleLimit
  }

  /// The scheduler `Port.wait` sleeps through.
  @_semantics("tarwin.context.any")
  public func waiter() -> KernelPortWaiter<M> { KernelPortWaiter(calls: calls) }

  /// Carry out pending port closes and destructions, at most `settleLimit`
  /// of them. The caller holds no handle-table or port lock.
  // Invariant: `ports` and the object space are the pinned storage the
  // initializers were promised. A notified header is a live port whose lock
  // is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle() -> Int {
    guard unsafe ports.pointee.pendingCount != 0 else { return 0 }
    let objects = unsafe calls.space
    let machine = calls.machine
    return unsafe ports.pointee.settle(
      limit: settleLimit, cpu: machine.cpuSlot,
      disarm: { machine.disarmOperation(port: $0, source: $1, operation: $2) },
      notify: { header in
        var work = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
        unsafe work.portEvent(.readiness(header.pointee.koid, header.pointee.signals))
      })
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
    let ports = unsafe self.ports
    settle()
    var made = unsafe ports.pointee.create(ownerJob: calls.process.pointee.job)
    if made == nil {
      // The pool may only be waiting for readers to leave: one call starts
      // a grace period, the next ends it.
      unsafe ports.pointee.reclaim()
      unsafe ports.pointee.reclaim()
      unsafe made = ports.pointee.create(ownerJob: calls.process.pointee.job)
    }
    guard let slot = made else { return failure(30) }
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

/// A thread's place among the `Port.wait` sleepers of a port.
public struct KernelPortWaitTicket {
  let sleep: SleepTicket
  let port: UInt64
}

/// How a thread sleeps in `Port.wait` (Tarwin §16.2). The sleeper is pinned
/// to the handle name it waits through, as an `Object.wait` is, so closing
/// that name completes the wait with `Cancelled` (Tarwin §9.1) and the port
/// outlives the sleep. Each completion wakes one sleeper, the longest
/// waiting; a sleeper woken for a completion it then cannot take passes the
/// wake to the next.
@safe
public struct KernelPortWaiter<M: PortCallMachine>: PortWaitScheduler {
  public typealias Ticket = KernelPortWaitTicket
  var calls: KernelCallContext<M>

  @_semantics("tarwin.context.any")
  init(calls: KernelCallContext<M>) { self.calls = calls }

  /// A sleeper is always pinned to a name; `Port.wait` and `Port.enter`
  /// enroll by name, so nothing reaches this form.
  public mutating func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? { nil }

  /// The caller holds the table lock and the port's lock and has found the
  /// queue empty under them. The sleeper is armed on the port's `READABLE`
  /// being clear, which it is under that lock.
  // Invariant: `port` is the live port whose lock the caller holds; the
  // object the name resolves to is pinned for the body. The wait table is
  // the object space's pinned storage.
  public mutating func enrollWaiter(
    named name: UInt64, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    let calls = self.calls
    let koid = unsafe port.pointee.koid
    var enrolled: Ticket? = nil
    _ = unsafe calls.withWaitObject(name: name, mask: 1) { object in
      guard unsafe object == port else { return .completed(failure(2)) }
      let armed = unsafe calls.objectWaits.pointee.arm(
        slot: calls.threadSlot, key: waitKey(koid), width: 4, expected: 0, deadline: deadline,
        load: { unsafe UInt64(object.pointee.signals & 1) }, now: { now },
        change: { calls.change($0, deadline: deadline) })
      guard case .blocked(let ticket) = armed else { return .completed(failure(23)) }
      enrolled = Ticket(sleep: ticket, port: koid)
      return .blocked(ticket)
    }
    return enrolled
  }

  public mutating func parkWaiter(_ ticket: Ticket) -> PortWaitEnd {
    switch calls.park(ticket.sleep) {
    case .woken: return .woken
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  // Invariant: The wait table is the object space's pinned storage. Only the
  // port's koid is used: the port itself may be gone.
  public mutating func passWake(_ ticket: Ticket) {
    let machine = calls.machine
    _ = unsafe calls.objectWaits.pointee.wake(
      waitKey(ticket.port), count: 1, change: { machine.schedule($0, deadline: .max) })
  }
}
