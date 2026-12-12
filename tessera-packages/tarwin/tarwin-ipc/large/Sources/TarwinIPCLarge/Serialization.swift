import TarwinABI
import TarwinSyscall

/// Serialization boundary of the memory manager beneath large channel
/// messages. The implementation is the memory composition's sleeping,
/// reentrant mutex in a production kernel; tests can supply a witness.
///
/// The lock is taken before a handle-table or channel lock when the piece
/// about to run can touch message memory beneath them. Channel write, read,
/// close-settlement capture work and nonblocking asynchronous-call work never
/// sleep inside it. It is deliberately not held across `parkCaller`,
/// `Service.receive`'s parked wait, or a direct switch: the pieces of those
/// operations that touch message captures are serialized separately by the
/// composition that wires them. In particular a service close settlement is
/// split out of the byte/create/handle leaf and entered only after that leaf's
/// serialization is released, because cancelling a donated call can make the
/// scheduler boundary switch threads when the settlement body returns.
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
/// nonblocking once user output has been pinned and whose context does not
/// direct-switch behind the provider's back: `Channel.write`,
/// `Channel.read`, `Channel.peek`, asynchronous `Channel.call`, ring turns and
/// port work. It enters the memory serialization before the provider can take
/// handle-table or channel spin locks, so the memory manager's sleeping mutex
/// is never acquired inside them. A context that defers service close
/// settlement keeps this property; a context that settles inside the leaf does
/// not, because settlement can cancel a donation and reach the scheduler
/// boundary.
///
/// Do not wrap a provider invocation that itself parks or direct-switches the
/// caller. Blocking Channel.call passes its start and park through unchanged
/// and serializes only collection and cleanup; Service.receive/reply likewise
/// serialize their exact capture edges rather than the operation.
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
