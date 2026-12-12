/// RFC 9293 passive-open machinery. The listener owns everything that is
/// listener policy rather than per-connection transport: the half-open
/// table, SYN/ACK retransmission, the accept queue, half-open expiry, RST
/// handling for stray segments, and stateless SYN cookies when the backlog
/// is under pressure. Address tuples are a composition concern: callers
/// identify flows with a `TcpListenerKey` derived from the tuple.
///
/// The listener never allocates connection state on the composition's
/// behalf. Half-open records and pending accepts live in fixed caller-owned
/// buffers; packet input reports directives through a synchronous closure,
/// so neither packet processing nor timer scans allocate. A half-open flow
/// that completes its handshake produces `.feedConnection`, which is
/// exactly the point where the composition instantiates the core and feeds
/// the segment in.
public struct TcpListenerKey: Hashable, Sendable {
  public var low: UInt64
  public var high: UInt64

  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }

  /// Derive a key from the opaque bytes of an address tuple. Any stable,
  /// collision-resistant reduction of the tuple is acceptable; this FNV-1a
  /// pair is the convenient default for compositions without their own.
  public init(bytes: UnsafeBufferPointer<UInt8>) {
    var low: UInt64 = 0xcbf29ce484222325
    var high: UInt64 = 0x9e3779b97f4a7c15
    guard let base = bytes.baseAddress else {
      self.init(low: low, high: high)
      return
    }
    for index in 0..<bytes.count {
      low = (low ^ UInt64(base[index])) &* 0x100000001b3
      high = (high &+ UInt64(base[index]) &+ UInt64(index)) &* 0xff51afd7ed558ccd
    }
    self.init(low: low, high: high)
  }
}

public enum TcpListenerDirective: Equatable, Sendable {
  /// Emit the SYN/ACK for a stateful half-open entry. The entry is in the
  /// listener and carries the negotiated parameters; this directive covers
  /// both the first answer and a peer SYN retransmission that must be
  /// answered again. Timer-driven retransmissions are reported by `poll`.
  case sendSynAck(key: TcpListenerKey)
  /// Instantiate or reuse the connection core for this flow and feed it
  /// the segment: the half-open entry exists and this is the completing
  /// ACK (or more handshake evidence) of a stateful handshake.
  case feedConnection(key: TcpListenerKey)
  /// Instantiate a connection immediately for cookie-valid RFC 7413 SYN
  /// payload and feed it the original SYN. The listener deliberately keeps
  /// no half-open entry: once promoted, retransmission and the final ACK
  /// belong entirely to the connection core and the composition's ordinary
  /// connection demux. `answerCookie` is the fresh cookie to place in the
  /// SYN/ACK; nil means keying policy could not issue one, not that the
  /// already validated inbound cookie was invalid.
  case fastOpenConnection(key: TcpListenerKey, answerCookie: TcpFastOpenCookieValue?)
  /// Emit a stateless SYN/ACK carrying a SYN-cookie initial sequence
  /// number. No connection state exists; if the handshake completes the
  /// cookie comes back as `acknowledgment - 1`.
  case statelessSynAck(
    key: TcpListenerKey, initialSendSequence: TcpSequenceNumber,
    initialReceiveSequence: TcpSequenceNumber,
    maximumSegmentSizeIndex: Int)
  /// A stateless-cookie handshake completed: the composition instantiates
  /// the connection core in SYN-RECEIVED, reconstructing negotiation state
  /// from the original SYN, which the composition must still hold or can
  /// infer from the peer's final ACK options. The cookie's MSS index is
  /// returned for the core's initial `maximumSegmentSize` selection.
  case cookieHandshakeCompleted(key: TcpListenerKey, maximumSegmentSizeIndex: Int)
  /// Answer a segment that does not belong to any flow with a reset, as
  /// RFC 9293 requires for a non-listening endpoint and for unacceptable
  /// acknowledgment evidence.
  case reset
  /// Silently discard. Handshake retransmissions already answered and
  /// out-of-window noise take this path.
  case discard
}

