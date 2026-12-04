import TarwinIPC
import TarwinIPCChannels
import TarwinObject

/// Channel lookup used by asynchronous Channel.call submission. In addition
/// to the pair and endpoint it exposes the fixed call table owned by that
/// endpoint. The body is nonescaping and remains under the same handle-table
/// and channel locks as an ordinary channel write.
public protocol RingChannelCallLookup: ~Copyable {
  mutating func withChannelCall<Value>(
    process: UInt64, object: UInt64, right: UInt64, table: inout HandleTable,
    _ body: (inout ChannelPair, ChannelEnd, inout ChannelCallTable, inout HandleTable) -> Value
  ) -> RingChannelLookupResult<Value>
}

/// Scheduler notification edge needed when a call completes during its own
/// submission (for example because the request channel is full or closed).
/// Successful submissions do not wake anyone: their completion arrives when
/// the response, deadline, cancellation or peer close is later finished.
public protocol RingChannelCallWake: ~Copyable {
  mutating func wakeOne(port: UInt64)
}

private enum RingChannelCallParametersStep {
  case parameters(ChannelCallParameters)
  case malformed
  case memoryFailed
}

/// Where a call's eight operands are: in a user parameter block still to be
/// copied, or already in kernel storage.
private enum RingChannelCallOperands {
  case block(UInt64)
  case registers(ChannelCallParameters)
}

private enum RingChannelCallSubmitStep {
  case finished(error: UInt32, detail: UInt64)
  case submitted(wake: Int)
  case capacity
}

private func ringChannelCallImmediate(
  _ error: UInt32, detail: UInt64 = 0
) -> RingChannelCallSubmitStep {
  .finished(error: error, detail: detail)
}

/// Production submission half of namespace-zero ring Channel.call. The
/// executor validates and copies the 64-byte parameter block, validates the
/// service request transaction header, reserves the transaction before the
/// request can be observed, pairs it with a Service completion reservation,
/// and only then sends the request through exactly the same copy/copy-on-write
/// and handle-consumption path as Channel.write.
///
/// Response matching is deliberately not hidden in this type: the channel
/// lookup exposes the endpoint table so composition can use the same table in
/// its write path. This type owns the submission-side exactly-once state
/// machine; a matched response provider finishes the reserved operation.
@safe
public struct RingChannelCallExecutor<
  Lookup: RingChannelCallLookup & ~Copyable,
  Memory: RingSubmissionMemory & ~Copyable,
  Transfers: ChannelPageTransfers & ~Copyable,
  Events: RingChannelEvents & ~Copyable,
  Wake: RingChannelCallWake & ~Copyable
