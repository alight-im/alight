import TarwinABI
import TarwinSyscall

/// Serialization boundary of the memory manager beneath large channel
/// messages. The implementation is the memory composition's sleeping,
/// reentrant mutex in a production kernel; tests can supply a witness.
///
/// The lock is taken before a handle-table or channel lock. Channel write,
/// read, close settlement and nonblocking asynchronous-call work never sleep
/// inside it. It is deliberately not held across `parkCaller`,
/// `Service.receive`'s parked wait, or a direct switch: the pieces of those
/// operations that touch message captures are serialized separately by the
/// composition that wires them.
public protocol LargeMessageSerialization: ~Copyable {
  func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R?
}

/// Internal error of a system call whose memory serialization boundary is
/// unavailable (for example an entry context with no schedulable owner).
func largeMessageSerializationFailure() -> CallResult {
  CallResult(status: syscallStatus(90, 1))
}

/// Serialize one nonblocking piece of IPC work. Nil is the memory
/// composition's refusal, never a partially run body.
public func largeMessagesSerialized<R: ~Copyable, S: LargeMessageSerialization>(
  over serialization: borrowing S, _ body: () -> R
) -> R? {
  serialization.largeMessageSerialized(body)
}

/// A call-provider adapter for IPC providers whose whole invocation is
/// nonblocking once user output has been pinned: `Channel.write`,
/// `Channel.read`, `Channel.peek`, asynchronous `Channel.call`, ring turns,
/// port work and close settlement. It enters the memory serialization before
/// the provider can take handle-table or channel spin locks, so the memory
/// manager's sleeping mutex is never acquired inside them.
///
/// Do not wrap a provider invocation that itself parks the caller. Use the
/// split blocking-call boundary and wrap `startCall`, `collectCall` and
/// `endCall`, never `parkCaller`.
public struct SerializedLargeMessageProvider<
  P: CallProvider, S: LargeMessageSerialization
>: CallProvider {
  public var provider: P
  public let serialization: S

  public init(provider: P, serialization: S) {
    self.provider = provider
    self.serialization = serialization
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    provider.argumentCount(for: number)
  }

  /// Argument-tail copies happen before the provider's object locks and do
  /// not touch message captures. They remain the provider's own
  /// fault-recoverable user copies.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe provider.copyUserWords(from: address, into: destination)
  }

  public mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe provider.copyUserWords(number: number, from: address, into: destination)
  }

  @_semantics("tarwin.context.sleepable")
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard
      let result = serialization.largeMessageSerialized({
        unsafe provider.invoke(number: number, words: words)
      })
    else { return largeMessageSerializationFailure() }
    return result
  }
}