/// The bounded MSS table a SYN cookie can encode. Cookies carry a three-bit
/// index rather than the peer's MSS value, so every representable value is
/// explicit and fixed.
public struct TcpListenerMssTable: Equatable, Sendable {
  private var values: InlineArray<8, UInt16>
  public private(set) var count: Int

  /// RFC cookie encoding's conventional table. Index 0 is the listener's
  /// own MSS; the remaining entries round peer offers down without
  /// inflating them.
  public init() {
    values = [1460, 1440, 1400, 1380, 1320, 1280, 1220, 536]
    count = 8
  }

  /// Copy one to eight entries. Nil for an empty or unencodable table.
  public init?(copying source: UnsafeBufferPointer<UInt16>) {
    guard source.count >= 1, source.count <= 8, let base = source.baseAddress else { return nil }
    values = InlineArray<8, UInt16>(repeating: 0)
    count = source.count
    for index in 0..<source.count { values[index] = base[index] }
  }

  public subscript(index: Int) -> UInt16 {
    precondition(index >= 0 && index < count)
    return values[index]
  }

  public static func == (left: TcpListenerMssTable, right: TcpListenerMssTable) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<left.count where left[index] != right[index] { return false }
    return true
  }
}

public struct TcpListenerConfiguration: Equatable, Sendable {
  /// Maximum simultaneous stateful half-open flows. Beyond this the
  /// listener either drops new SYNs or answers them with SYN cookies.
  public var backlogCapacity = 256
  /// Maximum flows whose handshake completed and which await accept.
  public var acceptCapacity = 256
  /// SYN/ACK retransmission attempts for stateful half-open flows before
  /// the entry is abandoned. RFC 9293 leaves the exact budget to policy;
  /// five covers the classic 1-2-4-8-16 second progression.
  public var synAckRetries = 5
  /// First SYN/ACK retransmission interval; it doubles per attempt.
  public var synAckInitialInterval: UInt64 = 1_000_000_000
  /// Half-open absolute lifetime cap, independent of retransmission state.
  public var halfOpenLifetime: UInt64 = 75_000_000_000
  /// When true the listener answers new SYNs with stateless SYN cookies
  /// only once the stateful backlog is full; when false it never uses
  /// cookies and drops new SYNs beyond capacity.
  public var cookiesUnderPressure = true
  /// Validity of one cookie time quantum. Two adjacent quanta are accepted
  /// on validation, so cookies live between one and two of these.
  public var cookieQuantum: UInt64 = 64_000_000_000
  /// The MSS table SYN cookies index into. Cookies cannot carry the peer's
  /// MSS option value directly, only an index into a small table of the
  /// values the listener is willing to speak; the reconstruction is exact
  /// because the index round-trips. Index 0 must be the listener's own MSS.
  public var cookieMssTable = TcpListenerMssTable()

  public init() {}
}

/// One stateful half-open flow. The listener tracks exactly enough to
/// retransmit the SYN/ACK, expire the entry, and recognize the handshake's
/// completing ACK; everything else belongs to the connection core once it
/// exists.
public struct TcpHalfOpen: Equatable, Sendable {
  public var key: TcpListenerKey
  public var initialSendSequence: TcpSequenceNumber
  public var initialReceiveSequence: TcpSequenceNumber
  public var peerMaximumSegmentSize: UInt16
  public var peerWindowScale: UInt8?
  public var timestamps = false
  public var selectiveAcknowledgments = false
  /// Cookie the SYN/ACK must repeat on retransmission when this half-open
  /// entry answered a Fast Open request or cookie. Nil means no Fast Open
  /// option is emitted. This is listener-owned wire state because SYN/ACK
  /// retransmission precedes connection-core ownership.
  public var fastOpenAnswer: TcpFastOpenCookieValue?
  public var created: UInt64
  public var lastTouched: UInt64
  public var retransmissions = 0
  public var nextRetransmission: UInt64

