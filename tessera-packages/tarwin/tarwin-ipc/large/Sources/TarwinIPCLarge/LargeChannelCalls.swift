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
    if number == TarwinCall.channelWrite {
      guard words.count == 5 else { return CallResult(status: syscallStatus(1, 1)) }
      return unsafe invokeWrite(words: words)
    }

    var receive = self.receive
    guard
      let result = serialization.largeMessageSerialized({
        unsafe receive.invoke(number: number, words: words)
      })
    else { return largeMessageSerializationFailure() }
    self.receive = receive
    return result
  }

  /// `Channel.write` with the sleeping part of a §16.1 capture outside every
  /// object lock. The upstream provider deliberately captures at the queue's
  /// atomic commit point; this composition prepares exactly that capture
  /// first, after the Write-right preflight the system-call ordering rules
  /// require, then lets the provider consume it once under the channel lock.
  /// A refusal, close or full queue leaves the preparation to
  /// `largeMessageWithPrecapture`, which releases it after the operation
  /// rather than while the caller is inside the channel commit.
  private mutating func invokeWrite(words: UnsafeBufferPointer<UInt64>) -> CallResult {
    var write = self.write

    // Keep the upstream wire refusal order before the extra preflight: the
    // handle-count and user-span checks are arithmetic only, while anything
    // that can read or revoke payload bytes waits until after Write rights
    // are proved. A bad byte span is not captured here; ChannelWriteCalls
    // applies its exact failed-write handle-consumption rule below.
    let length = unsafe words[2]
    let handleCount = unsafe words[4]
    guard handleCount <= 64 else {
      self.write = write
      return CallResult(status: syscallStatus(6, 1))
    }
    guard handleCount == 0 || (unsafe words[3]) & 7 == 0,
      largeChannelSpan(
        unsafe words[3], handleCount * 8, within: write.memory.userRange) != nil
    else {
      self.write = write
      return CallResult(status: syscallStatus(1, 1))
    }
    let byteSpan = length <= 65_536
      ? largeChannelSpan(unsafe words[1], length, within: write.memory.userRange)
      : nil

    // §9.3.2: prove the object and its Write right before the capture reads
    // or revokes user memory. ChannelWriteCalls repeats the resolution under
    // the table lock before moving anything; this first resolution is the
    // authorization boundary only, so a close racing it cannot consume the
    // prepared capture: the second resolution fails and the capture is
    // released unused.
    var authorizationSpace = write.space
    let preflight = unsafe authorizationSpace.withPair(named: unsafe words[0]) { pair, table, _ in
      switch largeResolveEnd(unsafe words[0], need: TarwinRights.write, pair: pair, table: table) {
      case .denied(let code): return CallResult(status: syscallStatus(code, 1))
      case .found: return CallResult()
      }
    }
    write.space = authorizationSpace
    guard preflight.status == 0 else {
      self.write = write
      return preflight
    }

    // The provider rejects an over-limit count before asking for a capture,
    // so the conversion here is only a prefilter for the preparatory path. A
    // span already rejected above is ineligible rather than pre-faulted here.
    let byteCount = byteSpan != nil && length <= UInt64(Int.max) ? Int(length) : 0
    var transfers = write.transfers
    let result = largeMessageWithPrecapture(
      address: unsafe words[1], byteCount: byteCount,
      transfers: &transfers, serialization: serialization
    ) { prepared in
      var preparedWrite = ChannelWriteCalls<
        Space, Input, Lifecycle, LargeMessagePrecapturedTransfers<Transfers>
      >(
        space: write.space, memory: write.memory, lifecycle: write.lifecycle,
        transfers: prepared)
      let outcome: CallResult
      if let serialized = serialization.largeMessageSerialized({
        unsafe preparedWrite.invoke(number: TarwinCall.channelWrite, words: words)
      }) {
        outcome = serialized
      } else {
        outcome = largeMessageSerializationFailure()
      }
      prepared = preparedWrite.transfers
      write.space = preparedWrite.space
      write.memory = preparedWrite.memory
      write.lifecycle = preparedWrite.lifecycle
      return outcome
    }
    write.transfers = transfers
    self.write = write
    return result
  }
}
