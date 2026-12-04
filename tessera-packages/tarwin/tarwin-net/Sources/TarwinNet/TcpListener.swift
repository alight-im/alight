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
  init(_ p: TcpArrival) {
    sequence = p.sequence
    window = p.window
    mss = p.options.mss
    scale = p.options.scale
    timestamp = p.options.timestamp
    sack = p.options.sackPermitted
    ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
    mark = p.ecn
    mpSynBody = p.multipath(0).map { packetCopy($0) }
    mpJoinSynBody = p.multipath(1).map { packetCopy($0) }
    payload = packetCopy(p.payload)
    fastOpenCookieRequest = p.options.fastOpenCookieRequest
    fastOpenCookie = p.fastOpenCookie.map { packetCopy($0) }
  }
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
  /// The reserved token, kept so release never recomputes its hash.
  var mpToken: UInt32 = 0
  /// Position in the listener's expiry order and in the retry order of its
  /// level: 0 while the SYN/ACK has never left, then one level per
  /// retransmission timeout (1, 2, 4, 8, 16 s).
  var olderExpiry = -1, newerExpiry = -1, earlierRetry = -1, laterRetry = -1, level = 0
  func response(_ capacity: Int, now: UInt64) -> [UInt8] {
    let ts = offset.map { $0 &+ UInt32(truncatingIfNeeded: now / 1_000_000) }
    return peer.reply(
      path: path, sequence: sequence, capacity: capacity, stamp: ts, accurate: accurate,
      mpBody: mpResponder?.synAckOptionBody() ?? mpJoinResponder?.synAckOptionBody(),
      fastOpenCookie: fastOpenCookie, omitFastOpen: sent, omitAccEcn: sent)
  }
}
private struct PendingJoinReset {
  let path: TcpPath, frame: [UInt8], expires: UInt64, serial: UInt64
}
/// A peer's address and port, the identity of a half-open handshake on one
/// listener; with the local address, the identity of an unsent join reset.
private struct TcpPeerKey: Hashable {
  let high: UInt64, low: UInt64, localHigh: UInt64, localLow: UInt64, port: UInt16
  /// A peer, and for a join reset also the local address it reached.
  init(_ address: NetAddress, _ port: UInt16, local: NetAddress? = nil) {
    high = address.high
    low = address.low
    localHigh = local?.high ?? 0
    localLow = local?.low ?? 0
    self.port = port
  }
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
  private var clock: UInt64 = 0, closed = false
  /// Half-open handshakes. Every segment finds its own through `bySender`
  /// and nothing reads the others: they are chained by expiry (all live
  /// equally long, so admission order is expiry order) and, per retry
  /// level, by retry time (a level's timeout is fixed, so the order in
  /// which entries enter it is the order in which they come due).
  private var slots: [HalfOpen?] = [], freeSlots: [Int] = [], live = 0
  private var bySender: [TcpPeerKey: Int] = [:]
  private var oldest = -1, newest = -1
  private static let retryLevels = 6
  private var retryFirst = [Int](repeating: -1, count: TcpListener.retryLevels)
  private var retryLast = [Int](repeating: -1, count: TcpListener.retryLevels)
  /// Reserved MP_CAPABLE receiver tokens of the half-open handshakes.
  private var reservedTokens: [UInt32: Int] = [:]
  /// Join resets the transmit path refused, by tuple, and their admission
  /// order (which is their expiry order). An order entry whose reset has
  /// gone, or was replaced (another serial), is skipped and compacted away.
  private var joinResets: [TcpPeerKey: PendingJoinReset] = [:]
  private var joinResetOrder: [(key: TcpPeerKey, serial: UInt64)] = []
  private var joinResetSerial: UInt64 = 0
  /// Token-reservation changes since the pump last drained them. Listener
  /// input mutates one value-type listener at a time; carrying the delta
  /// out lets the pump maintain its global index without scanning every
  /// listener or re-entering this one while it is being mutated.
  private var multipathTokenEvents: [(token: UInt32, delta: Int)] = []
  public var pending: Int { live + joinResets.count }
  /// The only destination port whose segments this listener takes.
  public var localPort: UInt16 { port }
  /// Tokens reserved by half-open MP_CAPABLE negotiations.
  func multipathTokens() -> Set<UInt32> {
    Set(reservedTokens.keys)
  }
  /// Whether a half-open MP_CAPABLE negotiation already uses this token.
  func hasMultipathToken(_ token: UInt32) -> Bool {
    reservedTokens[token] != nil
  }
  /// The earliest instant pump() would do work: a half-open's retry or its
  /// expiry. Nil when idle or closed — mirror of TcpConnection.nextDeadline.
  public var nextDeadline: UInt64? {
    guard !closed else { return nil }
    var deadline: UInt64? = oldest >= 0 ? slots[oldest]?.expires : nil
    for first in retryFirst where first >= 0 {
      guard let retryAt = slots[first]?.retryAt else { continue }
      deadline = deadline.map { min($0, retryAt) } ?? retryAt
    }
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
  }
  public mutating func close() {
    closed = true
    var i = oldest
    while i >= 0, let entry = slots[i] {
      releaseMultipathToken(entry)
      i = entry.newerExpiry
    }
    slots.removeAll()
    freeSlots.removeAll()
    bySender.removeAll()
    reservedTokens.removeAll()
    live = 0
    oldest = -1
    newest = -1
    for level in 0..<TcpListener.retryLevels {
      retryFirst[level] = -1
      retryLast[level] = -1
    }
    joinResets.removeAll()
    joinResetOrder.removeAll()
  }