>: PortRingCallBackend, ChannelCallSubmitter, ~Copyable {
  public var lookup: Lookup
  public var memory: Memory
  public var transfers: Transfers
  public var events: Events
  public var wake: Wake
  private let scratch: UnsafeMutableBufferPointer<UInt64>

  /// Scratch must hold at least the public maximum of 64 handles. Its first
  /// eight words are also used transiently for the fixed parameter block,
  /// before any handle names are copied.
  public init?(
    lookup: consuming Lookup, memory: consuming Memory,
    transfers: consuming Transfers, events: consuming Events,
    wake: consuming Wake,
    handleScratch: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard handleScratch.count >= 64, unsafe handleScratch.baseAddress != nil else { return nil }
    self.lookup = lookup
    self.memory = memory
    self.transfers = transfers
    self.events = events
    self.wake = wake
    unsafe self.scratch = unsafe handleScratch
  }

  private static func copyParameters(
    memory: inout Memory, scratch: UnsafeMutableBufferPointer<UInt64>, address: UInt64
  ) -> RingChannelCallParametersStep {
    guard address & 7 == 0, let base = scratch.baseAddress else { return .malformed }
    let copied: Bool? = unsafe memory.withReadableBytes(address: address, count: 64) { source in
      guard source.count == 64 else { return false }
      unsafe UnsafeMutableRawBufferPointer(start: base, count: 64).copyMemory(from: source)
      return true
    }
    guard copied == true else { return .memoryFailed }
    let words = unsafe UnsafeBufferPointer(start: base, count: 8)
    guard let parameters = unsafe ChannelCallParameters(words: words),
      Self.addressable(parameters)
    else { return .malformed }
    return .parameters(parameters)
  }

  /// Capacities the kernel can index and handle arrays it can address as
  /// words. The rule is the same whether the eight operands arrived in a
  /// ring parameter block or in system-call registers.
  private static func addressable(_ parameters: ChannelCallParameters) -> Bool {
    parameters.responseByteCapacity <= UInt64(Int.max)
      && parameters.responseHandleCapacity <= UInt64(Int.max)
      && (parameters.requestHandleCount == 0 || parameters.requestHandlesAddress & 7 == 0)
      && (parameters.responseHandleCapacity == 0 || parameters.responseHandlesAddress & 7 == 0)
  }

  private static func serviceRequestTransaction(
    memory: inout Memory, address: UInt64
  ) -> (valid: Bool, memoryFailed: Bool, transaction: UInt64) {
    let header: (valid: Bool, transaction: UInt64)? = unsafe memory.withReadableBytes(
      address: address, count: 24
    ) { bytes in
      guard bytes.count == 24 else { return (false, 0) }
      var transaction: UInt64 = 0
      for index in 0..<8 { unsafe transaction |= UInt64(bytes[index]) << UInt64(index * 8) }
      return unsafe (serviceRequestTransactionValid(bytes, transaction: transaction), transaction)
    }
    guard let header else { return (false, true, 0) }
    return (header.valid, false, header.transaction)
  }

  private static func transportFailurePacket(
    error: UInt32, detail: UInt64 = 0
  ) -> PortPacket {
    var packet = PortPacket()
    packet.error = error
    packet.subsystem = 1  // Kernel
    packet.detail = detail
    return packet
  }

  private static func finishFailedSubmission(
    calls: inout ChannelCallTable, operation: PortOperation,
    error: UInt32, detail: UInt64, at now: UInt64,
    queue: inout CompletionPort
  ) -> Int {
    guard let pending = calls.cancelOperation(operation) else {
      preconditionFailure("activated channel call missing from its endpoint table")
    }
    return queue.finish(pending.operation, at: now) {
      transportFailurePacket(error: error, detail: detail)
    }
  }

  private static func finishWriteFailure(
    calls: inout ChannelCallTable, operation: PortOperation,
    write: RingChannelWriteStep, at now: UInt64,
    queue: inout CompletionPort
  ) -> Int {
    switch write {
    case .malformed, .memoryFailed:
      return finishFailedSubmission(
        calls: &calls, operation: operation, error: 1, detail: 0, at: now, queue: &queue)
    case .status(.ok):
      preconditionFailure("successful channel write treated as a call failure")
    case .status(.bufferTooSmall(let requiredBytes, _)):
      return finishFailedSubmission(
        calls: &calls, operation: operation, error: 7, detail: UInt64(requiredBytes),
        at: now, queue: &queue)
    case .status(let status):
      return finishFailedSubmission(
        calls: &calls, operation: operation, error: ringChannelStatusError(status),
        detail: 0, at: now, queue: &queue)
    }
  }

  public mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    submit(
      process: process, object: object, operands: .block(parameterBlock), deadline: deadline,
      key: key, table: &table, at: now, port: port, queue: &queue)
  }

  /// The same submission with the eight operands already in kernel storage:
  /// the `Channel.call` system call passes them in registers, so there is no
  /// parameter block to copy. Everything after that is one code path.
  public mutating func callChannel(
    process: UInt64, object: UInt64, parameters: ChannelCallParameters, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    submit(
      process: process, object: object, operands: .registers(parameters), deadline: deadline,
      key: key, table: &table, at: now, port: port, queue: &queue)
  }

  private mutating func submit(
    process: UInt64, object: UInt64, operands: RingChannelCallOperands, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    let looked = lookup.withChannelCall(
      process: process, object: object, right: TarwinRights.write, table: &table
    ) { pair, end, calls, table -> RingChannelCallSubmitStep in
      let parameters: ChannelCallParameters
      switch operands {
      case .registers(let given):
        guard Self.addressable(given) else { return ringChannelCallImmediate(1) }
        parameters = given
      case .block(let address):
        switch unsafe Self.copyParameters(memory: &memory, scratch: scratch, address: address) {
        case .malformed: return ringChannelCallImmediate(1)
        case .memoryFailed: return ringChannelCallImmediate(1)
        case .parameters(let copied): parameters = copied
        }
      }

      let header = Self.serviceRequestTransaction(
        memory: &memory, address: parameters.requestAddress)
      guard !header.memoryFailed else { return ringChannelCallImmediate(1) }
      guard header.valid, header.transaction != 0 else { return ringChannelCallImmediate(1) }

      let response = ChannelCallResponse(
        process: process,
        bytesAddress: parameters.responseAddress,
        byteCapacity: parameters.responseByteCapacity,
        handlesAddress: parameters.responseHandlesAddress,
        handleCapacity: parameters.responseHandleCapacity)
      let reservation: ChannelCallReservation
      switch calls.begin(
        transaction: header.transaction, deadline: deadline, port: port, key: key,
        response: response, now: now)
      {
      case .reserved(let reserved): reservation = reserved
      case .noSpace: return .capacity
      case .expired: return ringChannelCallImmediate(25)
      case .invalidTransaction, .invalidProcess, .duplicate:
        return ringChannelCallImmediate(1)
      }

      guard let owner = OperationHandle(process: process, name: object),
        let operation = queue.reserve(
          object: pair.endpointKoid(end), key: key, kind: 10, owner: owner,
          attachment: reservation.attachment)
      else {
        precondition(calls.abandon(reservation), "unactivated channel call could not be abandoned")
        return .capacity
      }
      precondition(
        calls.activate(reservation, operation: operation),
        "fresh channel call reservation failed activation")

      let message = ChannelMessageSubmission(
        bytesAddress: parameters.requestAddress,
        byteCount: parameters.requestByteCount,
        handlesAddress: parameters.requestHandlesAddress,
        handleCount: parameters.requestHandleCount)
      let write = unsafe ringChannelWriteWithHandles(
        pair: &pair, end: end, message: message, table: &table,
        memory: &memory, transfers: &transfers, events: &events, scratch: scratch)
      if case .status(.ok) = write { return .submitted(wake: 0) }
      return .submitted(
        wake: Self.finishWriteFailure(
          calls: &calls, operation: operation, write: write, at: now, queue: &queue))
    }

    switch looked {
    case .invalidHandle: return .failure(2)
    case .wrongType: return .failure(3)
    case .denied: return .failure(4)
    case .unavailable: return .failure(90)
    case .value(.capacity): return .capacity
    case .value(.finished(let error, let detail)):
      return .finished(error: error, result0: 0, result1: 0, aux: 0, detail: detail)
    case .value(.submitted(let wakeCount)):
      // A synchronous transport failure finishes the reserved Service
      // completion inside capture. CompletionPort counts every ordered packet
      // it newly released, and the port's waiters are a work pool.
      for _ in 0..<wakeCount { wake.wakeOne(port: port) }
      return .submitted
    }
  }
}
