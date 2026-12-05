/// Hosted listener creation of promoted connections (the listener half of
/// decision NET-111). `TcpListener` itself allocates nothing: promotion is
/// a factory its composition supplies, so kernel composition can build the
/// connection in a table-owned slab. The hosted composition makes one slab
/// per connection through the hosted `TcpConnection` initializers. This
/// file is deliberately outside `check-kernel-profile.sh`.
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
