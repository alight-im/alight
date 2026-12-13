/// RFC 9293 connection states. `listen` is owned by `TcpListenerCore`;
/// connection cores begin closed and enter either SYN-SENT or SYN-RECEIVED.
public enum TcpConnectionState: UInt8, Equatable, Sendable {
  case closed
  case listen
  case synSent
  case synReceived
  case established
  case finWait1
  case finWait2
  case closing
  case timeWait
  case closeWait
  case lastAck

  public var synchronized: Bool { rawValue >= Self.established.rawValue }
  public var dataMayFlow: Bool {
    switch self {
    case .established, .finWait1, .finWait2, .closeWait: return true
    default: return false
    }
  }
}

public enum TcpTransmitCause: UInt8, Equatable, Sendable {
  case syn
  case synAck
  case acknowledgment
  case delayedAcknowledgment
  case data
  case retransmission
  case tailLossProbe
  case zeroWindowProbe
  case finish
  case reset
  case keepalive
}

/// ICMP error evidence the network composition authenticated as quoting one
/// of this connection's own packets. TCP does not parse the ICMP message:
/// the network layer owns that wire format and supplies only the transport
/// meaning here.
public enum TcpIcmpErrorKind: Equatable, Sendable {
  case networkUnreachable, hostUnreachable, protocolUnreachable, portUnreachable
  case administrativelyProhibited, fragmentationNeeded(mtu: Int), timeExceeded
  case other(UInt8)
}

/// What one authenticated ICMP error changed. Soft errors are evidence an
/// application or composition may count, but RFC 1122 does not let them
/// destroy a synchronized connection. Path-MTU reduction reports the new
/// effective segment ceiling; abort is the SYN-SENT unreachable failure.
public enum TcpIcmpErrorDisposition: Equatable, Sendable {
  case mtuReduced(Int)
  case aborted
  case soft
  /// The tuple may match, but the quoted sequence is not still outstanding.
  /// Such an error is stale or forged evidence and changes nothing.
  case unauthenticated
}

/// One synchronous emission request. Payload bytes are not copied into the
/// request: the emitter receives them beside it in up to two circular-buffer
/// pieces. `sequence` is the first sequence unit of the segment, including
/// SYN when present; `payloadBytes` is only application payload.
public struct TcpTransmit: Equatable, Sendable {
  public var sequence: TcpSequenceNumber
  public var acknowledgment: TcpSequenceNumber
  public var flags: TcpFlags
  public var window: UInt16
  public var payloadBytes: Int
  public var urgentPointer: UInt16 = 0
  public var options: TcpHeaderOptions
  public var cause: TcpTransmitCause
  /// Earliest departure time from congestion-control pacing, nanoseconds.
  public var notBefore: UInt64
  /// ECN codepoint the IP composition must put on this packet, or nil for
  /// Not-ECT. TCP owns the transport negotiation; the network layer owns
  /// the actual header field.
  public var ipMark: TcpIpEcn?

  public init(
    sequence: TcpSequenceNumber, acknowledgment: TcpSequenceNumber, flags: TcpFlags,
    window: UInt16, payloadBytes: Int, options: TcpHeaderOptions,
    cause: TcpTransmitCause, notBefore: UInt64, ipMark: TcpIpEcn? = nil
  ) {
    self.sequence = sequence
    self.acknowledgment = acknowledgment
    self.flags = flags
    self.window = window
    self.payloadBytes = payloadBytes
    self.options = options
    self.cause = cause
    self.notBefore = notBefore
    self.ipMark = ipMark
  }

  public var payloadRange: TcpSequenceRange? {
    guard payloadBytes > 0 else { return nil }
    let start = sequence + (flags.contains(.syn) ? 1 : 0)
    return TcpSequenceRange(start: start, length: payloadBytes)
  }
}

public typealias TcpEmitHandler = (
  TcpTransmit, UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>
) -> Void

/// Observable one-shot facts of an input or timer pass. Packet emission is
/// synchronous through the emit closure; these scalars are endpoint state
/// transitions and application notifications.
public struct TcpConnectionEvents: Equatable, Sendable {
  public var becameEstablished = false
  public var dataAvailable = false
  public var peerFinished = false
  public var localFinished = false
  public var resetReceived = false
  public var becameClosed = false
  public var conflictingOverlap = false
  public var congestionLoss = false
  public var malformed = false
  /// RFC 5482 user timeout or the retransmission retry budget ended the
  /// connection. `becameClosed` carries the state transition itself.
  public var timedOut = false
  public init() {}
}

public struct TcpKeepaliveConfiguration: Equatable, Sendable {
  public var idle: UInt64
  public var interval: UInt64
  public var count: Int

  public init(idle: UInt64 = 7_200_000_000_000, interval: UInt64 = 75_000_000_000, count: Int = 9) {
    self.idle = idle
    self.interval = interval
    self.count = count
  }
}

public struct TcpConnectionConfiguration: Equatable, Sendable {
  public var localWindowScale: UInt8 = 7
  public var timestamps = true
  public var selectiveAcknowledgments = true
  public var accurateEcn = true
  public var congestion: TcpCongestionControl?
  public var noDelay = false
  public var maximumAcknowledgmentDelay: UInt64 = 40_000_000
  public var maximumSegmentLifetime: UInt64 = 30_000_000_000
  public var zeroWindowProbeInterval: UInt64 = 1_000_000_000
  public var userTimeout: UInt64 = 0
  /// RFC 1122 keep-alive policy. Nil is disabled, as required unless the
  /// application explicitly asks for keep-alives.
  public var keepalive: TcpKeepaliveConfiguration?
  /// Consecutive RTO expirations without acknowledgment progress before
  /// the connection is abandoned. Zero means the retransmission timer is
  /// unbounded; nonzero is the kernel's retry budget.
  public var maximumRetransmissionAttempts = 12
  /// RFC 5961 ACK throttling policy for challenge acknowledgments emitted
  /// in response to unacceptable synchronized-state RST or SYN evidence.
  /// At most `challengeAckLimit` such acknowledgments are sent inside each
  /// `challengeAckInterval`; both values are composition policy because the
  /// RFC leaves their exact tuning to the system administrator. Zero in
  /// either value disables challenge acknowledgments, never ordinary ACKs
  /// owed by the base TCP state machine.
  public var challengeAckLimit = 10
  public var challengeAckInterval: UInt64 = 5_000_000_000
  public init() {}
}

private struct TcpInputOptionSummary {
  var maximumSegmentSize: UInt16?
  var windowScale: UInt8?
  var sackPermitted = false
  var timestamp: (value: UInt32, echo: UInt32)?
  var sacks = TcpSackSet()
  var accurateEcn: AccurateEcnOption?
  var fastOpenCookie: TcpFastOpenCookieValue?
  var fastOpenSeen = false
  var malformed = false

  init(segment: TcpSegmentView) {
    var iterator = segment.makeOptionIterator()
    while let option = iterator.next() {
      switch option {
      case .maximumSegmentSize(let value): maximumSegmentSize = value
      case .windowScale(let value): windowScale = value
      case .sackPermitted: sackPermitted = true
      case .sackBlock(let block): sacks.insert(block)
      case .timestamp(let value, let echo): timestamp = (value, echo)
      case .accurateEcn(let option): accurateEcn = option
      case .fastOpenCookie(let cookie):
        fastOpenSeen = true
        if let cookie { fastOpenCookie = cookie }
      case .malformed: malformed = true
      default: break
      }
    }
  }
}

/// One TCP connection's synchronized-state machinery. The type deliberately
/// does not own endpoint policy, IP routing or packet transmission: those
/// are composition concerns. It owns exactly the transport invariants —
/// sequence state, reassembly and flow control, retransmission and loss
/// recovery, congestion-control inputs, and RFC 9293 lifecycle transitions.
/// Every emission is synchronously handed to the caller with zero-copy
/// payload pieces.
public struct TcpConnectionCore {
  private var sendStorage: UnsafeMutableRawBufferPointer
  private var receiveStorage: UnsafeMutableRawBufferPointer
  private var receiveBitStorage: UnsafeMutableBufferPointer<UInt64>

  public private(set) var state: TcpConnectionState = .closed
  public private(set) var initialSendSequence: TcpSequenceNumber
  public private(set) var initialReceiveSequence = TcpSequenceNumber(0)
  public private(set) var sendUnacknowledged: TcpSequenceNumber
  public private(set) var sendNext: TcpSequenceNumber
  public private(set) var sendWindow = 0
  /// RFC 5961 MAX.SND.WND: the largest scaled window this peer has ever
  /// advertised. It bounds how far behind SND.UNA an ACK may credibly be.
  public private(set) var maximumPeerWindow = 0
  public private(set) var sendWindowUpdateSequence = TcpSequenceNumber(0)
  public private(set) var sendWindowUpdateAcknowledgment = TcpSequenceNumber(0)
  public private(set) var peerWindowScale: UInt8 = 0
  public private(set) var localWindowScale: UInt8 = 0
  public private(set) var maximumSegmentSize: Int
  public private(set) var peerMaximumSegmentSize: Int
  /// RFC 1191/4443 PMTUD: a discovered ceiling on the effective MSS, only
  /// ever tightened by ICMP too-big errors. Raising requires fresh probing,
  /// which is caller policy — nothing here inflates the ceiling back.
  private var pmtuCap: Int?
  public private(set) var timestamps = false
  public private(set) var selectiveAcknowledgments = false
  public private(set) var accurateEcnMode: TcpAccurateEcn.Mode = .notEcn

  public private(set) var sendBuffer: TcpSendBuffer
  public private(set) var receiveWindow: TcpReassemblyWindow
  public private(set) var flights: TcpFlightTable
  public private(set) var roundTrip = TcpRttEstimator()
  public private(set) var rack = TcpRackState()
  public private(set) var tailLossProbe = TcpTailLossProbe()
  public private(set) var congestion: TcpCongestionControl
  public var configuration: TcpConnectionConfiguration

