/// TVISA §8.6 frame-record layout. All Tarwin targets use a downward-growing
/// stack, so a valid chain is strictly ascending as it unwinds toward callers.
public enum FramePointerLayout: Equatable, Sendable {
  /// aarch64 x29 and x64 rbp point at their two-word frame record:
  /// saved frame pointer at +0 and return address at +8.
  case recordAtPointer
  /// rv64 s0 is the canonical frame address (the stack pointer at entry):
  /// saved frame pointer at -16 and return address at -8.
  case canonicalFrameAddress

  @_semantics("tarwin.context.any")
  fileprivate func recordRange(framePointer: UInt64) -> Range<UInt64>? {
    switch self {
    case .recordAtPointer:
      guard framePointer <= UInt64.max - 16 else { return nil }
      return framePointer..<(framePointer + 16)
    case .canonicalFrameAddress:
      guard framePointer >= 16 else { return nil }
      return (framePointer - 16)..<framePointer
    }
  }

  @_semantics("tarwin.context.any")
  fileprivate func slots(framePointer: UInt64) -> (previous: UInt64, returnAddress: UInt64) {
    switch self {
    case .recordAtPointer:
      (previous: framePointer, returnAddress: framePointer + 8)
    case .canonicalFrameAddress:
      (previous: framePointer - 16, returnAddress: framePointer - 8)
    }
  }
}

public enum FrameBacktraceEnd: Equatable, Sendable {
  /// A zero saved frame pointer ended the chain after the last valid frame.
  case clean
  /// The fault-recoverable user read failed for the next frame-record word.
  case readFault
  /// The chain was unaligned, outside user memory, wrapped or non-monotonic.
  case malformedChain
  /// The return word failed architectural decoding/authentication or was not a
  /// nonzero address in user space.
  case invalidReturnAddress
  /// The caller-supplied output filled. The collected prefix remains exact;
  /// this case exists because silent truncation would falsify crash evidence.
  case capacity
}

public struct FrameBacktrace: Equatable, Sendable {
  public let count: Int
  public let end: FrameBacktraceEnd
  @_semantics("tarwin.context.any")
  public init(count: Int, end: FrameBacktraceEnd) {
    self.count = count
    self.end = end
  }
  public var complete: Bool {
    @_semantics("tarwin.context.any") get { end == .clean }
  }
}

@_semantics("tarwin.context.any")
private func userContains(bytes range: Range<UInt64>, userRange: Range<UInt64>) -> Bool {
  range.lowerBound >= userRange.lowerBound && range.upperBound <= userRange.upperBound
    && range.lowerBound < range.upperBound
}

/// Collect caller PCs from a frame-pointer chain without allocation or direct
/// kernel dereference of user memory. `load` must be the memory layer's
/// fault-recoverable 64-bit user read (with user permissions applied); it
/// returns nil on any fault. `decodeReturn` is the architecture layer's return
/// authentication/canonicalization step and returns nil when authentication
/// fails. x64 and rv64 normally pass the identity after canonical checks.
///
/// The output receives a validated prefix. Collection stops at the first
/// malformed or unreadable link because following attacker-controlled memory
/// further would manufacture evidence rather than report it.
// Invariant: `count` was just checked to be below `output.count`, the
// caller's writable buffer.
@_semantics("tarwin.context.any")
public func collectFramePointerBacktrace(
  layout: FramePointerLayout,
  initialFramePointer: UInt64,
  userRange: Range<UInt64>,
  into output: UnsafeMutableBufferPointer<UInt64>,
  load: (UInt64) -> UInt64?,
  decodeReturn: (UInt64) -> UInt64?
) -> FrameBacktrace {
  var framePointer = initialFramePointer
  var count = 0

  while framePointer != 0 {
    if count == output.count { return FrameBacktrace(count: count, end: .capacity) }
    guard framePointer & 7 == 0,
      let recordBytes = layout.recordRange(framePointer: framePointer),
      userContains(bytes: recordBytes, userRange: userRange)
    else { return FrameBacktrace(count: count, end: .malformedChain) }

    let slots = layout.slots(framePointer: framePointer)
    guard let previous = load(slots.previous), let rawReturn = load(slots.returnAddress)
    else { return FrameBacktrace(count: count, end: .readFault) }

    // A zero link is the chain terminator. The root record may use a zero
    // return word as its sentinel; otherwise its final meaningful return is
    // decoded and appended before the clean end.
    if previous == 0 && rawReturn == 0 { return FrameBacktrace(count: count, end: .clean) }
    guard let pc = decodeReturn(rawReturn), pc != 0,
      pc >= userRange.lowerBound && pc < userRange.upperBound
    else { return FrameBacktrace(count: count, end: .invalidReturnAddress) }

    unsafe output[count] = pc
    count += 1

    if previous == 0 { return FrameBacktrace(count: count, end: .clean) }
    // Stack growth is downward on every Tarwin target. Equality is rejected
    // too: it is a self-cycle, not a leaf-frame omission, because TVISA leaf
    // functions that omit a record do not install a new frame-pointer link.
    guard previous > framePointer else {
      return FrameBacktrace(count: count, end: .malformedChain)
    }
    framePointer = previous
  }
  return FrameBacktrace(count: count, end: .clean)
}