  public init(
    key: TcpListenerKey, iss: TcpSequenceNumber, irs: TcpSequenceNumber,
    peerMaximumSegmentSize: UInt16, peerWindowScale: UInt8?,
    timestamps: Bool, selectiveAcknowledgments: Bool, now: UInt64,
    retransmissionInterval: UInt64, fastOpenAnswer: TcpFastOpenCookieValue? = nil
  ) {
    self.key = key
    initialSendSequence = iss
    initialReceiveSequence = irs
    self.peerMaximumSegmentSize = peerMaximumSegmentSize
    self.peerWindowScale = peerWindowScale
    self.timestamps = timestamps
    self.selectiveAcknowledgments = selectiveAcknowledgments
    self.fastOpenAnswer = fastOpenAnswer
    created = now
    lastTouched = now
    nextRetransmission = now &+ retransmissionInterval
  }
}

public struct TcpListenerEvents: Equatable, Sendable {
  /// A new stateful half-open entry appeared. The composition must emit the
  /// SYN/ACK — the listener reports the negotiated parameters through the
  /// `TcpHalfOpen` it returns from `input`.
  public var halfOpenCreated = false
  /// A handshake completed, statefully or through a cookie.
  public var handshakeCompleted = false
  /// The accept queue is now nonempty where it was empty.
  public var acceptAvailable = false
  /// A half-open entry was abandoned (timeout, retransmission budget or
  /// reset) and its composition-side state, if any, is dead.
  public var halfOpenAbandoned = false
  /// A cookie-valid Fast Open SYN was promoted directly to connection
  /// ownership. Composition uses this to distinguish immediate pre-accept
  /// data availability from an ordinary completed handshake.
  public var fastOpenPromoted = false
  public init() {}
}

/// Fixed-memory passive-open machinery. `halfOpenStorage` and
/// `acceptStorage` are dense caller-owned tables whose capacities bound the
/// configured stateful backlog and accept queue. The core keeps only counts
/// and normalized key state inline; copying the core is a composition
/// ownership error because copies would share the same tables while
/// diverging in those counts.
public struct TcpListenerCore {
  public private(set) var configuration: TcpListenerConfiguration
  private var halfOpenStorage: UnsafeMutableBufferPointer<TcpHalfOpen>
  private var acceptStorage: UnsafeMutableBufferPointer<TcpListenerKey>
  private var halfOpenEntries = 0
  private var acceptEntries = 0
  /// Cookie integrity key in HMAC-normalized fixed form. Rotation policy is
  /// the composition's; rotating invalidates in-flight cookies, exactly the
  /// standard cost.
  private var cookieSecret: TcpHmacSha256Key

  /// Format a listener over caller-owned table storage. Both buffers must
  /// contain initialized elements across their full capacity; the core uses
  /// only dense prefixes but assigns through typed memory. Nil when either
  /// configured capacity is negative or exceeds the storage supplied for
  /// it. Empty storage is valid for a zero configured capacity.
  public init?(
    configuration: TcpListenerConfiguration = TcpListenerConfiguration(),
    secret: UnsafeBufferPointer<UInt8>,
    halfOpenStorage: UnsafeMutableBufferPointer<TcpHalfOpen>,
    acceptStorage: UnsafeMutableBufferPointer<TcpListenerKey>
  ) {
    guard configuration.backlogCapacity >= 0,
      configuration.backlogCapacity <= halfOpenStorage.count,
      configuration.acceptCapacity >= 0,
      configuration.acceptCapacity <= acceptStorage.count
    else { return nil }
    self.configuration = configuration
    cookieSecret = TcpHmacSha256Key(secret)
    self.halfOpenStorage = halfOpenStorage
    self.acceptStorage = acceptStorage
  }

