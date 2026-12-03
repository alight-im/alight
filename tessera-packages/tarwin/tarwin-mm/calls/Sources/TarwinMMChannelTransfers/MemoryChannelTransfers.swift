import TarwinIPCChannels
import TarwinMM
import TarwinMMCalls

/// The memory manager's side of the channel page-transfer boundary (§16.1):
/// a channel captures, reads and releases large page-aligned messages through
/// `MemoryMessageCaptures`. The channel calls these under its own lock, and
/// they take the memory composition's serialization through `C`; nothing
/// here calls back into a channel.
public struct MemoryChannelTransfers<C: MemoryCallContext>: ChannelPageTransfers {
  public var captures: MemoryMessageCaptures<C>

  public init(context: C, table: UnsafeMutablePointer<MessageCaptureTable>) {
    captures = MemoryMessageCaptures(context: context, table: table)
  }

  public var pageSize: UInt64 { captures.pageSize }

  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    switch captures.capture(address: address, byteCount: byteCount) {
    case .captured(let token): .captured(token)
    case .invalidUser: .invalidUser
    case .internalFailure: .internalFailure
    }
  }

  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    captures.read(token, byteCount: byteCount, into: output)
  }

  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    captures.release(token)
  }
}
