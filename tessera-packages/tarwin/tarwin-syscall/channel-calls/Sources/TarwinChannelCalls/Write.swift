import TarwinABI
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// Capture names in immutable kernel storage, then the payload, before
/// taking either lock. Never pass mutable user aliases. If names cannot be
/// captured, return nil before body; a later payload fault passes nil data.
/// A nil requested span means the caller already rejected the payload.
public protocol ChannelUserInput {
  var userRange: Range<UInt64> { get }
  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult?
}

/// Copy-only page-transfer boundary for compositions that have not yet wired
/// the memory manager. Its zero page size makes every payload ineligible for
/// the §16.1 copy-on-write path; it is not a conforming production transfer
/// owner for large aligned channel messages.
public struct ChannelWriteNoPageTransfers: ChannelPageTransfers {
  public var pageSize: UInt64 { 0 }
  public init() {}
  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .internalFailure
  }
  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  public mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

public struct ChannelWriteCalls<
  S: ChannelNamespace, M: ChannelUserInput, L: HandleRetirement,
  T: ChannelPageTransfers
>: CallProvider {
  public var space: S, memory: M, lifecycle: L, transfers: T
  public init(space: S, memory: M, lifecycle: L, transfers: T) {
    self.space = space
    self.memory = memory
    self.lifecycle = lifecycle
    self.transfers = transfers
  }
  public func argumentCount(for n: UInt64) -> UInt32? { n == TarwinCall.channelWrite ? 5 : nil }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }
  // Invariant: `words` holds exactly this call's five argument words,
  // checked before any word is read, so every index is inside it. Captured
  // names and bytes are immutable kernel memory made by the input boundary;
  // object headers stay alive through the locked table or channel pair for
  // the whole use, and retirement callbacks only enqueue their objects.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.channelWrite else { return failure(10) }
    guard words.count == 5 else { return failure(1) }
    let channel = unsafe words[0]
    let length = unsafe words[2]
    let count = unsafe words[4]
    guard count <= 64 else { return failure(6) }
    let handlesAddress = unsafe words[3]
    guard count == 0 || handlesAddress & 7 == 0,
      let names = span(handlesAddress, count * 8, within: memory.userRange)
    else { return failure(1) }
    let byteSpan = length <= 65536 ? span(unsafe words[1], length, within: memory.userRange) : nil
    let copyOnWrite = byteSpan != nil
      && channelCopyOnWriteEligible(
        address: unsafe words[1], byteCount: Int(length), pageSize: transfers.pageSize)
    // An eligible large payload must not be copied into immutable capture
    // storage first: §16.1 allows exactly one kernel-copy conversion, and the
    // copy-on-write path is zero payload copies into the circular buffer.
    let bytes = copyOnWrite ? nil : byteSpan
    // §9.3.2: prove the channel's type and Write right before copying user
    // memory. Resolve again under the pair/table locks before acting.
    let preflight = unsafe space.withPair(named: channel) { pair, table, notify in
      switch resolveEnd(channel, need: 1 << 3, pair: pair, table: table) {
      case .denied(let code): return failure(code)
      case .found: return CallResult()
      }
    }
    guard preflight.status == 0 else { return preflight }
    return unsafe memory.withCaptured(names: names, bytes: bytes) { handles, data in
      guard handles.count == Int(count) else { return failure(1) }
      return unsafe space.withPair(named: channel) { pair, table, notify in
        switch resolveEnd(channel, need: 1 << 3, pair: pair, table: table) {
        case .denied(let code): return failure(code)
        case .found(let end):
          for unsafe name in unsafe handles {
            switch table.reader.pinWithinEpoch(name, kind: 0, need: 2) {
            case .accessDenied: return failure(4)
            case .invalidHandle: return failure(2)
            case .wrongType: return failure(2)
            case .found(let grant):
              unsafe grant.drop { _ in preconditionFailure("lost locked transfer reference") }
            }
          }
          if copyOnWrite {
            return unsafe channelResult(
              pair.sendCopyOnWrite(
                from: end, address: words[1], byteCount: Int(length), names: handles,
                transfers: &transfers, table: &table,
                invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
                notify: notify))
          }
          if bytes != nil, let data = unsafe data, UInt64(data.count) == length {
            return unsafe channelResult(
              pair.send(
                from: end, data, names: handles, table: &table,
                invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
                notify: notify))
          }
          // Even a failed write consumes transferable handles, but never
          // part of an invalid list. moveForChannel rechecks duplicates.
          switch unsafe table.moveForChannel(
            handles, invalidate: { lifecycle.invalidate($0) },
            take: {
              (g: consuming ObjectGrant) in unsafe g.drop { unsafe lifecycle.retire($0) }
            })
          {
          case .allowed: return failure(length > 65536 ? 6 : 1)
          case .accessDenied: return failure(4)
          case .invalidHandle, .wrongType: return failure(2)
          }
        }
      }
    } ?? failure(1)
  }
}
