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
    mpBody: [UInt8]? = nil, fastOpenCookie: [UInt8]? = nil, omitFastOpen: Bool = false,
    omitAccEcn: Bool = false
  ) -> [UInt8] {
    let answer = accurate ? AccEcnNegotiation.serverAnswer(synAce: ace, synMark: mark, accurate: true) : 0
    let offer = accurate && ace == 0b111
    let ecnFlags: UInt8 =
      offer ? (answer & 2 != 0 ? TcpEcnBit.cwr : 0) | (answer & 1 != 0 ? TcpEcnBit.ece : 0) : 0
    var options = tcpSynOptions(
      path, sack: sack, shift: scale == nil ? nil : tcpWindowShift(capacity),
      timestamp: timestamp == nil ? nil : stamp, echo: timestamp ?? 0)
    // RFC 9768 §3.2.3.2.1: the confirming SYN/ACK carries the initial
    // byte counters as a path-traversal probe when option space permits.
    if offer, !omitAccEcn, options.count + 11 <= 40 {
      options += accEcnOptionBytes(order: 0, e0b: 1, ceb: 0, e1b: 1)
    }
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
  /// Whether this half-open currently contributes its MP_CAPABLE receiver
  /// token to the pump-wide reservation index. The flag makes expiry,
  /// reset, promotion and close release exactly the reservation created at
  /// admission, never a fallback or never-negotiated responder.
  var mpTokenReserved = false
  func response(_ capacity: Int, now: UInt64) -> [UInt8] {
    let ts = offset.map { $0 &+ UInt32(truncatingIfNeeded: now / 1_000_000) }
    return peer.reply(
      path: path, sequence: sequence, capacity: capacity, stamp: ts, accurate: accurate,
      mpBody: mpResponder?.synAckOptionBody() ?? mpJoinResponder?.synAckOptionBody(),
      fastOpenCookie: fastOpenCookie, omitFastOpen: sent, omitAccEcn: sent)
  }
}
private struct PendingJoinReset {
  let path: TcpPath, frame: [UInt8], expires: UInt64
}
public enum TcpListenInput: ~Copyable {
  case ignored, pending, full
  case established(TcpConnection)
}

