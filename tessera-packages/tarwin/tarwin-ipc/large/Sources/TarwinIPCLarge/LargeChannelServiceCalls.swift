import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// A context whose activation user-memory owner can be exchanged around one
/// IPC operation. Production service contexts store the joined immutable
/// input/pinned output lease as a value; conforming to this protocol is a
/// composition declaration, not a second memory owner.
public protocol LargeMessageMemoryCarrier {
  associatedtype Memory: ChannelUserInput & ChannelUserOutput
  var memory: Memory { get set }
}

/// Deferred close-settlement edge of a complete large-message IPC context.
/// Byte-channel, creation and handle leaf operations run with this edge
/// suppressed; the complete provider invokes it only after the leaf, outside
/// any memory serialization the leaf used. Implementations serialize the capture
/// work inside settlement itself, never across a scheduler switch.
public protocol LargeChannelSettlementContext {
  /// Settle channel closes deferred by the leaf operation, returning how many
  /// were completed. Zero also means the memory serialization edge refused.
  mutating func settleLargeChannelCloses() -> Int
}

/// The complete channel, synchronous-service and handle surface of one
/// native large-message activation.
///
/// These calls share one kernel context in production: a byte-channel
/// operation can close or transfer handles, a handle close can tear down a
/// service, and a synchronous call can donate the caller into the service
/// half. Registering the upstream leaf providers independently copies the
/// context into each registration. That composition is correct only while
/// the context is a pure handle to pinned shared state; it loses mutations
/// of a value-backed context and of its value-backed transfer owner. This
/// provider keeps the canonical context, transfer owner and activation
/// memory owner in one place, dispatches through the production leaf
/// validators for exact wire behavior and writes back every piece the
/// invoked half advanced before returning.
///
/// The provider deliberately has no memory mutex of its own around service,
/// blocking-call, creation or handle operations. Byte pieces keep the
/// serialization rules of `LargeChannelCalls`, asynchronous calls keep those
/// of `SerializedLargeChannelCallCaller`, and creation/handle close
/// settlement is deferred until after the leaf because the settlement can
/// reach the scheduler boundary; a synchronous service operation may
/// park or direct-switch and must be serialized only by its context at the
/// exact memory-work edges. `memory` is the joined activation input/output
/// lease, so Channel.call's argument-tail gather and Channel.write's immutable
/// capture use the same user-memory boundary as Channel.read's pinned output.
public struct LargeChannelServiceCalls<
  Async: ChannelCallCaller,
  C: ChannelCreateContext & ChannelNamespace & HandleCallContext & BlockingChannelCallCaller
    & ServiceReceiveContext & ServiceReplyContext & LargeMessageTransferCarrier
    & LargeMessageMemoryCarrier & LargeChannelSettlementContext,
  Memory: ChannelUserInput & ChannelUserOutput,
  Serialization: LargeMessageSerialization
