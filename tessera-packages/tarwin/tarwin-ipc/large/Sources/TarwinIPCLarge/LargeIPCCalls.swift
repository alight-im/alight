import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// The complete channel-call surface of a native large-message composition:
/// `Channel.write`, `Channel.read`, `Channel.peek` and both forms of
/// `Channel.call`, with one memory-serialization edge shared by the byte
/// provider and the transfer-aware call submission/collection pieces.
///
/// This type is composition glue, not another channel implementation. The
/// write side decides between the kernel-copy and §16.1 copy-on-write paths;
/// asynchronous call submission is serialized as one nonblocking piece; the
/// blocking form serializes start, collect and end but never the park. The
/// contexts retain their own state across the invoke: a context whose
/// backing is value state is written back after the call exactly as it would
/// be if the unwrapped providers had been invoked.
public struct LargeIPCCalls<
  Space: ChannelNamespace,
  Input: ChannelUserInput,
  Output: ChannelUserOutput,
  Lifecycle: HandleRetirement,
  Transfers: ChannelPageTransfers,
  Serialization: LargeMessageSerialization,
  Async: ChannelCallCaller,
  Blocking: BlockingChannelCallCaller
>: CallProvider {
  public var bytes: LargeChannelCalls<Space, Input, Output, Lifecycle, Transfers, Serialization>
  public var asynchronous: Async
  public var blocking: Blocking
  public let serialization: Serialization

  public init(
    bytes: LargeChannelCalls<Space, Input, Output, Lifecycle, Transfers, Serialization>,
    asynchronous: Async, blocking: Blocking, serialization: Serialization
  ) {
    self.bytes = bytes
    self.asynchronous = asynchronous
    self.blocking = blocking
    self.serialization = serialization
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.channelWrite, TarwinCall.channelRead, TarwinCall.channelPeek:
      return bytes.argumentCount(for: number)
    case TarwinCall.channelCall:
      return 12
    default:
      return nil
    }
  }

  /// `Channel.call` is the one composed surface with an Appendix A.3
  /// argument tail. Copy that immutable block through the same user-input
  /// boundary a request uses, before the invocation can take an object lock.
  /// This is only the dispatcher's argument gather: it is not a message
  /// capture and therefore is not part of the large-message serialization.
  /// The span rule is the syscall tail rule exactly, not a channel-buffer rule.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard !destination.isEmpty else { return true }
    guard destination.count <= Int(UInt64.max / 8), address & 7 == 0 else { return false }
    let byteCount = UInt64(destination.count) * 8
    var memory = bytes.write.memory
    guard syscallTailInRange(
      address, byteCount, memory.userRange.lowerBound, memory.userRange.upperBound)
    else { return false }
    let range = address..<(address + byteCount)
    var copied = false
    let captured = unsafe memory.withCaptured(names: range, bytes: nil) { words, _ in
      guard words.count == destination.count else {
        return CallResult(status: syscallStatus(1, 1))
      }
      for index in destination.indices { unsafe destination[index] = words[index] }
      copied = true
      return CallResult()
    }
    bytes.write.memory = memory
    return captured != nil && copied
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if number != TarwinCall.channelCall {
      return unsafe bytes.invoke(number: number, words: words)
    }
    guard words.count == 12 else {
      return CallResult(status: syscallStatus(1, 1))
    }

    var asynchronous = SerializedLargeChannelCallCaller(
      context: self.asynchronous, serialization: serialization)
    var blocking = SerializedLargeBlockingChannelCallCaller(
      context: self.blocking, serialization: serialization)
    var calls = ChannelCalls(asynchronous: asynchronous, blocking: blocking)
    let result = unsafe calls.invoke(number: number, words: words)

    // The wrappers are values so the mutation of a value-backed production
    // context is not lost inside this one invoke. Both wrappers expose the
    // context they advanced; write both back regardless of which form the
    // port word selected.
    asynchronous = calls.asynchronous.context
    blocking = calls.blocking.split.context
    self.asynchronous = asynchronous.context
    self.blocking = blocking.context
    return result
  }
}
