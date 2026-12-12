import TarwinNetIPv6
/// A listener of TCP connections (decision NET-074). A segment reaches it as
/// a view of its packet and every answer (a SYN/ACK, a join rejection) is
/// written into room held inline and handed on as a view; the forms that
/// take and hand on arrays are wrappers in `LegacyArrayForms.swift`.

public enum TcpListenInput: ~Copyable {
  case ignored, pending, full
  case established(TcpConnection)
}

/// A half-open backlog for a single reserved local address, port, interface
/// and epoch. Serialize with established-connection demux and accept queues.
public struct TcpListener: ~Copyable {
  /// Release listener backlog storage only when hosted creation made it.
  /// A kernel composition's memory outlives every listener formatted in it
  /// and is never the listener's to release.
  deinit {
    if storageOwned {
      joinResetStorage.deallocate()
      halfOpenStorage.deallocate()
    }
  }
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
  private let local: NetAddress, port: UInt16, interface: UInt64, epoch: UInt64, limit: Int,
    capacity: Int, control: TcpControlLaw
  /// True when `local` is the family unspecified address: the listener
  /// accepts a SYN for any assigned local destination of that family.
  private let wildcard: Bool
  private var clock: UInt64 = 0, closed = false
  /// Backlog storage and its ownership. The fixed tables below are handles
  /// formatted in this memory; the memory itself belongs to composition
  /// unless hosted creation set `storageOwned`.
  private let halfOpenStorage: UnsafeMutableBufferPointer<UInt64>
  private let joinResetStorage: UnsafeMutableBufferPointer<UInt64>
  private let storageOwned: Bool
  /// Half-open handshakes (decision NET-072): every segment finds its own
  /// and nothing reads the others. The table also counts the MP_CAPABLE
  /// receiver tokens they reserve.
  private let halfOpens: TcpHalfOpenTable
  /// Join resets the transmit path refused (decision NET-073), found by
  /// tuple and kept in admission order, which is their expiry order.
  private let joinResets: TcpJoinResetTable
  public var pending: Int { halfOpens.count + joinResets.count }
  /// The endpoint-supplied accept backlog this listener was created with.
  /// The same limit governs half-open admission and the worker's promoted
  /// stream queue, so the worker reads it here rather than duplicating it in
  /// a hosted dictionary keyed by listener object.
  public var backlog: Int { limit }
  /// The only destination port whose segments this listener takes.
  public var localPort: UInt16 { port }
  /// Tokens reserved by half-open MP_CAPABLE negotiations.
  func eachMultipathToken(_ body: (UInt32) -> Void) {
    var name = halfOpens.oldest
    while let i = name, let entry = halfOpens.entry(i) {
      if entry.mpTokenReserved { body(entry.mpToken) }
      name = halfOpens.newer(than: i)
    }
  }
  /// Whether a half-open MP_CAPABLE negotiation already uses this token.
  func hasMultipathToken(_ token: UInt32) -> Bool {
    halfOpens.reserves(token)
  }
  /// The earliest instant pump() would do work: a half-open's retry or its
  /// expiry. Nil when idle or closed — mirror of TcpConnection.nextDeadline.
  public var nextDeadline: UInt64? {
    guard !closed else { return nil }
    var deadline: UInt64? = halfOpens.oldest.flatMap { halfOpens.entry($0)?.expires }
    for level in 0..<TcpHalfOpenTable.retryLevels {
      guard let retryAt = halfOpens.firstRetry(level: level).flatMap({ halfOpens.entry($0)?.retryAt })
      else { continue }
      deadline = deadline.map { min($0, retryAt) } ?? retryAt
    }
    guard joinResets.count > 0 else { return deadline }
    return min(deadline ?? clock, clock)
  }
  /// Server cookie authority for passive Fast Open. nil disables the
  /// mechanism: cookie options and SYN data fall back to ordinary handshake.
  private let fastOpen: TcpFastOpenAuthority?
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
  private let multipathJoinParameters: ((UInt32, NetAddress) -> (nonce: UInt32, addressId: UInt8)?)?
  /// Words of owner memory the two fixed backlog tables need for `backlog`.
  /// The tables share the listener's admission limit, so each is sized to
  /// the whole backlog even though their live entries together never exceed
  /// it. Nil when the backlog is outside the listener's bounds.
  public static func storageWords(backlog: Int) -> (halfOpen: Int, joinReset: Int)? {
    guard (1...1024).contains(backlog),
      let halfOpen = TcpHalfOpenTable.storageWords(capacity: backlog),
      let joinReset = TcpJoinResetTable.storageWords(capacity: backlog)
    else { return nil }
    return (halfOpen: halfOpen, joinReset: joinReset)
  }
  /// A listener whose half-open and join-reset tables are formatted in
  /// owner memory. Each storage must have at least the corresponding
  /// `storageWords(backlog:)` words; the keys seed their SipHash indexes and
  /// are composition-drawn unpredictable material. When `ownsStorage` is
  /// true the listener releases both buffers at destruction (the hosted
  /// form); when false they remain composition memory. A nil creation
  /// leaves both buffers in the caller's hands either way.
  public init?(
    serverEntitled: Bool, local: NetAddress, port: UInt16, interface: UInt64, epoch: UInt64,
    backlog: Int, receiveBytes: Int, control: TcpControlLaw = .bbr,
    fastOpen: TcpFastOpenAuthority? = nil,
    multipathKeys: (() -> UInt64)? = nil,
    multipathJoin: (
      lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8
    )? = nil,
    multipathJoinParameters: ((UInt32, NetAddress) -> (nonce: UInt32, addressId: UInt8)?)? = nil,
    halfOpenStorage: UnsafeMutableBufferPointer<UInt64>, halfOpenKey: (UInt64, UInt64),
    joinResetStorage: UnsafeMutableBufferPointer<UInt64>, joinResetKey: (UInt64, UInt64),
    ownsStorage: Bool
  ) {
    guard serverEntitled, port != 0, interface != 0,
      epoch != 0,
      (1...1024).contains(backlog), (1...1_048_576).contains(receiveBytes),
      let halfOpens = TcpHalfOpenTable(
        formatting: halfOpenStorage, capacity: backlog, key: halfOpenKey),
      let joinResets = TcpJoinResetTable(
        formatting: joinResetStorage, capacity: backlog, key: joinResetKey)
    else { return nil }
    self.local = local
    wildcard = local.isUnspecified
    self.port = port
    self.interface = interface
    self.epoch = epoch
    limit = backlog
    capacity = receiveBytes
    self.control = control
    self.halfOpenStorage = halfOpenStorage
    self.joinResetStorage = joinResetStorage
    storageOwned = ownsStorage
    self.halfOpens = halfOpens
    self.joinResets = joinResets
    self.fastOpen = fastOpen
    self.multipathKeys = multipathKeys
    self.multipathJoin = multipathJoin
    self.multipathJoinParameters = multipathJoinParameters
  }
  /// Retire every handshake. `multipathTokenChange` is told of each token
  /// reservation that ends, as it is by `input` and `pump`.
  public mutating func close(multipathTokenChange: (UInt32, Int) -> Void = { _, _ in }) {
    closed = true
    var name = halfOpens.oldest
    while let i = name, let entry = halfOpens.entry(i) {
      if entry.mpTokenReserved { multipathTokenChange(entry.mpToken, -1) }
      name = halfOpens.newer(than: i)
    }
    halfOpens.removeAll()
    joinResets.removeAll()
  }

