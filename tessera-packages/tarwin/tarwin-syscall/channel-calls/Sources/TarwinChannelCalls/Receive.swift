import TarwinABI
import TarwinIPCChannels
import TarwinObject
import TarwinSyscall

/// Resolve the candidate pair in the caller's namespace and hold the pair
/// lock and caller's table writer lock in kernel order across the body.
public protocol ChannelNamespace {
  /// notify forwards object-signal mutations to the waiter registry; the
  /// implementation supplies it because the registry is kernel assembly
  /// state the providers never see. It runs under the pair lock.
  mutating func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult
}

/// Pin writable user pages, including COW resolution, before taking channel
/// or table locks. Invoke body once with disjoint nonfaulting kernel aliases,
/// or return nil without invoking it. Reject physical aliases as well as VA
/// overlap. An empty span needs no mapping.
public protocol ChannelUserOutput {
  var userRange: Range<UInt64> { get }
  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult?
}

func failure(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
  CallResult(status: syscallStatus(code, 1), detail: detail)
}

func span(_ address: UInt64, _ count: UInt64, within range: Range<UInt64>) -> Range<UInt64>? {
  if count == 0 { return 0..<0 }
  guard address != 0, range.contains(address), count <= range.upperBound - address else {
    return nil
  }
  return address..<(address + count)
}

enum ResolvedEnd {
  case denied(UInt32)
  case found(ChannelEnd)
}

// Invariant: `table` is locked by the namespace and keeps its own reference
// to the header for the whole lookup and grant drop.
func resolveEnd(
  _ name: UInt64, need: UInt64, pair: borrowing ChannelPair, table: borrowing HandleTable
) -> ResolvedEnd {
  switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: need) {
  case .invalidHandle: return .denied(2)
  case .wrongType: return .denied(3)
  case .accessDenied: return .denied(4)
  case .found(let grant):
    let end = unsafe pair.end(of: grant.header)
    // The locked table still owns the source reference.
    unsafe grant.drop { _ in preconditionFailure("lost locked channel reference") }
    guard let end else { return .denied(2) }
    return .found(end)
  }
}

func channelResult(_ result: ChannelStatus, size: ChannelSize = ChannelSize()) -> CallResult {
  switch result {
  case .ok: return CallResult(first: UInt64(size.bytes), second: UInt64(size.handles))
  case .bufferTooSmall(let bytes, _): return failure(7, detail: UInt64(bytes))
  case .shouldWait: return failure(24)
  case .peerClosed: return failure(27)
  case .handleLimit: return failure(33)
  case .outOfRange: return failure(6)
  case .invalidHandle: return failure(2)
  case .accessDenied: return failure(4)
  case .invalidArgument: return failure(1)
  case .transferFailed: return failure(90)
  }
}

public struct ChannelReceiveCalls<Space: ChannelNamespace, Memory: ChannelUserOutput>: CallProvider
{
  public var space: Space, memory: Memory
  public init(space: Space, memory: Memory) {
    self.space = space
    self.memory = memory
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

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it. Writable output
  // reaches the channel only as the memory boundary's pinned disjoint spans.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return failure(10) }
    guard words.count == Int(count) else { return failure(1) }
    let name = unsafe words[0]
    if number == TarwinCall.channelPeek { return unsafe Self.access(name, space: &space, output: nil) }
    // The kernel cannot write more than one legal whole message.
    let byteCount = min(unsafe words[2], 65536)
    let handlesAddress = unsafe words[3]
    let nameCount = min(unsafe words[4], 64)
    guard nameCount == 0 || handlesAddress & 7 == 0,
      let bytes = span(unsafe words[1], byteCount, within: memory.userRange),
      let names = span(handlesAddress, nameCount * 8, within: memory.userRange),
      !bytes.overlaps(names)
    else { return failure(1) }
    // §9.3.2: prove the channel's type and Read right before pinning or
    // resolving writable user pages. access resolves again under the locks.
    let preflight = unsafe space.withPair(named: name) { pair, table, notify in
      switch resolveEnd(name, need: 1 << 2, pair: pair, table: table) {
      case .denied(let code): return failure(code)
      case .found: return CallResult()
      }
    }
    guard preflight.status == 0 else { return preflight }
    return unsafe memory.withWritable(bytes: bytes, names: names) { b, h in
      guard b.count == Int(byteCount), h.count == Int(nameCount) else { return failure(1) }
      return unsafe Self.access(name, space: &space, output: (b, h))
    } ?? failure(1)
  }

  // Invariant: `output` is either absent or the pair of pinned disjoint
  // buffers whose capacities the caller checked; the pair lock and table
  // lock keep the endpoint and handle objects alive for the dequeue.
  private static func access(
    _ name: UInt64, space: inout Space,
    output: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>)?
  ) -> CallResult {
    unsafe space.withPair(named: name) { pair, table, notify in
      switch resolveEnd(name, need: 1 << 2, pair: pair, table: table) {
      case .denied(let code): return failure(code)
      case .found(let end):
        var size = ChannelSize()
        let result: ChannelStatus
        if let (bytes, names) = unsafe output {
          result = unsafe pair.receive(at: end, into: bytes, names: names, table: &table, size: &size, notify: notify)
        } else {
          result = pair.peek(at: end, size: &size)
        }
        return channelResult(result, size: size)
      }
    }
  }
}
