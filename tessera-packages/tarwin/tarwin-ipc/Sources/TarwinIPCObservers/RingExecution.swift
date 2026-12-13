import TarwinIPC
import TarwinObject
import TarwinSyscall

/// Result of a ring operation whose execution is synchronous at capture time,
/// or of the submission half of an asynchronous operation. `submitted` means
/// the backend reserved and now owns exactly one future completion. `capacity`
/// means a temporary bounded resource was unavailable before ownership moved;
/// the ring record is left unacknowledged and retried. `finished` is completed
/// immediately by the interpreter with the supplied error and result lanes.
public enum RingOperationOutcome: Equatable {
  case submitted
  case finished(error: UInt32, result0: UInt64, result1: UInt64, aux: UInt64, detail: UInt64)
  case capacity

  public static func success(result0: UInt64 = 0, result1: UInt64 = 0, aux: UInt64 = 0)
    -> RingOperationOutcome
  {
    .finished(error: 0, result0: result0, result1: result1, aux: aux, detail: 0)
  }

  public static func failure(_ error: UInt32, detail: UInt64 = 0) -> RingOperationOutcome {
    .finished(error: error, result0: 0, result1: 0, aux: 0, detail: detail)
  }
}

/// Channel half of the ring backend boundary. Implementations resolve the
/// endpoint in the submitting process, enforce Read/Write/Transfer rights and
/// pin user memory with fault recovery. They are called while the destination
/// port and handle-table locks are held, so an implementation whose user-memory
/// or channel work can block must reserve its completion and defer that work
/// through its own bounded storage rather than sleeping in capture.
public protocol PortRingChannelBackend: ~Copyable {
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome

  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome

  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome
}

/// What a backend did with an asynchronous call a ring carried, and the
/// completion kind that call's completions have. The kind is used only when
/// the outcome is finished at once; a submitted call's backend fills it in
/// the completion it reserved.
public struct RingCallOutcome: Equatable {
  public let kind: UInt32
  public let outcome: RingOperationOutcome
  public init(kind: UInt32, outcome: RingOperationOutcome) {
    self.kind = kind
    self.outcome = outcome
  }
  /// The answer for a call this backend does not carry on rings.
  public static func unsupported(_ call: UInt64) -> RingCallOutcome {
    RingCallOutcome(kind: 0, outcome: .failure(10, detail: call))
  }
}

/// The asynchronous calls a ring carries besides the core object set: file,
/// network, stream, GPU, fence and service-backed calls, each owned by the
/// package that implements it as a system call. The backend decodes the
/// call's operands exactly as its system call does, except that the
/// completion goes to `queue`, which is the ring's own port and is held
/// locked: it reserves the completion there (`CompletionPort.reserve`)
/// instead of resolving a port handle, and does anything that can block
/// after returning `submitted`.
public protocol PortRingAsyncCallBackend: ~Copyable {
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome
}

/// Backend boundary for every operation carried by a port
/// submission ring. Signal and timer implementations resolve objects in the
/// submitting process, enforce handle rights and invoke the observer/timer
/// machinery. Both run under the port's lock, so an implementation whose
/// observer or timer lock is ordered before a port's takes it only without
/// waiting and answers `busy` when it cannot: the interpreter leaves the
/// record in the ring and schedules another turn. Channel semantics are the
/// PortRingChannelBackend contract.
public protocol PortRingBackend: PortRingChannelBackend, PortRingAsyncCallBackend, ~Copyable {
  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult

  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult
}

private func signalError(_ result: SignalArmResult) -> UInt32 {
  switch result {
  case .armed: return 0
  case .invalidArgument: return 1
  case .invalidHandle: return 2
  case .wrongType: return 3
  case .denied: return 4
  case .limit, .busy: return 30
  }
}

private func timerError(_ result: TimerArmResult) -> UInt32 {
  switch result {
  case .armed: return 0
  case .invalidArgument: return 1
  case .invalidHandle: return 2
  case .wrongType: return 3
  case .denied: return 4
  case .notEntitled: return 5
  // Fixed completion-reservation storage is kernel memory. A busy ring
  // backend is retried before this mapping is reached.
  case .limit, .busy: return 30
  }
}

private func submissionRecordKey(_ record: borrowing RingRecord) -> UInt64 {
  UInt64(record.words[0]) | UInt64(record.words[1]) << 32
}

private func hasCoreOpcode(_ call: UInt64) -> Bool {
  call == TarwinCall.objectWaitAsync || call == TarwinCall.timerSet
    || call == TarwinCall.timerSetPeriodic || call == TarwinCall.channelCall
    || call == TarwinCall.channelWrite || call == TarwinCall.channelRead
}

