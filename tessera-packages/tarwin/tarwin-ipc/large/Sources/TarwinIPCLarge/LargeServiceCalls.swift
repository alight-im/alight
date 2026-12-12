import TarwinABI
import TarwinIPCObservers
import TarwinSyscall

/// Service.receive and Service.reply over one context value.
///
/// The two private calls are different halves of one synchronous-service
/// operation set: a server commonly receives a request, mutates scheduler or
/// transfer state while serving it, and replies through the same context.
/// Registering independent `ServiceReceiveCalls` and `ServiceReplyCalls`
/// values copies that context at registration time, so later mutations of
/// one copy would not be visible to the other. This provider keeps the
/// canonical context in one place. Each invocation still uses the production
/// wire validators of the individual providers; the context is copied into
/// exactly one of them for the call and the mutated value is written back
/// before the result returns.
///
/// The provider adds no serialization around either operation. Large-message
/// output pinning is an activation-scope property supplied by the memory
/// composition, outbound copy-on-write preparation belongs to the reply
/// context (production kernel service contexts do it themselves), and a
/// receive or waiting reply may park, so neither invocation may run under
/// the memory manager's sleeping mutex as a whole.
public struct LargeServiceCalls<C: ServiceReceiveContext & ServiceReplyContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.serviceReceive || number == TarwinCall.serviceReply ? 6 : nil
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.serviceReceive:
      var provider = ServiceReceiveCalls(context: context)
      let result = unsafe provider.invoke(number: number, words: words)
      context = provider.context
      return result
    case TarwinCall.serviceReply:
      var provider = ServiceReplyCalls(context: context)
      let result = unsafe provider.invoke(number: number, words: words)
      context = provider.context
      return result
    default:
      return CallResult(status: syscallStatus(10, 1))
    }
  }
}

/// Channel.call and the two synchronous-service calls over one canonical
/// service context.
///
/// Channel.call's blocking form and Service.receive/Service.reply are one
/// synchronous IPC machinery in a production kernel: the service context owns
/// the call transaction, donation and receiver state behind both wire
/// surfaces. Routing them through independently registered providers copies
/// the context and can lose value mutations made by one surface before the
/// other runs. This provider dispatches every invocation from the canonical
/// value and writes the mutated copy back exactly once.
///
/// The asynchronous form keeps its own caller context because asynchronous
/// completion-port ownership is independent of the synchronous service
/// context. Asynchronous submission is serialized as a whole. Blocking start
/// and park are not serialized: the service context is required to prepare
/// its outbound capture before the operation (the production kernel service
/// context does) and a start may direct-switch, while collect and end are
/// serialized by `SerializedLargeBlockingChannelCallCaller`.
public struct LargeCallServiceCalls<
  Async: ChannelCallCaller,
  C: BlockingChannelCallCaller & ServiceReceiveContext & ServiceReplyContext,
  Serialization: LargeMessageSerialization
>: CallProvider {
  public var asynchronous: Async
  public var context: C
  public let serialization: Serialization

  public init(asynchronous: Async, context: C, serialization: Serialization) {
    self.asynchronous = asynchronous
    self.context = context
    self.serialization = serialization
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    if number == TarwinCall.channelCall { return 12 }
    if number == TarwinCall.serviceReceive || number == TarwinCall.serviceReply { return 6 }
    return nil
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.serviceReceive, TarwinCall.serviceReply:
      var provider = LargeServiceCalls(context: context)
      let result = unsafe provider.invoke(number: number, words: words)
      context = provider.context
      return result
    case TarwinCall.channelCall:
      if unsafe words.count == 12 && words[10] != 0 {
        var serialized = SerializedLargeChannelCallCaller(
          context: asynchronous, serialization: serialization)
        var provider = AsyncChannelCalls(context: serialized)
        let result = unsafe provider.invoke(number: number, words: words)
        asynchronous = provider.context.context
        return result
      }
      var serialized = SerializedLargeBlockingChannelCallCaller(
        context: context, serialization: serialization)
      var provider = BlockingChannelCalls(context: serialized)
      let result = unsafe provider.invoke(number: number, words: words)
      context = provider.split.context.context
      return result
    default:
      return CallResult(status: syscallStatus(10, 1))
    }
  }
}

extension PrecapturedLargeServiceReplyContext: ServiceReceiveContext
where C: ServiceReceiveContext {
  /// Receiving is passed through unchanged. It writes only into output memory
  /// already pinned for the activation and may park, so it has no outbound
  /// capture preparation boundary of its own.
  public mutating func preflightReceive(channel: UInt64) -> ServiceCallError? {
    context.preflightReceive(channel: channel)
  }

  public mutating func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    context.receive(
      channel: channel, request: request, requestCapacity: requestCapacity,
      requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity,
      deadline: deadline)
  }
}

/// The service surface of a context which does not prepare its outbound
/// reply capture itself. `LargeServiceCalls` supplies the single shared
/// context value; `PrecapturedLargeServiceReplyContext` supplies preparation
/// before every reply or waiting reply while leaving the parked receive
/// outside memory serialization.
///
/// Do not use this adapter with `KernelServiceContext`: that production
/// context already prepares its eligible capture before its service,
/// scheduler and channel boundary, and nesting preparation of the same
/// operation-scoped state is a composition error. Use `LargeServiceCalls`
/// directly there.
public typealias PrecapturedLargeServiceCalls<
  C: ServiceReceiveContext & ServiceReplyContext & LargeMessageTransferCarrier,
  Serialization: LargeMessageSerialization
> = LargeServiceCalls<PrecapturedLargeServiceReplyContext<C, Serialization>>
  where C.Transfers: LargeMessagePrecaptureOwner

/// Build the precaptured service provider around `context`. The serialization
/// value is retained by the reply wrapper for every later invocation.
public func precapturedLargeServiceCalls<
  C: ServiceReceiveContext & ServiceReplyContext & LargeMessageTransferCarrier,
  Serialization: LargeMessageSerialization
>(
  context: C, serialization: Serialization
) -> PrecapturedLargeServiceCalls<C, Serialization> {
  LargeServiceCalls(
    context: PrecapturedLargeServiceReplyContext(
      context: context, serialization: serialization))
}
