import TarwinABI
import TarwinIPC
import TarwinObject
import TarwinSyscall

/// Submission half of an asynchronous `Channel.call` whose operands are
/// already in kernel storage. `RingChannelCallExecutor` is the
/// implementation; it is the one that also serves ring submissions, so a
/// call made through the system call and a call written to a submission
/// ring share the transaction table, the completion reservation and the
/// request write.
public protocol ChannelCallSubmitter: ~Copyable {
  mutating func callChannel(
    process: UInt64, object: UInt64, parameters: ChannelCallParameters, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome
}

/// Kernel boundary for the `Channel.call` system call. The implementation
/// owns the caller's identity and handle table, the port registry and the
/// clock; the provider owns the wire shape, the order of checks and what
/// becomes a submission error and what becomes a completion.
public protocol ChannelCallCaller {
  associatedtype Calls: ChannelCallSubmitter
  associatedtype Notifications: PortNotifications
  var userRange: Range<UInt64> { get }
  /// Zero when `name` is a channel end the caller holds with Write, the
  /// LibTessera error code otherwise. It runs before any user address is
  /// looked at (section 9.3.2); the submission resolves the end again under
  /// its locks.
  mutating func authorizeChannel(_ name: UInt64) -> UInt32
  /// Select the completion port by name and hold its lock and the caller's
  /// table writer lock across the body, in that order, exactly as a ring
  /// capture on that port does. The operands are the port, the table, the
  /// caller process's KOID, the call submitter, the port's notification sink
  /// and the monotonic clock. An unknown name still runs the body, with the
  /// implementation's candidate, so `authorize` decides the error.
  mutating func withCallPort(
    named: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Calls, inout Notifications, UInt64
    ) -> CallResult
  ) -> CallResult
}

private enum ChannelCallStep {
  case taken
  case refused(UInt32, UInt64)
  case full
}

private func callError(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
  CallResult(status: syscallStatus(code, 1), detail: detail)
}

/// `Channel.call`: public call, twelve words (channel, request pointer,
/// request length, request handles pointer, request handle count, response
/// pointer, response capacity, response handles pointer, response handle
/// capacity, deadline, port, key).
///
/// The call is asynchronous. Its result is the submission's alone: a bad
/// handle, a missing right, a malformed operand or request header, or no room
/// to take the call on (`ShouldWait`). Once the call is taken on, everything
/// that happens to it, including a request the channel could not accept and
/// a deadline that had already passed, is the one completion on the port.
public struct AsyncChannelCalls<C: ChannelCallCaller>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.channelCall ? 12 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.channelCall else { return callError(10) }
    guard words.count == 12 else { return callError(1) }
    let channel = unsafe words[0]
    let deadline = unsafe words[9]
    let portName = unsafe words[10]
    let key = unsafe words[11]

    // Handles before memory: the channel with Write, then the port with Write.
    let denied = context.authorizeChannel(channel)
    guard denied == 0 else { return callError(denied) }
    let preflight = context.withCallPort(named: portName) { port, table, _, _, _, _ in
      let status = port.authorize(portName, need: TarwinRights.write, table: table)
      return status == 0 ? CallResult() : callError(status)
    }
    guard preflight.status == 0 else { return preflight }

    let range = context.userRange
    guard
      let parameters = unsafe ChannelCallParameters(
        requestAddress: words[1], requestByteCount: words[2],
        requestHandlesAddress: words[3], requestHandleCount: words[4],
        responseAddress: words[5], responseByteCapacity: words[6],
        responseHandlesAddress: words[7], responseHandleCapacity: words[8]),
      parameters.operandsAreIndexable,
      unsafe userBufferInRange(words[1], words[2], range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[3], words[4] &* 8, range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[5], words[6], range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[7], words[8] &* 8, range.lowerBound, range.upperBound)
    else { return callError(1) }

    return context.withCallPort(named: portName) { port, table, process, calls, notifications, now in
      let status = port.authorize(portName, need: TarwinRights.write, table: table)
      guard status == 0 else { return callError(status) }
      let id = unsafe port.header.pointee.koid
      let step: ChannelCallStep = port.withQueue(notify: { notifications.portEvent($0) }) { queue in
        switch calls.callChannel(
          process: process, object: channel, parameters: parameters, deadline: deadline,
          key: key, table: &table, at: now, port: id, queue: &queue)
        {
        case .submitted: return .taken
        case .capacity: return .full
        case .finished(let error, _, _, _, let detail):
          // Timeout is an outcome of the call, not of its submission: it is
          // the call's completion, as it would have been a moment later.
          guard error == 25 else { return .refused(error, detail) }
          var packet = PortPacket()
          packet.key = key
          packet.error = error
          packet.subsystem = 1  // Kernel
          packet.kind = 10  // Service
          packet.timestamp = now
          guard queue.postKernel(packet) else { return .full }
          notifications.wakeOne(port: id)
          return .taken
        }
      }
      switch step {
      case .taken: return CallResult()
      case .refused(let error, let detail): return callError(error, detail: detail)
      case .full: return callError(24)
      }
    }
  }
}