private func coreCompletionKind(_ opcode: UInt32) -> UInt32 {
  switch PortSubmissionOpcode(rawValue: opcode) {
  case .signalWait: return 1
  case .timerSet, .timerSetPeriodic: return 2
  case .channelWrite, .channelRead: return 3
  case .channelCall: return channelCallCompletionKind
  case nil: return 0
  }
}

/// Total interpreter for port submission records. It owns the
/// ring-specific validation/error-completion policy and delegates object
/// resolution, memory access and backend execution to PortRingBackend. A
/// record is consumed exactly when either ownership moved to a backend or its
/// terminal completion was queued; temporary capacity pressure leaves it
/// unacknowledged for a later turn.
public struct CorePortRingWork<Backend: PortRingBackend & PortNotifications & ~Copyable>: PortRingWork, ~Copyable {
  public var backend: Backend
  public init(backend: consuming Backend) { self.backend = backend }

  private func post(
    queue: inout CompletionPort, key: UInt64, kind: UInt32, error: UInt32,
    at now: UInt64, result0: UInt64 = 0, result1: UInt64 = 0, aux: UInt64 = 0,
    detail: UInt64 = 0
  ) -> Bool {
    var packet = PortPacket()
    packet.key = key
    packet.error = error
    packet.detail = detail
    packet.kind = kind
    // A Channel.call outcome posted at this edge is submission/transport
    // evidence owned by the kernel contract; service replies complete later
    // through the response executor with their own subsystem intact.
    if kind == channelCallCompletionKind, error != 0 {
      packet.subsystem = channelCallCompletionKernelSubsystem
      packet.errorFlags = channelCallTerminalImpliedErrorFlags(error)
    }
    packet.result0 = result0
    packet.result1 = result1
    packet.aux = aux
    packet.timestamp = now
    return queue.postKernel(packet)
  }

  private mutating func postAndWake(
    port: UInt64, queue: inout CompletionPort, key: UInt64, kind: UInt32,
    error: UInt32, at now: UInt64, result0: UInt64 = 0, result1: UInt64 = 0,
    aux: UInt64 = 0, detail: UInt64 = 0
  ) -> Bool {
    guard post(
      queue: &queue, key: key, kind: kind, error: error, at: now,
      result0: result0, result1: result1, aux: aux, detail: detail)
    else { return false }
    backend.wakeOne(port: port)
    return true
  }

  private mutating func finishOutcome(
    _ outcome: RingOperationOutcome, port: UInt64, queue: inout CompletionPort,
    key: UInt64, kind: UInt32, at now: UInt64
  ) -> Bool {
    switch outcome {
    case .submitted: return true
    case .capacity: return false
    case .finished(let error, let result0, let result1, let aux, let detail):
      return postAndWake(
        port: port, queue: &queue, key: key, kind: kind, error: error,
        at: now, result0: result0, result1: result1, aux: aux, detail: detail)
    }
  }

  /// The backend could not attempt the operation now. The record stays in
  /// the ring, and the port is owed a turn that does not wait for the
  /// process to enter again.
  private mutating func retryLater(port: UInt64) -> Bool {
    backend.portEvent(.scheduleTurn(port))
    return false
  }

