/// Terminal transport errors owned by the kernel's asynchronous Channel.call
/// machinery. Service-defined errors are copied from the reply instead (see
/// ServiceErrors.swift); these are the failures that prevent or replace a
/// reply. BufferTooSmall carries the required response byte capacity in
/// detail, matching the channel read contract.
public enum ChannelCallTerminalError: Equatable {
  case invalidArgument
  case invalidHandle
  case accessDenied
  case timeout
  case cancelled
  case peerClosed
  case bufferTooSmall(requiredBytes: UInt64)
  case handleLimit
  case transferFailed

  public var code: UInt32 {
    switch self {
    case .invalidArgument: return 1
    case .invalidHandle: return 2
    case .accessDenied: return 4
    case .bufferTooSmall: return 7
    case .timeout: return 25
    case .cancelled: return 26
    case .peerClosed: return 27
    case .handleLimit: return 33
    case .transferFailed: return 90
    }
  }

  public var detail: UInt64 {
    switch self {
    case .bufferTooSmall(let requiredBytes): return requiredBytes
    default: return 0
    }
  }
}

/// Completion error packet for terminal Channel.call failures. The port
/// retains the operation's key and Service kind when the operation finishes;
/// error completions have no result object lanes.
public func channelCallTerminalPacket(_ error: ChannelCallTerminalError) -> PortPacket {
  var packet = PortPacket()
  packet.error = error.code
  packet.subsystem = 1  // Kernel
  packet.detail = error.detail
  return packet
}

/// Finish one non-cancellation terminal outcome. The returned count is the
/// number of newly deliverable port packets, exactly CompletionPort.finish's
/// wake accounting. Zero also means a user cancellation won the token first;
/// completion ownership remains exactly once at the port.
@discardableResult
public func finishChannelCall(
  _ pending: PendingChannelCall, error: ChannelCallTerminalError,
  at now: UInt64, queue: inout CompletionPort
) -> Int {
  queue.finish(pending.operation, at: now) { channelCallTerminalPacket(error) }
}

/// Finish the cancellation side of a call after CompletionPort.cancel has
/// transitioned the operation. A nil result means the token was not in the
/// cancellation state (for example because a response or timeout had already
/// committed it), never a silently dropped completion.
@discardableResult
public func finishCancelledChannelCall(
  _ pending: PendingChannelCall, at now: UInt64, queue: inout CompletionPort,
  destroying: Bool = false
) -> Int? {
  queue.finishCancellation(pending.operation, at: now, destroying: destroying)
}

/// The tally of one drain of ended asynchronous calls: how many
/// completions were published and how many port waiters they woke, kept
/// separate because the port lock is already held when the drain runs and
/// the wake itself must happen after it is dropped.
public struct ChannelCallDrain: Equatable {
  public var completed: Int
  public var wake: Int
  public init(completed: Int = 0, wake: Int = 0) {
    self.completed = completed
    self.wake = wake
  }
}

/// Drain every expired call in deadline order. Repetition is bounded by the
/// fixed endpoint table and each victim is returned/finished exactly once.
public func drainExpiredChannelCalls(
  from calls: inout ChannelCallTable, at now: UInt64, queue: inout CompletionPort
) -> ChannelCallDrain {
  var drain = ChannelCallDrain()
  while let pending = calls.takeExpired(now: now) {
    drain.completed += 1
    drain.wake += finishChannelCall(pending, error: .timeout, at: now, queue: &queue)
  }
  return drain
}

/// Drain every outstanding call after the channel peer closes. Queued
/// ordinary messages remain independently readable; only the live atomic
/// call transactions become PeerClosed completions.
public func drainPeerClosedChannelCalls(
  from calls: inout ChannelCallTable, at now: UInt64, queue: inout CompletionPort
) -> ChannelCallDrain {
  var drain = ChannelCallDrain()
  while let pending = calls.takePeerClosed() {
    drain.completed += 1
    drain.wake += finishChannelCall(pending, error: .peerClosed, at: now, queue: &queue)
  }
  return drain
}
