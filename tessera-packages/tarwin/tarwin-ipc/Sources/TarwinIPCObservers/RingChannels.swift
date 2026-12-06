import TarwinIPC
import TarwinIPCChannels
import TarwinObject

/// Result of resolving one user handle to its managed channel pair. Lookup
/// implementations validate the handle, type and right before invoking the
/// body, then keep the pair/token pinned only for that nonescaping call.
public enum RingChannelLookupResult<Value> {
  case value(Value)
  case invalidHandle
  case wrongType
  case denied
  /// The object is a channel endpoint but composition has no live pair for
  /// it. Correct pair construction makes this an internal invariant failure.
  case unavailable
}

/// How a ring turn reaches the channel pair behind a submitted handle:
/// type, right and liveness are judged under the submitting process's
/// handle-table lock, and the body runs with the pair locked in kernel lock
/// order so validation and transfer are one atomic step. The same mutable
/// table threads through, so handles move without dropping the writer lock
/// between validation and transfer.
public protocol RingChannelLookup: ~Copyable {
  /// `right` is TarwinRights.write for a send and TarwinRights.read for a
  /// receive. The body receives the same mutable table so handles can move
  /// without dropping the table writer lock between validation and transfer.
  mutating func withChannel<Value>(
    process: UInt64, object: UInt64, right: UInt64, table: inout HandleTable,
    _ body: (inout ChannelPair, ChannelEnd, inout HandleTable) -> Value
  ) -> RingChannelLookupResult<Value>
}

/// Fault-recoverable access to the submitting process's memory. A writable
/// message pins both output regions before invoking the body, so channel
/// dequeue and handle installation cannot begin with only one half of the
/// user output valid. Implementations never retain the buffers after return.
public protocol RingSubmissionMemory: ~Copyable {
  mutating func withReadableBytes<Value>(
    address: UInt64, count: Int,
    _ body: (UnsafeRawBufferPointer) -> Value
  ) -> Value?

  mutating func withWritableMessage<Value>(
    bytesAddress: UInt64, byteCount: Int,
    handlesAddress: UInt64, handleCount: Int,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> Value
  ) -> Value?
}

/// Object-lifetime and signal side effects caused by a channel mutation.
/// Implementations enqueue or forward these effects; they must not re-enter
/// the pair or synchronously destroy objects while its lock is held.
public protocol RingChannelEvents: ~Copyable {
  mutating func invalidateHandle(_ name: UInt64)
  mutating func retireObject(_ header: UnsafePointer<ObjectHeader>)
  mutating func notifyChannel(_ header: UnsafePointer<ObjectHeader>)
}

/// Boundary for the request/reply half of channel operations. It is separate
/// so the FIFO write/read executor does not constrain the scheduler shape of
/// the Service.call implementation.
public protocol PortRingCallBackend: ~Copyable {
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome
}

enum RingChannelWriteStep {
  case status(ChannelStatus)
  case memoryFailed
  case malformed
}

private enum RingChannelReadStep {
  case status(ChannelStatus, ChannelSize)
  case memoryFailed
  case malformed
}

func ringChannelStatusError(_ status: ChannelStatus) -> UInt32 {
  switch status {
  case .ok: return 0
  case .shouldWait: return 24
  case .peerClosed: return 27
  case .outOfRange: return 6
  case .invalidHandle: return 2
  case .accessDenied: return 4
  case .handleLimit: return 33
  case .invalidArgument: return 1
  case .bufferTooSmall: return 7
  case .transferFailed: return 90
  }
}

func ringChannelCopyHandles<Memory: RingSubmissionMemory & ~Copyable>(
  memory: inout Memory, scratch: UnsafeMutableBufferPointer<UInt64>,
  address: UInt64, count: Int
) -> Bool {
  guard count != 0 else { return true }
  guard address & 7 == 0, let base = scratch.baseAddress else { return false }
  let byteCount = count &* MemoryLayout<UInt64>.stride
  let copied: Bool? = unsafe memory.withReadableBytes(address: address, count: byteCount) { source in
    guard source.count == byteCount else { return false }
    unsafe UnsafeMutableRawBufferPointer(start: base, count: byteCount).copyMemory(from: source)
    return true
  }
  return copied ?? false
}

/// Copy or capture one channel write after its handle names have been copied
/// into kernel-owned scratch. This helper is shared by ordinary writes and
/// asynchronous Channel.call requests so both paths have identical payload,
/// copy-on-write and handle-consumption behavior.
func ringChannelWriteWithHandles<
  Memory: RingSubmissionMemory & ~Copyable,
  Transfers: ChannelPageTransfers & ~Copyable,
  Events: RingChannelEvents & ~Copyable