  // MARK: Half-open storage

  private mutating func linkRetry(_ i: Int, level: Int) {
    slots[i]?.level = level
    slots[i]?.earlierRetry = retryLast[level]
    slots[i]?.laterRetry = -1
    if retryLast[level] >= 0 { slots[retryLast[level]]?.laterRetry = i } else { retryFirst[level] = i }
    retryLast[level] = i
  }
  private mutating func unlinkRetry(_ i: Int) {
    guard let e = slots[i] else { return }
    if e.earlierRetry >= 0 { slots[e.earlierRetry]?.laterRetry = e.laterRetry } else {
      retryFirst[e.level] = e.laterRetry
    }
    if e.laterRetry >= 0 { slots[e.laterRetry]?.earlierRetry = e.earlierRetry } else {
      retryLast[e.level] = e.earlierRetry
    }
  }
  /// Admit a half-open handshake; the caller has checked the backlog.
  private mutating func insert(_ entry: consuming HalfOpen) -> Int {
    let key = TcpPeerKey(entry.path.remoteAddress, entry.path.remotePort)
    let i: Int
    if let free = freeSlots.popLast() {
      i = free
      slots[i] = entry
    } else {
      i = slots.count
      slots.append(entry)
    }
    live += 1
    bySender[key] = i
    slots[i]?.olderExpiry = newest
    slots[i]?.newerExpiry = -1
    if newest >= 0 { slots[newest]?.newerExpiry = i } else { oldest = i }
    newest = i
    linkRetry(i, level: 0)
    return i
  }
  /// Retire a half-open handshake and the token reservation it holds.
  private mutating func remove(_ i: Int) {
    guard let e = slots[i] else { return }
    releaseMultipathToken(e)
    unlinkRetry(i)
    if e.olderExpiry >= 0 { slots[e.olderExpiry]?.newerExpiry = e.newerExpiry } else {
      oldest = e.newerExpiry
    }
    if e.newerExpiry >= 0 { slots[e.newerExpiry]?.olderExpiry = e.olderExpiry } else {
      newest = e.olderExpiry
    }
    bySender[TcpPeerKey(e.path.remoteAddress, e.path.remotePort)] = nil
    slots[i] = nil
    freeSlots.append(i)
    live -= 1
  }
  private func joinReset(_ path: TcpPath) -> PendingJoinReset? {
    guard !joinResets.isEmpty,
      let reset = joinResets[TcpPeerKey(path.remoteAddress, path.remotePort, local: path.localAddress)],
      reset.path == path
    else { return nil }
    return reset
  }
  private mutating func dropJoinReset(_ path: TcpPath) {
    joinResets[TcpPeerKey(path.remoteAddress, path.remotePort, local: path.localAddress)] = nil
    if joinResets.isEmpty { joinResetOrder.removeAll(keepingCapacity: true) }
  }