  public mutating func rotateSecret(_ secret: UnsafeBufferPointer<UInt8>) {
    cookieSecret = TcpHmacSha256Key(secret)
  }

  public var halfOpenCount: Int { halfOpenEntries }
  public var pendingAcceptCount: Int { acceptEntries }

  /// Pop the next flow awaiting accept, FIFO.
  public mutating func accept() -> TcpListenerKey? {
    guard acceptEntries > 0 else { return nil }
    let key = acceptStorage[0]
    for index in 1..<acceptEntries { acceptStorage[index - 1] = acceptStorage[index] }
    acceptEntries -= 1
    return key
  }

  public func halfOpenEntry(_ key: TcpListenerKey) -> TcpHalfOpen? {
    guard let index = halfOpenIndex(key) else { return nil }
    return halfOpenStorage[index]
  }

  private func halfOpenIndex(_ key: TcpListenerKey) -> Int? {
    for index in 0..<halfOpenEntries where halfOpenStorage[index].key == key { return index }
    return nil
  }

  private mutating func removeHalfOpen(at index: Int) {
    precondition(index >= 0 && index < halfOpenEntries)
    for moving in (index + 1)..<halfOpenEntries {
      halfOpenStorage[moving - 1] = halfOpenStorage[moving]
    }
    halfOpenEntries -= 1
  }

  private mutating func appendAccept(_ key: TcpListenerKey) {
    precondition(acceptEntries < configuration.acceptCapacity)
    acceptStorage[acceptEntries] = key
    acceptEntries += 1
  }

  private mutating func removeAccept(_ key: TcpListenerKey) {
    var index = 0
    while index < acceptEntries {
      if acceptStorage[index] == key {
        for moving in (index + 1)..<acceptEntries {
          acceptStorage[moving - 1] = acceptStorage[moving]
        }
        acceptEntries -= 1
      } else {
        index += 1
      }
    }
  }

  // MARK: - SYN cookies

  private func cookieMac(key: TcpListenerKey, quantum: UInt64, mssIndex: Int) -> UInt32 {
    var mac = TcpHmacSha256(key: cookieSecret)
    mac.append(quad: key.low)
    mac.append(quad: key.high)
    mac.append(quad: quantum)
    mac.append(word: UInt16(mssIndex))
    let digest = mac.digest()
    return UInt32(digest[0]) << 16 | UInt32(digest[1]) << 8 | UInt32(digest[2])
  }

  /// Encode one cookie initial sequence number. Layout: low 24 bits the
  /// truncated MAC of the flow and full time quantum, then a 3-bit MSS-table
  /// index, then the low 5 bits of that quantum. Validation reconstructs the
  /// full current or previous quantum, so a cookie remains valid across one
  /// boundary without becoming valid again when the encoded time bits wrap.
  public func cookieSequence(key: TcpListenerKey, mssIndex: Int, now: UInt64) -> TcpSequenceNumber {
    let quantum = now / max(configuration.cookieQuantum, 1)
    let index = min(max(mssIndex, 0), 7)
    let mac = cookieMac(key: key, quantum: quantum, mssIndex: index) & 0xffffff
    let encoded = mac
      | UInt32(UInt32(index) & 0x7) << 24
      | UInt32(UInt32(quantum) & 0x1f) << 27
    return TcpSequenceNumber(encoded)
  }