  // MARK: Half-open storage

  /// Retire a half-open handshake and report the token reservation it
  /// held; the table stopped counting it when the handshake left.
  private mutating func remove(_ i: Int, _ tokenChange: (UInt32, Int) -> Void) {
    if let entry = halfOpens.remove(i), entry.mpTokenReserved { tokenChange(entry.mpToken, -1) }
  }
  /// The unsent join reset of this path, with its name.
  private func joinReset(_ path: TcpPath) -> (name: Int, reset: TcpJoinReset)? {
    guard let name = joinResets.find(path), let reset = joinResets.entry(name), reset.path == path
    else { return nil }
    return (name, reset)
  }

  private mutating func advance(_ now: UInt64, _ tokenChange: (UInt32, Int) -> Void) -> Bool {
    guard !closed, now >= clock else { return false }
    clock = now
    while let i = halfOpens.oldest, let entry = halfOpens.entry(i), entry.expires <= now {
      remove(i, tokenChange)
    }
    while let i = joinResets.oldest, let reset = joinResets.entry(i), reset.expires <= now {
      _ = joinResets.remove(i)
    }
    return true
  }
  /// Write a join rejection into room held here and offer it to the
  /// transmit path; false when the path refused it.
  private func send(_ reset: TcpJoinReset, emit: (TcpPath, PacketBytes) -> Bool) -> Bool {
    var room = TcpHeaderSpace()
    return room.compose({ reset.write(to: &$0) }, then: { emit(reset.path, $0) })
  }
  private mutating func rejectJoin(
    path: TcpPath, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, reason: UInt8 = 1,
    now: UInt64,
    emit: (TcpPath, PacketBytes) -> Bool
  ) -> TcpListenInput {
    let reset = TcpJoinReset(
      path: path, sequence: sequence, acknowledgment: acknowledgment, flags: flags, reason: reason,
      expires: tcpLater(now, 60_000_000_000))
    if !send(reset, emit: emit), pending < limit { _ = joinResets.insert(reset) }
    return .pending
  }
  private mutating func reply(_ i: Int, now: UInt64, emit: (TcpPath, PacketBytes) -> Bool) {
    guard let e = halfOpens.entry(i), let level = halfOpens.level(of: i) else { return }
    var room = TcpHeaderSpace()
    let capacity = capacity
    if room.compose({ e.writeResponse(capacity, now: now, to: &$0) }, then: { emit(e.path, $0) }) {
      let rto = e.sent ? min(16_000_000_000, e.rto * 2) : e.rto
      halfOpens.update(i) {
        $0.rto = rto
        $0.sent = true
        $0.retryAt = tcpLater(now, rto)
      }
      // Its next retry is the latest of the level it enters.
      _ = halfOpens.enterRetry(i, level: e.sent ? min(TcpHalfOpenTable.retryLevels - 1, level + 1) : 1)
    }
  }
  /// Draw a unique token for this host. The listener checks its own
  /// half-open keys directly; composition answers from the pump-wide token
  /// index, independent fixed memory that cannot re-enter the listener
  /// currently being mutated.
  private func drawMultipathResponder(tokenInUse: (UInt32) -> Bool) -> MpResponder? {
    guard let draw = multipathKeys else { return nil }
    for _ in 0..<16 {
      let key = draw()
      let token = mptcpToken(key)
      if !hasMultipathToken(token), !tokenInUse(token) { return MpResponder(key: key) }
    }
    return nil
  }

