import TarwinNetIPv6
/// Hosted allocation of one multipath pipe's owner memory image
/// (decision NET-130). Kernel composition formats or reuses owner memory
/// itself and calls the layout-taking `MpPipe` initializer directly; this
/// class exists for hosted owner graphs such as the pump's fixed session
/// object slots and for the long-standing hosted constructor; the pipe's
/// data memory
/// remains one measured layout rather than per-mechanism allocations.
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
  #if !hasFeature(Embedded)
    /// Hosted pipe creation with memory made exactly to the default layout.
    /// The behavioral contract is the layout-taking initializer's; this
    /// convenience only owns the memory for callers that have no owner graph
    /// yet. Session records that cannot freeze into the fixed capacity are
    /// owner-geometry corruption because pipe adoption happens at birth.
    /// Embedded composition uses the layout-taking initializer directly:
    /// hiding this owner-allocating constructor there is what lets the pipe
    /// value itself carry no hosted lifetime reference.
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
  #endif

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

  /// Hosted byte-array form of local-address installation. The fixed pipe
  /// stores only `NetAddress`; conversion happens here at the hosted
  /// boundary.
  mutating func setInitialLocalAddress(_ address: [UInt8]) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return setInitialLocalAddress(address)
  }

  mutating func restrictPeerSourceJoins(address: [UInt8], port: UInt16) {
    guard let address = NetAddress(address) else { return }
    restrictPeerSourceJoins(address: address, port: port)
  }

  mutating func reserveLocalAddress(_ address: [UInt8], id: UInt8) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return reserveLocalAddress(address, id: id)
  }

  mutating func joinParameters(localAddress: [UInt8]) -> (nonce: UInt32, addressId: UInt8)? {
    guard let address = NetAddress(localAddress) else { return nil }
    return joinParameters(localAddress: address)
  }

  /// Hosted array form of join minting. Kernel composition passes the
  /// typed address directly and allocates nothing.
  public mutating func mintJoin(localAddress: [UInt8], backup: Bool = false) -> MpJoinHandshake? {
    guard let address = NetAddress(localAddress) else { return nil }
    return mintJoin(localAddress: address, backup: backup)
  }

  /// Hosted array tuple form of session attachment. The pipe mechanism
  /// stores the typed fixed tuple; conversion is confined to this adapter.
  mutating func attachSessionSubflow(_ subflow: MpSession.Subflow, id: UInt64) -> Bool {
    guard let local = NetAddress(subflow.local), let remote = NetAddress(subflow.remote) else {
      return false
    }
    return attachSessionSubflow(
      MpSubflowTuple(
        local: local, remote: remote, localPort: subflow.localPort,
        remotePort: subflow.remotePort, localAddressId: subflow.localAddressId,
        remoteAddressId: subflow.remoteAddressId, active: subflow.active),
      id: id)
  }

  /// Hosted set-shaped withdrawal adapter. The pipe mechanism consumes the
  /// fixed REMOVE_ADDR-shaped identifier list and returns fixed subflow
  /// identifiers; the set rendering below is exactly the legacy result.
  @discardableResult
  mutating func withdrawLocalAddresses(_ ids: Set<UInt8>) -> Set<UInt64> {
    var fixed = MpRemoveAddr()
    for id in ids {
      guard fixed.append(id) else { return [] }
    }
    let affected = withdrawLocalAddresses(fixed)
    var out = Set<UInt64>()
    affected.forEach { out.insert($0) }
    return out
  }

  /// Hosted collection write adapter. The kernel pipe accepts only a
  /// contiguous packet view; hosted callers without such storage render
  /// their collection once here, preserving the pipe's atomic admission
  /// behavior because the fixed write still accepts all bytes or none.
  @discardableResult
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    let copied = Array(data)
    return copied.withUnsafeBytes { write(PacketBytes($0)) }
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

extension MpPipeScheduler {
  /// Hosted collection write adapter. Already contiguous input still
  /// crosses straight into the fixed send ring; other collection shapes are
  /// materialized once here, outside the kernel composition surface, before
  /// the same atomic fixed-memory write. This preserves the legacy hosted
  /// API without making the scheduler mechanism depend on collections.
  @discardableResult
  mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    if let written = data.withContiguousStorageIfAvailable({
      (bytes: UnsafeBufferPointer<UInt8>) -> Bool in
      write(PacketBytes(UnsafeRawBufferPointer(bytes)))
    }) {
      return written
    }
    let bytes = Array(data)
    return bytes.withUnsafeBytes { write(PacketBytes($0)) }
  }
}

extension MpPipeSession {
  /// Hosted array rendering of the fixed subflow table. The typed tuple
  /// traversal in the pipe session remains the mechanism authority.
  var subflows: [MpSession.Subflow] {
    var all: [MpSession.Subflow] = []
    forEachSubflow {
      all.append(
        MpSession.Subflow(
          local: $0.local.bytes, remote: $0.remote.bytes, localPort: $0.localPort,
          remotePort: $0.remotePort, localAddressId: $0.localAddressId,
          remoteAddressId: $0.remoteAddressId, active: $0.active))
    }
    return all
  }

  /// Hosted array rendering of observed peer sources.
  public func observedPeerAddresses(for id: UInt8) -> [[UInt8]] {
    var all: [[UInt8]] = []
    forEachObservedPeerAddress(for: id) { all.append($0.bytes) }
    return all
  }

  /// Hosted array rendering of authenticated peer advertisements.
  public func advertisedPeerAddresses(for id: UInt8) -> [MpSession.PeerAdvertisement] {
    var all: [MpSession.PeerAdvertisement] = []
    forEachAdvertisedPeerAddress(for: id) {
      all.append(MpSession.PeerAdvertisement(address: $0.bytes, port: $1))
    }
    return all
  }
}