  /// Validate a cookie returning as `acknowledgment - 1`. Returns the MSS
  /// index when valid. The current and previous full time quanta are the
  /// only candidates whose low bits may match the cookie's five time bits.
  public func validateCookie(
    _ sequence: TcpSequenceNumber, key: TcpListenerKey, now: UInt64
  ) -> Int? {
    let encoded = sequence.rawValue
    let mssIndex = Int((encoded >> 24) & 0x7)
    let quantumBits = UInt64((encoded >> 27) & 0x1f)
    let currentQuantum = now / max(configuration.cookieQuantum, 1)
    // The cookie's quantum must be the current one or the immediately
    // preceding one. Only five time bits travel in the cookie, so the full
    // candidate quantum is reconstructed from those two ages and the MAC is
    // computed over the full quantum: a replay exactly one 32-quantum wrap
    // later collides in the encoded bits but not in the MAC.
    for age in 0...1 {
      guard currentQuantum >= UInt64(age) else { continue }
      let candidate = currentQuantum - UInt64(age)
      guard candidate & 0x1f == quantumBits else { continue }
      let expected = cookieMac(key: key, quantum: candidate, mssIndex: mssIndex) & 0xffffff
      if (encoded & 0xffffff) == expected { return mssIndex }
    }
    return nil
  }

  /// Choose the MSS table index for an inbound SYN, rounding the peer's
  /// offered MSS down to the nearest table entry the listener can speak.
  private func cookieMssIndex(for peerMss: UInt16) -> Int {
    let entries = min(configuration.cookieMssTable.count, 8)
    guard entries > 0 else { return 0 }
    var best: Int?
    var smallest = 0
    for index in 0..<entries {
      let value = configuration.cookieMssTable[index]
      if value < configuration.cookieMssTable[smallest] { smallest = index }
      if value <= peerMss,
        best == nil || value > configuration.cookieMssTable[best!]
      {
        best = index
      }
    }
    // A peer MSS below every representable entry is outside the usable TCP
    // MSS space; use the smallest encoding rather than silently inflating it.
    return best ?? smallest
  }

  // MARK: - Input

  /// Process one segment arriving at a listened port for which the
  /// composition found no existing connection. Directives are reported in
  /// order through `emit`; after a stateful SYN the composition reads
  /// `halfOpenEntry(key)` for the parameters of the SYN/ACK it is directed
  /// to emit.
  @discardableResult
  public mutating func input(
    _ segment: TcpSegmentView, key: TcpListenerKey, now: UInt64,
    fastOpenAuthority: TcpFastOpenCookieAuthority? = nil,
    fastOpenClient: UnsafeBufferPointer<UInt8>? = nil,
    emit: (TcpListenerDirective) -> Void
  ) -> TcpListenerEvents {
    var events = TcpListenerEvents()

    if segment.flags.contains(.rst) {
      // A reset matching a half-open flow kills it; unmatched resets are
      // never answered.
      if let index = halfOpenIndex(key) {
        let entry = halfOpenStorage[index]
        // A half-open receiver has consumed exactly the peer SYN. The ACK
        // flag does not widen reset evidence: a random or stale ACK/RST is
        // noise, while the exact next sequence is the peer aborting the
        // handshake it started.
        if segment.sequence == entry.initialReceiveSequence + 1 {
          removeHalfOpen(at: index)
          events.halfOpenAbandoned = true
        }
      }
      return events
    }

    if segment.flags.contains(.syn) {
      return inputSyn(
        segment, key: key, now: now, fastOpenAuthority: fastOpenAuthority,
        fastOpenClient: fastOpenClient, emit: emit)
    }

    // No SYN: this is potentially the completing ACK of a stateful or
    // stateless handshake, or noise.
    guard segment.flags.contains(.ack) else {
      emit(.discard)
      return events
    }

    if let index = halfOpenIndex(key) {
      let entry = halfOpenStorage[index]
      if segment.acknowledgment == entry.initialSendSequence + 1,
        segment.sequence == entry.initialReceiveSequence + 1
      {
        guard acceptEntries < configuration.acceptCapacity else {
          // A completed connection the application cannot yet accept is not
          // promoted and forgotten. Keep the half-open entry so its SYN/ACK
          // retransmission policy continues; when accept capacity appears a
          // later completing ACK can promote the flow honestly.
          emit(.discard)
          return events
        }
        removeHalfOpen(at: index)
        events.handshakeCompleted = true
        appendAccept(key)
        if acceptEntries == 1 { events.acceptAvailable = true }
        emit(.feedConnection(key: key))
        return events
      }
      // Wrong acknowledgment: either noise or a reset candidate. RFC 9293
      // resets unacceptable ACKs in non-synchronized states.
      emit(.reset)
      return events
    }

    if configuration.cookiesUnderPressure {
      let cookie = segment.acknowledgment - UInt32(1)
      if let mssIndex = validateCookie(cookie, key: key, now: now) {
        guard acceptEntries < configuration.acceptCapacity else {
          emit(.discard)
          return events
        }
        // The peer answers a SYN/ACK we never statefully sent. Stateless
        // cookies cannot prove the peer's initial sequence number; the
        // connection core the composition instantiates remains responsible
        // for synchronized-state sequence validation. The cookie does prove
        // that this exact flow received and answered our SYN/ACK.
        events.handshakeCompleted = true
        appendAccept(key)
        if acceptEntries == 1 { events.acceptAvailable = true }
        emit(.cookieHandshakeCompleted(key: key, maximumSegmentSizeIndex: mssIndex))
        return events
      }
    }

    emit(.reset)
    return events
  }

