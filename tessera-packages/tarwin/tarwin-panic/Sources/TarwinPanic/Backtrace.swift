// Tarwin §28.4: backtraces for the panic record. The walker follows frame
// records and never reads outside the stacks it is given, so a corrupted
// frame chain ends the backtrace instead of faulting inside the panic path.

/// Where a frame record sits relative to the frame pointer.
public enum FrameRecordLayout: Sendable, Equatable {
  /// aarch64 and x64: the caller's frame pointer at `fp`, the return address
  /// at `fp + 8`.
  case atFramePointer
  /// rv64: the caller's frame pointer at `fp - 16`, the return address at
  /// `fp - 8`.
  case belowFramePointer
}

/// One kernel stack, as the half-open address range `[low, high)`.
public struct StackBounds: Sendable, Equatable {
  public let low: UInt64
  public let high: UInt64
  @_semantics("tarwin.context.any")
  public init?(low: UInt64, high: UInt64) {
    guard low < high, low & 7 == 0, high & 7 == 0 else { return nil }
    self.low = low
    self.high = high
  }
  @_semantics("tarwin.context.any")
  func holdsRecord(at address: UInt64) -> Bool {
    // A stack smaller than one record is valid input to `init` (it is only
    // required to be a non-empty aligned range), so the end test must not
    // subtract below zero.
    address >= low && address <= high && high - address >= 16 && address & 7 == 0
  }
}

public struct BacktraceResult: Sendable, Equatable {
  /// Return addresses emitted, including the starting program counter.
  public let frames: Int
  /// True when the walk ended because `limit` was reached or `emit` refused
  /// a frame, rather than at the end of the chain.
  public let truncated: Bool
}

/// Walk a frame-pointer chain starting at `pc` and `framePointer`.
///
/// `stack` is the stack the CPU was running on. `interrupted`, when given, is
/// the thread stack an interrupt or exception left: the chain may cross to it
/// once and never back. Inside one stack every caller's frame must lie
/// strictly above its callee's, which bounds the walk by the stack size.
/// `read` is called only for addresses inside one of the two stacks.
/// `strip` removes pointer-authentication bits from a return address.
@_semantics("tarwin.context.any")
public func walkFrames(
  pc: UInt64, framePointer: UInt64, stack: StackBounds, interrupted: StackBounds? = nil,
  layout: FrameRecordLayout, limit: Int, strip: (UInt64) -> UInt64 = { $0 },
  read: (UInt64) -> UInt64, emit: (UInt64) -> Bool
) -> BacktraceResult {
  guard limit > 0 else { return BacktraceResult(frames: 0, truncated: true) }
  guard emit(pc) else { return BacktraceResult(frames: 0, truncated: true) }
  var frames = 1
  @_semantics("tarwin.context.any")
  func recordAddress(_ fp: UInt64) -> UInt64? {
    switch layout {
    case .atFramePointer: return fp
    case .belowFramePointer: return fp >= 16 ? fp - 16 : nil
    }
  }
  var current = stack
  var crossed = interrupted == nil
  var fp = framePointer
  guard var record = recordAddress(fp) else { return BacktraceResult(frames: 1, truncated: false) }
  if !current.holdsRecord(at: record) {
    guard let other = interrupted, other.holdsRecord(at: record) else {
      return BacktraceResult(frames: 1, truncated: false)
    }
    current = other
    crossed = true
  }
  while true {
    let next = read(record)
    let returnAddress = strip(read(record + 8))
    guard returnAddress != 0 else { return BacktraceResult(frames: frames, truncated: false) }
    if frames == limit { return BacktraceResult(frames: frames, truncated: true) }
    guard emit(returnAddress) else { return BacktraceResult(frames: frames, truncated: true) }
    frames += 1
    guard let nextRecord = recordAddress(next) else {
      return BacktraceResult(frames: frames, truncated: false)
    }
    if next > fp && current.holdsRecord(at: nextRecord) {
      // A caller's frame lies strictly above its callee's.
    } else if !crossed, let other = interrupted, other.holdsRecord(at: nextRecord) {
      // The single legal crossing: from the interrupt stack to the stack it
      // interrupted.
      current = other
      crossed = true
    } else {
      // The end of the chain, a loop or a damaged frame.
      return BacktraceResult(frames: frames, truncated: false)
    }
    fp = next
    record = nextRecord
  }
}