  public mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool {
    guard let frame = PortSubmissionFrame(record: record) else {
      return postAndWake(
        port: port, queue: &queue, key: submissionRecordKey(record), kind: 0,
        error: 1, at: now)
    }
    let key = frame.key
    if let call = PortCallSubmission(frame: frame) {
      // A call with a core opcode has that one encoding, and a number the
      // train does not assign reaches no backend.
      guard TarwinCall.isAssigned(call.call), !hasCoreOpcode(call.call) else {
        return postAndWake(
          port: port, queue: &queue, key: key, kind: 0, error: 10, at: now,
          detail: UInt64(frame.opcode))
      }
      let result = backend.submitCall(
        process: process, call: call, table: &table, at: now, port: port, queue: &queue)
      return finishOutcome(
        result.outcome, port: port, queue: &queue, key: key, kind: result.kind, at: now)
    }
    guard PortSubmissionOpcode.namespace(frame.opcode) == 0 else {
      return postAndWake(
        port: port, queue: &queue, key: key, kind: 0, error: 10, at: now,
        detail: UInt64(frame.opcode))
    }
    guard let submission = PortSubmission(frame: frame) else {
      let known = PortSubmissionOpcode(rawValue: frame.opcode) != nil
      return postAndWake(
        port: port, queue: &queue, key: key, kind: coreCompletionKind(frame.opcode),
        error: known ? 1 : 10, at: now, detail: UInt64(frame.opcode))
    }
    switch submission.payload {
    case .signalWait(let wait):
      let mode: SignalWaitMode
      switch wait.options {
      case .once: mode = .once
      case .repeat: mode = .repeating
      case .edge: mode = .edge
      }
      let result = backend.waitSignal(
        process: process, object: submission.object, mask: wait.mask, mode: mode,
        key: key, table: &table, at: now, port: port, queue: &queue)
      if result.status == .armed {
        // CompletionPort reports how many ordered packets became deliverable,
        // not merely whether the queue is nonempty. A port's waiters are a
        // work pool: exactly one waiter is woken for each of those packets.
        for _ in 0..<result.wake { backend.wakeOne(port: port) }
        return true
      }
      if result.status == .busy { return retryLater(port: port) }
      return postAndWake(
        port: port, queue: &queue, key: key, kind: 1,
        error: signalError(result.status), at: now)
    case .timer(let timer, periodic: let periodic):
      let result = backend.setTimer(
        process: process, object: submission.object, first: timer.first,
        period: periodic ? timer.period : 0, slack: timer.slack, wake: timer.wake,
        key: key, table: &table, at: now, port: port, queue: &queue)
      if result == .armed { return true }
      if result == .busy { return retryLater(port: port) }
      return postAndWake(
        port: port, queue: &queue, key: key, kind: 2,
        error: timerError(result), at: now)
    case .channelWrite(let message):
      return finishOutcome(
        backend.writeChannel(
          process: process, object: submission.object, message: message,
          key: key, table: &table, at: now),
        port: port, queue: &queue, key: key, kind: 3, at: now)
    case .channelRead(let message):
      return finishOutcome(
        backend.readChannel(
          process: process, object: submission.object, message: message,
          key: key, table: &table, at: now),
        port: port, queue: &queue, key: key, kind: 3, at: now)
    case .channelCall(let parameterBlock):
      return finishOutcome(
        backend.callChannel(
          process: process, object: submission.object, parameterBlock: parameterBlock,
          deadline: submission.deadline, key: key, table: &table, at: now,
          port: port, queue: &queue),
        port: port, queue: &queue, key: key, kind: channelCallCompletionKind, at: now)
    }
  }

  public mutating func portEvent(_ event: PortQueueEvent) { backend.portEvent(event) }
  public mutating func wakeOne(port: UInt64) { backend.wakeOne(port: port) }
  public mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    backend.scheduleCancel(port: port, source: source, operation: operation)
  }
}

/// A backend that is a value of pointers into pinned kernel state (the native
/// kernel's, made anew for each call) can be copied, and so can its work.
extension CorePortRingWork: Copyable where Backend: Copyable {}

/// Production adapter for the object-owned half of namespace-zero ring
/// execution. It wires the central signal registry and timer table into the
/// interpreter while delegating channel operations and scheduler/provider
/// notifications to composition. All state is moved into the adapter: there
/// is no shared copy of a registry, timer table, port namespace or channel
/// backend behind the port lock.
public struct SignalTimerRingBackend<
  Channels: PortRingChannelBackend & ~Copyable,
  Calls: PortRingAsyncCallBackend & ~Copyable,
  Ports: SignalPorts & ~Copyable,
  Notifications: PortNotifications & ~Copyable
>: PortRingBackend, PortNotifications, ~Copyable {
  public var registry: SignalRegistry
  public var timers: TimerTable
  public var channels: Channels
  public var calls: Calls
  public var ports: Ports
  public var notifications: Notifications
  public var wakeEntitled: Bool

  public init(
    registry: consuming SignalRegistry, timers: consuming TimerTable,
    channels: consuming Channels, calls: consuming Calls, ports: consuming Ports,
    notifications: consuming Notifications, wakeEntitled: Bool
  ) {
    self.calls = calls
    self.registry = registry
    self.timers = timers
    self.channels = channels
    self.ports = ports
    self.notifications = notifications
    self.wakeEntitled = wakeEntitled
  }

  public mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    registry.armInPort(
      process: process, source: object, mask: mask, mode: mode, key: key,
      table: table, at: now, port: port, queue: &queue)
  }

  public mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult {
    timers.armInPort(
      process: process, source: object, first: first, period: period, slack: slack,
      wake: wake, wakeEntitled: wakeEntitled, key: key, table: table, at: now,
      port: port, queue: &queue, ports: &ports)
  }

  public mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    channels.writeChannel(
      process: process, object: object, message: message, key: key, table: &table, at: now)
  }

  public mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    channels.readChannel(
      process: process, object: object, message: message, key: key, table: &table, at: now)
  }

  public mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    channels.callChannel(
      process: process, object: object, parameterBlock: parameterBlock,
      deadline: deadline, key: key, table: &table, at: now, port: port, queue: &queue)
  }

  public mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    calls.submitCall(
      process: process, call: call, table: &table, at: now, port: port, queue: &queue)
  }

  public mutating func portEvent(_ event: PortQueueEvent) { notifications.portEvent(event) }
  public mutating func wakeOne(port: UInt64) { notifications.wakeOne(port: port) }
  public mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    notifications.scheduleCancel(port: port, source: source, operation: operation)
  }
}
