import TarwinIPC
import TarwinIPCChannels
import TarwinObject

/// Lookup used by the response-matching half of channel writes. The call
/// table exposed to the body belongs to the destination endpoint (the end
/// that would receive this write), not necessarily to the handle named by
/// the writer. The body remains under the channel and writer-table locks.
public protocol RingChannelResponseLookup: ~Copyable {
  mutating func withChannelResponse<Value>(
    process: UInt64, object: UInt64, right: UInt64, table: inout HandleTable,
    _ body: (inout ChannelPair, ChannelEnd, inout ChannelCallTable, inout HandleTable) -> Value
  ) -> RingChannelLookupResult<Value>
}

/// Cross-process response output boundary. Implementations pin the exact
/// byte and handle output prefixes needed by one matched reply and hold the
/// destination process's handle table while invoking the body. When the
/// destination is also the sender they must pass the already-held table
/// rather than locking it again. Buffers never escape the body.
public protocol RingChannelResponseTarget: ~Copyable {
  mutating func withResponseTarget<Value>(
    process: UInt64,
    bytesAddress: UInt64, byteCount: Int,
    handlesAddress: UInt64, handleCount: Int,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>, inout HandleTable) -> Value
  ) -> Value?
}

/// Port ownership boundary for finishing a matched asynchronous call. The
/// implementation resolves the kernel port koid, finishes exactly this token
/// under that port's lock, publishes any queued ring packets and returns the
/// number of newly deliverable ordered packets (CompletionPort.finish's wake
/// accounting). A closed port or a token already won by cancellation returns
/// zero; ownership remains exactly-once in CompletionPort.
public protocol RingChannelResponsePorts: ~Copyable {
  mutating func finishCall(
    port: UInt64, operation: PortOperation, at now: UInt64, packet: PortPacket
  ) -> Int
}

private enum RingChannelResponseWriteStep {
  case ordinary
  case consumed(writeError: UInt32, wakePort: UInt64, wake: Int)
}

private struct RingChannelResponseDelivery {
  var move: ChannelResponseHandleMove
  var wireError: ServiceWireError?
  var receiverHadSpace: Bool
}

private enum RingChannelResponseTargetOpen {
  case failed
  case delivery(RingChannelResponseDelivery)
}

private func ringChannelResponseTerminal(_ error: ChannelCallTerminalError) -> PortPacket {
  channelCallTerminalPacket(error)
}

private func ringChannelResponseMoveError(_ move: ChannelResponseHandleMove) -> ChannelCallTerminalError? {
  switch move {
  case .installed, .discarded: return nil
  case .invalidHandle: return .invalidHandle
  case .accessDenied: return .accessDenied
  }
}

/// Response-aware channel write executor. Unmatched writes delegate to the
/// ordinary FIFO implementation unchanged. A valid response whose nonzero
/// transaction names an outstanding call on the destination endpoint is
/// consumed before it can enter that FIFO: bytes are copied to the original
/// caller's pinned response buffer, handles move directly from the replying
/// process to that caller (or are dropped when the completion cannot carry
/// them), and the reserved Service completion finishes exactly once.
///
/// Transport validation is ordered deliberately. The endpoint and write
/// right are resolved first, the candidate transaction is only probed, the
/// kernel-copied handle list is validated, and only then is the transaction
/// consumed. Thus a write invalid as a channel message cannot destroy an
/// unrelated live call, while every accepted response has exactly one winner
/// among reply, deadline, user cancellation and peer close.
@safe
public struct RingChannelResponseExecutor<
  Lookup: RingChannelResponseLookup & ~Copyable,
  Memory: RingSubmissionMemory & ~Copyable,
  Target: RingChannelResponseTarget & ~Copyable,
  Ports: RingChannelResponsePorts & ~Copyable,
  Events: RingChannelEvents & ~Copyable,
  Wake: RingChannelCallWake & ~Copyable,
  Backend: PortRingChannelBackend & ~Copyable
