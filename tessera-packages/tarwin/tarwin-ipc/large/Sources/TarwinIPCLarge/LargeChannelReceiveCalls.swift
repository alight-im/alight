import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinSyscall

@inline(__always)
private func largeChannelFailure(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
  CallResult(status: syscallStatus(code, 1), detail: detail)
}

@inline(__always)
func largeChannelSpan(
  _ address: UInt64, _ count: UInt64, within range: Range<UInt64>
) -> Range<UInt64>? {
  if count == 0 { return 0..<0 }
  guard address != 0, range.contains(address), count <= range.upperBound - address else {
    return nil
  }
  return address..<(address + count)
}

enum LargeResolvedEnd {
  case denied(UInt32)
  case found(ChannelEnd)
}

// Invariant: `table` is locked by the namespace and keeps its own reference
// to the header for the whole use.
func largeResolveEnd(
  _ name: UInt64, need: UInt64, pair: borrowing ChannelPair, table: borrowing HandleTable
) -> LargeResolvedEnd {
  switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: need) {
  case .invalidHandle: return .denied(2)
  case .wrongType: return .denied(3)
  case .accessDenied: return .denied(4)
  case .found(let grant):
    let end = unsafe pair.end(of: grant.header)
    unsafe grant.drop { _ in preconditionFailure("lost locked channel reference") }
    guard let end else { return .denied(2) }
    return .found(end)
  }
}

private func largeChannelResult(
  _ result: ChannelStatus, size: ChannelSize = ChannelSize()
) -> CallResult {
  switch result {
  case .ok: return CallResult(first: UInt64(size.bytes), second: UInt64(size.handles))
  case .bufferTooSmall(let bytes, _): return largeChannelFailure(7, detail: UInt64(bytes))
  case .shouldWait: return largeChannelFailure(24)
  case .peerClosed: return largeChannelFailure(27)
  case .handleLimit: return largeChannelFailure(33)
  case .outOfRange: return largeChannelFailure(6)
  case .invalidHandle: return largeChannelFailure(2)
  case .accessDenied: return largeChannelFailure(4)
  case .invalidArgument: return largeChannelFailure(1)
  case .transferFailed: return largeChannelFailure(90)
  }
}

/// `Channel.read` and `Channel.peek` for a composition that enables §16.1
/// copy-on-write payloads. The upstream copy-only receive provider cannot
/// dequeue such a payload: its compatibility path has no transfer owner.
/// This provider is otherwise the same wire boundary and the same ordering:
/// authorize the channel, pin writable user output outside the channel and
/// handle-table locks, then dequeue the whole message under them.
///
/// Use it through `SerializedLargeMessageProvider` (or another edge that
/// enters `LargeMessageSerialization` first) in a production kernel. Reading
/// or releasing a capture is memory-composition work even though it happens
/// under the channel lock.
public struct LargeChannelReceiveCalls<
  Space: ChannelNamespace, Memory: ChannelUserOutput, Transfers: ChannelPageTransfers
>: CallProvider {
  public var space: Space
  public var memory: Memory
  public var transfers: Transfers

  public init(space: Space, memory: Memory, transfers: Transfers) {
    self.space = space
    self.memory = memory
    self.transfers = transfers
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.channelPeek: return 1
    case TarwinCall.channelRead: return 5
    default: return nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return largeChannelFailure(10) }
    guard words.count == Int(count) else { return largeChannelFailure(1) }
    let name = unsafe words[0]
    if number == TarwinCall.channelPeek { return unsafe access(name, output: nil) }

    // The kernel cannot write more than one legal whole message.
    let byteCount = min(unsafe words[2], 65_536)
    let handlesAddress = unsafe words[3]
    let nameCount = min(unsafe words[4], 64)
    guard nameCount == 0 || handlesAddress & 7 == 0,
      let bytes = unsafe largeChannelSpan(words[1], byteCount, within: memory.userRange),
      let names = largeChannelSpan(handlesAddress, nameCount * 8, within: memory.userRange),
      !bytes.overlaps(names)
    else { return largeChannelFailure(1) }

    // §9.3.2: prove the channel's type and Read right before pinning or
    // resolving writable user pages. access resolves again under the locks.
    let preflight = unsafe space.withPair(named: name) { pair, table, notify in
      switch largeResolveEnd(name, need: TarwinRights.read, pair: pair, table: table) {
      case .denied(let code): return largeChannelFailure(code)
      case .found: return CallResult()
      }
    }
    guard preflight.status == 0 else { return preflight }
    var input = memory
    let result = unsafe input.withWritable(bytes: bytes, names: names) { output, outputNames in
      guard output.count == Int(byteCount), outputNames.count == Int(nameCount) else {
        return largeChannelFailure(1)
      }
      return unsafe access(name, output: (output, outputNames))
    } ?? largeChannelFailure(1)
    // Output pinning can be value state as well as fixed kernel storage:
    // the memory owner is advanced by the pin/reversal attempt even when the
    // operation fails, and dropping that mutation would desynchronize every
    // later invocation that copies this provider from a canonical context.
    memory = input
    return result
  }

  private mutating func access(
    _ name: UInt64,
    output: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>)?
  ) -> CallResult {
    unsafe space.withPair(named: name) { pair, table, notify in
      switch largeResolveEnd(name, need: TarwinRights.read, pair: pair, table: table) {
      case .denied(let code): return largeChannelFailure(code)
      case .found(let end):
        var size = ChannelSize()
        let result: ChannelStatus
        if let (bytes, names) = unsafe output {
          result = unsafe pair.receive(
            at: end, into: bytes, names: names, table: &table, size: &size,
            transfers: &transfers, notify: notify)
        } else {
          result = pair.peek(at: end, size: &size)
        }
        return largeChannelResult(result, size: size)
      }
    }
  }
}
