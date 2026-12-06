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

  /// Typed control events in the hosted endpoint surface's array form.
  /// The fixed `MpControlEvent` values remain the ordering and ownership
  /// authority; this rendering exists only for the long-standing hosted
  /// API and its tests.
  public enum ControlEvent: Equatable {
    /// Peer advertises an address with a validated HMAC, or echoes one
    /// of our advertisements without a proof.
    case addressAdded(id: UInt8, address: [UInt8], port: UInt16?, echo: Bool)
    case addressRemoved(ids: [UInt8])
    /// Peer re-marked the subflow backup/primary.
    case priority(backup: Bool)
    /// Peer closed the session fast; subflow resets remain service-owned.
    case fastClose
    /// Infinite-mapping fallback signal (RFC 8684 §3.7).
    case fail
    /// Peer reset one subflow at multipath level (RFC 8684 §3.6). The
    /// pipe drops non-transient resets from scheduling immediately;
    /// transient ones surface for composition policy.
    case subflowReset(id: UInt64, transient: Bool, reason: UInt8)
  }

  private func hostedControlEvent(_ event: MpControlEvent) -> ControlEvent {
    switch event.kind {
    case .addressAdded:
      var address: [UInt8] = []
      var index = 0
      while index < event.address.count {
        address.append(event.address[index])
        index += 1
      }
      return .addressAdded(id: event.addressId, address: address, port: event.port, echo: event.echo)
    case .addressRemoved:
      var ids: [UInt8] = []
      var index = 0
      while index < event.removed.count {
        ids.append(event.removed[index])
        index += 1
      }
      return .addressRemoved(ids: ids)
    case .priority:
      return .priority(backup: event.backup)
    case .fastClose:
      return .fastClose
    case .fail:
      return .fail
    case .subflowReset:
      return .subflowReset(id: event.subflow, transient: event.transient, reason: event.reason)
    }
  }

  /// Drain typed control events in the hosted array representation.
  /// Kernel composition drains `takeControl()` directly and allocates
  /// nothing; both surfaces consume the same fixed wire-order queue.
  public mutating func drainControl() -> [ControlEvent] {
    var out: [ControlEvent] = []
    while let event = takeControl() { out.append(hostedControlEvent(event)) }
    return out
  }

  /// Ordered connection-level bytes for the hosted endpoint surface,
  /// first-copy-wins. This is a convenience rendering of the direct-memory
  /// read primitive, not independent reassembly state.
  public mutating func read(upTo limit: Int) -> [UInt8] {
    let n = min(limit, readableBytes)
    guard n > 0 else { return [] }
    var out = [UInt8](repeating: 0, count: n)
    let copied = out.withUnsafeMutableBytes { read(upTo: n, into: $0) }
    precondition(copied == n)
    return out
  }

  /// The same ordered prefix without consuming it, rendered for the hosted
  /// endpoint surface. The direct-memory peek primitive is exact and does
  /// not allocate.
  public func peek(upTo limit: Int) -> [UInt8] {
    let n = min(limit, readableBytes)
    guard n > 0 else { return [] }
    var out = [UInt8](repeating: 0, count: n)
    let copied = out.withUnsafeMutableBytes { peek(upTo: n, into: $0) }
    precondition(copied == n)
    return out
  }
}
