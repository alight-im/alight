struct TcpPeerSyn {
  let sequence: UInt32, window: UInt16, mss: UInt16?, scale: UInt8?, timestamp: UInt32?, sack: Bool
  var payload: [UInt8]
  let fastOpenCookieRequest: Bool
  let fastOpenCookie: [UInt8]?
  /// Byte prefix of payload the server accepted with a validated Fast Open
  /// cookie. Zero is also the ordinary-handshake fallback state.
  var fastOpenAcceptedBytes = 0
  /// The SYN's three ECN flag bits as one ACE-shaped value and its IP-ECN
  /// field — RFC 9768 Table 2 server inputs.
  let ace: UInt8
  let mark: IpEcn
  /// The SYN's MP_CAPABLE body exactly as offered, for responder validation.
  let mpSynBody: [UInt8]?
  /// The SYN's MP_JOIN body when present — a new subflow for an existing
  /// session rather than a new connection.
  let mpJoinSynBody: [UInt8]?
  init(_ p: TcpSegment) {
    sequence = p.sequence
    window = p.window
    mss = p.options.mss
    scale = p.options.scale
    timestamp = p.options.timestamp
    sack = p.options.sackPermitted
    ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
    mark = p.ecn
    mpSynBody = p.options.multipath.first(where: { $0.subtype == 0 }).map { Array($0.body) }
    mpJoinSynBody = p.options.multipath.first(where: { $0.subtype == 1 }).map { Array($0.body) }
    payload = Array(p.payload)
    fastOpenCookieRequest = p.options.fastOpenCookieRequest
    fastOpenCookie = p.options.fastOpenCookie
  }
  /// When the server is AccECN-capable and the SYN requested it, the
  /// SYN/ACK answers with the Table 2 reflection of the SYN's IP-ECN field.
  func reply(
    path: TcpPath, sequence local: UInt32, capacity: Int, stamp: UInt32?, accurate: Bool = false,
    mpBody: [UInt8]? = nil, fastOpenCookie: [UInt8]? = nil, omitFastOpen: Bool = false
  ) -> [UInt8] {
    let answer = accurate ? AccEcnNegotiation.serverAnswer(synAce: ace, synMark: mark, accurate: true) : 0
    let offer = accurate && ace == 0b111
    let ecnFlags: UInt8 =
      offer ? (answer & 2 != 0 ? TcpEcnBit.cwr : 0) | (answer & 1 != 0 ? TcpEcnBit.ece : 0) : 0
    var options = tcpSynOptions(
      path, sack: sack, shift: scale == nil ? nil : tcpWindowShift(capacity),
      timestamp: timestamp == nil ? nil : stamp, echo: timestamp ?? 0)
    if let mpBody {
      options += [30, UInt8(2 + mpBody.count)] + mpBody
    }
    if !omitFastOpen, let fastOpenCookie, let option = tcpFastOpenOption(cookie: fastOpenCookie) {
      options += option
    }
    return path.encode(
      local, sequence &+ 1 &+ UInt32(fastOpenAcceptedBytes), 18 | ecnFlags,
      UInt32(min(capacity, 65535)), options, [], ae: offer && answer & 4 != 0)
  }
}
private struct HalfOpen {
  let path: TcpPath, peer: TcpPeerSyn, sequence: UInt32, offset: UInt32?, expires: UInt64
  var retryAt: UInt64, rto: UInt64 = 1_000_000_000, sent = false
  var accurate = false
  var fastOpenCookie: [UInt8]?
  var mpResponder: MpResponder?
  var mpJoinResponder: MpJoinResponder?
  func response(_ capacity: Int, now: UInt64) -> [UInt8] {
    let ts = offset.map { $0 &+ UInt32(truncatingIfNeeded: now / 1_000_000) }
    return peer.reply(
      path: path, sequence: sequence, capacity: capacity, stamp: ts, accurate: accurate,
      mpBody: mpResponder?.synAckOptionBody() ?? mpJoinResponder?.synAckOptionBody(),
      fastOpenCookie: fastOpenCookie, omitFastOpen: sent)
  }
}
public enum TcpListenInput: ~Copyable {
  case ignored, pending, full
  case established(TcpConnection)
}