  private mutating func inputSyn(
    _ segment: TcpSegmentView, key: TcpListenerKey, now: UInt64,
    fastOpenAuthority: TcpFastOpenCookieAuthority?,
    fastOpenClient: UnsafeBufferPointer<UInt8>?,
    emit: (TcpListenerDirective) -> Void
  ) -> TcpListenerEvents {
    var events = TcpListenerEvents()

    // A retransmitted SYN of a known half-open flow: touch it, the
    // retransmission timer answers through `poll`.
    if let index = halfOpenIndex(key) {
      if segment.sequence == halfOpenStorage[index].initialReceiveSequence {
        halfOpenStorage[index].lastTouched = now
        emit(.sendSynAck(key: key))
      } else {
        emit(.discard)
      }
      return events
    }

    var peerMss: UInt16 = 1460
    var windowScale: UInt8?
    var timestamps = false
    var sack = false
    var iterator = segment.makeOptionIterator()
    while let option = iterator.next() {
      switch option {
      case .maximumSegmentSize(let value): peerMss = value
      case .windowScale(let value): windowScale = min(value, 14)
      case .timestamp: timestamps = true
      case .sackPermitted: sack = true
      default: break
      }
    }

    var fastOpenEvidence: TcpFastOpenSynEvidence?
    var fastOpenAnswer: TcpFastOpenCookieValue?
    if let fastOpenAuthority, let fastOpenClient {
      let evidence = TcpFastOpenSynEvidence(
        segment: segment, authority: fastOpenAuthority,
        client: fastOpenClient, now: now)
      fastOpenEvidence = evidence
      if evidence.optionSeen {
        fastOpenAnswer = fastOpenAuthority.issue(client: fastOpenClient, at: now)
      }
    }

    if fastOpenEvidence?.mayAdmitPayload == true,
      acceptEntries < configuration.acceptCapacity
    {
      // Valid-cookie Fast Open is authenticated enough to allocate the real
      // connection immediately. It must not also occupy half-open state:
      // the core owns SYN/ACK retransmission, sequence acknowledgment and
      // fallback behavior from this point. The accept queue remains for
      // established handshakes; capacity is the admission bound because the
      // connection may complete before the application catches up.
      events.fastOpenPromoted = true
      emit(.fastOpenConnection(key: key, answerCookie: fastOpenAnswer))
      return events
    }

    if halfOpenEntries < configuration.backlogCapacity {
      let iss = mintInitialSequence(key: key, now: now)
      let entry = TcpHalfOpen(
        key: key, iss: iss, irs: segment.sequence,
        peerMaximumSegmentSize: peerMss, peerWindowScale: windowScale,
        timestamps: timestamps, selectiveAcknowledgments: sack, now: now,
        retransmissionInterval: configuration.synAckInitialInterval,
        fastOpenAnswer: fastOpenAnswer)
      halfOpenStorage[halfOpenEntries] = entry
      halfOpenEntries += 1
      events.halfOpenCreated = true
      emit(.sendSynAck(key: key))
      return events
    }

    if configuration.cookiesUnderPressure {
      let index = cookieMssIndex(for: peerMss)
      let iss = cookieSequence(key: key, mssIndex: index, now: now)
      emit(
        .statelessSynAck(
          key: key, initialSendSequence: iss,
          initialReceiveSequence: segment.sequence,
          maximumSegmentSizeIndex: index))
    } else {
      emit(.discard)
    }
    return events
  }

