/// Hosted allocation of one multipath pipe's owner memory image
/// (decision NET-130). Kernel composition formats or reuses owner memory
/// itself and calls the layout-taking `MpPipe` initializer directly; this
/// class exists only so the long-standing hosted constructor can keep its
/// simple creation surface while the pipe's data memory remains one
/// measured layout rather than per-mechanism allocations.
final class MpPipeMemoryOwner {
  let layout: MpPipeLayout
  let words: UnsafeMutableBufferPointer<UInt64>
  let bytes: UnsafeMutableRawBufferPointer
  let paths: UnsafeMutableBufferPointer<LiaPath>

  init(layout: MpPipeLayout) {
    self.layout = layout
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: layout.wordCount)
    words.initialize(repeating: 0)
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.byteCount, alignment: 8)
    paths = UnsafeMutableBufferPointer<LiaPath>.allocate(capacity: layout.pathCount)
    paths.initialize(repeating: LiaPath())
  }

  deinit {
    paths.deinitialize()
    paths.deallocate()
    bytes.deallocate()
    words.deinitialize()
    words.deallocate()
  }
}

extension MpPipe {
  /// Hosted pipe creation with memory made exactly to the default layout.
  /// The behavioral contract is the layout-taking initializer's; this
  /// convenience only owns the memory for callers that have no owner graph
  /// yet. Session records that cannot freeze into the fixed capacity are
  /// owner-geometry corruption because pipe adoption happens at birth.
  public init(session: MpSession, receiveBufferLimit: Int = 1 << 20) {
    precondition((1...1_048_576).contains(receiveBufferLimit))
    // The receive-memory bound is the same validated range, so layout and
    // owner construction cannot fail for reasons input can cause.
    let layout = MpPipeLayout(receiveBytes: receiveBufferLimit)!
    let owner = MpPipeMemoryOwner(layout: layout)
    guard var pipe = MpPipe(
      session: session, receiveBufferLimit: receiveBufferLimit, layout: layout,
      words: owner.words, bytes: owner.bytes, paths: owner.paths)
    else { preconditionFailure() }
    pipe.memoryOwner = owner
    self = pipe
  }
}