/// A half-open backlog for a single reserved local address, port, interface
/// and epoch. Serialize with established-connection demux and accept queues.
public struct TcpListener: ~Copyable {
  /// Transmit checksum-offload consumption: set once at creation when
  /// the egress interface completes TCP checksums in hardware; every
  /// promoted connection inherits it on its path (EX-103 contract).
  public var checksumOffload = false
  /// Largest IP packet bytes the composed transmit path can hand to TCP
  /// segmentation hardware, zero when unavailable. Promoted connections
  /// inherit the same generation-local offload fact as checksum offload.
  public var tcpSegmentationFrameBytes = 0
  /// RFC 1122 delayed-acknowledgement policy promoted connections inherit.
  /// Zero is immediate-ACK compatibility mode; the worker composition sets
  /// a positive value below the RFC's 500 ms ceiling.
  var delayedAcknowledgementDelay: UInt64 = 0
  private let local: [UInt8], port: UInt16, interface: UInt64, epoch: UInt64, limit: Int,
    capacity: Int, control: TcpControlLaw
  /// True when `local` is the family unspecified address: the listener
  /// accepts a SYN for any assigned local destination of that family.
  private let wildcard: Bool
  private var entries: [HalfOpen] = [], clock: UInt64 = 0, closed = false
  private var joinResets: [PendingJoinReset] = []
  /// Token-reservation changes since the pump last drained them. Listener
  /// input mutates one value-type listener at a time; carrying the delta
  /// out lets the pump maintain its global index without scanning every
  /// listener or re-entering this one while it is being mutated.
  private var multipathTokenEvents: [(token: UInt32, delta: Int)] = []
  public var pending: Int { entries.count + joinResets.count }
  /// The only destination port whose segments this listener takes.
  public var localPort: UInt16 { port }
  /// Tokens reserved by half-open MP_CAPABLE negotiations.
  func multipathTokens() -> Set<UInt32> {
    Set(entries.compactMap { entry in
      guard let responder = entry.mpResponder, responder.outcome != .fallback else { return nil }
      return mptcpToken(responder.localKey, sha256: sha256)
    })
  }
  /// Whether a half-open MP_CAPABLE negotiation already uses this token.
  func hasMultipathToken(_ token: UInt32) -> Bool {
    multipathTokens().contains(token)
  }
  /// The earliest instant pump() would do work: a half-open's retry or its
  /// expiry. Nil when idle or closed — mirror of TcpConnection.nextDeadline.
  public var nextDeadline: UInt64? {
    guard !closed else { return nil }
    let deadline = entries.map { min($0.retryAt, $0.expires) }.min()
    guard !joinResets.isEmpty else { return deadline }
    return min(deadline ?? clock, clock)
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
  /// disables joining: MPTCP-aware listeners reject it and TCP-only
  /// listeners treat it as an unknown option. The lookup must validate
  /// token/key consistency itself.
  private let multipathJoin:
    (lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8)?
  /// Worker composition can issue nonce and address ID from the matched
  /// session. Without it, the supplied join policy owns both values.
  private let multipathJoinParameters: ((UInt32, [UInt8]) -> (nonce: UInt32, addressId: UInt8)?)?
  public init?(
    serverEntitled: Bool, local: [UInt8], port: UInt16, interface: UInt64, epoch: UInt64,
    backlog: Int, receiveBytes: Int, control: TcpControlLaw = .bbr,
    fastOpen: TcpFastOpenCookieAuthority? = nil,
    multipathKeys: (() -> UInt64)? = nil,
    multipathJoin: (
      lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8
    )? = nil,
    multipathJoinParameters: ((UInt32, [UInt8]) -> (nonce: UInt32, addressId: UInt8)?)? = nil
  ) {
    guard serverEntitled, local.count == 4 || local.count == 16, port != 0, interface != 0,
      epoch != 0,
      (1...1024).contains(backlog), (1...1_048_576).contains(receiveBytes)
    else { return nil }
    self.local = local
    wildcard = local.allSatisfy { $0 == 0 }
    self.port = port
    self.interface = interface
    self.epoch = epoch
    limit = backlog
    capacity = receiveBytes
    self.control = control
    self.fastOpen = fastOpen
    self.multipathKeys = multipathKeys
    self.multipathJoin = multipathJoin
    self.multipathJoinParameters = multipathJoinParameters
    entries.reserveCapacity(backlog)
  }
  public mutating func close() {
    closed = true
    for entry in entries { releaseMultipathToken(entry) }
    entries.removeAll()
    joinResets.removeAll()
  }

  /// Half-open MP_CAPABLE tokens are reservations while the negotiation is
  /// live. Fallback responders never reserve: their key was not accepted as
  /// multipath state. Events are deltas because the listener cannot touch
  /// the pump's index while the pump is mutating this listener.
  private mutating func reserveMultipathToken(_ responder: MpResponder?) -> Bool {
    guard let responder, responder.outcome != .fallback else { return false }
    multipathTokenEvents.append((token: mptcpToken(responder.localKey, sha256: sha256), delta: 1))
    return true
  }

  private mutating func releaseMultipathToken(_ entry: HalfOpen) {
    guard entry.mpTokenReserved, let responder = entry.mpResponder else { return }
    multipathTokenEvents.append((token: mptcpToken(responder.localKey, sha256: sha256), delta: -1))
  }

  /// Deltas in admission order. The pump applies them to its token index;
  /// tests can therefore prove both sides of every reservation lifecycle.
  mutating func drainMultipathTokenEvents() -> [(token: UInt32, delta: Int)] {
    let out = multipathTokenEvents
    multipathTokenEvents.removeAll()
    return out
  }
  private mutating func advance(_ now: UInt64) -> Bool {
    guard !closed, now >= clock else { return false }
    clock = now
    let expired = entries.filter { $0.expires <= now }
    for entry in expired { releaseMultipathToken(entry) }
    entries.removeAll { $0.expires <= now }
    joinResets.removeAll { $0.expires <= now }
    return true
  }
  private mutating func rejectJoin(
    path: TcpPath, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, reason: UInt8 = 1,
    now: UInt64,
    emit: (TcpPath, [UInt8]) -> Bool
  ) -> TcpListenInput {
    let body = MpTcpRst(transient: false, reason: reason).encode()
    let options: [UInt8] = [30, UInt8(2 + body.count)] + body
    let frame = path.encode(sequence, acknowledgment, flags, 0, options, [])
    if !emit(path, frame), pending < limit {
      joinResets.append(PendingJoinReset(path: path, frame: frame, expires: tcpLater(now, 60_000_000_000)))
    }
    return .pending
  }
  private mutating func reply(_ i: Int, now: UInt64, emit: (TcpPath, [UInt8]) -> Bool) {
    let e = entries[i]
    if emit(e.path, e.response(capacity, now: now)) {
      if e.sent { entries[i].rto = min(16_000_000_000, e.rto * 2) }
      entries[i].sent = true
      entries[i].retryAt = tcpLater(now, entries[i].rto)
    }
  }
  /// Draw a unique token for this host. The listener checks its own
  /// half-open keys directly; composition answers from the pump-wide token
  /// index, an independent class-boxed object that cannot re-enter the
  /// listener currently being mutated.
  private func drawMultipathResponder(tokenInUse: ((UInt32) -> Bool)?) -> MpResponder? {
    guard let draw = multipathKeys else { return nil }
    for _ in 0..<16 {
      let key = draw()
      let token = mptcpToken(key, sha256: sha256)
      if !hasMultipathToken(token), tokenInUse?(token) != true { return MpResponder(key: key) }
    }
    return nil
  }

  /// The route provider excludes reserved/established tuples. Generate fresh
  /// unpredictable ISS and (if offered) timestamp offsets only on admission.
  /// Egress authorization and pacing are mandatory inside emit, even on retries.
  public mutating func input(
    _ p: TcpSegment, path: TcpPath, interface: UInt64, epoch: UInt64,
    at now: UInt64, permit: (TcpSegment) -> Bool, initial: () -> (UInt32, UInt32?),
    canPromote: () -> Bool, emit: (TcpPath, [UInt8]) -> Bool,
    multipathTokenInUse: ((UInt32) -> Bool)? = nil
  ) -> TcpListenInput {
    // Offload consumption stamps once at entry: every encode downstream —
    // SYN/ACK replies, promoted connections, join rejections — inherits it.
    var path = path
    path.checksumOffload = checksumOffload
    path.tcpSegmentationFrameBytes = tcpSegmentationFrameBytes
    guard interface == self.interface, epoch == self.epoch, wildcard || path.local == local,
      path.localPort == port,
      path.matches(p), permit(p), advance(now)
    else { return .ignored }
    if let i = joinResets.firstIndex(where: { $0.path == path }) {
      if p.flags & 4 != 0 {
        joinResets.remove(at: i)
        return .pending
      }
      if emit(path, joinResets[i].frame) { joinResets.remove(at: i) }
      return .pending
    }
    if let i = entries.firstIndex(where: {
      $0.path.remote == path.remote && $0.path.remotePort == path.remotePort
    }) {
      let e = entries[i]
      guard path == e.path else { return .ignored }
      if p.flags & 4 != 0 {
        if e.sent, p.sequence == e.peer.sequence &+ 1, p.flags & 16 == 0 || p.ack == e.sequence &+ 1
        {
          releaseMultipathToken(entries[i])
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
      var responder = e.mpResponder
      if responder != nil {
        let body = p.options.multipath.first(where: { $0.subtype == 0 })?.body
        responder?.receiveAck(body)
      }
      var joinResponder = e.mpJoinResponder
      if joinResponder != nil {
        let body = p.options.multipath.first(where: { $0.subtype == 1 })?.body
        joinResponder?.receiveAck(body)
        if joinResponder?.outcome == .failed || !p.payload.isEmpty || p.flags & 1 != 0 {
          releaseMultipathToken(entries[i])
          entries.remove(at: i)
          return rejectJoin(
            path: path, sequence: p.ack, acknowledgment: 0, flags: 4, now: now, emit: emit)
        }
      }
      guard canPromote() else { return .full }
      guard
        var c = TcpConnection(
          accepted: path, localNext: p.ack, peer: e.peer, capacity: capacity,
          timestampOffset: e.offset, now: now, control: control,
          multipathResponder: responder, multipathJoinResponder: joinResponder)
      else { return .ignored }
      c.delayedAcknowledgementDelay = delayedAcknowledgementDelay
      guard c.input(p, at: now, admit: { _ in true }) else { return .ignored }
      releaseMultipathToken(entries[i])
      entries.remove(at: i)
      return .established(c)
    }
    guard p.flags & 0x3f == 2 else { return .ignored }
    var syn = TcpPeerSyn(p)
    var joinResponder: MpJoinResponder?
    if syn.mpJoinSynBody != nil, multipathJoin == nil, multipathKeys != nil {
      return rejectJoin(
        path: path, sequence: 0, acknowledgment: p.sequence &+ 1 &+ UInt32(p.payload.count),
        flags: 20, reason: 3, now: now, emit: emit)
    }
    if let body = syn.mpJoinSynBody, let join = multipathJoin {
      guard let token = MpJoin.decode(body[...])?.receiverToken, let keys = join.lookup(token) else {
        return rejectJoin(
          path: path, sequence: 0, acknowledgment: p.sequence &+ 1 &+ UInt32(p.payload.count),
          flags: 20, now: now, emit: emit)
      }
      guard pending < limit else { return .full }
      let parameters: (nonce: UInt32, addressId: UInt8)
      if let resolve = multipathJoinParameters {
        guard let issued = resolve(token, path.local) else {
          return rejectJoin(
            path: path, sequence: 0, acknowledgment: p.sequence &+ 1 &+ UInt32(p.payload.count),
            flags: 20, now: now, emit: emit)
        }
        parameters = issued
      } else {
        parameters = (join.nonce(), join.addressId)
      }
      var jr = MpJoinResponder(
        localKey: keys.localKey, peerKey: keys.peerKey, nonce: parameters.nonce,
        addressId: parameters.addressId)
      jr.receiveSyn(body[...])
      guard jr.outcome != .failed else {
        return rejectJoin(
          path: path, sequence: 0, acknowledgment: p.sequence &+ 1 &+ UInt32(p.payload.count),
          flags: 20, now: now, emit: emit)
      }
      joinResponder = jr
    }
    guard pending < limit else { return .full }
    let (iss, ts) = initial()
    var issuedCookie: [UInt8]?
    var fastOpenValid = false
    if joinResponder == nil, let authority = fastOpen {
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
    if joinResponder == nil, syn.mpSynBody != nil {
      responder = drawMultipathResponder(tokenInUse: multipathTokenInUse)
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
        var c = TcpConnection(
          accepted: path, localNext: iss &+ 1, peer: syn, capacity: capacity,
          timestampOffset: tsValue, now: now, control: control,
          multipathResponder: responder, multipathJoinResponder: joinResponder,
          earlySynReceived: true)
      else { return .ignored }
      c.delayedAcknowledgementDelay = delayedAcknowledgementDelay
      return .established(c)
    }
    var halfOpen = HalfOpen(
      path: path, peer: syn, sequence: iss,
      offset: p.options.timestamp == nil ? nil : ts, expires: tcpLater(now, 60_000_000_000),
      retryAt: now, accurate: control == .prague, fastOpenCookie: issuedCookie,
      mpResponder: responder, mpJoinResponder: joinResponder)
    halfOpen.mpTokenReserved = reserveMultipathToken(responder)
    entries.append(halfOpen)
    reply(entries.count - 1, now: now, emit: emit)
    return .pending
  }
  /// Call on timer and writable notifications. Half-opens expire even when
  /// TX cannot publish. The caller closes this listener on interface removal.
  public mutating func pump(at now: UInt64, emit: (TcpPath, [UInt8]) -> Bool) {
    guard advance(now) else { return }
    joinResets = joinResets.filter { !emit($0.path, $0.frame) }
    for i in entries.indices where entries[i].retryAt <= now { reply(i, now: now, emit: emit) }
  }
}
