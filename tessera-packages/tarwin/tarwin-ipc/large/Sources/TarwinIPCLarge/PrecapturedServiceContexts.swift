import TarwinIPCChannels
import TarwinIPCObservers

/// Service.reply boundary with its outbound large response captured before
/// the service operation. Preparation and cleanup are separate serialized
/// edges around the operation, so the memory mutex is never held while the
/// waiting form waits for the next request.
public struct PrecapturedLargeServiceReplyContext<
  C: ServiceReplyContext & LargeMessageTransferCarrier,
  Serialization: LargeMessageSerialization
>: ServiceReplyContext where C.Transfers: LargeMessagePrecaptureOwner {
  public var context: C
  public let serialization: Serialization

  public init(context: C, serialization: Serialization) {
    self.context = context
    self.serialization = serialization
  }

  public var userRange: Range<UInt64> { context.userRange }

  public mutating func preflightReply(channel: UInt64) -> ServiceCallError? {
    context.preflightReply(channel: channel)
  }

  public mutating func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    var context = self.context
    var transfers = context.transfers
    let byteCount = responseCount <= UInt64(Int.max) ? Int(responseCount) : 0
    let result = largeMessageWithPreparedCapture(
      address: response, byteCount: byteCount,
      transfers: &transfers, serialization: serialization
    ) { owner in
      context.transfers = owner
      let replied = context.reply(
        channel: channel, transaction: transaction, response: response,
        responseCount: responseCount, responseHandles: responseHandles,
        responseHandleCount: responseHandleCount)
      owner = context.transfers
      return replied
    }
    context.transfers = transfers
    self.context = context
    return result
  }

  public mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome {
    var context = self.context
    var transfers = context.transfers
    let byteCount = responseCount <= UInt64(Int.max) ? Int(responseCount) : 0
    let result = largeMessageWithPreparedCapture(
      address: response, byteCount: byteCount,
      transfers: &transfers, serialization: serialization
    ) { owner in
      context.transfers = owner
      let replied = context.replyAndReceive(
        channel: channel, transaction: transaction, response: response,
        responseCount: responseCount, responseHandles: responseHandles,
        responseHandleCount: responseHandleCount,
        request: request, requestCapacity: requestCapacity,
        requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity)
      owner = context.transfers
      return replied
    }
    context.transfers = transfers
    self.context = context
    return result
  }
}
