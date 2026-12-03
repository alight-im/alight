import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall

/// Asynchronous `Channel.call` beneath the memory serialization of §16.1
/// large messages. The submission captures user input, may take a
/// copy-on-write snapshot, and moves handles under port, handle-table and
/// channel locks; entering the sleeping memory mutex first is the kernel's
/// lock ordering. Authorization is intentionally not serialized: it ends
/// before user memory or message captures are touched.
public struct SerializedLargeChannelCallCaller<
  C: ChannelCallCaller, S: LargeMessageSerialization
>: ChannelCallCaller {
  public typealias Calls = C.Calls
  public typealias Notifications = C.Notifications

  public var context: C
  public let serialization: S

  public init(context: C, serialization: S) {
    self.context = context
    self.serialization = serialization
  }

  public var userRange: Range<UInt64> { context.userRange }

  public mutating func authorizeChannel(_ name: UInt64) -> UInt32 {
    context.authorizeChannel(name)
  }

  public mutating func withCallPort(
    named: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Calls, inout Notifications, UInt64
    ) -> CallResult
  ) -> CallResult {
    var context = self.context
    guard
      let result = serialization.largeMessageSerialized({
        context.withCallPort(named: named, body)
      })
    else { return largeMessageSerializationFailure() }
    self.context = context
    return result
  }
}

/// Blocking `Channel.call` beneath the same ordering. Only the pieces that
/// pin memory, consume message pages, or release those pins are serialized.
/// `startCall` and `parkCaller` are deliberately passed through unchanged:
/// the first may direct-switch and the second may sleep, so neither may run
/// with the memory manager's sleeping mutex held. A large-message composition
/// uses a blocking context whose start prepares an eligible outbound capture
/// before its channel and scheduler boundary (`KernelServiceContext` does so;
/// `PrecapturedLargeBlockingChannelCallCaller` adds that boundary to a context
/// that does not).
public struct SerializedLargeBlockingChannelCallCaller<
  C: BlockingChannelCallCaller, S: LargeMessageSerialization
>: BlockingChannelCallCaller {
  public var context: C
  public let serialization: S

  public init(context: C, serialization: S) {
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
    context.startCall(channel: channel, parameters: parameters, deadline: deadline)
  }

  /// Never serialize the park. A successful start or collect has already
  /// established the memory ownership the wake consumes after the caller
  /// runs again.
  public mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    context.parkCaller(wait)
  }

  public mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    var context = self.context
    guard
      let result = serialization.largeMessageSerialized({
        context.collectCall(wait)
      })
    else { return .failed(code: 90, detail: 0) }
    self.context = context
    return result
  }

  public mutating func endCall(_ wait: BlockingCallWait) {
    var context = self.context
    guard
      serialization.largeMessageSerialized({
        context.endCall(wait)
      }) != nil
    else {
      preconditionFailure("large-message serialization lost before blocking-call cleanup")
    }
    self.context = context
  }
}