/// A half-open backlog for a single reserved local address, port, interface
/// and epoch. Serialize with established-connection demux and accept queues.
public struct TcpListener: ~Copyable {
  private let local: [UInt8], port: UInt16, interface: UInt64, epoch: UInt64, limit: Int,
    capacity: Int, control: TcpControlLaw
  private var entries: [HalfOpen] = [], clock: UInt64 = 0, closed = false
  public var pending: Int { entries.count }
  /// The earliest instant pump() would do work: a half-open's retry or its
  /// expiry. Nil when idle or closed — mirror of TcpConnection.nextDeadline.
  public var nextDeadline: UInt64? {
    guard !closed, !entries.isEmpty else { return nil }
    return entries.map { min($0.retryAt, $0.expires) }.min()
  }
  /// Server cookie authority for passive Fast Open. nil disables the
  /// mechanism: cookie options and SYN data fall back to ordinary handshake.
  private let fastOpen: TcpFastOpenCookieAuthority?
  /// Per-connection responder keys. nil disables multipath entirely — SYNs
  /// offering MP_CAPABLE are answered as plain TCP. The closure must draw
  /// fresh unpredictable key material per call (same entropy class as ISS).
  private let multipathKeys: (() -> UInt64)?
  /// Session registry for MP_JOIN passive admission: resolve a receiver
  /// token to the session's keys, and draw fresh nonce material. nil
  /// disables joining — MP_JOIN SYNs are noise like any other unknown
  /// option. The lookup must validate token/key consistency itself.
  private let multipathJoin:
    (lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8)?
  public init?(
    serverEntitled: Bool, local: [UInt8], port: UInt16, interface: UInt64, epoch: UInt64,
    backlog: Int, receiveBytes: Int, control: TcpControlLaw = .bbr,
    fastOpen: TcpFastOpenCookieAuthority? = nil,
    multipathKeys: (() -> UInt64)? = nil,
    multipathJoin: (
      lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8
    )? = nil
  ) {
    guard serverEntitled, local.count == 4 || local.count == 16, port != 0, interface != 0,
      epoch != 0,
      (1...1024).contains(backlog), (1...1_048_576).contains(receiveBytes)
    else { return nil }
    self.local = local
    self.port = port
    self.interface = interface
    self.epoch = epoch
    limit = backlog
    capacity = receiveBytes
    self.control = control
    self.fastOpen = fastOpen
    self.multipathKeys = multipathKeys
    self.multipathJoin = multipathJoin
    entries.reserveCapacity(backlog)
  }
  public mutating func close() {
    closed = true
    entries.removeAll()
  }
  private mutating func advance(_ now: UInt64) -> Bool {
    guard !closed, now >= clock else { return false }
    clock = now
    entries.removeAll { $0.expires <= now }
    return true
  }
  private mutating func reply(_ i: Int, now: UInt64, emit: (TcpPath, [UInt8]) -> Bool) {
    let e = entries[i]
    if emit(e.path, e.response(capacity, now: now)) {
      if e.sent { entries[i].rto = min(16_000_000_000, e.rto * 2) }
      entries[i].sent = true
      entries[i].retryAt = tcpLater(now, entries[i].rto)
    }
  }
  /// The route provider excludes reserved/established tuples. Generate fresh
  /// unpredictable ISS and (if offered) timestamp offsets only on admission.
  /// Egress authorization and pacing are mandatory inside emit, even on retries.
  public mutating func input(
    _ p: TcpSegment, path: TcpPath, interface: UInt64, epoch: UInt64,
    at now: UInt64, permit: (TcpSegment) -> Bool, initial: () -> (UInt32, UInt32?),
    canPromote: () -> Bool, emit: (TcpPath, [UInt8]) -> Bool
  ) -> TcpListenInput {
    guard interface == self.interface, epoch == self.epoch, path.local == local,
      path.localPort == port,
      path.matches(p), permit(p), advance(now)
    else { return .ignored }
    if let i = entries.firstIndex(where: {
      $0.path.remote == path.remote && $0.path.remotePort == path.remotePort
    }) {
      let e = entries[i]
      guard path == e.path else { return .ignored }
      if p.flags & 4 != 0 {
        if e.sent, p.sequence == e.peer.sequence &+ 1, p.flags & 16 == 0 || p.ack == e.sequence &+ 1
        {
          entries.remove(at: i)
        }
        return .ignored
      }
      if p.flags & 0x3f == 2, p.sequence == e.peer.sequence, p.payload.isEmpty {
        if e.retryAt <= now { reply(i, now: now, emit: emit) }
        return .pending
      }
      guard e.sent, p.flags & 0x36 == 16, p.ack == e.sequence &+ 1,
        p.sequence == e.peer.sequence &+ 1 &+ UInt32(e.peer.fastOpenAcceptedBytes),
        p.payload.count + (p.flags & 1 != 0 ? 1 : 0) <= min(capacity, 65535)
      else { return .ignored }
      if e.offset != nil {
        guard let ts = p.options.timestamp, let previous = e.peer.timestamp,
          Int32(bitPattern: ts &- previous) >= 0
        else { return .ignored }
      }
      guard canPromote() else { return .full }
      var responder = e.mpResponder
      if responder != nil {
        let body = p.options.multipath.first(where: { $0.subtype == 0 })?.body
        responder?.receiveAck(body)
      }
      var joinResponder = e.mpJoinResponder
      if joinResponder != nil {
        let body = p.options.multipath.first(where: { $0.subtype == 1 })?.body
        joinResponder?.receiveAck(body)
        // A failed proof never admits: the subflow simply does not exist.
        if joinResponder?.outcome == .failed {
          entries.remove(at: i)
          return .ignored
        }
      }
      guard
        var c = TcpConnection(
          accepted: path, localNext: p.ack, peer: e.peer, capacity: capacity,
          timestampOffset: e.offset, now: now, control: control,
          multipathResponder: responder, multipathJoinResponder: joinResponder),
        c.input(p, at: now, admit: { _ in true })
      else { return .ignored }
      entries.remove(at: i)
      return .established(c)
    }
    guard p.flags & 0x3f == 2 else { return .ignored }
    guard entries.count < limit else { return .full }
    let (iss, ts) = initial()
    var syn = TcpPeerSyn(p)
    var issuedCookie: [UInt8]?
    var fastOpenValid = false
    if let authority = fastOpen {
      if syn.fastOpenCookieRequest, p.payload.isEmpty {
        issuedCookie = authority.issue(client: path.remote, at: now)
      } else if let cookie = syn.fastOpenCookie,
        authority.valid(cookie, client: path.remote, at: now)
      {
        fastOpenValid = true
        syn.fastOpenAcceptedBytes = min(syn.payload.count, capacity)
      }
    }
    // Half-open storage is not a receive-buffer allocation. Retain only a
    // validated accepted prefix; dropped fallback data belongs to the peer's
    // post-handshake retransmission, never to listener memory.
    syn.payload = Array(syn.payload.prefix(syn.fastOpenAcceptedBytes))
    var responder: MpResponder?
    var joinResponder: MpJoinResponder?
    if syn.mpJoinSynBody != nil, let join = multipathJoin,
      let body = syn.mpJoinSynBody,
      let token = MpJoin.decode(body[...])?.receiverToken,
      let keys = join.lookup(token)
    {
      var jr = MpJoinResponder(
        localKey: keys.localKey, peerKey: keys.peerKey, nonce: join.nonce(),
        addressId: join.addressId)
      jr.receiveSyn(syn.mpJoinSynBody?[...])
      joinResponder = jr
    } else {
      responder = multipathKeys.flatMap { MpResponder(key: $0()) }
      responder?.receiveSyn(syn.mpSynBody?[...])
    }
    if fastOpenValid, canPromote() {
      // RFC 7413 server fast open: cookie validation is the authorization
      // to expose the connection before the final ACK. The connection owns
      // SYN/ACK retransmission from birth; no half-open copy remains here.
      let accurate = control == .prague
      let tsValue = p.options.timestamp == nil ? nil : ts
      let response = syn.reply(
        path: path, sequence: iss, capacity: capacity,
        stamp: tsValue.map { $0 &+ UInt32(truncatingIfNeeded: now / 1_000_000) },
        accurate: accurate,
        mpBody: responder?.synAckOptionBody() ?? joinResponder?.synAckOptionBody(),
        fastOpenCookie: issuedCookie)
      _ = emit(path, response)
      guard
        let c = TcpConnection(
          accepted: path, localNext: iss &+ 1, peer: syn, capacity: capacity,
          timestampOffset: tsValue, now: now, control: control,
          multipathResponder: responder, multipathJoinResponder: joinResponder,
          earlySynReceived: true)
      else { return .ignored }
      return .established(c)
    }
    entries.append(
      HalfOpen(
        path: path, peer: syn, sequence: iss,
        offset: p.options.timestamp == nil ? nil : ts, expires: tcpLater(now, 60_000_000_000),
        retryAt: now, accurate: control == .prague, fastOpenCookie: issuedCookie,
        mpResponder: responder, mpJoinResponder: joinResponder))
    reply(entries.count - 1, now: now, emit: emit)
    return .pending
  }
  /// Call on timer and writable notifications. Half-opens expire even when
  /// TX cannot publish. The caller closes this listener on interface removal.
  public mutating func pump(at now: UInt64, emit: (TcpPath, [UInt8]) -> Bool) {
    guard advance(now) else { return }
    for i in entries.indices where entries[i].retryAt <= now { reply(i, now: now, emit: emit) }
  }
}