>(
  pair: inout ChannelPair, end: ChannelEnd, message: ChannelMessageSubmission,
  table: inout HandleTable, memory: inout Memory, transfers: inout Transfers,
  events: inout Events, scratch: UnsafeMutableBufferPointer<UInt64>
) -> RingChannelWriteStep {
  let handleCount = Int(message.handleCount)
  guard unsafe ringChannelCopyHandles(
    memory: &memory, scratch: scratch, address: message.handlesAddress, count: handleCount)
  else {
    return handleCount != 0 && message.handlesAddress & 7 != 0 ? .malformed : .memoryFailed
  }
  let names = unsafe UnsafeBufferPointer(start: scratch.baseAddress, count: handleCount)
  let byteCount = Int(message.byteCount)
  if channelCopyOnWriteEligible(
    address: message.bytesAddress, byteCount: byteCount, pageSize: transfers.pageSize)
  {
    return unsafe .status(
      pair.sendCopyOnWrite(
        from: end, address: message.bytesAddress, byteCount: byteCount,
        names: names, transfers: &transfers, table: &table,
        invalidate: { events.invalidateHandle($0) },
        retire: { unsafe events.retireObject($0) },
        notify: { unsafe events.notifyChannel($0) }))
  }
  if byteCount == 0 {
    let empty = unsafe UnsafeRawBufferPointer(start: nil, count: 0)
    return unsafe .status(
      pair.send(
        from: end, empty, names: names, table: &table,
        invalidate: { events.invalidateHandle($0) },
        retire: { unsafe events.retireObject($0) },
        notify: { unsafe events.notifyChannel($0) }))
  }
  let result: ChannelStatus? = unsafe memory.withReadableBytes(
    address: message.bytesAddress, count: byteCount
  ) { bytes in
    unsafe pair.send(
      from: end, bytes, names: names, table: &table,
      invalidate: { events.invalidateHandle($0) },
      retire: { unsafe events.retireObject($0) },
      notify: { unsafe events.notifyChannel($0) })
  }
  guard let result else {
    // A payload-copy fault is still a failed Channel.write. Transferable
    // handles therefore leave the sender and are closed exactly as they are
    // for backpressure or peer death; an invalid or non-transferable list
    // is preflighted by moveForChannel and remains untouched.
    switch unsafe table.moveForChannel(
      names, invalidate: { events.invalidateHandle($0) },
      take: { (grant: consuming ObjectGrant) in unsafe grant.drop { unsafe events.retireObject($0) } })
    {
    case .allowed: return .memoryFailed
    case .accessDenied: return .status(.accessDenied)
    case .invalidHandle, .wrongType: return .status(.invalidHandle)
    }
  }
  return .status(result)
}

/// Concrete executor for the FIFO halves of namespace-zero channel ring
/// operations. Small writes copy directly from pinned user memory into the
/// channel queue (one copy); eligible large writes go through the memory
/// manager's copy-on-write token boundary. Reads dequeue directly into both
/// pinned user output regions and install moved handles under the same table
/// writer lock that authorized the operation.
@safe
public struct RingChannelExecutor<
  Lookup: RingChannelLookup & ~Copyable,
  Memory: RingSubmissionMemory & ~Copyable,
  Transfers: ChannelPageTransfers & ~Copyable,
  Events: RingChannelEvents & ~Copyable,
  Calls: PortRingCallBackend & ~Copyable
