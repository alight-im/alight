import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers

/// Fixed, operation-scoped state of one prepared copy-on-write capture.
/// A kernel keeps one of these in pinned per-thread transfer storage and
/// passes its address to `LargeMessagePrecapturingTransfers`. It is not a
/// synchronization object: the calling thread prepares, consumes and clears
/// it inside one system-call operation, although kernel copies of the
/// transfer owner may share the pointer during that operation.
public struct LargeMessageTransferPrecaptureState {
  var armed = false
  var consumed = false
  var address: UInt64 = 0
  var byteCount = 0
  var result = ChannelCaptureResult.internalFailure

  public init() {}

  var unconsumedToken: UInt64? {
    guard armed, !consumed, case .captured(let token) = result, token != 0 else { return nil }
    return token
  }
}

/// A transfer owner that can prepare one §16.1 capture before an operation
/// enters channel, port, service or handle-table locks. The preparation and
/// cleanup run under the memory serialization supplied by the caller. The
/// operation itself keeps the same owner type, so production channel and
/// service contexts do not have to change their stored transfer type to use
/// the prepared token.
public protocol LargeMessagePrecaptureOwner: ChannelPageTransfers {
  /// Prepare `address`/`byteCount` when it is eligible for §16.1 transfer.
  /// Nil means ineligible; otherwise the result is what the first exactly
  /// matching capture inside the operation reports.
  @discardableResult
  mutating func prepareLargeMessageCapture<Serialization: LargeMessageSerialization>(
    address: UInt64, byteCount: Int, serialization: Serialization
  ) -> ChannelCaptureResult?

  /// Release a prepared capture the operation did not consume and clear the
  /// fixed state. Exactly-once consumption is the state's contract even when
  /// the operation made no send at all.
  mutating func finishLargeMessageCapture<Serialization: LargeMessageSerialization>(
    serialization: Serialization
  )
}

/// Production transfer owner with one pinned precapture cell. `base` remains
/// the owner used for reads, releases and unprepared captures. The state
/// pointer must name pinned storage assigned to this calling thread or
/// operation for the owner's whole life; copying the owner shares that one
/// cell, which is what makes consumption exactly once inside an operation.
@safe
public struct LargeMessagePrecapturingTransfers<Base: ChannelPageTransfers>:
  LargeMessagePrecaptureOwner
{
  public var base: Base
  public let state: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>

  // Invariant: `state` is the pinned, exclusively owned precapture cell the
  // caller promised for the whole life of this value.
  public init(base: Base, state: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>) {
    self.base = base
    unsafe self.state = state
  }

  public var pageSize: UInt64 { base.pageSize }

  @discardableResult
  public mutating func prepareLargeMessageCapture<Serialization: LargeMessageSerialization>(
    address: UInt64, byteCount: Int, serialization: Serialization
  ) -> ChannelCaptureResult? {
    guard channelCopyOnWriteEligible(
      address: address, byteCount: byteCount, pageSize: base.pageSize)
    else { return nil }
    let state = unsafe self.state
    precondition(unsafe !state.pointee.armed, "nested large-message capture preparation")
    var captureBase = base
    let result: ChannelCaptureResult
    if let captured = serialization.largeMessageSerialized({
      captureBase.captureCopyOnWrite(address: address, byteCount: byteCount)
    }) {
      base = captureBase
      result = captured
    } else {
      result = .internalFailure
    }
    unsafe state.pointee.armed = true
    unsafe state.pointee.consumed = false
    unsafe state.pointee.address = address
    unsafe state.pointee.byteCount = byteCount
    unsafe state.pointee.result = result
    return result
  }

  public mutating func finishLargeMessageCapture<Serialization: LargeMessageSerialization>(
    serialization: Serialization
  ) {
    let state = unsafe self.state
    guard unsafe state.pointee.armed else { return }
    if let token = unsafe state.pointee.unconsumedToken {
      var releaseBase = base
      guard
        serialization.largeMessageSerialized({
          releaseBase.releaseCopyOnWrite(token)
        }) != nil
      else {
        preconditionFailure("large-message serialization lost before capture cleanup")
      }
      base = releaseBase
    }
    unsafe state.pointee = LargeMessageTransferPrecaptureState()
  }

  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    let state = unsafe self.state
    if unsafe (state.pointee.armed && !state.pointee.consumed
      && state.pointee.address == address && state.pointee.byteCount == byteCount)
    {
      unsafe state.pointee.consumed = true
      return unsafe state.pointee.result
    }
    return base.captureCopyOnWrite(address: address, byteCount: byteCount)
  }

  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe base.readCopyOnWrite(token, byteCount: byteCount, into: output)
  }

  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    base.releaseCopyOnWrite(token)
  }
}

/// Run `body` with the eligible capture of `[address, byteCount)` already
/// prepared in `transfers`. Unlike the frame-state adapter above it, this
/// helper keeps the same transfer-owner type for the operation. Preparation
/// and unused-capture cleanup are serialized memory work; `body` is not
/// serialized as a whole, so a service operation may park or direct-switch
/// inside it without holding the memory mutex.
public func largeMessageWithPreparedCapture<
  Owner: LargeMessagePrecaptureOwner, Serialization: LargeMessageSerialization, R
>(
  address: UInt64, byteCount: Int,
  transfers: inout Owner, serialization: Serialization,
  _ body: (inout Owner) -> R
) -> R {
  transfers.prepareLargeMessageCapture(
    address: address, byteCount: byteCount, serialization: serialization)
  let result = body(&transfers)
  transfers.finishLargeMessageCapture(serialization: serialization)
  return result
}

/// A context whose stored transfer owner can be exchanged around one IPC
/// operation. Production service contexts already store the owner as a
/// value; conforming to this protocol is a composition declaration, not a
/// second owner.
public protocol LargeMessageTransferCarrier {
  associatedtype Transfers: ChannelPageTransfers
  var transfers: Transfers { get set }
}

/// Blocking-channel caller whose outbound request capture is prepared
/// before `startCall`. This wrapper deliberately does not serialize
/// `startCall` as a whole: a small request may direct-switch inside it.
/// Memory work in already queued messages remains the underlying service
/// composition's separately serialized pieces; the outbound sleeping capture
/// is the piece this boundary removes from the channel commit.
public struct PrecapturedLargeBlockingChannelCallCaller<
  C: BlockingChannelCallCaller & LargeMessageTransferCarrier,
  Serialization: LargeMessageSerialization
>: BlockingChannelCallCaller where C.Transfers: LargeMessagePrecaptureOwner {
  public var context: C
  public let serialization: Serialization

  public init(context: C, serialization: Serialization) {
    self.context = context
    self.serialization = serialization
  }

  public var userRange: Range<UInt64> { context.userRange }

  public mutating func authorizeChannel(_ name: UInt64) -> UInt32 {
    context.authorizeChannel(name)
  }

  public mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    var context = self.context
    var transfers = context.transfers
    let byteCount = parameters.requestByteCount <= UInt64(Int.max)
      ? Int(parameters.requestByteCount) : 0
    let result = largeMessageWithPreparedCapture(
      address: parameters.requestAddress, byteCount: byteCount,
      transfers: &transfers, serialization: serialization
    ) { owner in
      context.transfers = owner
      let started = context.startCall(
        channel: channel, parameters: parameters, deadline: deadline)
      owner = context.transfers
      return started
    }
    context.transfers = transfers
    self.context = context
    return result
  }

  public mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    context.parkCaller(wait)
  }

  public mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    context.collectCall(wait)
  }

  public mutating func endCall(_ wait: BlockingCallWait) {
    context.endCall(wait)
  }
}