  /// Half-open MP_CAPABLE tokens are reservations while the negotiation is
  /// live. Fallback responders never reserve: their key was not accepted as
  /// multipath state. Events are deltas because the listener cannot touch
  /// the pump's index while the pump is mutating this listener.
  private mutating func reserveMultipathToken(_ responder: MpResponder?) -> UInt32? {
    guard let responder, responder.outcome != .fallback else { return nil }
    let token = mptcpToken(responder.localKey, sha256: sha256)
    multipathTokenEvents.append((token: token, delta: 1))
    reservedTokens[token, default: 0] += 1
    return token
  }

  private mutating func releaseMultipathToken(_ entry: HalfOpen) {
    guard entry.mpTokenReserved else { return }
    multipathTokenEvents.append((token: entry.mpToken, delta: -1))
    if let count = reservedTokens[entry.mpToken] {
      reservedTokens[entry.mpToken] = count > 1 ? count - 1 : nil
    }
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
    while oldest >= 0, let entry = slots[oldest], entry.expires <= now { remove(oldest) }
    var passed = 0
    while passed < joinResetOrder.count {
      let item = joinResetOrder[passed]
      if let reset = joinResets[item.key], reset.serial == item.serial {
        guard reset.expires <= now else { break }
        joinResets[item.key] = nil
      }
      passed += 1
    }
    if passed > 0 { joinResetOrder.removeFirst(passed) }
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
      let key = TcpPeerKey(path.remoteAddress, path.remotePort, local: path.localAddress)
      joinResetSerial &+= 1
      joinResets[key] = PendingJoinReset(
        path: path, frame: frame, expires: tcpLater(now, 60_000_000_000), serial: joinResetSerial)
      // Resets that left since leave their order entries behind; drop them
      // before the order outgrows what the backlog can hold twice over.
      if joinResetOrder.count >= 2 * limit {
        joinResetOrder.removeAll { joinResets[$0.key]?.serial != $0.serial }
      }
      joinResetOrder.append((key: key, serial: joinResetSerial))
    }
    return .pending
  }
  private mutating func reply(_ i: Int, now: UInt64, emit: (TcpPath, [UInt8]) -> Bool) {
    guard let e = slots[i] else { return }
    if emit(e.path, e.response(capacity, now: now)) {
      let rto = e.sent ? min(16_000_000_000, e.rto * 2) : e.rto
      slots[i]?.rto = rto
      slots[i]?.sent = true
      slots[i]?.retryAt = tcpLater(now, rto)
      // Its next retry is the latest of the level it enters.
      unlinkRetry(i)
      linkRetry(i, level: e.sent ? min(TcpListener.retryLevels - 1, e.level + 1) : 1)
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
    if let reset = joinReset(path) {
      if p.flags & 4 != 0 || emit(path, reset.frame) { dropJoinReset(path) }
      return .pending
    }
    if live > 0, let i = bySender[TcpPeerKey(path.remoteAddress, path.remotePort)], let e = slots[i] {
      guard path == e.path else { return .ignored }
      if p.flags & 4 != 0 {
        if e.sent, p.sequence == e.peer.sequence &+ 1, p.flags & 16 == 0 || p.ack == e.sequence &+ 1
        {
          remove(i)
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
          remove(i)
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
      remove(i)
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
    if let token = reserveMultipathToken(responder) {
      halfOpen.mpTokenReserved = true
      halfOpen.mpToken = token
    }
    reply(insert(halfOpen), now: now, emit: emit)
    return .pending
  }
  /// Call on timer and writable notifications. Half-opens expire even when
  /// TX cannot publish. The caller closes this listener on interface removal.
  public mutating func pump(at now: UInt64, emit: (TcpPath, [UInt8]) -> Bool) {
    guard advance(now) else { return }
    if !joinResets.isEmpty {
      for item in joinResetOrder {
        guard let reset = joinResets[item.key], reset.serial == item.serial else { continue }
        if emit(reset.path, reset.frame) { joinResets[item.key] = nil }
      }
      joinResetOrder.removeAll { joinResets[$0.key]?.serial != $0.serial }
    }
    // Within a level the entries come due in order, so each walk ends at
    // the first one still waiting. A reply that left moves its entry to a
    // later level, where it is not due.
    for level in 0..<TcpListener.retryLevels {
      var i = retryFirst[level]
      while i >= 0, let entry = slots[i], entry.retryAt <= now {
        let later = entry.laterRetry
        reply(i, now: now, emit: emit)
        i = later
      }
    }
  }
}