>: CallProvider where C.Memory == Memory {
  public var asynchronous: Async
  public var context: C
  public var memory: Memory
  public var lifecycle: C.Retirement
  public let serialization: Serialization

  /// `lifecycle` is the same retirement stream `context` uses for handle
  /// operations, made once for the activation because the byte-channel leaf
  /// provider takes it as a separate value. The initial memory owner is the
  /// context's own value by construction; later invocation and argument-tail
  /// writebacks keep those two names of the canonical owner equal.
  public init(
    asynchronous: Async, context: C, lifecycle: C.Retirement,
    serialization: Serialization
  ) {
    self.asynchronous = asynchronous
    self.context = context
    self.memory = context.memory
    self.lifecycle = lifecycle
    self.serialization = serialization
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.channelCreate:
      return 0
    case TarwinCall.channelWrite, TarwinCall.channelRead:
      return 5
    case TarwinCall.channelPeek:
      return 1
    case TarwinCall.channelCall:
      return 12
    case TarwinCall.serviceReceive, TarwinCall.serviceReply:
      return 6
    case TarwinCall.handleClose:
      return 1
    case TarwinCall.handleCloseMany, TarwinCall.handleDuplicate, TarwinCall.handleInfo,
      TarwinCall.handleReplace:
      return 2
    default:
      return nil
    }
  }

  /// Copy a Channel.call tail through the activation's immutable user-input
  /// boundary. This legacy hook is sufficient when this provider is the leaf
  /// handed to dispatch; composed routers use the number-aware hook below.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    var memory = self.memory
    // Invariant: `destination` is the dispatcher's kernel scratch, handed on;
    // the immutable-input boundary reads `address` only as user memory.
    let copied = unsafe memory.copyUserWordsThroughImmutableInput(
      from: address, into: destination)
    self.memory = memory
    self.context.memory = memory
    return copied
  }

  /// Only Channel.call consumes the dispatcher's user-memory argument tail.
  /// Handle operations perform their own fault-recoverable copies inside
  /// `HandleCalls` after validating their register-carried arguments; copying
  /// a tail for a call with no tail would incorrectly extend the wire ABI.
  public mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard number == TarwinCall.channelCall else { return false }
    return unsafe copyUserWords(from: address, into: destination)
  }

  // Invariant: `words` holds exactly the count `argumentCount` published for
  // `number`; every leaf invoked here validates that wire shape again before
  // dereferencing a word or an object named by one.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.channelCreate:
      var provider = ChannelCreateCalls(context: context)
      // Creation touches no message memory. Its close settlement is deferred
      // and serializes only its own capture piece, so this leaf needs no
      // memory serialization at all.
      let result = unsafe provider.invoke(number: number, words: words)
      context = provider.context
      _ = context.settleLargeChannelCloses()
      memory = context.memory
      return result

    case TarwinCall.channelWrite, TarwinCall.channelRead, TarwinCall.channelPeek:
      return unsafe invokeBytes(number: number, words: words)

    case TarwinCall.channelCall, TarwinCall.serviceReceive, TarwinCall.serviceReply:
      var provider = LargeCallServiceCalls(
        asynchronous: asynchronous, context: context, serialization: serialization,
        input: memory)
      let result = unsafe provider.invoke(number: number, words: words)
      asynchronous = provider.asynchronous
      context = provider.context
      // `LargeCallServiceCalls.invoke` does not consume its input owner; the
      // dispatcher tail gather is the separate copy hook. The memory mutations
      // made inside service operations are therefore the context's canonical
      // memory value, and this surface republishes that exact owner.
      memory = context.memory
      return result

    case TarwinCall.handleClose, TarwinCall.handleCloseMany, TarwinCall.handleDuplicate,
      TarwinCall.handleInfo, TarwinCall.handleReplace:
      var provider = HandleCalls(context: context)
      // User copies happen outside handle-table locks and object close only
      // enqueues channel settlement; neither touches message memory. Close
      // settlement is deferred and serializes only its own capture piece, so
      // this leaf needs no memory serialization at all.
      let result = unsafe provider.invoke(number: number, words: words)
      context = provider.context
      _ = context.settleLargeChannelCloses()
      memory = context.memory
      return result

    default:
      return CallResult(status: syscallStatus(10, 1))
    }
  }

  /// Run one byte-channel invocation through the transfer-aware leaf
  /// providers, starting both halves from the canonical context. Exactly one
  /// half is selected by the call number; only that half's advanced context,
  /// memory owner, transfer owner and retirement stream are written back.
  /// Constructing the other half costs no object or memory operation.
  private mutating func invokeBytes(
    number: UInt64, words: UnsafeBufferPointer<UInt64>
  ) -> CallResult {
    var provider = LargeChannelCalls(
      write: ChannelWriteCalls(
        space: context, memory: memory, lifecycle: lifecycle, transfers: context.transfers),
      receive: LargeChannelReceiveCalls(
        space: context, memory: memory, transfers: context.transfers),
      serialization: serialization)
    let result = unsafe provider.invoke(number: number, words: words)

    if number == TarwinCall.channelWrite {
      context = provider.write.space
      context.transfers = provider.write.transfers
      context.memory = provider.write.memory
      memory = context.memory
      lifecycle = provider.write.lifecycle
    } else {
      context = provider.receive.space
      context.transfers = provider.receive.transfers
      context.memory = provider.receive.memory
      memory = context.memory
    }
    _ = context.settleLargeChannelCloses()
    memory = context.memory
    return result
  }
}