>: PortRingChannelBackend, ~Copyable {
  public var lookup: Lookup
  public var memory: Memory
  public var target: Target
  public var ports: Ports
  public var events: Events
  public var wake: Wake
  public var backend: Backend
  private let handleScratch: UnsafeMutableBufferPointer<UInt64>

  public init?(
    lookup: consuming Lookup, memory: consuming Memory, target: consuming Target,
    ports: consuming Ports, events: consuming Events, wake: consuming Wake,
    backend: consuming Backend, handleScratch: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard handleScratch.count >= 64, unsafe handleScratch.baseAddress != nil else { return nil }
    self.lookup = lookup
    self.memory = memory
    self.target = target
    self.ports = ports
    self.events = events
    self.wake = wake
    self.backend = backend
    unsafe self.handleScratch = unsafe handleScratch
  }

  private static func discardHandles(
    names: UnsafeBufferPointer<UInt64>, table: inout HandleTable, events: inout Events
  ) -> ChannelResponseHandleMove {
    unsafe dropChannelResponseHandles(
      names: names, sender: &table,
      invalidate: { events.invalidateHandle($0) },
      retire: { unsafe events.retireObject($0) })
  }

  private static func finish(
    _ pending: PendingChannelCall, packet: PortPacket, at now: UInt64,
    ports: inout Ports
  ) -> (port: UInt64, count: Int) {
    (pending.port, ports.finishCall(
      port: pending.port, operation: pending.operation, at: now, packet: packet))
  }

  private static func finishExpired(
    _ pending: PendingChannelCall, names: UnsafeBufferPointer<UInt64>,
    table: inout HandleTable, events: inout Events, ports: inout Ports, at now: UInt64
  ) -> RingChannelResponseWriteStep {
    let move = unsafe discardHandles(names: names, table: &table, events: &events)
    let error = ringChannelResponseMoveError(move) ?? .timeout
    let done = finish(
      pending, packet: ringChannelResponseTerminal(error), at: now, ports: &ports)
    let writeError = ringChannelResponseMoveError(move)?.code ?? 0
    return .consumed(writeError: writeError, wakePort: done.port, wake: done.count)
  }

  private static func finishMatched(
    _ pending: PendingChannelCall, message: ChannelMessageSubmission,
    names: UnsafeBufferPointer<UInt64>, process: UInt64,
    table: inout HandleTable, memory: inout Memory, target: inout Target,
    events: inout Events, ports: inout Ports, at now: UInt64
  ) -> RingChannelResponseWriteStep {
    let byteCount = Int(message.byteCount)
    let handleCount = Int(message.handleCount)
    let response = pending.response
    // A strict service error is copied in the completion itself and has no
    // result objects. Decode it before any destination-output validation:
    // neither response capacity participates, and transport handles attached
    // by a malformed service are dropped rather than installed. An inexact
    // error-shaped message remains ordinary payload below.
    let serviceError: ServiceWireError? = unsafe byteCount == 40
      ? memory.withReadableBytes(
        address: message.bytesAddress, count: byteCount
      ) { unsafe serviceResponseError($0) } ?? nil
      : nil
    if let serviceError {
      let move = unsafe discardHandles(names: names, table: &table, events: &events)
      let moveError = ringChannelResponseMoveError(move)
      let packet: PortPacket
      if let moveError {
        packet = ringChannelResponseTerminal(moveError)
      } else {
        var errorPacket = PortPacket()
        errorPacket.error = serviceError.code
        errorPacket.subsystem = serviceError.subsystem
        errorPacket.errorFlags = serviceError.flags
        errorPacket.detail = serviceError.detail
        packet = errorPacket
      }
      let done = finish(pending, packet: packet, at: now, ports: &ports)
      return .consumed(
        writeError: moveError?.code ?? 0, wakePort: done.port, wake: done.count)
    }

    let byteCapacityFits = UInt64(byteCount) <= response.byteCapacity
    let handleCapacityFits = UInt64(handleCount) <= response.handleCapacity
    guard byteCapacityFits && handleCapacityFits,
      response.byteCapacity <= UInt64(Int.max), response.handleCapacity <= UInt64(Int.max)
    else {
      let move = unsafe discardHandles(names: names, table: &table, events: &events)
      let moveError = ringChannelResponseMoveError(move)
      let packet = ringChannelResponseTerminal(
        moveError ?? .bufferTooSmall(
          requiredBytes: UInt64(byteCount), requiredHandles: UInt64(handleCount)))
      let done = finish(pending, packet: packet, at: now, ports: &ports)
      return .consumed(
        writeError: moveError?.code ?? 0, wakePort: done.port, wake: done.count)
    }

    let delivery: RingChannelResponseTargetOpen? = unsafe memory.withReadableBytes(
      address: message.bytesAddress, count: byteCount
    ) { source in
      let opened: RingChannelResponseTargetOpen? = unsafe target.withResponseTarget(
        process: response.process,
        bytesAddress: response.bytesAddress, byteCount: byteCount,
        handlesAddress: response.handlesAddress, handleCount: handleCount
      ) { outputBytes, outputHandles, receiverTable -> RingChannelResponseTargetOpen in
        guard outputBytes.count >= byteCount, outputHandles.count >= handleCount else { return .failed }
        if byteCount != 0 {
          unsafe outputBytes.baseAddress!.copyMemory(from: source.baseAddress!, byteCount: byteCount)
        }
        let wireError = unsafe serviceResponseError(source)
        let hadSpace = response.process == process || receiverTable.freeCount >= handleCount
        let move: ChannelResponseHandleMove
        if response.process == process && wireError == nil {
          // A loopback reply never leaves its process table. Keeping the same
          // names is the net effect of removing and reinstalling them in one
          // serialized table critical section, without aliasing that table as
          // two independent writer objects.
          for index in 0..<handleCount { unsafe outputHandles[index] = unsafe names[index] }
          move = .installed(handleCount)
        } else if response.process == process {
          move = unsafe dropChannelResponseHandles(
            names: names, sender: &table,
            invalidate: { events.invalidateHandle($0) },
            retire: { unsafe events.retireObject($0) })
        } else {
          move = unsafe moveChannelResponseHandles(
            names: names, install: true, sender: &table, receiver: &receiverTable,
            output: outputHandles,
            invalidate: { events.invalidateHandle($0) },
            retire: { unsafe events.retireObject($0) })
        }
        return .delivery(
          RingChannelResponseDelivery(
            move: move, wireError: wireError, receiverHadSpace: hadSpace))
      }
      return opened ?? .failed
    }

    guard let openedDelivery = delivery else {
      // The response bytes themselves faulted. That is a failed write by the
      // replying process as well as the call's terminal InvalidArgument.
      let move = unsafe discardHandles(names: names, table: &table, events: &events)
      let moveError = ringChannelResponseMoveError(move)
      let done = finish(
        pending,
        packet: ringChannelResponseTerminal(moveError ?? .invalidArgument),
        at: now, ports: &ports)
      return .consumed(writeError: moveError?.code ?? 1, wakePort: done.port, wake: done.count)
    }
    guard case .delivery(let delivered) = openedDelivery else {
      // Destination output could not be pinned. The server's write itself was
      // valid and is consumed; the caller receives the copy fault as its
      // terminal completion.
      let move = unsafe discardHandles(names: names, table: &table, events: &events)
      let moveError = ringChannelResponseMoveError(move)
      let done = finish(
        pending,
        packet: ringChannelResponseTerminal(moveError ?? .invalidArgument),
        at: now, ports: &ports)
      return .consumed(writeError: moveError?.code ?? 0, wakePort: done.port, wake: done.count)
    }

    let packet: PortPacket
    if let moveError = ringChannelResponseMoveError(delivered.move) {
      packet = ringChannelResponseTerminal(moveError)
    } else if let wireError = delivered.wireError {
      var errorPacket = PortPacket()
      errorPacket.error = wireError.code
      errorPacket.subsystem = wireError.subsystem
      errorPacket.errorFlags = wireError.flags
      errorPacket.detail = wireError.detail
      packet = errorPacket
    } else if !delivered.receiverHadSpace {
      packet = ringChannelResponseTerminal(.handleLimit)
    } else {
      // Strict service errors were decoded before handle movement and took
      // the branch above; ordinary successful replies carry copied sizes.
      var success = PortPacket()
      success.result0 = UInt64(byteCount)
      success.result1 = UInt64(handleCount)
      packet = success
    }
    let done = finish(pending, packet: packet, at: now, ports: &ports)
    let writeError = ringChannelResponseMoveError(delivered.move)?.code ?? 0
    return .consumed(writeError: writeError, wakePort: done.port, wake: done.count)
  }

  public mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    guard message.byteCount <= UInt64(Int.max), message.byteCount <= 65_536,
      message.handleCount <= 64
    else { return .failure(6) }
    let byteCount = Int(message.byteCount)
    let handleCount = Int(message.handleCount)
    let step = lookup.withChannelResponse(
      process: process, object: object, right: TarwinRights.write, table: &table
    ) { pair, end, destinationCalls, table -> RingChannelResponseWriteStep in
      _ = end
      var transaction: UInt64? = nil
      var headerFault = false
      if byteCount >= 24 {
        let header: UInt64?? = unsafe memory.withReadableBytes(
          address: message.bytesAddress, count: 24
        ) { unsafe serviceResponseTransaction($0) }
        if let header {
          transaction = header
        } else {
          headerFault = true
        }
      }
      guard !headerFault, let candidate = transaction,
        destinationCalls.wouldMatchResponse(transaction: candidate)
      else { return .ordinary }

      guard unsafe ringChannelCopyHandles(
        memory: &memory, scratch: handleScratch,
        address: message.handlesAddress, count: handleCount)
      else { return .consumed(writeError: 1, wakePort: 0, wake: 0) }
      let names = unsafe UnsafeBufferPointer(start: handleScratch.baseAddress, count: handleCount)
      switch unsafe validateChannelHandleNames(names, table: table) {
      case .allowed: break
      case .invalidHandle, .wrongType:
        return .consumed(writeError: 2, wakePort: 0, wake: 0)
      case .accessDenied:
        return .consumed(writeError: 4, wakePort: 0, wake: 0)
      }

      switch destinationCalls.matchResponse(transaction: candidate, now: now) {
      case .none:
        return .ordinary
      case .expired(let pending):
        return unsafe Self.finishExpired(
          pending, names: names, table: &table, events: &events, ports: &ports, at: now)
      case .matched(let pending):
        return unsafe Self.finishMatched(
          pending, message: message, names: names, process: process,
          table: &table, memory: &memory, target: &target, events: &events,
          ports: &ports, at: now)
      }
    }

    switch step {
    case .invalidHandle: return .failure(2)
    case .wrongType: return .failure(3)
    case .denied: return .failure(4)
    case .unavailable: return .failure(90)
    case .value(.ordinary):
      return backend.writeChannel(
        process: process, object: object, message: message, key: key, table: &table, at: now)
    case .value(.consumed(let error, let wakePort, let wakeCount)):
      for _ in 0..<wakeCount { wake.wakeOne(port: wakePort) }
      if error == 0 {
        return .success(result0: message.byteCount, result1: message.handleCount)
      }
      return .failure(error)
    }
  }

  public mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    backend.readChannel(
      process: process, object: object, message: message, key: key, table: &table, at: now)
  }

  public mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    backend.callChannel(
      process: process, object: object, parameterBlock: parameterBlock,
      deadline: deadline, key: key, table: &table, at: now, port: port, queue: &queue)
  }
}
