import TarwinBlock
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinIPCKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSync

/// The production wake and event provider for `BlockKernelPorts` in the
/// native call kernel. Port completions wake `Port.wait` sleepers by the
/// same object-wait key as the IPC port context. Readiness wakes `Object.wait`
/// sleepers and publishes observer work exactly as the IPC port context does;
/// ring traffic goes to the port machine's event hook. The machine value is
/// the cheap per-thread call-machine value, while the object space is pinned
/// kernel storage shared with every other port user.
@safe
public struct BlockKernelPortCallMachine<Machine: PortCallMachine>: BlockKernelPortMachine {
  public var machine: Machine
  private let objects: UnsafePointer<KernelObjectSpace>
  private let cancellationRouter: UnsafePointer<BlockKernelCancellationRouter>?

  // Invariant: `objects` is the kernel's pinned object space and, when a
  // router is supplied, the router is pinned kernel storage; both outlive
  // every use of this value.
  public init(
    objects: UnsafePointer<KernelObjectSpace>, machine: consuming Machine,
    cancellationRouter: UnsafePointer<BlockKernelCancellationRouter>? = nil
  ) {
    unsafe self.objects = objects
    self.machine = machine
    unsafe self.cancellationRouter = cancellationRouter
  }

  public func blockPortCPU() -> Int { machine.cpuSlot }

  /// The production block ownership branch of a composed
  /// `PortCallMachine.cancelOperation` implementation. `.routed` means the
  /// exact report entered fixed device ingress; `.refused` means a live block
  /// route owns the source but rejected malformed or overflowing evidence.
  /// Both are terminal for the caller's branch: a consumed or failed block
  /// cancellation must never also reach another backend. `.unrouted` is the
  /// only answer for which the caller continues the kernel's ordinary
  /// cancellation delivery and asynchronous-call wake handling; it covers a
  /// machine composed without a cancellation router, a non-block completion
  /// kind and a source object with no block route. This helper deliberately
  /// does not perform that fallthrough itself: ordinary delivery is the
  /// outer machine's single ownership point.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func cancelBlockOperation(
    port: UInt64, source: UInt64, operation: PortOperation
  ) -> BlockKernelCancellationRouting {
    guard operation.kind == blockPortCompletionKind,
      let router = unsafe cancellationRouter
    else { return .unrouted }
    return unsafe router.pointee.routeOperation(port: port, source: source, operation: operation)
  }

  /// Runs beneath the port lock through `PortObject.withQueue`. The IPC
  /// machine contract already requires this hook only to queue or publish
  /// the event and never to reenter the port.
  public func blockPortEvent(_ header: UnsafePointer<ObjectHeader>, _ event: PortQueueEvent) {
    guard case .readiness = event else {
      machine.portEvent(event)
      return
    }
    _ = unsafe wakeObjectWaiters(
      objects.pointee.objectWaits, object: header,
      change: { machine.schedule($0, deadline: .max) })
    unsafe machine.signalsChanged(header)
  }

  /// Wake the FIFO `Port.wait` sleepers of this port. The wait key is the
  /// port KOID at offset zero, the same key `KernelPortNotifications` uses;
  /// the scheduler change runs beneath the wait-table bucket lock and the
  /// actual switch or donation remains the call machine's work.
  public func wakeBlockPort(_ port: UInt64, count: Int) {
    guard count > 0, count <= Int(UInt32.max) else { return }
    _ = unsafe objects.pointee.objectWaits.pointee.wake(
      WaitAddress(frame: port, offset: 0), count: UInt32(count),
      change: { machine.schedule($0, deadline: .max) })
  }
}