  /// The route provider excludes reserved/established tuples. Generate fresh
  /// unpredictable ISS and (if offered) timestamp offsets only on admission.
  /// Egress authorization and pacing are mandatory inside emit, even on retries.
  ///
  /// `emit` is handed each answer as a view valid for the length of the
  /// call. `multipathTokenInUse` answers for the tokens of the rest of the
  /// host; `multipathTokenChange` is told, as it happens, of each token a
  /// half-open MP_CAPABLE handshake reserves (+1) or stops reserving (-1).
  /// All three are called while this listener is being changed, so none may
  /// reach it. `makeConnection` is the composition's promotion factory: it
  /// creates the connection over memory its owner already controls (the
  /// connection table's slab in the kernel profile, one allocation in the
  /// hosted form). A nil answer means no promotion memory is available; the
  /// handshake is left to be retried rather than half-established.
  mutating func inputPromoting(
    _ p: TcpArrival, path: TcpPath, interface: UInt64, epoch: UInt64,
    at now: UInt64, permit: (TcpArrival) -> Bool, initial: () -> (UInt32, UInt32?),
    canPromote: () -> Bool, emit: (TcpPath, PacketBytes) -> Bool,
    multipathTokenInUse: (UInt32) -> Bool = { _ in false },
    multipathTokenChange: (UInt32, Int) -> Void = { _, _ in },
    makeConnection: (
      _ path: TcpPath, _ localNext: UInt32, _ peer: TcpPeerSyn, _ payload: PacketBytes,
      _ capacity: Int, _ timestampOffset: UInt32?, _ now: UInt64, _ control: TcpControlLaw,
      _ multipathResponder: MpResponder?, _ multipathJoinResponder: MpJoinResponder?,
      _ earlySynReceived: Bool
    ) -> TcpConnection?
  ) -> TcpListenInput {
    // Offload consumption stamps once at entry: every encode downstream —
    // SYN/ACK replies, promoted connections, join rejections — inherits it.
    var path = path
    path.checksumOffload = checksumOffload
    path.tcpSegmentationFrameBytes = tcpSegmentationFrameBytes
    guard interface == self.interface, epoch == self.epoch,
      wildcard || path.localAddress == local,
      path.localPort == port,
      path.matches(p.segment), permit(p), advance(now, multipathTokenChange)
    else { return .ignored }
    if let held = joinReset(path) {
      if p.flags & 4 != 0 || send(held.reset, emit: emit) { _ = joinResets.remove(held.name) }
      return .pending
    }
    if let i = halfOpens.find(path.remoteAddress, path.remotePort), let e = halfOpens.entry(i) {
      guard path == e.path else { return .ignored }
      if p.flags & 4 != 0 {
        if e.sent, p.sequence == e.peer.sequence &+ 1, p.flags & 16 == 0 || p.ack == e.sequence &+ 1
        {
          remove(i, multipathTokenChange)
        }
        return .ignored
      }
      if p.flags & 0x3f == 2, p.sequence == e.peer.sequence, p.payload.count == 0 {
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
      responder?.receiveAck(option: p.multipath(0))
      var joinResponder = e.mpJoinResponder
      if joinResponder != nil {
        joinResponder?.receiveAck(option: p.multipath(1))
        if joinResponder?.outcome == MpJoinResponder.Outcome.failed || p.payload.count > 0
          || p.flags & 1 != 0
        {
          remove(i, multipathTokenChange)
          return rejectJoin(
            path: path, sequence: p.ack, acknowledgment: 0, flags: 4, now: now, emit: emit)
        }
      }
      guard canPromote() else { return .full }
      guard
        var c = makeConnection(
          path, p.ack, e.peer, PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)),
          capacity, e.offset, now, control, responder, joinResponder, false)
      else { return .ignored }
      c.delayedAcknowledgementDelay = delayedAcknowledgementDelay
      guard c.input(p, at: now, admit: { (_: TcpArrival) in true }) else { return .ignored }
      remove(i, multipathTokenChange)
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
      guard let token = body.with({ MpJoin.decode($0) })?.receiverToken, let keys = join.lookup(token)
      else {
        return rejectJoin(
          path: path, sequence: 0, acknowledgment: p.sequence &+ 1 &+ UInt32(p.payload.count),
          flags: 20, now: now, emit: emit)
      }
      guard pending < limit else { return .full }
      let parameters: (nonce: UInt32, addressId: UInt8)
      if let resolve = multipathJoinParameters {
        guard let issued = resolve(token, path.localAddress) else {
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
      body.with { jr.receiveSyn(option: $0) }
      guard jr.outcome != MpJoinResponder.Outcome.failed else {
        return rejectJoin(
          path: path, sequence: 0, acknowledgment: p.sequence &+ 1 &+ UInt32(p.payload.count),
          flags: 20, now: now, emit: emit)
      }
      joinResponder = jr
    }
    guard pending < limit else { return .full }
    let (iss, ts) = initial()
    var issuedCookie: TcpOptionBytes?
    var fastOpenValid = false
    if joinResponder == nil, let authority = fastOpen {
      if syn.fastOpenCookieRequest, p.payload.count == 0 {
        issuedCookie = authority.issue(client: path.remoteAddress, at: now)
      } else if let cookie = syn.fastOpenCookie,
        cookie.with({ authority.valid($0, client: path.remoteAddress, at: now) }), canPromote()
      {
        // RFC 7413 section 4.2: data in a SYN is accepted only when the
        // connection can be handed on at once. A listener that cannot
        // promote answers as to an ordinary SYN, so a half-open handshake
        // never holds payload (decision NET-072).
        fastOpenValid = true
        syn.fastOpenAcceptedBytes = min(syn.payloadBytes, capacity)
      }
    }
    var responder: MpResponder?
    if joinResponder == nil, let body = syn.mpSynBody {
      responder = drawMultipathResponder(tokenInUse: multipathTokenInUse)
      body.with { responder?.receiveSyn(option: $0) }
    }
    if fastOpenValid {
      // RFC 7413 server fast open: cookie validation is the authorization
      // to expose the connection before the final ACK. The connection owns
      // SYN/ACK retransmission from birth; no half-open copy remains here.
      let accurate = control == .prague
      let tsValue = p.options.timestamp == nil ? nil : ts
      let capacity = capacity
      // Dropped fallback data belongs to the peer's post-handshake
      // retransmission, never to listener memory. Promotion memory is
      // committed before the SYN/ACK answer: answering first and then
      // failing creation would half-establish the peer without an owner here.
      guard let accepted = p.payload.slice(0, syn.fastOpenAcceptedBytes),
        var c = makeConnection(
          path, iss &+ 1, syn, accepted, capacity, tsValue, now, control,
          responder, joinResponder, true)
      else { return .ignored }
      var room = TcpHeaderSpace()
      _ = room.compose({
        syn.writeReply(
          path: path, sequence: iss, capacity: capacity,
          stamp: tsValue.map { $0 &+ UInt32(truncatingIfNeeded: now / 1_000_000) },
          accurate: accurate,
          mpResponder: responder, mpJoinResponder: joinResponder,
          fastOpenCookie: issuedCookie, to: &$0)
      }, then: { emit(path, $0) })
      c.delayedAcknowledgementDelay = delayedAcknowledgementDelay
      return .established(c)
    }
    var halfOpen = TcpHalfOpen(
      path: path, peer: syn, sequence: iss,
      offset: p.options.timestamp == nil ? nil : ts, expires: tcpLater(now, 60_000_000_000),
      retryAt: now, accurate: control == .prague, fastOpenCookie: issuedCookie,
      mpResponder: responder, mpJoinResponder: joinResponder)
    // A half-open MP_CAPABLE token is a reservation while the negotiation
    // is live. A fallback responder reserves none: its key was not accepted
    // as multipath state.
    if let responder, responder.outcome != MpHandshake.Outcome.fallback {
      halfOpen.mpTokenReserved = true
      halfOpen.mpToken = mptcpToken(responder.localKey)
      multipathTokenChange(halfOpen.mpToken, 1)
    }
    // Admission above proved both a free table slot and the absence of
    // this peer, so fixed-table insertion cannot refuse.
    guard let inserted = halfOpens.insert(halfOpen) else { preconditionFailure() }
    reply(inserted, now: now, emit: emit)
    return .pending
  }
  /// Call on timer and writable notifications. Half-opens expire even when
  /// TX cannot publish. The caller closes this listener on interface removal.
  @_disfavoredOverload
  public mutating func pump(
    at now: UInt64, emit: (TcpPath, PacketBytes) -> Bool,
    multipathTokenChange: (UInt32, Int) -> Void = { _, _ in }
  ) {
    guard advance(now, multipathTokenChange) else { return }
    var name = joinResets.oldest
    while let i = name, let reset = joinResets.entry(i) {
      name = joinResets.newer(than: i)
      if send(reset, emit: emit) { _ = joinResets.remove(i) }
    }
    // Within a level the entries come due in order, so each walk ends at
    // the first one still waiting. A reply that left moves its entry to a
    // later level, where it is not due.
    for level in 0..<TcpHalfOpenTable.retryLevels {
      var name = halfOpens.firstRetry(level: level)
      while let i = name, let entry = halfOpens.entry(i), entry.retryAt <= now {
        name = halfOpens.laterRetry(than: i)
        reply(i, now: now, emit: emit)
      }
    }
  }
}
