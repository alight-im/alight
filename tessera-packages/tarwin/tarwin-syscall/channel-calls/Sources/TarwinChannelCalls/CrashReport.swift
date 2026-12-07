import TarwinCallKernel
import TarwinIPCChannels
import TarwinObject

/// Encode and enqueue the crash report of an unhandled exception through an
/// already locked channel pair. `reporter` must be one of the pair's two end
/// objects. The bytes are written from the opposite end so the process that
/// registered the reporter reads them on the exact endpoint its handle names.
/// False is malformed crash evidence, insufficient scratch, definite queue
/// backpressure or a closed peer. Backpressure consumes nothing and is not
/// retried: LibTessera §20.2 does not let a full diagnostic channel hold the
/// faulted process alive.
///
/// The write is kernel authority but has an empty handle list. It performs
/// the one payload copy into the channel's bounded circular buffer, charges
/// no process buffer account (`writer` zero) and moves no capability.
/// `notify` is the same object-signal publication used by user writes.
// Invariant: `scratch` and the pair/queue storage are pinned and valid for
// the call, as their owners' contracts require. Every payload byte copied
// into the queue is inside the exact encoded prefix `count` proved by
// `encodeCrashReport`.
@_semantics("tarwin.context.any")
public func writeCrashReport(
  _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>,
  pair: inout ChannelPair, table: inout HandleTable,
  scratch: UnsafeMutableRawBufferPointer,
  notify: (UnsafePointer<ObjectHeader>) -> Void
) -> Bool {
  guard let count = unsafe encodeCrashReport(message, into: scratch),
    let base = unsafe scratch.baseAddress
  else { return false }
  let bytes = unsafe UnsafeRawBufferPointer(start: base, count: count)
  return unsafe writeKernelChannelEvent(
    bytes, to: reporter, pair: &pair, table: &table, notify: notify)
}

extension ExceptionMachine where Self: ExceptionChannelMachine {
  /// Production default implementation of `ExceptionMachine.sendCrashReport`.
  /// It resolves the reporter object through the machine's channel owner and
  /// writes the canonical `TarwinCrash/report` wire event. A lookup failure,
  /// encoding failure or transport refusal is exactly the protocol's false
  /// answer; crash recording and process termination continue either way.
  // Invariant: `exceptionScratch` is exclusive to this faulting thread for
  // the call as the protocol requires, and the channel owner holds its pair
  // lock for the whole `writeCrashReport` call.
  @_semantics("tarwin.context.any")
  public func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    guard let count = unsafe encodeCrashReport(message, into: exceptionScratch),
      let base = unsafe exceptionScratch.baseAddress
    else { return false }
    let bytes = unsafe UnsafeRawBufferPointer(start: base, count: count)
    return unsafe withExceptionChannel(reporter) { pair, table, notify in
      unsafe writeKernelChannelEvent(bytes, to: reporter, pair: &pair, table: &table, notify: notify)
    } ?? false
  }
}

extension MemoryErrorMachine where Self: ExceptionChannelMachine {
  /// Production default implementation of
  /// `MemoryErrorMachine.sendMemoryErrorReport`. It resolves the reporter
  /// object through the same channel owner as an exception-caused report and
  /// writes the canonical `TarwinCrash/report` event with cause MemoryError.
  /// A lookup failure, encoding failure or transport refusal is exactly the
  /// protocol's false answer; system crash recording and process termination
  /// continue either way. The write is bounded and uses only the channel
  /// owner's inner locks and kernel-private table, so it is valid while the
  /// victim's process lock is held to exclude settlement.
  // Invariant: `exceptionScratch` is exclusive to this reporting thread for
  // the call as the protocol requires, and the channel owner holds its pair
  // lock for the whole `writeKernelChannelEvent` call.
  @_semantics("tarwin.context.any")
  public func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    guard let count = unsafe encodeMemoryErrorCrashReport(evidence, into: exceptionScratch),
      let base = unsafe exceptionScratch.baseAddress
    else { return false }
    let bytes = unsafe UnsafeRawBufferPointer(start: base, count: count)
    return unsafe withExceptionChannel(reporter) { pair, table, notify in
      unsafe writeKernelChannelEvent(bytes, to: reporter, pair: &pair, table: &table, notify: notify)
    } ?? false
  }
}
