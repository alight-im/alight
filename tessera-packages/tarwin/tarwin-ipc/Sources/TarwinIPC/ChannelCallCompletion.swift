import TarwinSyscallExact

/// Terminal transport errors owned by the kernel's asynchronous Channel.call
/// machinery. Service-defined errors are copied from the reply instead (see
/// ServiceErrors.swift); these are the failures that prevent or replace a
/// reply. Their completion packets carry subsystem Kernel and the exact error
/// flags each code implies. BufferTooSmall carries the required response byte
/// capacity in detail, matching the channel read contract; its completion's
/// result1 is the required response-handle capacity.
public enum ChannelCallTerminalError: Equatable {
  case invalidArgument
  case invalidHandle
  case accessDenied
  case timeout
  case cancelled
  case peerClosed
  case busy
  case bufferTooSmall(requiredBytes: UInt64, requiredHandles: UInt64)
  case handleLimit
  case transferFailed

  /// The wire error code of `bufferTooSmall`, named so validators do not
  /// repeat the numeric contract at every pattern match.
  public static var bufferTooSmallCode: UInt32 { 7 }

  public var code: UInt32 {
    switch self {
    case .invalidArgument: return 1
    case .invalidHandle: return 2
    case .accessDenied: return 4
    case .bufferTooSmall: return ChannelCallTerminalError.bufferTooSmallCode
    case .timeout: return 25
    case .cancelled: return 26
    case .peerClosed: return 27
    case .busy: return 22
    case .handleLimit: return 33
    case .transferFailed: return 90
    }
  }

  public var detail: UInt64 {
    switch self {
    case .bufferTooSmall(let requiredBytes, _): return requiredBytes
    default: return 0
    }
  }

  /// The response-handle capacity BufferTooSmall reports in result1. Every
  /// other terminal error has no result-object evidence.
  public var requiredHandles: UInt64 {
    switch self {
    case .bufferTooSmall(_, let requiredHandles): return requiredHandles
    default: return 0
    }
  }

  /// The exact structured-Error flags implied by this terminal error's code.
  /// TransferFailed is the kernel's Internal error and therefore carries the
  /// backend-code flag; Busy carries retryable. Repeating those bits is not
  /// optional decoration: without them the completion is not exact wire
  /// evidence and validators must reject it as malformed transport.
  public var errorFlags: UInt16 {
    channelCallTerminalImpliedErrorFlags(code)
  }
}

/// The structured-Error flags a kernel-owned Channel.call terminal error
/// with `code` must carry. Unknown codes have no exact terminal meaning and
/// therefore no implied flags; completion validation rejects them through
/// `ServiceWireError.isWireExact` independently of this helper.
@_semantics("tarwin.context.any")
public func channelCallTerminalImpliedErrorFlags(_ code: UInt32) -> UInt16 {
  guard let error = SyscallErrorCode(rawValue: code) else { return 0 }
  return impliedSyscallErrorFlags(error)
}

/// Completion error packet for terminal Channel.call failures. The port
/// retains the operation's key and Service kind when the operation finishes.
/// Error completions have no result object in result0; BufferTooSmall's
/// result1 is capacity evidence only, never a moved-handle count.
public func channelCallTerminalPacket(_ error: ChannelCallTerminalError) -> PortPacket {
  var packet = PortPacket()
  packet.error = error.code
  packet.subsystem = channelCallCompletionKernelSubsystem
  packet.errorFlags = error.errorFlags
  packet.detail = error.detail
  packet.result1 = error.requiredHandles
  return packet
}

/// The completion kind the kernel assigns to an asynchronous `Channel.call`.
/// Keeping the identity with the completion contract prevents the kernel and
/// client runtimes from drifting into two copies of the same wire fact.
public var channelCallCompletionKind: UInt32 { 10 }

/// The completion-error subsystem of transport failures the kernel itself
/// produced, as distinct from service errors copied from a reply.
public var channelCallCompletionKernelSubsystem: UInt16 { 1 }

/// The validated transport shape of one asynchronous `Channel.call`
/// completion. This is evidence about the completion packet only: a reply's
/// bytes and handles still have to be validated as service wire data before
/// generated decoding may consume them.
public enum ChannelCallCompletionEvidence: Equatable {
  /// A successful channel response. The counts are within the channel's
  /// fixed message limits and the byte count can have carried the fixed
  /// response header, but they say nothing about whether the response is a
  /// well-formed service reply.
  case reply(bytes: Int, handles: Int)
  /// One exact terminal error. Kernel-subsystem errors are transport
  /// failures; errors of another exact subsystem are service evidence copied
  /// from the reply. `neededHandles` is nonzero only for the kernel's
  /// BufferTooSmall capacity evidence.
  case failure(ServiceWireError, neededHandles: Int)
  /// The packet cannot be the terminal completion of an asynchronous
  /// `Channel.call`.
  case malformed
}

/// Validate the fixed completion-packet shape of asynchronous `Channel.call`.
/// The kernel never uses auxiliary data or completion flags for this kind;
/// a terminal call never has the multi-shot bit. Success carries only its
/// byte and handle counts, inside the one-message limits and never below the
/// fixed response header that transaction matching had to read. An error
/// carries no result object (result0 is zero); service-copied errors also
/// carry no result1 evidence; kernel errors carry it only as BufferTooSmall's
/// needed handle capacity. Exactness is deliberately stricter than merely
/// decoding the lanes: a contaminated lane is malformed transport evidence
/// rather than a second meaning smuggled beside the completion.
@_semantics("tarwin.context.any")
public func validateChannelCallCompletion(
  _ packet: PortPacket
) -> ChannelCallCompletionEvidence {
  guard packet.kind == channelCallCompletionKind, packet.flags == 0, packet.aux == 0
  else { return .malformed }
  let kernelSubsystem = channelCallCompletionKernelSubsystem
  let bufferTooSmall = ChannelCallTerminalError.bufferTooSmallCode
  if packet.error != 0 {
    guard packet.result0 == 0 else { return .malformed }
    let error = ServiceWireError(
      code: packet.error, subsystem: packet.subsystem,
      flags: packet.errorFlags, detail: packet.detail)
    guard error.isWireExact else { return .malformed }
    if error.subsystem == kernelSubsystem, error.code == bufferTooSmall {
      // BufferTooSmall's global Error contract already makes its byte
      // requirement nonzero; result1 may still be zero because a response
      // need not carry handles.
      guard packet.result1 <= UInt64(Int.max),
        channelMessageFits(error.detail, packet.result1)
      else { return .malformed }
      return .failure(error, neededHandles: Int(packet.result1))
    }
    guard packet.result1 == 0 else { return .malformed }
    return .failure(error, neededHandles: 0)
  }
  guard packet.subsystem == 0, packet.errorFlags == 0, packet.detail == 0,
    packet.result0 >= UInt64(ServiceWireFormat.headerBytes),
    packet.result0 <= UInt64(Int.max), packet.result1 <= UInt64(Int.max),
    channelMessageFits(packet.result0, packet.result1)
  else { return .malformed }
  return .reply(bytes: Int(packet.result0), handles: Int(packet.result1))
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