>: PortRingChannelBackend, ~Copyable {
  public var lookup: Lookup
  public var memory: Memory
  public var transfers: Transfers
  public var events: Events
  public var calls: Calls
  private let handleScratch: UnsafeMutableBufferPointer<UInt64>

  /// Scratch storage must hold the public maximum of 64 handles. The caller
  /// keeps it allocated for as long as the executor exists; channel mutations
  /// copy names into it before any handle is consumed.
  public init?(
    lookup: consuming Lookup, memory: consuming Memory,
    transfers: consuming Transfers, events: consuming Events,
    calls: consuming Calls,
    handleScratch: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard handleScratch.count >= 64, unsafe handleScratch.baseAddress != nil else { return nil }
    self.lookup = lookup
    self.memory = memory
    self.transfers = transfers
    self.events = events
    self.calls = calls
    unsafe self.handleScratch = unsafe handleScratch
  }

  private static func writeWithHandles(
    pair: inout ChannelPair, end: ChannelEnd, message: ChannelMessageSubmission,
    table: inout HandleTable, memory: inout Memory, transfers: inout Transfers,
    events: inout Events, scratch: UnsafeMutableBufferPointer<UInt64>
  ) -> RingChannelWriteStep {
    unsafe ringChannelWriteWithHandles(
      pair: &pair, end: end, message: message, table: &table,
      memory: &memory, transfers: &transfers, events: &events, scratch: scratch)
  }

  public mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    let looked = lookup.withChannel(
      process: process, object: object, right: TarwinRights.write, table: &table
    ) { pair, end, table in
      unsafe Self.writeWithHandles(
        pair: &pair, end: end, message: message, table: &table,
        memory: &memory, transfers: &transfers, events: &events, scratch: handleScratch)
    }
    switch looked {
    case .invalidHandle: return .finished(error: 2, result0: 0, result1: 0, aux: 0, detail: 0)
    case .wrongType: return .finished(error: 3, result0: 0, result1: 0, aux: 0, detail: 0)
    case .denied: return .finished(error: 4, result0: 0, result1: 0, aux: 0, detail: 0)
    case .unavailable: return .finished(error: 90, result0: 0, result1: 0, aux: 0, detail: 0)
    case .value(.malformed):
      return .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0)
    case .value(.memoryFailed):
      return .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0)
    case .value(.status(let status)):
      if status == .ok {
        return .success(result0: message.byteCount, result1: message.handleCount, aux: 0)
      }
      return .finished(
        error: ringChannelStatusError(status), result0: 0, result1: 0, aux: 0, detail: 0)
    }
  }

  public mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    // Read sizes are output capacities, not message sizes: the kernel can
    // never write more than one legal whole message, so wider capacities are
    // narrowed before pinning instead of making the pin or its refusal grow
    // with caller-controlled width. A write's fields are input dimensions and
    // remain malformed when they exceed the same message limits.
    let byteCount = Int(min(message.byteCount, 65_536))
    let handleCount = Int(min(message.handleCount, 64))
    if message.handleCount != 0 && message.handlesAddress & 7 != 0 {
      // The object still must be resolved first; defer this error until the
      // lookup has authorized the endpoint, preserving handle-error ordering.
    }
    let looked = lookup.withChannel(
      process: process, object: object, right: TarwinRights.read, table: &table
    ) { pair, end, table -> RingChannelReadStep in
      if handleCount != 0 && message.handlesAddress & 7 != 0 { return .malformed }
      let received: RingChannelReadStep? = unsafe memory.withWritableMessage(
        bytesAddress: message.bytesAddress, byteCount: byteCount,
        handlesAddress: message.handlesAddress, handleCount: handleCount
      ) { bytes, names in
        var size = ChannelSize()
        let status = unsafe pair.receive(
          at: end, into: bytes, names: names, table: &table, size: &size,
          transfers: &transfers,
          notify: { unsafe events.notifyChannel($0) })
        return RingChannelReadStep.status(status, size)
      }
      return received ?? .memoryFailed
    }
    switch looked {
    case .invalidHandle: return .finished(error: 2, result0: 0, result1: 0, aux: 0, detail: 0)
    case .wrongType: return .finished(error: 3, result0: 0, result1: 0, aux: 0, detail: 0)
    case .denied: return .finished(error: 4, result0: 0, result1: 0, aux: 0, detail: 0)
    case .unavailable: return .finished(error: 90, result0: 0, result1: 0, aux: 0, detail: 0)
    case .value(.malformed):
      return .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0)
    case .value(.memoryFailed):
      return .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0)
    case .value(.status(let status, let size)):
      if status == .ok {
        return .success(
          result0: UInt64(size.bytes), result1: UInt64(size.handles), aux: 0)
      }
      if case .bufferTooSmall(let requiredBytes, let requiredHandles) = status {
        return .finished(
          error: 7, result0: UInt64(requiredBytes), result1: UInt64(requiredHandles),
          aux: 0, detail: UInt64(requiredBytes))
      }
      return .finished(
        error: ringChannelStatusError(status), result0: 0, result1: 0, aux: 0, detail: 0)
    }
  }

  public mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    calls.callChannel(
      process: process, object: object, parameterBlock: parameterBlock,
      deadline: deadline, key: key, table: &table, at: now, port: port, queue: &queue)
  }
}