  private var finPending = false
  private var finSequence: TcpSequenceNumber?
  private var peerFinSequence: TcpSequenceNumber?
  private var peerFinAccepted = false
  private var duplicateAcknowledgments = 0
  private var recoveryPoint: TcpSequenceNumber?
  private var lossInRecovery = false
  private var retransmissionDeadline: UInt64 = 0
  private var reorderingDeadline: UInt64?
  private var probeDeadline: UInt64?
  private var zeroWindowDeadline: UInt64?
  private var delayedAcknowledgmentDeadline: UInt64?
  private var acknowledgmentPending = false
  private var unacknowledgedContiguousBytes = 0
  private var timeWaitDeadline: UInt64?
  private var lastUnacknowledgedChange: UInt64 = 0
  private var nextDeparture: UInt64 = 0
  private var deliveredBytesTotal: UInt64 = 0
  private var applicationLimitedWatermark: UInt64 = 0
  private var timestampClockOffset: UInt64 = 0
  private var accurateReceiver = AccurateEcnReceiver()
  private var accurateSender = AccurateEcnSender()
  private var accurateByteReceiver = AccurateEcnByteReceiver()
  private var accurateByteSender = AccurateEcnByteSender()
  /// Fast Open option this endpoint puts on its SYN or SYN/ACK. Active
  /// opens carry a request or cached cookie; passive Fast Open carries the
  /// server authority's answer cookie. It is connection state because a
  /// retransmitted SYN must repeat the same option.
  private var fastOpenOption: TcpFastOpenOption?
  /// Whether the unacknowledged SYN flight still owns payload accepted for
  /// RFC 7413 transmission. While the SYN itself is unacknowledged its
  /// retransmission is dataless; whatever the SYN/ACK leaves unacknowledged
  /// becomes the first ordinary post-handshake data retransmission.
  private var fastOpenDataInSyn = false
  /// RFC 7413 cookie-validated passive opens may send response data before
  /// the handshake's final ACK. Ordinary SYN-RECEIVED state never can.
  private var fastOpenServerDataAllowed = false
  /// Newest opaque Fast Open cookie the peer sent on a SYN/ACK. Composition
  /// caches it against the exact remote address for a later open; transport
  /// never interprets server cookie bytes.
  public private(set) var peerFastOpenCookie: TcpFastOpenCookieValue?
  private var synAckAccurateAce: UInt8?
  private var recentTimestamp: UInt32?
  private var recentTimestampTime: UInt64 = 0
  private var latestTimestampEcho: UInt32?
  private var lastAcknowledgmentSent = TcpSequenceNumber(0)
  /// RFC 5961 challenge-ACK throttle window. A count of zero means no
  /// window is open; the first admitted challenge both opens and charges it.
  private var challengeAckWindowStart: UInt64 = 0
  private var challengeAckWindowCount = 0
  private var retransmissionAttempts = 0
  private var lastInputAt: UInt64 = 0
  private var keepaliveUnanswered = 0
  private var keepaliveDeadline: UInt64?

  public init?(
    sendBytes: UnsafeMutableRawBufferPointer,
    receiveBytes: UnsafeMutableRawBufferPointer,
    receiveBits: UnsafeMutableBufferPointer<UInt64>,
    flightRecords: UnsafeMutableBufferPointer<TcpFlightRecord>,
    initialSendSequence: TcpSequenceNumber,
    maximumSegmentSize: Int,
    configuration: TcpConnectionConfiguration = TcpConnectionConfiguration()
  ) {
    guard let send = TcpSendBuffer(
      bytes: sendBytes, firstSequence: initialSendSequence + 1),
      let receive = TcpReassemblyWindow(
        bytes: receiveBytes, bits: receiveBits, receiveNext: TcpSequenceNumber(0),
        sillyWindowAvoidanceUnit: maximumSegmentSize),
      let control = configuration.congestion
        ?? TcpCongestionControl.default(maximumSegmentSize: maximumSegmentSize),
      (1...65_535).contains(maximumSegmentSize), flightRecords.count > 0
    else { return nil }
    self.sendStorage = sendBytes
    self.receiveStorage = receiveBytes
    self.receiveBitStorage = receiveBits
    self.initialSendSequence = initialSendSequence
    self.sendUnacknowledged = initialSendSequence
    self.sendNext = initialSendSequence
    self.maximumSegmentSize = maximumSegmentSize
    self.peerMaximumSegmentSize = maximumSegmentSize
    self.sendBuffer = send
    self.receiveWindow = receive
    self.flights = TcpFlightTable(records: flightRecords)
    self.congestion = control
    self.configuration = configuration
  }

  /// Bytes of application payload accepted but not yet acknowledged.
  public var bufferedSendBytes: Int { sendBuffer.count }
  public var receiveBytesAvailable: Int {
    receiveWindow.contiguousAvailable(limit: receiveWindow.capacity)
  }
  public var bytesInFlight: Int { flights.outstandingUnits }
  public var peerReceiveWindow: Int { sendWindow }
  /// The effective maximum segment: peer advertisement, configured path
  /// bound and the PMTUD ceiling, whichever is tightest.
  public var effectiveMaximumSegmentSize: Int {
    min(maximumSegmentSize, pmtuCap ?? Int.max)
  }

  /// RFC 1191/4443 path-MTU feedback from an ICMP error quoting one of
  /// this connection's own packets. `ipHeaderBytes` is the exact header
  /// length of the quoted packet's IP family, including IPv4 options or
  /// IPv6 extension headers the composition carried end to end. Only
  /// decreases apply; errors quoting ancient larger MTUs or impossible
  /// small values are ignored. Returns the new effective ceiling when it
  /// changed.
  @discardableResult
  public mutating func reduceMtu(_ mtu: Int, ipHeaderBytes: Int) -> Int? {
    guard mtu >= 20, ipHeaderBytes >= 0, ipHeaderBytes <= mtu - 20 else { return nil }
    let candidate = mtu - ipHeaderBytes - 20
    guard candidate > 0, candidate < maximumSegmentSize,
      pmtuCap == nil || candidate < pmtuCap!
    else { return nil }
    pmtuCap = candidate
    return effectiveMaximumSegmentSize
  }

  /// Apply one ICMP error to this connection. The caller has already proved
  /// that the quoted datagram is this exact tuple; transport itself then
  /// authenticates `sequence` against sequence space still outstanding, so a
  /// stale or off-path error cannot move PMTUD or abort an open merely by
  /// naming the tuple. Destination-unreachable errors are soft once a
  /// connection is synchronized, while in SYN-SENT they end the open because
  /// there is no established state worth preserving. PMTU evidence tightens
  /// subsequent segmentation through `reduceMtu`; all other errors leave the
  /// connection unchanged.
  @discardableResult
  public mutating func inputIcmpError(
    _ kind: TcpIcmpErrorKind, ipHeaderBytes: Int, sequence: TcpSequenceNumber
  ) -> TcpIcmpErrorDisposition {
    guard TcpSequenceRange(start: sendUnacknowledged, end: sendNext).contains(sequence)
    else { return .unauthenticated }
    switch kind {
    case .fragmentationNeeded(let mtu):
      if let effective = reduceMtu(mtu, ipHeaderBytes: ipHeaderBytes) {
        return .mtuReduced(effective)
      }
      return .soft
    case .networkUnreachable, .hostUnreachable, .protocolUnreachable, .portUnreachable,
      .administrativelyProhibited:
      guard state == .synSent else { return .soft }
      state = .closed
      retransmissionDeadline = 0
      return .aborted
    case .timeExceeded, .other:
      return .soft
    }
  }

