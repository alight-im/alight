import TarwinNetIPv6
/// Hosted creation of connections over slab memory made one connection at
/// a time (decision NET-111, the keystone of the kernel-profile conversion
/// program in WORKER.md). `TcpConnection` itself allocates nothing: every
/// ring, table and scratch it works over is a slice of one slab laid out by
/// `TcpConnectionLayout`. A kernel composition formats slot memory once and
/// calls the slab-taking initializers directly; the hosted composition makes
/// the memory here, one slab per connection, and the connection releases it
/// at destruction. This file is hosted-only: it is the allocation the
/// kernel profile cannot make, so it is not part of `check-kernel-profile.sh`.
///
/// Each initializer repeats the slab-independent validation of the
/// slab-taking one before allocating, so the delegation it then performs
/// cannot fail: a refused creation never allocated, and an accepted one is
/// the slab's owner. The validations must stay in step with the primitive
/// initializers in `TcpConnection.swift`.
extension TcpConnection {
  /// Supply a private per-connection timestamp offset to offer timestamps.
  /// Same surface as the slab-taking active open, with the slab made to
  /// measure for these creation parameters.
  public init?(
    path: TcpPath, initialSequence: UInt32, receiveBytes: Int, retries: Int = 5,
    timestampOffset: UInt32? = nil, control: TcpControlLaw = .bbr,
    multipathKey: UInt64? = nil, multipathRequireChecksum: Bool = false,
    multipathJoin: MpJoinHandshake? = nil
  ) {
    // Everything the slab-taking initializer can refuse, judged before the
    // slab exists. Given these, its layout always computes and its initial
    // window always forms: the capacity is inside the reassembly bound and
    // no peer scaling or SWS width exists to refuse yet.
    guard multipathKey == nil || multipathJoin == nil,
      !multipathRequireChecksum || multipathKey != nil,
      (1...1_048_576).contains(receiveBytes), (1...12).contains(retries),
      let layout = TcpConnectionLayout(
        sendBudget: TcpConnection.outputByteCapacity, receiveBytes: receiveBytes,
        scratchBytes: TcpConnection.segmentScratchBytes(path: path))
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: layout.wordCount)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.byteCount, alignment: 8)
    self.init(
      path: path, initialSequence: initialSequence, receiveBytes: receiveBytes,
      retries: retries, timestampOffset: timestampOffset, control: control,
      multipathKey: multipathKey, multipathRequireChecksum: multipathRequireChecksum,
      multipathJoin: multipathJoin, slabWords: words, slabBytes: bytes, ownsSlab: true)
  }

  /// Passive creation with the slab made to measure, exactly as the hosted
  /// active open. `capacity` sizes the slab; the window inside it still
  /// answers the peer's scaling exactly as the slab-taking initializer does.
  init?(
    accepted path: TcpPath, localNext: UInt32, peer: TcpPeerSyn,
    payload: PacketBytes = PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)), capacity: Int,
    timestampOffset: UInt32?, now: UInt64, control: TcpControlLaw = .bbr,
    multipathResponder: MpResponder? = nil,
    multipathJoinResponder: MpJoinResponder? = nil,
    earlySynReceived: Bool = false
  ) {
    // Everything the slab-taking initializer can refuse: the capacity
    // outside the reassembly bound, the accepted Fast Open prefix longer
    // than the payload it must slice out of, and a zero peer MSS, which the
    // SWS width cannot survive. Given these, the delegation cannot fail.
    guard (1...1_048_576).contains(capacity),
      peer.fastOpenAcceptedBytes <= payload.count,
      min(Int(peer.mss ?? UInt16(path.ip == 20 ? 536 : 1220)), path.mss) > 0,
      let layout = TcpConnectionLayout(
        sendBudget: TcpConnection.outputByteCapacity, receiveBytes: capacity,
        scratchBytes: TcpConnection.segmentScratchBytes(path: path))
    else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: layout.wordCount)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.byteCount, alignment: 8)
    self.init(
      accepted: path, localNext: localNext, peer: peer, payload: payload, capacity: capacity,
      timestampOffset: timestampOffset, now: now, control: control,
      multipathResponder: multipathResponder, multipathJoinResponder: multipathJoinResponder,
      earlySynReceived: earlySynReceived, slabWords: words, slabBytes: bytes, ownsSlab: true)
  }
}
