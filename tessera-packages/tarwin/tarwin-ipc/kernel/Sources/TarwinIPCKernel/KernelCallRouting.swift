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

/// The completion kind of an asynchronous `Channel.call` (Service), shared
/// with client validation through the user-wire module.
let callCompletionKind = channelCallCompletionKind

/// What the fourth operand of a call's parked work says the work is. The
/// low 32 bits are the response byte capacity and bits 32 to 39 the response
/// handle capacity of a reply to collect.
let callWorkSubmit: UInt64 = 1 << 63
let callWorkClosed: UInt64 = 1 << 62
let callWorkReply: UInt64 = 1 << 61
let callWorkExpired: UInt64 = 1 << 60

/// How the asynchronous `Channel.call` transactions of the native kernel
/// (`KernelCallSpace`) are joined to its channels and ports (Tarwin §16.4
/// rule 2, §16.5). A channel context that is given one (`routing`) runs
/// `route` on every pair it has changed, before it lets go of the pair's
/// lock.
///
/// A reply is recognised when it stands at the head of the caller's end,
/// which is where a caller's thread takes it from: the kernel never writes
/// one process's reply into another's memory from the replier's thread. The
/// call then leaves the call space and is parked as work on its completion
/// port (`CompletionPort.deferWork`), and one of the port's sleepers is
/// woken; a thread of the calling process that enters the port carries the
/// work out (`KernelRingPortContext`), copying the reply into the buffers
/// the call named. A call whose end, or whose peer, has closed and has
/// nothing left to read is parked the same way and completes `PeerClosed`.
///
/// The cost for a pair with no call outstanding is one load when no call is
/// outstanding anywhere and two when some are; for an end with calls it is
/// one 24-byte look at the head and one transaction lookup. Nothing looks
/// at another end.
@safe
public struct KernelCallRouting {
  public let calls: UnsafePointer<KernelCallSpace>
  public let ports: UnsafePointer<KernelPortSpace>
  /// Fixed completion-lending storage shared by the port and service
  /// compositions, or nil where the kernel has no scheduler propagation
  /// boundary for port completions (Tarwin §12.2 rule 3, IP-051).
  public let completionWaits: UnsafeMutablePointer<PortCompletionWaits>?

