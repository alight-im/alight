import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync
import TarwinSyscall

/// How an observer reaches the port it delivers to: by koid, under the
/// port's lock, with the port's own notifications, so a completion raises
/// `READABLE` and wakes `Port.wait` sleepers exactly as a post does.
@safe
public struct KernelObserverPorts<M: PortCallMachine>: SignalPorts {
  let objects: UnsafePointer<KernelObjectSpace>
  let ports: UnsafePointer<KernelPortSpace>
  let machine: M

  // Invariant: Both are the kernel's pinned spaces, alive while calls run.
  @_semantics("tarwin.context.any")
  init(objects: UnsafePointer<KernelObjectSpace>, ports: UnsafePointer<KernelPortSpace>, machine: M)
  {
    // Invariant: both are the kernel's pinned spaces, alive while calls
    // run; storing the pointers touches nothing.
    unsafe self.objects = objects
    // Invariant: as above.
    unsafe self.ports = ports
    self.machine = machine
  }

  // Invariant: The initializer's promise; the header is the live port whose
  // lock is held for the body.
  @_semantics("tarwin.context.any")
  public mutating func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    let objects = unsafe self.objects
    let machine = self.machine
    return unsafe ports.pointee.withPort(koid: id, cpu: machine.cpuSlot) { port, header in
      var work = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
      return port.withQueue(notify: { work.portEvent($0) }) { body(&$0) }
    }
  }

  // Invariant: The wait table is the object space's pinned storage.
  @_semantics("tarwin.context.any")
  public mutating func wake(port: UInt64, count: Int) {
    let machine = self.machine
    _ = unsafe objects.pointee.objectWaits.pointee.wake(
      waitKey(port), count: UInt32(clamping: count),
      change: { machine.schedule($0, deadline: .max) })
  }
}

/// The kernel's context for `Object.waitAsync` of one thread (Tarwin §9.6):
/// the native call context of its process, the kernel's observer space and
/// its port space. `WaitAsyncCalls` composes over it directly:
///
///     WaitAsyncCalls(context: observers)
///
/// The kernel's machine routes to the observer space what it is told:
/// `signalsChanged` to `KernelObserverSpace.signalsChanged(koid:)`, a port's
/// `rearm` event to `consumed`, `cancelOperation` to `cancelled` and
/// `disarmOperation` to `portClosed`. Those only record; `settle` delivers.
/// The context settles before its own call returns; a kernel also calls
/// `settle` on its way out of any other call and from its timer tick while
/// the space's `pendingCount` is nonzero.
@safe
public struct KernelObserverContext<M: PortCallMachine> {
  public var calls: KernelCallContext<M>
  public let observers: UnsafePointer<KernelObserverSpace>
  public let ports: UnsafePointer<KernelPortSpace>
  /// The most lists one call delivers to before it returns.
  public let settleLimit: Int

  /// `observers` and `ports` are pinned kernel storage that outlives the
  /// call, built over the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, observers: UnsafePointer<KernelObserverSpace>,
    ports: UnsafePointer<KernelPortSpace>, settleLimit: Int = 64
  ) {
    self.calls = calls
    unsafe self.observers = observers
    unsafe self.ports = ports
    self.settleLimit = settleLimit
  }

  /// Deliver what was reported to the observer space, at most `settleLimit`
  /// lists. The caller holds no handle-table, list or port lock.
  // Invariant: The spaces are the pinned storage the initializer was
  // promised.
  @discardableResult
  public func settle() -> Int {
    guard unsafe observers.pointee.pendingCount != 0 else { return 0 }
    let observers = unsafe self.observers
    let machine = calls.machine
    let limit = settleLimit
    var reach = unsafe KernelObserverPorts(objects: calls.space, ports: ports, machine: machine)
    var lookup = calls
    return lookup.withRead { _, lifecycle in
      unsafe observers.pointee.settle(
        limit: limit, now: machine.monotonic(), ports: &reach,
        retire: { unsafe lifecycle.retire($0) })
    }
  }
}

extension KernelObserverContext: SignalCaller {
  public typealias Ports = KernelObserverPorts<M>

  /// Object.waitAsync: resolve `source` in the caller's table and run `body`
  /// on the object's observer list, under the table lock and then the
  /// list's. `body` checks the Wait right and the destination port itself
  /// and delivers at once when the signals are already asserted. An object
  /// with no list is given one; an exhausted fixed pool is memory exhaustion.
  // Invariant: The header comes from a name the locked table holds, so it
  // stays referenced for the whole use.
  public mutating func withObservers(
    source: UInt64,
    _ body: (UInt64, borrowing HandleTable, inout SignalObservers, inout Ports, UInt64) ->
      SignalArmResult
  ) -> SignalArmResult {
    let observers = unsafe self.observers
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    var reach = unsafe KernelObserverPorts(objects: calls.space, ports: ports, machine: machine)
    let result = calls.withWriter { table, lifecycle -> SignalArmResult in
      let header: UnsafePointer<ObjectHeader>
      switch table.reader.pinWithinEpoch(source, kind: 0, need: 0) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .denied
      case .found(let grant):
        unsafe header = grant.header
        // The table's own reference stays under its lock.
        unsafe grant.drop { unsafe lifecycle.retire($0) }
      }
      return unsafe observers.pointee.withList(
        for: header, retire: { unsafe lifecycle.retire($0) }
      ) { list in
        body(process, table, &list, &reach, machine.monotonic())
      } ?? .limit
    }
    settle()
    return result
  }
}