  /// Initial sequence numbers for stateful opens mix a time counter with a
  /// keyed MAC of the flow, per RFC 6528: unpredictable across flows,
  /// monotone-ish in time so that old incarnations die in TIME-WAIT.
  private func mintInitialSequence(key: TcpListenerKey, now: UInt64) -> TcpSequenceNumber {
    let quantum = now / 4_000_000 // 4 ms ticks, RFC 6528's granularity
    var mac = TcpHmacSha256(key: cookieSecret)
    mac.append(quad: key.low)
    mac.append(quad: key.high)
    mac.append(quad: quantum)
    let digest = mac.digest()
    let mac32 = UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8
      | UInt32(digest[3])
    // Time component advances at roughly 250k units/second as RFC 6528
    // prescribes, added to the per-flow MAC so reuse across flows diverges.
    let clock = UInt32(truncatingIfNeeded: quantum)
    return TcpSequenceNumber(mac32 &+ clock)
  }

  // MARK: - Timers

  /// Scan half-open state for retransmissions due and abandonments. The
  /// closures receive keys in table order: retransmissions that need a
  /// SYN/ACK and separately entries that died. Scanning is O(backlog) but
  /// runs on the transport's coarse timer wheel, never per packet.
  public mutating func poll(
    now: UInt64,
    retransmit: (TcpListenerKey) -> Void,
    abandoned: (TcpListenerKey) -> Void
  ) {
    var kept = 0
    for index in 0..<halfOpenEntries {
      var entry = halfOpenStorage[index]
      let age = now &- entry.created
      if age >= configuration.halfOpenLifetime {
        abandoned(entry.key)
        continue
      }
      if now >= entry.nextRetransmission {
        if entry.retransmissions >= configuration.synAckRetries {
          abandoned(entry.key)
          continue
        }
        retransmit(entry.key)
        entry.retransmissions += 1
        var backoff = configuration.synAckInitialInterval
        var shifts = min(entry.retransmissions, 8)
        while shifts > 0 {
          backoff = backoff > UInt64.max / 2 ? UInt64.max : backoff * 2
          shifts -= 1
        }
        entry.nextRetransmission = now > UInt64.max - backoff ? UInt64.max : now + backoff
      }
      halfOpenStorage[kept] = entry
      kept += 1
    }
    halfOpenEntries = kept
  }

  /// The next deadline at which `poll` has work, for timer-wheel
  /// integration. Nil when no half-open state exists.
  public func nextDeadline() -> UInt64? {
    var earliest: UInt64?
    for index in 0..<halfOpenEntries {
      let candidate = halfOpenStorage[index].nextRetransmission
      if earliest == nil || candidate < earliest! { earliest = candidate }
    }
    return earliest
  }

  /// A flow the composition accepted and handed to the application leaves
  /// the accept queue explicitly; also used when an accepted connection
  /// dies before accept so the queue cannot leak entries.
  public mutating func forget(_ key: TcpListenerKey) {
    while let index = halfOpenIndex(key) { removeHalfOpen(at: index) }
    removeAccept(key)
  }
}
