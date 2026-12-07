import TarwinCallKernel
import TarwinIPCChannels
import TarwinObject

/// Channel-pair access needed by the production kernel exception-event
/// transports: the exception-offer encoder and the crash-report encoder.
///
/// The implementation is the kernel composition's channel owner. For one
/// offer it resolves the exact handler object to the pair that object is an
/// end of, invokes `body` exactly once with that pair's lock held across
/// it, and supplies a kernel-private handle table only because
/// `ChannelPair.send` shares its entry point with handle-carrying writes.
/// Exception offers carry no handles, so that table is never inspected or
/// mutated; making it private per wait slot keeps the transport independent
/// of every process table lock. `body` also receives
/// the composition's signal-publication closure. Nil means the live object
/// is not in the composition's channel space.
///
/// `exceptionScratch` is pinned kernel storage exclusive to the faulting
/// thread for the duration of one offer or report, normally indexed by the
/// thread's wait-slot number. It is needed only until the bytes are copied into the
/// bounded channel queue: delivery may sleep afterwards without retaining
/// the scratch. Its size bounds the register and backtrace vectors the
/// composition can transport; a message that does not fit is not offered and
/// exception routing continues at the next lane.
///
/// Lock ordering is part of the channel owner's contract. Memory-error
/// termination invokes the report transport while holding the victim's
/// process lock so concurrent thread settlement cannot publish termination
/// first. The lookup lock and pair lock used by `withExceptionChannel` must
/// therefore be ordered inside every process lock and must never be held
/// while taking one. This matches the user-call channel path, which resolves
/// process handles before entering channel serialization; the kernel-event
/// path additionally uses the private handle table above precisely so it
/// never needs a process handle-table lock.
public protocol ExceptionChannelMachine: ExceptionMachine {
  var exceptionScratch: UnsafeMutableRawBufferPointer { get }
  func withExceptionChannel<R>(
    _ handler: UnsafePointer<ObjectHeader>,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) -> R
  ) -> R?
}

/// Encode and enqueue one kernel exception offer through an already locked
/// channel pair. `handler` must be one of `pair`'s two end objects. The bytes
/// are written from the opposite end so the debugger reads them on the exact
/// endpoint its handle names. False is also the answer for a malformed
/// exception, insufficient scratch, definite queue backpressure or a closed
/// peer. Backpressure consumes nothing and is deliberately not retried here:
/// `ExceptionMachine.offerException` defines that outcome as a lane that cannot take the message, so the router moves
/// on rather than letting a full debugger channel wedge the faulting thread.
///
/// The write is kernel authority but has an empty handle list. It therefore
/// performs the one payload copy into the channel's bounded circular buffer,
/// charges no process buffer account (`writer` zero) and moves no capability.
/// `notify` is the same object-signal publication used by user writes.
// Invariant: `scratch` and the pair/queue storage are pinned and valid for
// the call, as their owners' contracts require. `pair.end(of:)` only
// compares the handler address; every payload byte copied into the queue is
// inside the exact encoded prefix `count` proved by `encodeExceptionMessage`.
@_semantics("tarwin.context.any")
public func writeExceptionOffer(
  _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
  to handler: UnsafePointer<ObjectHeader>, pair: inout ChannelPair,
  table: inout HandleTable, scratch: UnsafeMutableRawBufferPointer,
  notify: (UnsafePointer<ObjectHeader>) -> Void
) -> Bool {
  guard let count = unsafe encodeExceptionMessage(message, exchange: exchange, lane: lane, into: scratch),
    let base = unsafe scratch.baseAddress
  else { return false }
  let bytes = unsafe UnsafeRawBufferPointer(start: base, count: count)
  return unsafe writeKernelChannelEvent(
    bytes, to: handler, pair: &pair, table: &table, notify: notify)
}

/// Write one already encoded kernel event message into the endpoint opposite
/// `handler`, so the owner of `handler` reads it on the exact endpoint its
/// handle names. Kernel event messages carry no handles. False is endpoint
/// mismatch, definite queue backpressure or peer close; in every false case
/// the bounded queue is unchanged.
// Invariant: the pair/queue storage is pinned as `ChannelPair` requires, the
// pair lock is held by the caller and every byte is inside `bytes`.
@_semantics("tarwin.context.any")
func writeKernelChannelEvent(
  _ bytes: UnsafeRawBufferPointer, to handler: UnsafePointer<ObjectHeader>,
  pair: inout ChannelPair, table: inout HandleTable,
  notify: (UnsafePointer<ObjectHeader>) -> Void
) -> Bool {
  guard let end = unsafe pair.end(of: handler) else { return false }
  let names = unsafe UnsafeBufferPointer<UInt64>(start: nil, count: 0)
  pair.setWriter(0)
  let source: ChannelEnd
  switch end {
  case .a: source = .b
  case .b: source = .a
  }
  let status = unsafe pair.send(
    from: source, bytes, names: names, table: &table,
    invalidate: { _ in preconditionFailure("kernel event carried a handle name") },
    retire: { _ in preconditionFailure("kernel event moved a handle") },
    notify: notify)
  return status == .ok
}

extension ExceptionMachine where Self: ExceptionChannelMachine {
  /// Production default implementation of `ExceptionMachine.offerException`.
  /// It resolves the handler object through the machine's channel owner and
  /// writes the canonical `TarwinException/offer` wire event of EX-224. A
  /// lookup failure, encoding failure or transport refusal is exactly the
  /// protocol's false answer; no exception state is changed here.
  // Invariant: `exceptionScratch` is exclusive to this faulting thread for
  // the call as the protocol requires, and the channel owner holds its pair
  // lock for the whole `writeExceptionOffer` call.
  @_semantics("tarwin.context.any")
  public func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    guard let count = unsafe encodeExceptionMessage(
      message, exchange: exchange, lane: lane, into: exceptionScratch),
      let base = unsafe exceptionScratch.baseAddress
    else { return false }
    let bytes = unsafe UnsafeRawBufferPointer(start: base, count: count)
    return unsafe withExceptionChannel(handler) { pair, table, notify in
      unsafe writeKernelChannelEvent(bytes, to: handler, pair: &pair, table: &table, notify: notify)
    } ?? false
  }
}