  /// All three are pinned kernel storage that outlive every context holding
  /// the routing; `calls` is built over the channel space of those contexts
  /// and `ports` over the same object space. `completionWaits` is already
  /// initialized and is touched only under the scheduler propagation lock.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: UnsafePointer<KernelCallSpace>, ports: UnsafePointer<KernelPortSpace>,
    completionWaits: UnsafeMutablePointer<PortCompletionWaits>? = nil
  ) {
    unsafe self.calls = calls
    unsafe self.ports = ports
    unsafe self.completionWaits = completionWaits
  }

  /// Record `owner` as the producer of the completion identified by
  /// `(source, operation)` on `port` (IP-051). A nil result means lending is
  /// not composed; the table result itself is returned unchanged otherwise.
  // Invariant: `completionWaits` is the pinned initialized table the
  // initializer was promised. The machine's boundary takes only scheduler
  // propagation locks.
  @_semantics("tarwin.context.any")
  @discardableResult
  func beginCompletionWork<M: CallMachine>(
    port: UInt64, source: UInt64, operation: UInt64, owner: UInt64, machine: M
  ) -> PortCompletionWaitResult? {
    guard let waits = unsafe completionWaits,
      let boundary = machine as? any PortCompletionLendingMachine
    else { return nil }
    return boundary.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.beginWork(
        port: port, source: source, operation: operation, owner: owner,
        graph: &graph, baseClass: baseClass, apply: apply)
    }
  }

  /// End the completion work identified by `(port, source, operation)`.
  /// Ending work nobody recorded is the table's `.absent` no-op, which lets
  /// every terminal completion path use one unconditional call.
  // Invariant: As for `beginCompletionWork`.
  @_semantics("tarwin.context.any")
  @discardableResult
  func endCompletionWork<M: CallMachine>(
    port: UInt64, source: UInt64, operation: UInt64, machine: M
  ) -> PortCompletionWaitResult? {
    guard let waits = unsafe completionWaits,
      let boundary = machine as? any PortCompletionLendingMachine
    else { return nil }
    return boundary.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.endWork(
        port: port, source: source, operation: operation, graph: &graph,
        baseClass: baseClass, apply: apply)
    }
  }

  /// Release every completion operation `thread` still owns because the
  /// thread is exiting. The count is the operations removed; nil means this
  /// routing is not composed for lending, the machine exposes no propagation
  /// boundary, or the scheduler refused part of the release. The kernel's
  /// thread-exit path calls this after the service-space exit cleanup.
  // Invariant: As for `beginCompletionWork`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func releaseCompletionOwner<M: CallMachine>(_ thread: UInt64, machine: M) -> Int? {
    guard let waits = unsafe completionWaits,
      let boundary = machine as? any PortCompletionLendingMachine
    else { return nil }
    return boundary.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.releaseOwner(
        thread, graph: &graph, baseClass: baseClass, apply: apply)
    }
  }

  /// Park work for `operation` on the port `koid` and wake one of the
  /// port's sleepers. False when the port is gone or the operation is not
  /// pending any more (it was cancelled, which parked it already).
  // Invariant: `ports` and `objects` are pinned storage; the header handed
  // on is the live port's, under its lock.
  @_semantics("tarwin.context.any")
  func park<M: CallMachine>(
    _ operation: PortOperation, port koid: UInt64, operands: (UInt64, UInt64, UInt64),
    extra: UInt64, objects: UnsafePointer<KernelObjectSpace>, machine: M
  ) -> Bool {
    let parked = unsafe ports.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, header in
      port.deferWork(operation, operands: operands, extra: extra) { _ in
        _ = unsafe wakeObjectWaiters(
          objects.pointee.objectWaits, object: header,
          change: { machine.schedule($0, deadline: .max) })
        unsafe machine.signalsChanged(header)
      }
    }
    guard parked == true else { return false }
    _ = unsafe objects.pointee.objectWaits.pointee.wake(
      waitKey(koid), count: 1, change: { machine.schedule($0, deadline: .max) })
    return true
  }

  /// The caller holds `pair`'s lock (and at most its own handle table's)
  /// and has just changed the pair, or closed one of its ends.
  // Invariant: `calls`, its channel space, `ports` and `objects` are pinned
  // storage; the headers are the locked pair's own.
  @_semantics("tarwin.context.any")
  public func route<M: CallMachine, Transfers: ChannelPageTransfers & ~Copyable>(
    _ pair: inout ChannelPair, objects: UnsafePointer<KernelObjectSpace>, machine: M,
    transfers: inout Transfers, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    guard unsafe calls.pointee.boundCount != 0 else { return }
    unsafe route(
      &pair, .a, objects: objects, machine: machine, transfers: &transfers, retire: retire,
      notify: notify)
    unsafe route(
      &pair, .b, objects: objects, machine: machine, transfers: &transfers, retire: retire,
      notify: notify)
  }

  // Invariant: As for `route` above.
  @_semantics("tarwin.context.any")
  private func route<M: CallMachine, Transfers: ChannelPageTransfers & ~Copyable>(
    _ pair: inout ChannelPair, _ end: ChannelEnd, objects: UnsafePointer<KernelObjectSpace>,
    machine: M, transfers: inout Transfers, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    let calls = unsafe self.calls
    guard let index = unsafe calls.pointee.channels.pointee.end(of: pair.header(of: end)),
      unsafe calls.pointee.count(end: index) != 0
    else { return }
    while true {
      var words: (UInt64, UInt64, UInt64) = (0, 0, 0)
      var readable = false
      let transaction = withUnsafeMutableBytes(of: &words) { scratch -> UInt64? in
        guard let length = unsafe pair.peekPrefix(at: end, into: scratch, transfers: &transfers)
        else { return nil }
        readable = true
        return unsafe serviceResponseTransaction(
          UnsafeRawBufferPointer(start: scratch.baseAddress, count: length))
      }
      guard let transaction, unsafe calls.pointee.wouldMatch(end: index, transaction: transaction)
      else {
        // Nothing to read and nothing more to come: the calls still
        // outstanding will never be answered.
        if !readable, pair.isShut(at: end) {
          while let pending = unsafe calls.pointee.takeClosed(end: index) {
            endCompletionWork(
              port: pending.port, source: pending.operation.source,
              operation: pending.transaction, machine: machine)
            _ = unsafe park(
              pending.operation, port: pending.port, operands: (0, 0, 0), extra: callWorkClosed,
              objects: objects, machine: machine)
          }
        }
        return
      }
      let parked: Bool
      switch unsafe calls.pointee.match(
        end: index, transaction: transaction, now: machine.monotonic())
      {
      case .none: return
      case .expired(let pending):
        // The deadline passed before the reply came: the call ends as
        // Timeout and the reply to it is discarded (Tarwin §16.5).
        endCompletionWork(
          port: pending.port, source: pending.operation.source,
          operation: pending.transaction, machine: machine)
        _ = unsafe park(
          pending.operation, port: pending.port, operands: (0, 0, 0), extra: callWorkExpired,
          objects: objects, machine: machine)
        parked = false
      case .matched(let pending):
        // The serving thread has produced the reply; its completion is now
        // only kernel transport state, so the donation edge ends before the
        // completion is parked on the port.
        endCompletionWork(
          port: pending.port, source: pending.operation.source,
          operation: pending.transaction, machine: machine)
        let response = pending.response
        parked = unsafe park(
          pending.operation, port: pending.port,
          operands: (response.bytesAddress, response.handlesAddress, transaction),
          extra: callWorkReply | min(response.byteCapacity, 65536)
            | min(response.handleCapacity, 64) << 32,
          objects: objects, machine: machine)
      }
      // It stays at the head until a thread of the caller collects it.
      if parked { return }
      // The call was cancelled or its port is gone: the reply to it is
      // discarded (Tarwin §16.5), and the next message is looked at.
      guard unsafe pair.discardNext(at: end, transfers: &transfers, retire: retire, notify: notify)
      else { return }
    }
  }
}
