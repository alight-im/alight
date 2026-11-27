import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// The complete nonblocking channel byte path of Tarwin §16.1 in a native
/// memory composition: `Channel.write`, `Channel.read` and `Channel.peek`,
/// with the write side's copy-on-write capture owner and the transfer-aware
/// receive side sharing the memory serialization edge.
///
/// This provider is deliberately separate from the blocking call path. Every
/// invocation here is nonblocking once its user input or output has been
/// pinned, so the memory mutex can surround the whole invocation. It never
/// surrounds `Channel.call`'s park or `Service.receive`'s wait.
public struct LargeChannelCalls<
  Space: ChannelNamespace,
  Input: ChannelUserInput,
  Output: ChannelUserOutput,
  Lifecycle: HandleRetirement,
  Transfers: ChannelPageTransfers,
  Serialization: LargeMessageSerialization
>: CallProvider {
  public var write: ChannelWriteCalls<Space, Input, Lifecycle, Transfers>
  public var receive: LargeChannelReceiveCalls<Space, Output, Transfers>
  public let serialization: Serialization

  public init(
    write: ChannelWriteCalls<Space, Input, Lifecycle, Transfers>,
    receive: LargeChannelReceiveCalls<Space, Output, Transfers>,
    serialization: Serialization
  ) {
    self.write = write
    self.receive = receive
    self.serialization = serialization
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.channelWrite: return 5
    case TarwinCall.channelRead: return 5
    case TarwinCall.channelPeek: return 1
    default: return nil
    }
  }

  /// Neither channel provider copies an argument tail; the hook fails closed
  /// rather than reading user memory outside the memory serialization.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else {
      return CallResult(status: syscallStatus(10, 1))
    }
    var write = self.write
    var receive = self.receive
    guard
      let result = serialization.largeMessageSerialized({
        if number == TarwinCall.channelWrite {
          return unsafe write.invoke(number: number, words: words)
        }
        return unsafe receive.invoke(number: number, words: words)
      })
    else { return largeMessageSerializationFailure() }
    self.write = write
    self.receive = receive
    return result
  }
}
