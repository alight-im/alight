import TarwinNetIPv6
/// Hosted listener creation of promoted connections (the listener half of
/// decision NET-111). `TcpListener` itself allocates nothing: promotion is
/// a factory its composition supplies, so kernel composition can build the
/// connection in a table-owned slab. The hosted composition makes one slab
/// per connection through the hosted `TcpConnection` initializers. This
/// file also makes the hosted listener's exact fixed-table backlog storage.
/// It is deliberately outside `check-kernel-profile.sh`.
extension TcpListener {
  /// Hosted creation with one exact backlog-storage allocation for each
  /// fixed table. The delegation cannot fail after these validations and
  /// measurements; the primitive listener owns and releases both buffers.
  public init?(
    serverEntitled: Bool, local: NetAddress, port: UInt16, interface: UInt64, epoch: UInt64,
    backlog: Int, receiveBytes: Int, control: TcpControlLaw = .bbr,
    fastOpen: TcpFastOpenAuthority? = nil,
    multipathKeys: (() -> UInt64)? = nil,
    multipathJoin: (
      lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8
    )? = nil,
    multipathJoinParameters: ((UInt32, NetAddress) -> (nonce: UInt32, addressId: UInt8)?)? = nil
  ) {
    guard serverEntitled, port != 0, interface != 0, epoch != 0,
      (1...1024).contains(backlog), (1...1_048_576).contains(receiveBytes),
      let words = TcpListener.storageWords(backlog: backlog)
    else { return nil }
    let halfOpen = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words.halfOpen)
    let joinReset = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words.joinReset)
    self.init(
      serverEntitled: serverEntitled, local: local, port: port, interface: interface,
      epoch: epoch, backlog: backlog, receiveBytes: receiveBytes, control: control,
      fastOpen: fastOpen, multipathKeys: multipathKeys, multipathJoin: multipathJoin,
      multipathJoinParameters: multipathJoinParameters,
      halfOpenStorage: halfOpen,
      halfOpenKey: (UInt64.random(in: 0...UInt64.max), UInt64.random(in: 0...UInt64.max)),
      joinResetStorage: joinReset,
      joinResetKey: (UInt64.random(in: 0...UInt64.max), UInt64.random(in: 0...UInt64.max)),
      ownsStorage: true)
  }
}

extension TcpListener {
  /// `inputPromoting` with hosted per-connection slab allocation. The
  /// observable handshake, admission and promotion behavior is exactly the
  /// primitive form's; only the ownership of the promoted connection's
  /// memory differs.
  @_disfavoredOverload
  public mutating func input(
    _ p: TcpArrival, path: TcpPath, interface: UInt64, epoch: UInt64,
    at now: UInt64, permit: (TcpArrival) -> Bool, initial: () -> (UInt32, UInt32?),
    canPromote: () -> Bool, emit: (TcpPath, PacketBytes) -> Bool,
    multipathTokenInUse: (UInt32) -> Bool = { _ in false },
    multipathTokenChange: (UInt32, Int) -> Void = { _, _ in }
  ) -> TcpListenInput {
    inputPromoting(
      p, path: path, interface: interface, epoch: epoch, at: now,
      permit: permit, initial: initial, canPromote: canPromote, emit: emit,
      multipathTokenInUse: multipathTokenInUse,
      multipathTokenChange: multipathTokenChange,
      makeConnection: {
        path, localNext, peer, payload, capacity, timestampOffset, now, control,
        multipathResponder, multipathJoinResponder, earlySynReceived in
        TcpConnection(
          accepted: path, localNext: localNext, peer: peer, payload: payload,
          capacity: capacity, timestampOffset: timestampOffset, now: now, control: control,
          multipathResponder: multipathResponder, multipathJoinResponder: multipathJoinResponder,
          earlySynReceived: earlySynReceived)
      })
  }
}