  private func timestampValue(now: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: (now + timestampClockOffset) / 1_000_000)
  }

  private func scaledReceiveWindow() -> UInt16 {
    UInt16(min(65_535, receiveWindow.advertisedWindow >> Int(localWindowScale)))
  }

  private func feedbackFlags(base: TcpFlags, accurateAce: UInt8? = nil) -> TcpFlags {
    guard case .accurate = accurateEcnMode else { return base }
    if base.contains(.syn), accurateAce == nil { return base }
    var result = base
    let ace = accurateAce ?? accurateReceiver.ace
    if ace & 4 != 0 { result.insert(.ns) }
    if ace & 2 != 0 { result.insert(.cwr) }
    if ace & 1 != 0 { result.insert(.ece) }
    return result
  }

  private mutating func pacingNotBefore(bytes: Int, now: UInt64) -> UInt64 {
    var rate = congestion.scaledPacingRate
    if rate == 0, roundTrip.smoothed > 0 {
      // Window-based controls pace at approximately cwnd/SRTT. The 5/4
      // multiplier is the implementation headroom chosen so the window law,
      // not the pacer arithmetic, remains the real constraint.
      let window = UInt64(congestion.congestionBytes(maximumSegmentSize: effectiveMaximumSegmentSize))
      rate = window * 1024 * 5 / 4 * 1_000_000_000 / max(roundTrip.smoothed, 1)
    }
    guard rate > 0, bytes > 0 else { return now }
    let spacing = UInt64(bytes) * 1_000_000_000 * 1024 / rate
    let departure = max(now, nextDeparture)
    nextDeparture = departure + max(spacing, 1)
    return departure
  }

  private func transmitOptions(
    syn: Bool, now: UInt64, echo: UInt32? = nil
  ) -> TcpHeaderOptions {
    var options = TcpHeaderOptions()
    if syn {
      options.maximumSegmentSize = UInt16(min(maximumSegmentSize, 65_535))
      let scale = min(configuration.localWindowScale, 14)
      if scale > 0 {
        options.windowScale = scale
      }
      options.sackPermitted = configuration.selectiveAcknowledgments
    }
    if timestamps {
      // Once synchronized, TSval's echo is the most recent timestamp that
      // advanced the receive edge, not zero merely because this ACK was
      // emitted later by a timer or by output pumping.
      options.timestamp = (value: timestampValue(now: now), echo: echo ?? recentTimestamp ?? 0)
    }
    if selectiveAcknowledgments, receiveWindow.hasOutOfOrderBytes {
      options.sacks = receiveWindow.sackBlocks()
    }
    if case .accurate = accurateEcnMode,
      accurateByteReceiver.hasPendingFeedback
    {
      options.accurateEcn = accurateByteReceiver.option()
    }
    if syn, let fastOpenOption {
      options.fastOpen = fastOpenOption
    }
    // TCP has forty option bytes. SACK feedback is loss-recovery critical;
    // if everything does not fit, drop byte-counter feedback before any
    // SACK block.
    while options.encodedLength > 40 {
      if options.accurateEcn != nil {
        options.accurateEcn = nil
      } else if options.fastOpen != nil, !syn {
        options.fastOpen = nil
      } else if options.sacks.count > 1 {
        var reduced = TcpSackSet()
        for index in 0..<(options.sacks.count - 1) {
          if let block = options.sacks[index] { reduced.insert(block) }
        }
        options.sacks = reduced
      } else {
        options.timestamp = nil
        if options.encodedLength > 40 { options.sacks = TcpSackSet() }
      }
    }
    return options
  }

  private mutating func emit(
    sequence: TcpSequenceNumber,
    flags: TcpFlags,
    payloadBytes: Int,
    cause: TcpTransmitCause,
    now: UInt64,
    timestampEcho: UInt32? = nil,
    payloadStart: TcpSequenceNumber? = nil,
    accurateAce: UInt8? = nil,
    handler: TcpEmitHandler
  ) {
    var actualFlags = flags
    if state.synchronized || state == .synReceived || flags.contains(.syn) || flags.contains(.rst) {
      if !flags.contains(.syn), !flags.contains(.rst) { actualFlags.insert(.ack) }
    }
    actualFlags = feedbackFlags(base: actualFlags, accurateAce: accurateAce)
    let options = transmitOptions(syn: flags.contains(.syn), now: now, echo: timestampEcho)
    let mark: TcpIpEcn?
    if case .accurate = accurateEcnMode, payloadBytes > 0 {
      mark = congestion.isL4SScalable ? .ect1 : .ect0
    } else {
      mark = nil
    }
    let request = TcpTransmit(
      sequence: sequence, acknowledgment: receiveWindow.receiveNext,
      flags: actualFlags, window: scaledReceiveWindow(), payloadBytes: payloadBytes,
      options: options, cause: cause,
      notBefore: payloadBytes > 0 ? pacingNotBefore(bytes: payloadBytes, now: now) : now,
      ipMark: mark)
    if actualFlags.contains(.ack) {
      lastAcknowledgmentSent = receiveWindow.receiveNext
    }
    var first = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    var second = first
    if payloadBytes > 0, let start = payloadStart ?? request.payloadRange?.start,
      let pieces = sendBuffer.pieces(range: TcpSequenceRange(start: start, length: payloadBytes))
    {
      first = pieces.first
      second = pieces.second
    }
    handler(request, first, second)
    if options.accurateEcn != nil { accurateByteReceiver.noteOptionSent() }
  }

  private mutating func recordNewFlight(
    sequence: TcpSequenceNumber, payloadBytes: Int, syn: Bool, fin: Bool,
    now: UInt64, probe: Bool = false
  ) {
    var flight = TcpFlightRecord(
      sequence: sequence, payloadBytes: payloadBytes, includesSyn: syn, includesFin: fin,
      firstSent: now, lastSent: now,
      timestampValue: timestamps ? timestampValue(now: now) : nil,
      deliveredAtFirstSent: deliveredBytesTotal,
      applicationLimited: deliveredBytesTotal == applicationLimitedWatermark,
      probe: probe)
    flight.probe = probe
    // RFC 5482's U1 clock starts when previously acknowledged sequence
    // space becomes newly outstanding. It is not enough to initialize it at
    // connection creation: after a fully acknowledged idle period, the next
    // byte or FIN must start a fresh unacknowledged interval.
    if flights.count == 0 { lastUnacknowledgedChange = now }
    _ = flights.append(flight)
  }

  /// Begin an active open and emit the initial SYN. Entitlement, routing
  /// and address selection are composition policy and deliberately absent.
  @discardableResult
  public mutating func openActive(now: UInt64, emit handler: TcpEmitHandler) -> Bool {
    guard state == .closed else { return false }
    fastOpenOption = nil
    fastOpenDataInSyn = false
    fastOpenServerDataAllowed = false
    state = .synSent
    localWindowScale = min(configuration.localWindowScale, 14)
    timestamps = configuration.timestamps
    selectiveAcknowledgments = configuration.selectiveAcknowledgments
    if configuration.accurateEcn { accurateEcnMode = .accurate(synMark: .notEct) }
    let sequence = sendNext
    emit(
      sequence: sequence, flags: [.syn], payloadBytes: 0, cause: .syn, now: now,
      accurateAce: configuration.accurateEcn ? TcpAccurateEcn.clientSynAce : nil,
      handler: handler)
    recordNewFlight(sequence: sequence, payloadBytes: 0, syn: true, fin: false, now: now)
    sendNext = sendNext + 1
    retransmissionDeadline = now + roundTrip.timeout
    lastUnacknowledgedChange = now
    lastInputAt = now
    return true
  }

  /// Begin an RFC 7413 active open. `cookie` is the opaque cached cookie
  /// for this exact peer; when it is absent `requestCookie` emits the
  /// empty-cookie request and `payload` must be empty. With a valid cached
  /// cookie the accepted payload prefix travels in the SYN. Acceptance is
  /// exact and durable, like `send`: the return value is the prefix length
  /// the connection owns, capped to the pre-handshake MSS and send memory.
  /// Nil means the connection was not closed or the argument combination
  /// is not Fast Open evidence.
  @discardableResult
  public mutating func openActiveFastOpen(
    payload: UnsafeBufferPointer<UInt8>, cookie: TcpFastOpenCookieValue?,
    requestCookie: Bool, now: UInt64, emit handler: TcpEmitHandler
  ) -> Int? {
    guard state == .closed else { return nil }
    guard cookie != nil || (requestCookie && payload.count == 0) else { return nil }
    let offered = min(payload.count, maximumSegmentSize)
    let boundedPayload = UnsafeBufferPointer(
      start: payload.baseAddress, count: offered)
    let accepted = sendBuffer.append(boundedPayload)
    fastOpenOption = cookie.map { .cookie($0) } ?? .request
    fastOpenDataInSyn = accepted > 0
    fastOpenServerDataAllowed = false
    state = .synSent
    localWindowScale = min(configuration.localWindowScale, 14)
    timestamps = configuration.timestamps
    selectiveAcknowledgments = configuration.selectiveAcknowledgments
    if configuration.accurateEcn { accurateEcnMode = .accurate(synMark: .notEct) }
    let sequence = sendNext
    emit(
      sequence: sequence, flags: [.syn], payloadBytes: accepted, cause: .syn, now: now,
      accurateAce: configuration.accurateEcn ? TcpAccurateEcn.clientSynAce : nil,
      handler: handler)
    recordNewFlight(sequence: sequence, payloadBytes: accepted, syn: true, fin: false, now: now)
    sendNext = sendNext + 1 + accepted
    retransmissionDeadline = now + roundTrip.timeout
    lastUnacknowledgedChange = now
    lastInputAt = now
    return accepted
  }

  /// Begin the server half of a passive open from a validated SYN. The
  /// listener remains responsible for SYN-cookie/half-open policy; this
  /// method is the exact transport transition into SYN-RECEIVED and emits
  /// the SYN/ACK.
  @discardableResult
  public mutating func openPassive(
    syn segment: TcpSegmentView, ipMark: TcpIpEcn? = nil,
    now: UInt64, emit handler: TcpEmitHandler
  ) -> Bool {
    openPassiveImplementation(
      syn: segment, acceptSynPayload: false, fastOpenAnswer: nil,
      fastOpenServer: false, ipMark: ipMark, now: now, emit: handler)
  }

  /// Begin the server half of an RFC 7413 passive open. The listener or
  /// composition must already have validated the cookie and decided
  /// `acceptSynPayload`; transport deliberately does not know client address
  /// policy. Accepted SYN payload enters the receive ring at once, so the
  /// SYN/ACK acknowledges exactly the contiguous prefix the ring admitted
  /// and the application can read before the handshake's final ACK. The
  /// cookie validation also authorizes response payload in SYN-RECEIVED;
  /// such segments carry the ordinary acknowledgment of the peer's SYN. An
  /// invalid or absent cookie must use ordinary `openPassive`, which makes
  /// the peer retransmit the data after the handshake.
  @discardableResult
  public mutating func openPassiveFastOpen(
    syn segment: TcpSegmentView, acceptSynPayload: Bool,
    answerCookie: TcpFastOpenCookieValue?, ipMark: TcpIpEcn? = nil,
    now: UInt64, emit handler: TcpEmitHandler
  ) -> Bool {
    openPassiveImplementation(
      syn: segment, acceptSynPayload: acceptSynPayload, fastOpenAnswer: answerCookie,
      fastOpenServer: true, ipMark: ipMark, now: now, emit: handler)
  }

  private mutating func openPassiveImplementation(
    syn segment: TcpSegmentView, acceptSynPayload: Bool,
    fastOpenAnswer: TcpFastOpenCookieValue?, fastOpenServer: Bool, ipMark: TcpIpEcn?,
    now: UInt64, emit handler: TcpEmitHandler
  ) -> Bool {
    guard state == .closed, segment.flags.contains(.syn), !segment.flags.contains(.rst)
    else { return false }
    let options = TcpInputOptionSummary(segment: segment)
    initialReceiveSequence = segment.sequence
    guard let replacement = TcpReassemblyWindow(
      bytes: receiveStorage, bits: receiveBitStorage,
      receiveNext: segment.sequence + 1,
      sillyWindowAvoidanceUnit: maximumSegmentSize)
    else { return false }
    receiveWindow = replacement
    if acceptSynPayload {
      _ = receiveWindow.insert(sequence: segment.sequence + 1, payload: segment.payload)
    }
    fastOpenOption = fastOpenAnswer.map { .cookie($0) }
    fastOpenDataInSyn = false
    fastOpenServerDataAllowed = fastOpenServer
    // A SYN's advertised window is unscaled even when window scaling is
    // later negotiated. It is nevertheless the peer's first receive window
    // and is what cookie-validated Fast Open response data uses before the
    // handshake-completing ACK supplies the first scaled update.
    sendWindow = Int(segment.window)
    maximumPeerWindow = max(maximumPeerWindow, sendWindow)
    localWindowScale = min(configuration.localWindowScale, 14)
    if let scale = options.windowScale {
      peerWindowScale = min(scale, 14)
    }
    if let peerMss = options.maximumSegmentSize, peerMss > 0 {
      peerMaximumSegmentSize = Int(peerMss)
      maximumSegmentSize = min(maximumSegmentSize, peerMaximumSegmentSize)
      receiveWindow.sillyWindowAvoidanceUnit = maximumSegmentSize
    }
    selectiveAcknowledgments = configuration.selectiveAcknowledgments && options.sackPermitted
    timestamps = configuration.timestamps && options.timestamp != nil
    if let stamp = options.timestamp {
      recentTimestamp = stamp.value
      recentTimestampTime = now
    }
    accurateEcnMode = .notEcn
    let synAce = aceValue(of: segment)
    let synIpMark = ipMark ?? .notEct
    let answer = TcpAccurateEcn.serverAnswer(
      synAce: synAce, synMark: synIpMark, accurate: configuration.accurateEcn)
    if answer != 0, synAce == TcpAccurateEcn.clientSynAce {
      accurateEcnMode = .accurate(synMark: synIpMark)
    }
    synAckAccurateAce = answer == 0 ? nil : answer
    state = .synReceived
    let sequence = sendNext
    emit(
      sequence: sequence, flags: [.syn, .ack], payloadBytes: 0, cause: .synAck,
      now: now, timestampEcho: options.timestamp?.value,
      accurateAce: answer == 0 ? nil : answer, handler: handler)
    recordNewFlight(sequence: sequence, payloadBytes: 0, syn: true, fin: false, now: now)
    sendNext = sendNext + 1
    retransmissionDeadline = now + roundTrip.timeout
    lastUnacknowledgedChange = now
    lastInputAt = now
    return true
  }

  private func aceValue(of segment: TcpSegmentView) -> UInt8 {
    TcpAccurateEcn.ace(
      ae: segment.flags.contains(.ns), cwr: segment.flags.contains(.cwr),
      ece: segment.flags.contains(.ece))
  }

  /// Accept application payload into the send buffer. Sequence numbers are
  /// assigned at acceptance, so a partial append is exact and durable.
  @discardableResult
  public mutating func send(
    _ payload: UnsafeBufferPointer<UInt8>, now: UInt64, emit handler: TcpEmitHandler
  ) -> Int {
    guard applicationDataStateAllowed else { return 0 }
    let accepted = sendBuffer.append(payload)
    if accepted > 0 {
      if flights.outstandingUnits == 0 {
        applicationLimitedWatermark = deliveredBytesTotal
      }
      pump(now: now, maximumSegments: 8, emit: handler)
    }
    return accepted
  }

  /// Read acknowledged contiguous payload to the application. Reading
  /// frees flow-control memory but never changes the acknowledgment edge.
  /// Receiver silly-window avoidance may withhold the corresponding right
  /// edge until the RFC 1122 increment; the next emitted segment advertises
  /// whatever edge is then open. Compositions that can emit immediately
  /// should use the timed form below.
  @discardableResult
  public mutating func receive(into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
    receiveWindow.takeContiguous(into: output)
  }

  /// Read and emit a window-update acknowledgment when this read reopens
  /// the RFC 1122 withheld right edge. A small read whose freed memory is
  /// still withheld emits nothing: the peer must not be invited to consume
  /// the window in small increments. When the update also carries pending
  /// cumulative acknowledgment state, delayed-acknowledgment state is
  /// retired exactly as for any other ACK.
  @discardableResult
  public mutating func receive(
    into output: UnsafeMutableBufferPointer<UInt8>, now: UInt64, emit handler: TcpEmitHandler
  ) -> Int {
    let windowBefore = receiveWindow.advertisedWindow
    let amount = receiveWindow.takeContiguous(into: output)
    guard amount > 0, receiveWindow.advertisedWindow > windowBefore else { return amount }
    emit(
      sequence: sendNext, flags: [.ack], payloadBytes: 0,
      cause: .acknowledgment, now: now, handler: handler)
    acknowledgmentPending = false
    unacknowledgedContiguousBytes = 0
    delayedAcknowledgmentDeadline = nil
    return amount
  }

  /// Begin local close. The FIN is emitted only after every previously
  /// accepted byte, as RFC 9293 ordering requires.
  @discardableResult
  public mutating func close(now: UInt64, emit handler: TcpEmitHandler) -> Bool {
    guard state.dataMayFlow, !finPending else { return false }
    finPending = true
    pump(now: now, maximumSegments: 8, emit: handler)
    if state == .closeWait {
      // CLOSE-WAIT means the peer's FIN already arrived; once our FIN is
      // queued the half-close becomes LAST-ACK when transmitted.
      return true
    }
    return true
  }

  /// Whether application payload may enter sequence space now. Besides
  /// ordinary synchronized data states this is exactly the RFC 7413 server
  /// case: a cookie-validated passive open in SYN-RECEIVED.
  private var applicationDataStateAllowed: Bool {
    state.dataMayFlow || (state == .synReceived && fastOpenServerDataAllowed)
  }

  private mutating func transitionClosed(events: inout TcpConnectionEvents) {
    if state != .closed {
      state = .closed
      events.becameClosed = true
    }
  }

  /// Process one decoded segment. The caller has already authenticated the
  /// tuple, checksum and IP ECN evidence. `ipMark` is nil when the input
  /// path cannot supply it; accurate ECN then simply sees no new marks.
  @discardableResult
  public mutating func input(
    _ segment: TcpSegmentView, ipMark: TcpIpEcn?, now: UInt64,
    emit handler: TcpEmitHandler
  ) -> TcpConnectionEvents {
    var events = TcpConnectionEvents()
    let options = TcpInputOptionSummary(segment: segment)
    if options.malformed { events.malformed = true }

    var consumedHandshakeSyn = false
    switch state {
    case .closed, .listen:
      if !segment.flags.contains(.rst) {
        emitReset(for: segment, now: now, handler: handler)
      }
      return events
    case .synSent:
      inputSynSent(segment, options: options, ipMark: ipMark, now: now, events: &events, handler: handler)
      if state != .established, state != .synReceived { return events }
      consumedHandshakeSyn = segment.flags.contains(.syn)
    case .synReceived:
      inputSynReceived(segment, options: options, ipMark: ipMark, now: now, events: &events, handler: handler)
      if state != .established, !state.synchronized { return events }
      consumedHandshakeSyn = segment.flags.contains(.syn)
    default:
      break
    }

    if state.synchronized {
      inputSynchronized(
        segment, options: options, ipMark: ipMark, now: now,
        handshakeSynConsumed: consumedHandshakeSyn,
        acknowledgmentConsumed: events.becameEstablished,
        events: &events, handler: handler)
    }
    return events
  }

  private mutating func emitReset(
    for segment: TcpSegmentView, now: UInt64, handler: TcpEmitHandler
  ) {
    if segment.flags.contains(.ack) {
      // RFC 9293 reset generation: a reset answering an ACK carries that
      // acknowledgment number as its sequence number and no ACK flag.
      var flags: TcpFlags = [.rst]
      let request = TcpTransmit(
        sequence: segment.acknowledgment, acknowledgment: TcpSequenceNumber(0),
        flags: flags, window: 0, payloadBytes: 0,
        options: TcpHeaderOptions(), cause: .reset, notBefore: now)
      handler(request, UnsafeBufferPointer(start: nil, count: 0), UnsafeBufferPointer(start: nil, count: 0))
      flags = []
      _ = flags
    } else {
      var flags: TcpFlags = [.rst, .ack]
      let acknowledgment = segment.sequence + max(segment.sequenceLength, 1)
      let request = TcpTransmit(
        sequence: TcpSequenceNumber(0), acknowledgment: acknowledgment,
        flags: flags, window: 0, payloadBytes: 0,
        options: TcpHeaderOptions(), cause: .reset, notBefore: now)
      handler(request, UnsafeBufferPointer(start: nil, count: 0), UnsafeBufferPointer(start: nil, count: 0))
      flags = []
      _ = flags
    }
  }

  private mutating func inputSynSent(
    _ segment: TcpSegmentView, options: TcpInputOptionSummary, ipMark: TcpIpEcn?,
    now: UInt64, events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
    var ackAcceptable = false
    if segment.flags.contains(.ack) {
      ackAcceptable = segment.acknowledgment.isAfter(initialSendSequence)
        && segment.acknowledgment.isAtOrBefore(sendNext)
      if !ackAcceptable {
        if segment.flags.contains(.rst) { return }
        emitReset(for: segment, now: now, handler: handler)
        return
      }
    }
    if segment.flags.contains(.rst) {
      if ackAcceptable {
        events.resetReceived = true
        transitionClosed(events: &events)
      }
      return
    }
    guard segment.flags.contains(.syn) else { return }

    initialReceiveSequence = segment.sequence
    if let replacement = TcpReassemblyWindow(
      bytes: receiveStorage, bits: receiveBitStorage,
      receiveNext: segment.sequence + 1,
      sillyWindowAvoidanceUnit: maximumSegmentSize)
    {
      receiveWindow = replacement
    }
    if let scale = options.windowScale { peerWindowScale = min(scale, 14) }
    if let peerMss = options.maximumSegmentSize, peerMss > 0 {
      peerMaximumSegmentSize = Int(peerMss)
      maximumSegmentSize = min(maximumSegmentSize, peerMaximumSegmentSize)
      receiveWindow.sillyWindowAvoidanceUnit = maximumSegmentSize
    }
    selectiveAcknowledgments = selectiveAcknowledgments && options.sackPermitted
    timestamps = timestamps && options.timestamp != nil
    if let stamp = options.timestamp {
      recentTimestamp = stamp.value
      recentTimestampTime = now
    }
    if let cookie = options.fastOpenCookie {
      peerFastOpenCookie = cookie
    }
    let mode = TcpAccurateEcn.clientMode(synAckAce: aceValue(of: segment))
    accurateEcnMode = configuration.accurateEcn ? mode : .notEcn
    if case .accurate(let mark) = accurateEcnMode, mark == .ce {
      accurateReceiver.ceSynAck()
    }

    if segment.flags.contains(.ack) {
      let handshakeAce: UInt8?
      if case .accurate = accurateEcnMode {
        handshakeAce = TcpAccurateEcn.handshakeAce(synAckMark: ipMark ?? .notEct)
      } else {
        handshakeAce = nil
      }
      completeHandshake(
        acknowledgment: segment.acknowledgment, window: segment.window,
        segmentSequence: segment.sequence, now: now,
        timestampEcho: options.timestamp?.value, accurateAce: handshakeAce,
        emitCompletionAcknowledgment: true, events: &events, handler: handler)
    } else {
      // Simultaneous open: the peer's SYN consumes one receive unit, and
      // our SYN remains unacknowledged in SYN-RECEIVED.
      state = .synReceived
      let answer = TcpAccurateEcn.serverAnswer(
        synAce: aceValue(of: segment), synMark: ipMark ?? .notEct,
        accurate: configuration.accurateEcn)
      if answer != 0, aceValue(of: segment) == TcpAccurateEcn.clientSynAce {
        accurateEcnMode = .accurate(synMark: ipMark ?? .notEct)
      }
      synAckAccurateAce = answer == 0 ? nil : answer
      emit(
        sequence: initialSendSequence, flags: [.syn, .ack], payloadBytes: 0,
        cause: .synAck, now: now, timestampEcho: options.timestamp?.value,
        accurateAce: answer == 0 ? nil : answer, handler: handler)
    }
  }

  private mutating func inputSynReceived(
    _ segment: TcpSegmentView, options: TcpInputOptionSummary, ipMark: TcpIpEcn?,
    now: UInt64, events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
    if segment.flags.contains(.rst) {
      let acceptable = segment.sequence == receiveWindow.receiveNext
        || segment.flags.contains(.ack)
      if acceptable {
        events.resetReceived = true
        transitionClosed(events: &events)
      }
      return
    }
    if segment.flags.contains(.syn), segment.sequence == initialReceiveSequence {
      // A retransmitted SYN: repeat the SYN/ACK and consume no new state.
      emit(
        sequence: initialSendSequence, flags: [.syn, .ack], payloadBytes: 0,
        cause: .synAck, now: now, timestampEcho: options.timestamp?.value,
        accurateAce: synAckAccurateAce, handler: handler)
      _ = flights.noteRetransmission(
        index: 0, now: now, timestamp: timestamps ? timestampValue(now: now) : nil)
      return
    }
    guard segment.flags.contains(.ack) else { return }
    guard segment.acknowledgment.isAfter(initialSendSequence),
      segment.acknowledgment.isAtOrBefore(sendNext)
    else {
      emitReset(for: segment, now: now, handler: handler)
      return
    }
    if case .accurate = accurateEcnMode {
      _ = accurateSender.serverHandshake(ace: aceValue(of: segment))
    }
    completeHandshake(
      acknowledgment: segment.acknowledgment, window: segment.window,
      segmentSequence: segment.sequence, now: now,
      timestampEcho: options.timestamp?.value,
      emitCompletionAcknowledgment: false, events: &events, handler: handler)
  }

  private mutating func completeHandshake(
    acknowledgment: TcpSequenceNumber, window: UInt16,
    segmentSequence: TcpSequenceNumber, now: UInt64,
    timestampEcho: UInt32?, accurateAce: UInt8? = nil,
    emitCompletionAcknowledgment: Bool,
    events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
    var fastOpenPayloadLeft = false
    let result = flights.acknowledgeThrough(acknowledgment) { flight in
      if let sample = rack.noteDelivered(
        flight, acknowledgmentTimestampEcho: timestampEcho, now: now)
      {
        roundTrip.measure(sample)
        tailLossProbe.noteRoundTripMeasurement()
      }
    }
    if result.sequenceUnits > 0 {
      deliveredBytesTotal += UInt64(result.payloadBytes)
      sendUnacknowledged = acknowledgment
      sendBuffer.discardThrough(acknowledgment)
      roundTrip.resetBackoff()
      if fastOpenDataInSyn, result.partialFlightAdvanced,
        let first = flights.flight(0), !first.includesSyn, first.payloadBytes > 0
      {
        fastOpenPayloadLeft = true
      }
      fastOpenDataInSyn = false
    }
    // RFC 6298 §5.2/§5.3: acknowledgment of the handshake retires the
    // retransmission timer when nothing remains outstanding and otherwise
    // restarts it once, at this acknowledgment. The same segment must not
    // score a second time when synchronized payload processing continues.
    if flights.outstandingUnits == 0 {
      retransmissionDeadline = 0
    } else {
      retransmissionDeadline = now + roundTrip.timeout
    }
    // The SYN/ACK (or completing ACK in simultaneous open) is also the
    // first RFC 9293 send-window update. Without taking it here the sender
    // would remain behind the zero initial window even though the peer has
    // advertised space.
    sendWindow = scaledPeerWindow(window)
    maximumPeerWindow = max(maximumPeerWindow, sendWindow)
    sendWindowUpdateSequence = segmentSequence
    sendWindowUpdateAcknowledgment = acknowledgment
    state = .established
    events.becameEstablished = true
    if emitCompletionAcknowledgment {
      // Only the side that received SYN/ACK owes the handshake's final
      // ACK. A passive or simultaneous-open peer completing from its own
      // final ACK must not answer that pure ACK with another pure ACK.
      emit(
        sequence: sendNext, flags: [.ack], payloadBytes: 0, cause: .acknowledgment,
        now: now, timestampEcho: timestampEcho, accurateAce: accurateAce,
        handler: handler)
    }
    if fastOpenPayloadLeft {
      // RFC 7413 fallback: data the peer did not acknowledge in the SYN/ACK
      // is not sent in further SYN retransmissions. It becomes ordinary
      // data immediately after the handshake while preserving its original
      // sequence allocation and retransmission scoreboard entry.
      retransmit(0, now: now, probe: false, emit: handler)
    }
    pump(now: now, maximumSegments: 8, emit: handler)
  }

  private func scaledPeerWindow(_ window: UInt16) -> Int {
    let shifted = UInt64(window) << UInt64(min(peerWindowScale, 14))
    return Int(min(UInt64(Int.max), shifted))
  }

  private func sequenceAcceptable(_ segment: TcpSegmentView) -> Bool {
    let length = max(segment.sequenceLength, segment.payload.count)
    let window = max(receiveWindow.advertisedWindow, 1)
    let offset = receiveWindow.receiveNext.distance(to: segment.sequence)
    if length == 0 {
      if receiveWindow.advertisedWindow == 0 { return segment.sequence == receiveWindow.receiveNext }
      return offset >= 0 && offset < window
    }
    let endOffset = receiveWindow.receiveNext.distance(to: segment.sequence + length)
    return endOffset > 0 && offset < window
  }

  private func timestampIsBefore(_ left: UInt32, _ right: UInt32) -> Bool {
    Int32(bitPattern: left &- right) < 0
  }

  /// Admit one RFC 5961 challenge ACK under the configuration's fixed-rate
  /// window. Wrapping subtraction is deliberate: monotonic-time ordering is
  /// the composition's contract, and a wrapped clock difference cannot make
  /// an old window look fresh forever.
  private mutating func admitChallengeAck(now: UInt64) -> Bool {
    guard configuration.challengeAckLimit > 0, configuration.challengeAckInterval != 0
    else { return false }
    if challengeAckWindowCount != 0,
      now &- challengeAckWindowStart >= configuration.challengeAckInterval
    {
      challengeAckWindowCount = 0
    }
    guard challengeAckWindowCount < configuration.challengeAckLimit else { return false }
    if challengeAckWindowCount == 0 { challengeAckWindowStart = now }
    challengeAckWindowCount += 1
    return true
  }

  /// Emit the exact challenge shape RFC 5961 requires when throttling
  /// admits it. A throttled challenge is silently dropped with the segment
  /// that caused it; the connection state does not change either way.
  private mutating func emitChallengeAck(
    now: UInt64, timestampEcho: UInt32?, handler: TcpEmitHandler
  ) {
    guard admitChallengeAck(now: now) else { return }
    emit(
      sequence: sendNext, flags: [.ack], payloadBytes: 0,
      cause: .acknowledgment, now: now, timestampEcho: timestampEcho,
      handler: handler)
  }

  private mutating func inputSynchronized(
    _ segment: TcpSegmentView, options: TcpInputOptionSummary, ipMark: TcpIpEcn?,
    now: UInt64, handshakeSynConsumed: Bool = false,
    acknowledgmentConsumed: Bool = false,
    events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
    let consumedHandshakeSyn = handshakeSynConsumed && segment.sequence == initialReceiveSequence
    // A retransmission of the peer's FIN in TIME-WAIT restarts the full
    // two-MSL wait. Such a segment is behind RCV.NXT by construction, so it
    // must be recognized before the ordinary synchronized-state window test.
    if state == .timeWait, segment.flags.contains(.fin) {
      let finAt = segment.sequence + segment.payload.count
      if finAt + 1 == receiveWindow.receiveNext {
        enterTimeWait(now: now)
        emit(
          sequence: sendNext, flags: [.ack], payloadBytes: 0,
          cause: .acknowledgment, now: now, timestampEcho: options.timestamp?.value,
          handler: handler)
        return
      }
    }

    if timestamps, !segment.flags.contains(.rst) {
      // RFC 7323: once timestamps are negotiated they are mandatory on
      // non-RST segments. PAWS drops old timestamp evidence but answers it
      // with a current ACK so the peer learns the receive edge.
      guard let stamp = options.timestamp else { return }
      let pawsWindow: UInt64 = 24 * 24 * 3_600 * 1_000_000_000
      if let recent = recentTimestamp,
        timestampIsBefore(stamp.value, recent),
        now >= recentTimestampTime, now - recentTimestampTime < pawsWindow
      {
        emit(
          sequence: sendNext, flags: [.ack], payloadBytes: 0,
          cause: .acknowledgment, now: now, timestampEcho: recent,
          handler: handler)
        return
      }
    }

    guard sequenceAcceptable(segment) else {
      if segment.flags.contains(.syn) {
        // RFC 5961's SYN challenge applies irrespective of sequence number.
        if !consumedHandshakeSyn {
          emitChallengeAck(now: now, timestampEcho: options.timestamp?.value, handler: handler)
        }
      } else if !segment.flags.contains(.rst) {
        // RFC 9293's out-of-window ACK does not apply to RST: RFC 5961
        // makes an out-of-window reset silent so reset probes cannot use
        // the reply as a connection-presence oracle.
        emit(
          sequence: sendNext, flags: [.ack], payloadBytes: 0, cause: .acknowledgment,
          now: now, timestampEcho: options.timestamp?.value, handler: handler)
      }
      return
    }

    if segment.flags.contains(.rst) {
      // RFC 5961 reset validation: sequenceAcceptable has already proved
      // that the reset lies in the receive window, but only the exact
      // receive edge is teardown evidence. Every other in-window sequence
      // number is answered once with a current ACK so a genuine peer can
      // resynchronize while blind in-window noise cannot close the flow.
      guard segment.sequence == receiveWindow.receiveNext else {
        emitChallengeAck(now: now, timestampEcho: options.timestamp?.value, handler: handler)
        return
      }
      events.resetReceived = true
      transitionClosed(events: &events)
      return
    }

    if segment.flags.contains(.syn), !consumedHandshakeSyn {
      // RFC 5961 blind-SYN mitigation: once synchronized, a SYN inside the
      // receive window is never teardown evidence. Answer with the current
      // acknowledgment so a genuine peer can resynchronize, then discard the
      // segment with the connection intact. The handshake-completing SYN
      // itself is excluded only because this state machine deliberately
      // continues that same segment into synchronized processing for any
      // data or FIN it carries; a later SYN at even the same sequence
      // number is a challenge like any other.
      emitChallengeAck(now: now, timestampEcho: options.timestamp?.value, handler: handler)
      return
    }
    guard segment.flags.contains(.ack) else { return }

    // RFC 5961 data-injection mitigation: an ACK is credible only in the
    // range SND.UNA - MAX.SND.WND through SND.NXT. A sequence number can
    // otherwise carry payload or FIN/FIN-close evidence into the connection
    // merely because an attacker guessed it inside the receive window. The
    // answer is the ordinary current ACK and the rest of the segment is
    // discarded; this is not one of the RST/SYN challenge classes and is
    // therefore outside the challenge-ACK throttle.
    let oldestAcceptableAck = sendUnacknowledged - UInt32(maximumPeerWindow)
    if !acknowledgmentConsumed,
      segment.acknowledgment.isBefore(oldestAcceptableAck)
        || segment.acknowledgment.isAfter(sendNext)
    {
      emit(
        sequence: sendNext, flags: [.ack], payloadBytes: 0,
        cause: .acknowledgment, now: now, timestampEcho: options.timestamp?.value,
        handler: handler)
      return
    }

    if let stamp = options.timestamp,
      segment.sequence.isAtOrBefore(lastAcknowledgmentSent)
    {
      recentTimestamp = stamp.value
      recentTimestampTime = now
    }
    lastInputAt = now
    keepaliveUnanswered = 0
    keepaliveDeadline = nil

    // Accurate ECN packet feedback counts packets before transport content
    // is interpreted; byte feedback counts only accepted payload below.
    if ipMark == .ce, case .accurate = accurateEcnMode {
      accurateReceiver.cePacket()
    }

    var deliveredPayload = 0
    var deliveredUnits = 0
    var newlyCumulativePayload = 0
    var measuredRtt: UInt64 = 0
    var newestDelivery: TcpFlightRecord?
    var ackAdvanced = false
    // AccECN freshness: a superseded ACK consumes no feedback. When the
    // cumulative number does not advance, a strictly newer echoed timestamp
    // is the proof RFC 9768 Appendix A uses that this is fresh feedback.
    var timestampIsNewer = false
    if let echo = options.timestamp?.echo {
      if let latest = latestTimestampEcho {
        timestampIsNewer = Int32(bitPattern: echo &- latest) > 0
      } else {
        timestampIsNewer = true
      }
      if timestampIsNewer { latestTimestampEcho = echo }
    }
    if acknowledgmentConsumed {
      // completeHandshake has already scored this exact ACK once. The
      // segment still carries receive payload, FIN, SACK and feedback
      // evidence, but its cumulative number is not a duplicate ACK merely
      // because it no longer advances the already-updated SND.UNA.
    } else if segment.acknowledgment.isAfter(sendUnacknowledged) {
      if segment.acknowledgment.isAfter(sendNext) {
        // ACK of something not yet sent: answer with the current ACK and
        // ignore the rest of the segment, as RFC 9293 requires.
        emit(
          sequence: sendNext, flags: [.ack], payloadBytes: 0,
          cause: .acknowledgment, now: now, timestampEcho: options.timestamp?.value,
          handler: handler)
        return
      }
      let cumulative = flights.acknowledgeThrough(segment.acknowledgment) { flight in
        newestDelivery = flight
        if let sample = rack.noteDelivered(
          flight, acknowledgmentTimestampEcho: options.timestamp?.echo, now: now)
        {
          measuredRtt = sample
          roundTrip.measure(sample)
          tailLossProbe.noteRoundTripMeasurement()
        }
      }
      if cumulative.sequenceUnits > 0 {
        ackAdvanced = true
        duplicateAcknowledgments = 0
        deliveredUnits += cumulative.sequenceUnits
        deliveredPayload += cumulative.payloadBytes
        newlyCumulativePayload = cumulative.payloadBytes
        deliveredBytesTotal += UInt64(cumulative.payloadBytes)
        sendUnacknowledged = segment.acknowledgment
        sendBuffer.discardThrough(segment.acknowledgment)
        roundTrip.resetBackoff()
        retransmissionAttempts = 0
        lastUnacknowledgedChange = now
        armTailLossProbe(now: now)
        if let point = recoveryPoint, sendUnacknowledged.isAtOrAfter(point) {
          recoveryPoint = nil
          congestion.resume(now: now)
          rack.noteExitingRecovery()
        }
      }
    } else if segment.acknowledgment == sendUnacknowledged,
      segment.payload.isEmpty, !segment.flags.contains(.fin)
    {
      duplicateAcknowledgments += 1
    }
    noteLocalFinishAcknowledged(now: now, events: &events)

    // RFC 9293 send-window update: use SEG.SEQ and SEG.ACK ordering so a
    // stale segment cannot reopen or move the window backward.
    if sendWindowUpdateSequence.isBefore(segment.sequence)
      || (sendWindowUpdateSequence == segment.sequence
        && sendWindowUpdateAcknowledgment.isAtOrBefore(segment.acknowledgment))
    {
      sendWindow = scaledPeerWindow(segment.window)
      maximumPeerWindow = max(maximumPeerWindow, sendWindow)
      sendWindowUpdateSequence = segment.sequence
      sendWindowUpdateAcknowledgment = segment.acknowledgment
    }

    // Normalize all SACK blocks before applying them so overlapping or
    // touching blocks cannot charge one byte twice. DSACK evidence is a
    // first block below SND.UNA or wholly covered by another block.
    var hasDsack = false
    var sackedBytes = 0
    if selectiveAcknowledgments, options.sacks.count > 0 {
      var normalized = TcpSackSet()
      for index in 0..<options.sacks.count {
        guard let block = options.sacks[index] else { continue }
        normalized.insert(block)
        if index == 0, block.end.isAtOrBefore(segment.acknowledgment) {
          hasDsack = true
        }
      }
      var segmentsSacked = 0
      for index in 0..<normalized.count {
        guard let block = normalized[index] else { continue }
        let covered = flights.acknowledgeSelectively(block) { flight in
          newestDelivery = flight
          segmentsSacked += 1
          if let sample = rack.noteDelivered(
            flight, acknowledgmentTimestampEcho: options.timestamp?.echo, now: now)
          {
            measuredRtt = sample
            roundTrip.measure(sample)
            tailLossProbe.noteRoundTripMeasurement()
          }
        }
        sackedBytes += covered
      }
      if segmentsSacked > 0 {
        deliveredPayload += sackedBytes
      }
    }

    let probeOutcome = tailLossProbe.acknowledge(
      cumulativeAcknowledgment: segment.acknowledgment,
      duplicateAcknowledgmentWithoutSack: duplicateAcknowledgments > 0
        && options.sacks.count == 0,
      duplicateSackMatchesProbe: hasDsack)
    if probeOutcome == .presumedLoss {
      events.congestionLoss = true
      congestion.congestion(now: now)
      if recoveryPoint == nil { recoveryPoint = sendNext }
    }

    // RACK-TLP loss detection. The adaptive window is recomputed from the
    // current recovery/DSACK evidence before the scoreboard walk.
    let reoWindow = rack.reorderingWindow(
      hasDuplicateSack: hasDsack, sendUnacknowledged: sendUnacknowledged,
      sendNext: sendNext, segmentsSacked: countSackedFlights(),
      inRecovery: recoveryPoint != nil, exitingRecovery: false)
    var newlyLostUnits = 0
    if let newest = newestDelivery {
      let detection = flights.detectRackLosses(
        deliveredSent: rack.deliveredSent == 0 ? newest.lastSent : rack.deliveredSent,
        deliveredEnd: rack.deliveredEnd.rawValue == 0 ? newest.end : rack.deliveredEnd,
        roundTripTime: max(rack.rackRoundTripTime, measuredRtt),
        reorderingWindow: reoWindow, now: now)
      newlyLostUnits += detection.newlyLostUnits
      if let remaining = detection.timer {
        reorderingDeadline = now + remaining
      } else {
        reorderingDeadline = nil
      }
    }

    if newlyLostUnits > 0, recoveryPoint == nil {
      recoveryPoint = sendNext
      lossInRecovery = true
      events.congestionLoss = true
      congestion.congestion(now: now)
    }

    // Decode AccECN feedback exactly once for a non-superseded ACK. The
    // byte-counter option is exact when present; the ACE packet count is
    // the specified fallback and is converted conservatively in MSS units.
    var ceMarkedBytes: UInt64 = 0
    if case .accurate = accurateEcnMode {
      let aceDelta = accurateSender.decode(
        ace: aceValue(of: segment), newlyAcknowledgedBytes: newlyCumulativePayload,
        timestampIsNewer: timestampIsNewer, maximumSegmentSize: effectiveMaximumSegmentSize)
      var exactCeBytes: UInt64?
      if let option = options.accurateEcn,
        let decoded = accurateByteSender.decode(
          option, newlyAcknowledgedBytes: newlyCumulativePayload,
          timestampIsNewer: timestampIsNewer)
      {
        exactCeBytes = decoded.ce
      }
      if let exact = exactCeBytes {
        ceMarkedBytes = exact
      } else if let packets = aceDelta {
        ceMarkedBytes = UInt64(packets) * UInt64(max(1, effectiveMaximumSegmentSize))
      }
    }

    // Feed the selected congestion-control law one exact aggregate sample
    // for this ACK. BBR consumes the delivery rate; CUBIC and Prague use
    // the byte/CE/round fields of the same measurement.
    if deliveredUnits > 0 || sackedBytes > 0 || ceMarkedBytes > 0 || newlyLostUnits > 0 {
      var sample = TcpCongestionAck(
        deliveredBytes: UInt64(deliveredPayload),
        lostBytes: UInt64(newlyLostUnits),
        inflightBytes: UInt64(max(0, flights.outstandingUnits)),
        roundTripTime: measuredRtt,
        applicationLimited: newestDelivery?.applicationLimited ?? false,
        ceMarkedBytes: ceMarkedBytes,
        roundEnded: ackAdvanced,
        now: now)
      if measuredRtt > 0, newestDelivery != nil {
        // The transport's delivery-rate sample is bytes newly delivered
        // over the time since the corresponding flight's first send. This
        // intentionally measures the whole flight's delivery progress, not
        // the wire burst rate of the ACK itself.
        let elapsed = max(now - (newestDelivery?.firstSent ?? now), 1)
        sample.scaledBandwidth = UInt64(deliveredPayload) * 1_000_000_000 * 1024 / elapsed
      }
      congestion.acknowledge(sample, maximumSegmentSize: effectiveMaximumSegmentSize)
    }

    if retransmissionDeadline != 0, flights.outstandingUnits == 0 {
      retransmissionDeadline = 0
    } else if ackAdvanced {
      // RFC 6298 §5.3 restarts the retransmission timer only when the
      // cumulative ACK acknowledges previously unacknowledged sequence
      // space. Duplicate ACKs, window updates and SACK-only progress must
      // not postpone loss recovery for the oldest flight.
      retransmissionDeadline = now + roundTrip.timeout
    }

    processPayloadAndFinish(
      segment, options: options, ipMark: ipMark, now: now,
      events: &events, handler: handler)

    // Fast retransmit fallback for non-SACK paths and very small flights.
    // RACK is primary; the duplicate threshold remains as the compatibility
    // trigger RFC 8985 explicitly replaces but must interoperate with.
    if duplicateAcknowledgments >= 3, recoveryPoint == nil {
      // RFC 5681 compatibility fallback. RACK normally proves loss through
      // time and SACK evidence; when neither is available the third strict
      // duplicate ACK itself declares the oldest outstanding flight lost,
      // once per recovery episode rather than on every later duplicate.
      if flights.firstLost() == nil { _ = flights.markFirstOutstandingLost() }
      if let lost = flights.firstLost() {
        recoveryPoint = sendNext
        lossInRecovery = true
        events.congestionLoss = true
        congestion.congestion(now: now)
        retransmit(lost.index, now: now, probe: false, emit: handler)
      }
    }

    if acknowledgmentPending {
      let immediate = events.peerFinished
        || receiveWindow.hasOutOfOrderBytes
        || unacknowledgedContiguousBytes >= 2 * effectiveMaximumSegmentSize
        || !receiveWindow.hasOutOfOrderBytes && receiveWindow.advertisedWindow == receiveWindow.capacity
      if immediate {
        acknowledgmentPending = false
        unacknowledgedContiguousBytes = 0
        delayedAcknowledgmentDeadline = nil
        emit(
          sequence: sendNext, flags: [.ack], payloadBytes: 0,
          cause: .acknowledgment, now: now, timestampEcho: options.timestamp?.value,
          handler: handler)
      } else if delayedAcknowledgmentDeadline == nil {
        delayedAcknowledgmentDeadline = now + configuration.maximumAcknowledgmentDelay
      }
    }

    pump(now: now, maximumSegments: 8, emit: handler)
  }

  private func countSackedFlights() -> Int {
    var count = 0
    var index = 0
    while index < flights.count {
      if let flight = flights.flight(index), flight.selectivelyAcknowledgedUnits > 0 { count += 1 }
      index += 1
    }
    return count
  }

  private mutating func processPayloadAndFinish(
    _ segment: TcpSegmentView, options: TcpInputOptionSummary, ipMark: TcpIpEcn?,
    now: UInt64, events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
    if segment.payload.count > 0 {
      let insert = receiveWindow.insert(sequence: segment.sequence, payload: segment.payload)
      if insert.conflictingOverlap { events.conflictingOverlap = true }
      if insert.newlyReceivedBytes > 0 {
        acknowledgmentPending = true
        unacknowledgedContiguousBytes += insert.newlyReceivedBytes
      }
      if let mark = ipMark {
        // Byte-counter feedback is wire reception accounting, not stream
        // admission accounting: retransmitted duplicates were packets on
        // the wire and their CE marks still require accurate feedback.
        accurateByteReceiver.data(mark: mark, bytes: segment.payload.count)
      }
      if receiveBytesAvailable > 0 { events.dataAvailable = true }
    }

    if segment.flags.contains(.fin) {
      let finAt = segment.sequence + segment.payload.count
      if finAt == receiveWindow.receiveNext {
        acceptPeerFin(now: now, events: &events)
      } else if finAt.isAfter(receiveWindow.receiveNext) {
        peerFinSequence = finAt
      }
    }
    if let pending = peerFinSequence, pending == receiveWindow.receiveNext,
      !peerFinAccepted
    {
      acceptPeerFin(now: now, events: &events)
    }
  }

  private mutating func enterTimeWait(now: UInt64) {
    state = .timeWait
    timeWaitDeadline = now + 2 * configuration.maximumSegmentLifetime
  }

  /// Apply acknowledgment of the local FIN exactly once the cumulative ACK
  /// passes its one sequence unit. This is the edge that distinguishes
  /// FIN-WAIT-1/FIN-WAIT-2, CLOSING/TIME-WAIT and LAST-ACK/CLOSED.
  private mutating func noteLocalFinishAcknowledged(
    now: UInt64, events: inout TcpConnectionEvents
  ) {
    guard let finAt = finSequence, finAt.isBefore(sendUnacknowledged) else { return }
    switch state {
    case .finWait1:
      state = .finWait2
      events.localFinished = true
    case .closing:
      events.localFinished = true
      enterTimeWait(now: now)
    case .lastAck:
      events.localFinished = true
      transitionClosed(events: &events)
    default:
      break
    }
  }

  private mutating func acceptPeerFin(now: UInt64, events: inout TcpConnectionEvents) {
    peerFinAccepted = true
    receiveWindow.acceptSequenceUnit()
    acknowledgmentPending = true
    events.peerFinished = true
    switch state {
    case .established:
      state = .closeWait
    case .finWait1:
      // If our FIN is already acknowledged the close is complete in both
      // directions; otherwise both sides wait for that ACK in CLOSING.
      if let finAt = finSequence, finAt.isBefore(sendUnacknowledged) {
        enterTimeWait(now: now)
      } else {
        state = .closing
      }
    case .finWait2:
      enterTimeWait(now: now)
    default:
      break
    }
  }

  /// Start or restart the TLP PTO after forward progress as RFC 8985
  /// specifies. It is deliberately not armed inside fast/RTO recovery or
  /// while SACK scoreboard evidence exists; those cases are already covered
  /// by the reordering timer, limited transmit or F-RTO style recovery.
  private mutating func armTailLossProbe(now: UInt64) {
    guard flights.outstandingUnits > 0, recoveryPoint == nil,
      flights.selectivelyAcknowledgedUnits == 0
    else {
      probeDeadline = nil
      return
    }
    let rto = retransmissionDeadline == 0 ? now + roundTrip.timeout : retransmissionDeadline
    let flightSegments = max(1, flights.outstandingUnits / max(effectiveMaximumSegmentSize, 1))
    let interval = tailLossProbe.probeTimeout(
      smoothedRoundTripTime: roundTrip.smoothed,
      flightSizeSegments: flightSegments,
      maximumAcknowledgmentDelay: configuration.maximumAcknowledgmentDelay,
      now: now, retransmissionDeadline: rto)
    // probeTimeout returns zero when the RTO has already won; zero is not
    // a license to fire a TLP immediately in its place.
    probeDeadline = interval == 0 ? nil : now + interval
  }

  /// Drive output: lost retransmissions first, then new payload within the
  /// receive and congestion windows, then FIN. Emission is synchronous and
  /// bounded by `maximumSegments` so a caller's packet queue cannot be
  /// asked for unbounded work in one transport pass.
  public mutating func pump(
    now: UInt64, maximumSegments: Int, emit handler: TcpEmitHandler
  ) {
    guard maximumSegments > 0 else { return }
    var emitted = 0

    // Loss repair is legal in every state that has an unacknowledged flight.
    // In particular SYN and SYN/ACK retransmission must not be suppressed
    // merely because synchronized-state data may not flow yet.
    while emitted < maximumSegments, let lost = flights.firstLost() {
      retransmit(lost.index, now: now, probe: false, emit: handler)
      emitted += 1
    }

    guard applicationDataStateAllowed || finPending else { return }
    while emitted < maximumSegments {
      let unsent = sendNext.bytesForward(to: sendBuffer.endSequence)
      let usableWindow = usablePeerWindow()
      let congestionAllowance = max(
        0, congestion.congestionBytes(maximumSegmentSize: effectiveMaximumSegmentSize)
          - flights.outstandingUnits)
      var allowance = min(unsent, min(usableWindow, congestionAllowance))
      allowance = min(allowance, effectiveMaximumSegmentSize)
      if allowance > 0 {
        // Nagle: with unacknowledged payload, a partial segment waits
        // unless TCP_NODELAY is set or this is the final byte stream.
        let finalData = finPending && allowance == unsent
        if !configuration.noDelay, flights.payloadBytes > 0,
          allowance < effectiveMaximumSegmentSize, !finalData
        {
          break
        }
        // Sender SWS avoidance: a small usable window is consumed only for
        // a full segment, when it reaches half the peer window, or when no
        // unacknowledged data is outstanding (the RFC's bracketed cases).
        if usableWindow < effectiveMaximumSegmentSize, usableWindow < sendWindow / 2,
          flights.payloadBytes > 0, !finalData
        {
          break
        }
        let sequence = sendNext
        emit(
          sequence: sequence, flags: [.ack], payloadBytes: allowance,
          cause: .data, now: now, payloadStart: sequence, handler: handler)
        recordNewFlight(
          sequence: sequence, payloadBytes: allowance, syn: false, fin: false, now: now)
        sendNext = sendNext + allowance
        armRetransmissionTimerIfNeeded(now: now)
        armTailLossProbe(now: now)
        emitted += 1
        continue
      }

      if finPending, unsent == 0, finSequence == nil {
        let sequence = sendNext
        emit(
          sequence: sequence, flags: [.ack, .fin], payloadBytes: 0,
          cause: .finish, now: now, handler: handler)
        recordNewFlight(sequence: sequence, payloadBytes: 0, syn: false, fin: true, now: now)
        finSequence = sequence
        sendNext = sendNext + 1
        if state == .established {
          state = .finWait1
        } else if state == .closeWait {
          state = .lastAck
        }
        emitted += 1
        continue
      }
      break
    }

    let unsentRemainder = sendNext.bytesForward(to: sendBuffer.endSequence)
    if usablePeerWindow() == 0,
      flights.outstandingUnits > 0 || unsentRemainder > 0
    {
      // The persist timer is a stable deadline, not a delay re-promised on
      // every pump; resetting it whenever output is examined would starve
      // the probe forever on a busy connection.
      if zeroWindowDeadline == nil {
        zeroWindowDeadline = now + configuration.zeroWindowProbeInterval
      }
    } else {
      zeroWindowDeadline = nil
    }
  }

  private func usablePeerWindow() -> Int {
    guard sendWindow > 0 else { return 0 }
    let rightEdge = sendUnacknowledged + sendWindow
    return max(0, sendNext.bytesForward(to: rightEdge))
  }

  /// RFC 6298 §5.1: a new transmission starts the retransmission timer
  /// only when it is not already running. Later sends never restart it;
  /// otherwise a continuously writing application could starve recovery of
  /// the oldest unacknowledged flight forever.
  private mutating func armRetransmissionTimerIfNeeded(now: UInt64) {
    if retransmissionDeadline == 0 {
      retransmissionDeadline = now + roundTrip.timeout
    }
  }

  private mutating func retransmit(
    _ index: Int, now: UInt64, probe: Bool, emit handler: TcpEmitHandler
  ) {
    guard let flight = flights.flight(index) else { return }
    let payloadStart = flight.sequence + (flight.includesSyn ? 1 : 0)
    var flags: TcpFlags = [.ack]
    if flight.includesSyn { flags.insert(.syn) }
    if flight.includesFin { flags.insert(.fin) }
    // RFC 7413: a retransmitted SYN does not carry the data again. The
    // flight retains that payload in sequence space; once the SYN itself is
    // acknowledged the remaining bytes are retransmitted as ordinary data.
    let retransmittedPayload = flight.includesSyn && fastOpenDataInSyn ? 0 : flight.payloadBytes
    emit(
      sequence: flight.sequence, flags: flags, payloadBytes: retransmittedPayload,
      cause: probe ? .tailLossProbe : .retransmission, now: now,
      payloadStart: payloadStart, handler: handler)
    _ = flights.noteRetransmission(
      index: index, now: now,
      timestamp: timestamps ? timestampValue(now: now) : nil, probe: probe)
    armRetransmissionTimerIfNeeded(now: now)
  }

  /// The single next transport timer. RACK reordering, TLP, RTO and the
  /// zero-window probe are mutually exclusive per RFC 8985 §8; delayed ACK
  /// and TIME-WAIT are independent endpoint timers and are represented by
  /// the caller comparing `delayedAcknowledgmentTimer`/`timeWaitTimer`.
  public func lossTimer(now: UInt64) -> TcpLossTimer {
    if let deadline = reorderingDeadline { return .reordering(deadline: deadline) }
    if let zero = zeroWindowDeadline { return .zeroWindowProbe(deadline: zero) }
    if flights.outstandingUnits == 0 { return .none }
    let rto = retransmissionDeadline == 0 ? now + roundTrip.timeout : retransmissionDeadline
    if let probe = probeDeadline, probe < rto {
      return .tailLossProbe(deadline: probe)
    }
    return .retransmissionTimeout(deadline: rto)
  }

  public func delayedAcknowledgmentTimer() -> UInt64? { delayedAcknowledgmentDeadline }
  public func timeWaitTimer() -> UInt64? { timeWaitDeadline }

  /// Fire one timer previously reported by `lossTimer` or the independent
  /// endpoint timers. The composition supplies the kind it scheduled; this
  /// avoids time-of-check/time-of-flight ambiguity in a serialized worker.
  @discardableResult
  public mutating func timer(
    _ kind: TcpLossTimer, now: UInt64, emit handler: TcpEmitHandler
  ) -> TcpConnectionEvents {
    var events = TcpConnectionEvents()
    switch kind {
    case .none:
      break
    case .reordering:
      let window = rack.reorderingWindow(
        hasDuplicateSack: false, sendUnacknowledged: sendUnacknowledged,
        sendNext: sendNext, segmentsSacked: countSackedFlights(),
        inRecovery: recoveryPoint != nil, exitingRecovery: false)
      if rack.deliveredSent > 0 {
        _ = flights.detectRackLosses(
          deliveredSent: rack.deliveredSent, deliveredEnd: rack.deliveredEnd,
          roundTripTime: rack.rackRoundTripTime, reorderingWindow: window, now: now)
      }
      reorderingDeadline = nil
      pump(now: now, maximumSegments: 8, emit: handler)
    case .tailLossProbe:
      probeDeadline = nil
      if tailLossProbe.mayProbe {
        // Prefer unsent data. If none exists, probe with the highest-sequence
        // outstanding flight, exactly the ambiguity-resolving choice RFC 8985
        // specifies. The probe may temporarily exceed cwnd by one segment.
        if sendNext.bytesForward(to: sendBuffer.endSequence) > 0, usablePeerWindow() > 0 {
          let sequence = sendNext
          let amount = min(effectiveMaximumSegmentSize, sendNext.bytesForward(to: sendBuffer.endSequence))
          emit(
            sequence: sequence, flags: [.ack], payloadBytes: amount,
            cause: .tailLossProbe, now: now, payloadStart: sequence, handler: handler)
          recordNewFlight(sequence: sequence, payloadBytes: amount, syn: false, fin: false, now: now, probe: true)
          sendNext = sendNext + amount
          tailLossProbe.noteProbeSent(end: sendNext, retransmission: false)
        } else if flights.count > 0, let flight = flights.flight(flights.count - 1) {
          let payloadStart = flight.sequence + (flight.includesSyn ? 1 : 0)
          var flags: TcpFlags = [.ack]
          if flight.includesSyn { flags.insert(.syn) }
          if flight.includesFin { flags.insert(.fin) }
          let probePayload = flight.includesSyn && fastOpenDataInSyn ? 0 : flight.payloadBytes
          emit(
            sequence: flight.sequence, flags: flags, payloadBytes: probePayload,
            cause: .tailLossProbe, now: now, payloadStart: payloadStart,
            handler: handler)
          _ = flights.noteRetransmission(
            index: flights.count - 1, now: now,
            timestamp: timestamps ? timestampValue(now: now) : nil, probe: true)
          tailLossProbe.noteProbeSent(end: sendNext, retransmission: true)
        }
      }
      retransmissionDeadline = now + roundTrip.timeout
    case .retransmissionTimeout:
      retransmissionAttempts += 1
      if configuration.maximumRetransmissionAttempts > 0,
        retransmissionAttempts > configuration.maximumRetransmissionAttempts
      {
        events.timedOut = true
        transitionClosed(events: &events)
        return events
      }
      roundTrip.backoff()
      congestion.timeout(inflightBytes: UInt64(max(0, flights.outstandingUnits)), now: now)
      _ = flights.markLossesOnTimeout(
        roundTripTime: max(roundTrip.latest, 1), reorderingWindow: 0, now: now)
      lossInRecovery = true
      events.congestionLoss = flights.lostUnits > 0
      pump(now: now, maximumSegments: 1, emit: handler)
      retransmissionDeadline = now + roundTrip.timeout
    case .zeroWindowProbe:
      guard usablePeerWindow() == 0 else {
        zeroWindowDeadline = nil
        break
      }
      let unsent = sendNext.bytesForward(to: sendBuffer.endSequence)
      if unsent > 0 {
        // Prefer one byte of new data. This both probes the window and
        // commits sequence space exactly once; when the window opens the
        // byte is ordinary forward progress rather than a duplicate probe.
        let sequence = sendNext
        emit(
          sequence: sequence, flags: [.ack], payloadBytes: 1,
          cause: .zeroWindowProbe, now: now, payloadStart: sequence,
          handler: handler)
        recordNewFlight(
          sequence: sequence, payloadBytes: 1, syn: false, fin: false,
          now: now, probe: true)
        sendNext = sendNext + 1
        armRetransmissionTimerIfNeeded(now: now)
        zeroWindowDeadline = now + configuration.zeroWindowProbeInterval
      } else if let first = flights.flight(0), first.payloadBytes > 0 {
        // With nothing unsent, probe with one byte of the oldest
        // unacknowledged payload. The byte already belongs to that flight,
        // so the scoreboard records timing rather than duplicate ownership.
        let payloadStart = first.sequence + (first.includesSyn ? 1 : 0)
        emit(
          sequence: payloadStart, flags: [.ack], payloadBytes: 1,
          cause: .zeroWindowProbe, now: now, payloadStart: payloadStart,
          handler: handler)
        _ = flights.noteRetransmission(
          index: 0, now: now, timestamp: timestamps ? timestampValue(now: now) : nil,
          probe: true)
        zeroWindowDeadline = now + configuration.zeroWindowProbeInterval
      } else {
        zeroWindowDeadline = nil
      }
    }
    return events
  }

  private func saturatingDeadline(_ base: UInt64, _ delay: UInt64) -> UInt64 {
    base > UInt64.max - delay ? UInt64.max : base + delay
  }

  /// Deadline of the RFC 5482 user-timeout check, or nil when the policy is
  /// disabled or no sequence space is unacknowledged. The clock starts at the
  /// oldest unacknowledged byte/SYN/FIN becoming outstanding and restarts
  /// only on cumulative forward acknowledgment, not on duplicate evidence.
  public func userTimeoutTimer() -> UInt64? {
    guard configuration.userTimeout > 0, flights.count > 0 else { return nil }
    return saturatingDeadline(lastUnacknowledgedChange, configuration.userTimeout)
  }

  /// Expire the RFC 5482 user timeout previously observed through
  /// `userTimeoutTimer`. Closing is silent: the peer has already failed to
  /// acknowledge within the application's explicit bound.
  @discardableResult
  public mutating func userTimeoutExpired(now: UInt64) -> TcpConnectionEvents {
    var events = TcpConnectionEvents()
    guard let deadline = userTimeoutTimer(), now >= deadline else { return events }
    events.timedOut = true
    transitionClosed(events: &events)
    return events
  }

  /// The next keep-alive probe deadline, or nil when keep-alives are disabled
  /// or the state machine is still responsible for handshake/close progress.
  public func keepaliveTimer() -> UInt64? {
    guard let keepalive = configuration.keepalive,
      keepalive.count > 0, keepalive.interval > 0,
      state == .established || state == .closeWait
    else { return nil }
    if let deadline = keepaliveDeadline { return deadline }
    return saturatingDeadline(lastInputAt, keepalive.idle)
  }

  /// Send or conclude one keep-alive probe generation. Probes are zero-length
  /// ACKs one sequence number behind SND.UNA, consume no sequence space and
  /// never enter the retransmission scoreboard. Any acceptable input resets
  /// the unanswered count; only sustained silence can close the connection.
  @discardableResult
  public mutating func keepaliveExpired(now: UInt64, emit handler: TcpEmitHandler) -> TcpConnectionEvents {
    var events = TcpConnectionEvents()
    guard let keepalive = configuration.keepalive,
      state == .established || state == .closeWait,
      let due = keepaliveTimer(), now >= due
    else { return events }
    if keepaliveUnanswered >= keepalive.count {
      events.timedOut = true
      transitionClosed(events: &events)
      return events
    }
    emit(
      sequence: sendUnacknowledged - UInt32(1), flags: [.ack], payloadBytes: 0,
      cause: .keepalive, now: now, handler: handler)
    keepaliveUnanswered += 1
    keepaliveDeadline = saturatingDeadline(now, keepalive.interval)
    return events
  }

  /// Fire the independent delayed-acknowledgment deadline.
  @discardableResult
  public mutating func delayedAcknowledgmentExpired(now: UInt64, emit handler: TcpEmitHandler) -> Bool {
    guard acknowledgmentPending else {
      delayedAcknowledgmentDeadline = nil
      return false
    }
    acknowledgmentPending = false
    unacknowledgedContiguousBytes = 0
    delayedAcknowledgmentDeadline = nil
    emit(
      sequence: sendNext, flags: [.ack], payloadBytes: 0,
      cause: .delayedAcknowledgment, now: now, handler: handler)
    return true
  }

  /// TIME-WAIT expiry. Reopening/reincarnation protection is exactly the
  /// two-MSL wait; no connection state survives this transition.
  @discardableResult
  public mutating func timeWaitExpired(now: UInt64) -> Bool {
    guard state == .timeWait else { return false }
    state = .closed
    timeWaitDeadline = nil
    return true
  }
}
