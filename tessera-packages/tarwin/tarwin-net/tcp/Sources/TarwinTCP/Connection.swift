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

  public init(
    sequence: TcpSequenceNumber, acknowledgment: TcpSequenceNumber, flags: TcpFlags,
    window: UInt16, payloadBytes: Int, options: TcpHeaderOptions,
    cause: TcpTransmitCause, notBefore: UInt64
  ) {
    self.sequence = sequence
    self.acknowledgment = acknowledgment
    self.flags = flags
    self.window = window
    self.payloadBytes = payloadBytes
    self.options = options
    self.cause = cause
    self.notBefore = notBefore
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
  public init() {}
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
  public init() {}
}

private struct TcpInputOptionSummary {
  var maximumSegmentSize: UInt16?
  var windowScale: UInt8?
  var sackPermitted = false
  var timestamp: (value: UInt32, echo: UInt32)?
  var sacks = TcpSackSet()
  var accurateEcn: AccurateEcnOption?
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
  public private(set) var sendWindowUpdateSequence = TcpSequenceNumber(0)
  public private(set) var sendWindowUpdateAcknowledgment = TcpSequenceNumber(0)
  public private(set) var peerWindowScale: UInt8 = 0
  public private(set) var localWindowScale: UInt8 = 0
  public private(set) var maximumSegmentSize: Int
  public private(set) var peerMaximumSegmentSize: Int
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
        bytes: receiveBytes, bits: receiveBits, receiveNext: TcpSequenceNumber(0)),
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
      let window = UInt64(congestion.congestionBytes(maximumSegmentSize: maximumSegmentSize))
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
      if configuration.localWindowScale > 0 {
        options.windowScale = configuration.localWindowScale
      }
      options.sackPermitted = configuration.selectiveAcknowledgments
    }
    if timestamps {
      options.timestamp = (value: timestampValue(now: now), echo: echo ?? 0)
    }
    if selectiveAcknowledgments, receiveWindow.hasOutOfOrderBytes {
      options.sacks = receiveWindow.sackBlocks()
    }
    if case .accurate = accurateEcnMode,
      accurateByteReceiver.hasPendingFeedback
    {
      options.accurateEcn = accurateByteReceiver.option()
    }
    // TCP has forty option bytes. SACK feedback is loss-recovery critical;
    // if everything does not fit, drop byte-counter feedback before any
    // SACK block.
    while options.encodedLength > 40 {
      if options.accurateEcn != nil {
        options.accurateEcn = nil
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
    if state.synchronized || flags.contains(.syn) || flags.contains(.rst) {
      if !flags.contains(.syn), !flags.contains(.rst) { actualFlags.insert(.ack) }
    }
    actualFlags = feedbackFlags(base: actualFlags, accurateAce: accurateAce)
    let options = transmitOptions(syn: flags.contains(.syn), now: now, echo: timestampEcho)
    let request = TcpTransmit(
      sequence: sequence, acknowledgment: receiveWindow.receiveNext,
      flags: actualFlags, window: scaledReceiveWindow(), payloadBytes: payloadBytes,
      options: options, cause: cause,
      notBefore: payloadBytes > 0 ? pacingNotBefore(bytes: payloadBytes, now: now) : now)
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
    _ = flights.append(flight)
  }

  /// Begin an active open and emit the initial SYN. Entitlement, routing
  /// and address selection are composition policy and deliberately absent.
  @discardableResult
  public mutating func openActive(now: UInt64, emit handler: TcpEmitHandler) -> Bool {
    guard state == .closed else { return false }
    state = .synSent
    localWindowScale = configuration.localWindowScale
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
    return true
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
    guard state == .closed, segment.flags.contains(.syn), !segment.flags.contains(.rst)
    else { return false }
    let options = TcpInputOptionSummary(segment: segment)
    initialReceiveSequence = segment.sequence
    guard let replacement = TcpReassemblyWindow(
      bytes: receiveStorage, bits: receiveBitStorage,
      receiveNext: segment.sequence + 1)
    else { return false }
    receiveWindow = replacement
    localWindowScale = configuration.localWindowScale
    if let scale = options.windowScale {
      peerWindowScale = min(scale, 14)
    }
    if let peerMss = options.maximumSegmentSize, peerMss > 0 {
      peerMaximumSegmentSize = Int(peerMss)
      maximumSegmentSize = min(maximumSegmentSize, peerMaximumSegmentSize)
    }
    selectiveAcknowledgments = configuration.selectiveAcknowledgments && options.sackPermitted
    timestamps = configuration.timestamps && options.timestamp != nil
    accurateEcnMode = .notEcn
    let synAce = aceValue(of: segment)
    let synIpMark = ipMark ?? .notEct
    let answer = TcpAccurateEcn.serverAnswer(
      synAce: synAce, synMark: synIpMark, accurate: configuration.accurateEcn)
    if answer != 0, synAce == TcpAccurateEcn.clientSynAce {
      accurateEcnMode = .accurate(synMark: synIpMark)
    }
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
    guard state.dataMayFlow else { return 0 }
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
  /// frees flow-control memory but never changes the acknowledgment edge;
  /// the next emitted segment advertises the larger window.
  @discardableResult
  public mutating func receive(into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
    receiveWindow.takeContiguous(into: output)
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

    switch state {
    case .closed, .listen:
      if !segment.flags.contains(.rst) {
        emitReset(for: segment, now: now, handler: handler)
      }
      return events
    case .synSent:
      inputSynSent(segment, options: options, ipMark: ipMark, now: now, events: &events, handler: handler)
      if state != .established, state != .synReceived { return events }
    case .synReceived:
      inputSynReceived(segment, options: options, ipMark: ipMark, now: now, events: &events, handler: handler)
      if state != .established, !state.synchronized { return events }
    default:
      break
    }

    if state.synchronized {
      inputSynchronized(
        segment, options: options, ipMark: ipMark, now: now,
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
      receiveNext: segment.sequence + 1)
    {
      receiveWindow = replacement
    }
    if let scale = options.windowScale { peerWindowScale = min(scale, 14) }
    if let peerMss = options.maximumSegmentSize, peerMss > 0 {
      peerMaximumSegmentSize = Int(peerMss)
      maximumSegmentSize = min(maximumSegmentSize, peerMaximumSegmentSize)
    }
    selectiveAcknowledgments = selectiveAcknowledgments && options.sackPermitted
    timestamps = timestamps && options.timestamp != nil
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
        acknowledgment: segment.acknowledgment, window: segment.window, now: now,
        timestampEcho: options.timestamp?.value, accurateAce: handshakeAce,
        events: &events, handler: handler)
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
        handler: handler)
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
      acknowledgment: segment.acknowledgment, window: segment.window, now: now,
      timestampEcho: options.timestamp?.value, events: &events, handler: handler)
  }

  private mutating func completeHandshake(
    acknowledgment: TcpSequenceNumber, window: UInt16, now: UInt64,
    timestampEcho: UInt32?, accurateAce: UInt8? = nil,
    events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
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
    }
    // The SYN/ACK (or completing ACK in simultaneous open) is also the
    // first RFC 9293 send-window update. Without taking it here the sender
    // would remain behind the zero initial window even though the peer has
    // advertised space.
    sendWindow = Int(window) << Int(peerWindowScale)
    sendWindowUpdateSequence = receiveWindow.receiveNext
    sendWindowUpdateAcknowledgment = acknowledgment
    state = .established
    events.becameEstablished = true
    emit(
      sequence: sendNext, flags: [.ack], payloadBytes: 0, cause: .acknowledgment,
      now: now, timestampEcho: timestampEcho, accurateAce: accurateAce,
      handler: handler)
    pump(now: now, maximumSegments: 8, emit: handler)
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

  private mutating func inputSynchronized(
    _ segment: TcpSegmentView, options: TcpInputOptionSummary, ipMark: TcpIpEcn?,
    now: UInt64, events: inout TcpConnectionEvents, handler: TcpEmitHandler
  ) {
    guard sequenceAcceptable(segment) else {
      emit(
        sequence: sendNext, flags: [.ack], payloadBytes: 0, cause: .acknowledgment,
        now: now, timestampEcho: options.timestamp?.value, handler: handler)
      return
    }

    if segment.flags.contains(.rst) {
      // RFC 9293 reset validation: in synchronized states a reset must lie
      // in the receive window; exact-edge and window probes are accepted by
      // the sequenceAcceptable rule above.
      events.resetReceived = true
      transitionClosed(events: &events)
      return
    }

    if segment.flags.contains(.syn) {
      // A SYN inside synchronized states is a protocol error unless it is
      // the exact handshake retransmission handled before this point.
      emitReset(for: segment, now: now, handler: handler)
      transitionClosed(events: &events)
      return
    }
    guard segment.flags.contains(.ack) else { return }

    // Accurate ECN packet feedback counts packets before transport content
    // is interpreted; byte feedback counts only accepted payload below.
    if ipMark == .ce, case .accurate = accurateEcnMode {
      accurateReceiver.cePacket()
    }

    var deliveredPayload = 0
    var deliveredUnits = 0
    var measuredRtt: UInt64 = 0
    var newestDelivery: TcpFlightRecord?
    var ackAdvanced = false
    if segment.acknowledgment.isAfter(sendUnacknowledged) {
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
        deliveredBytesTotal += UInt64(cumulative.payloadBytes)
        sendUnacknowledged = segment.acknowledgment
        sendBuffer.discardThrough(segment.acknowledgment)
        roundTrip.resetBackoff()
        lastUnacknowledgedChange = now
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
      sendWindow = Int(segment.window) << Int(peerWindowScale)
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
    if let newest = newestDelivery {
      if let remaining = flights.detectRackLosses(
        deliveredSent: rack.deliveredSent == 0 ? newest.lastSent : rack.deliveredSent,
        deliveredEnd: rack.deliveredEnd.rawValue == 0 ? newest.end : rack.deliveredEnd,
        roundTripTime: max(rack.rackRoundTripTime, measuredRtt),
        reorderingWindow: reoWindow, now: now)
      {
        reorderingDeadline = now + remaining
      } else {
        reorderingDeadline = nil
      }
    }

    if flights.lostUnits > 0, recoveryPoint == nil {
      recoveryPoint = sendNext
      lossInRecovery = true
      events.congestionLoss = true
      congestion.congestion(now: now)
    }

    // Feed the selected congestion-control law one exact aggregate sample
    // for this ACK. BBR consumes the delivery rate; CUBIC and Prague use
    // the byte/CE/round fields of the same measurement.
    if deliveredUnits > 0 || sackedBytes > 0 {
      var sample = TcpCongestionAck(
        deliveredBytes: UInt64(deliveredPayload),
        lostBytes: UInt64(max(0, flights.lostUnits)),
        inflightBytes: UInt64(max(0, flights.outstandingUnits)),
        roundTripTime: measuredRtt,
        applicationLimited: newestDelivery?.applicationLimited ?? false,
        ceMarkedBytes: 0,
        roundEnded: newestDelivery.map { delivery in
          delivery.end.isAfter(sendUnacknowledged) || ackAdvanced
        } ?? false,
        now: now)
      if measuredRtt > 0, newestDelivery != nil {
        // The transport's delivery-rate sample is bytes newly delivered
        // over the time since the corresponding flight's first send. This
        // intentionally measures the whole flight's delivery progress, not
        // the wire burst rate of the ACK itself.
        let elapsed = max(now - (newestDelivery?.firstSent ?? now), 1)
        sample.scaledBandwidth = UInt64(deliveredPayload) * 1_000_000_000 * 1024 / elapsed
      }
      congestion.acknowledge(sample, maximumSegmentSize: maximumSegmentSize)
    }

    if retransmissionDeadline != 0, flights.outstandingUnits == 0 {
      retransmissionDeadline = 0
    } else if flights.outstandingUnits > 0 {
      retransmissionDeadline = now + roundTrip.timeout
    }

    processPayloadAndFinish(
      segment, options: options, ipMark: ipMark, now: now,
      events: &events, handler: handler)

    // Fast retransmit fallback for non-SACK paths and very small flights.
    // RACK is primary; the duplicate threshold remains as the compatibility
    // trigger RFC 8985 explicitly replaces but must interoperate with.
    if duplicateAcknowledgments >= 3, let lost = flights.firstLost() {
      retransmit(lost.index, now: now, probe: false, emit: handler)
    }

    if acknowledgmentPending {
      let immediate = events.peerFinished
        || receiveWindow.hasOutOfOrderBytes
        || unacknowledgedContiguousBytes >= 2 * maximumSegmentSize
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
        if let mark = ipMark {
          accurateByteReceiver.data(mark: mark, bytes: insert.newlyReceivedBytes)
        }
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

  /// Drive output: lost retransmissions first, then new payload within the
  /// receive and congestion windows, then FIN. Emission is synchronous and
  /// bounded by `maximumSegments` so a caller's packet queue cannot be
  /// asked for unbounded work in one transport pass.
  public mutating func pump(
    now: UInt64, maximumSegments: Int, emit handler: TcpEmitHandler
  ) {
    guard maximumSegments > 0, state.dataMayFlow || finPending else { return }
    var emitted = 0

    while emitted < maximumSegments, let lost = flights.firstLost() {
      retransmit(lost.index, now: now, probe: false, emit: handler)
      emitted += 1
    }

    while emitted < maximumSegments {
      let unsent = sendNext.bytesForward(to: sendBuffer.endSequence)
      let usableWindow = usablePeerWindow()
      let congestionAllowance = max(
        0, congestion.congestionBytes(maximumSegmentSize: maximumSegmentSize)
          - flights.outstandingUnits)
      var allowance = min(unsent, min(usableWindow, congestionAllowance))
      allowance = min(allowance, maximumSegmentSize)
      if allowance > 0 {
        // Nagle: with unacknowledged payload, a partial segment waits
        // unless TCP_NODELAY is set or this is the final byte stream.
        let finalData = finPending && allowance == unsent
        if !configuration.noDelay, flights.outstandingUnits > 0,
          allowance < maximumSegmentSize, !finalData
        {
          break
        }
        // Sender SWS avoidance: a small usable window is consumed only for
        // a full segment, when it reaches half the peer window, or when no
        // unacknowledged data is outstanding (the RFC's bracketed cases).
        if usableWindow < maximumSegmentSize, usableWindow < sendWindow / 2,
          flights.outstandingUnits > 0, !finalData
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
        retransmissionDeadline = now + roundTrip.timeout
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

    if usablePeerWindow() == 0, flights.outstandingUnits > 0 {
      zeroWindowDeadline = now + configuration.zeroWindowProbeInterval
    } else {
      zeroWindowDeadline = nil
    }
  }

  private func usablePeerWindow() -> Int {
    guard sendWindow > 0 else { return 0 }
    let rightEdge = sendUnacknowledged + sendWindow
    return max(0, sendNext.bytesForward(to: rightEdge))
  }

  private mutating func retransmit(
    _ index: Int, now: UInt64, probe: Bool, emit handler: TcpEmitHandler
  ) {
    guard let flight = flights.flight(index) else { return }
    let payloadStart = flight.sequence + (flight.includesSyn ? 1 : 0)
    var flags: TcpFlags = [.ack]
    if flight.includesSyn { flags.insert(.syn) }
    if flight.includesFin { flags.insert(.fin) }
    emit(
      sequence: flight.sequence, flags: flags, payloadBytes: flight.payloadBytes,
      cause: probe ? .tailLossProbe : .retransmission, now: now,
      payloadStart: payloadStart, handler: handler)
    _ = flights.noteRetransmission(
      index: index, now: now,
      timestamp: timestamps ? timestampValue(now: now) : nil, probe: probe)
    retransmissionDeadline = now + roundTrip.timeout
  }

  /// The single next transport timer. RACK reordering, TLP, RTO and the
  /// zero-window probe are mutually exclusive per RFC 8985 §8; delayed ACK
  /// and TIME-WAIT are independent endpoint timers and are represented by
  /// the caller comparing `delayedAcknowledgmentTimer`/`timeWaitTimer`.
  public func lossTimer(now: UInt64) -> TcpLossTimer {
    if let deadline = reorderingDeadline { return .reordering(deadline: deadline) }
    if flights.outstandingUnits == 0 { return .none }
    let rto = retransmissionDeadline == 0 ? now + roundTrip.timeout : retransmissionDeadline
    if tailLossProbe.probeEnd != nil || tailLossProbe.mayProbe {
      let flightSegments = max(1, flights.outstandingUnits / max(maximumSegmentSize, 1))
      let pto = tailLossProbe.probeTimeout(
        smoothedRoundTripTime: roundTrip.smoothed,
        flightSizeSegments: flightSegments,
        maximumAcknowledgmentDelay: configuration.maximumAcknowledgmentDelay,
        now: now, retransmissionDeadline: rto)
      if pto > 0 { return .tailLossProbe(deadline: now + pto) }
    }
    if let zero = zeroWindowDeadline { return .zeroWindowProbe(deadline: zero) }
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
      if tailLossProbe.mayProbe {
        // Prefer unsent data. If none exists, probe with the highest-sequence
        // outstanding flight, exactly the ambiguity-resolving choice RFC 8985
        // specifies. The probe may temporarily exceed cwnd by one segment.
        if sendNext.bytesForward(to: sendBuffer.endSequence) > 0, usablePeerWindow() > 0 {
          let sequence = sendNext
          let amount = min(maximumSegmentSize, sendNext.bytesForward(to: sendBuffer.endSequence))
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
          emit(
            sequence: flight.sequence, flags: flags, payloadBytes: flight.payloadBytes,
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
      roundTrip.backoff()
      congestion.timeout(inflightBytes: UInt64(max(0, flights.outstandingUnits)), now: now)
      _ = flights.markLossesOnTimeout(
        roundTripTime: max(roundTrip.latest, 1), reorderingWindow: 0, now: now)
      lossInRecovery = true
      events.congestionLoss = flights.lostUnits > 0
      pump(now: now, maximumSegments: 1, emit: handler)
      retransmissionDeadline = now + roundTrip.timeout
    case .zeroWindowProbe:
      // A zero-window probe carries one byte of the oldest unacknowledged
      // data when available. It is not a new sequence commitment: the byte
      // already belongs to the first flight, and its retransmission state
      // is updated rather than duplicated.
      if usablePeerWindow() == 0, let first = flights.flight(0), first.payloadBytes > 0 {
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
