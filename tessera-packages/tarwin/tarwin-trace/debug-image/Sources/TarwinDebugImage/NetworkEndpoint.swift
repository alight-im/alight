// §28.5 polled network endpoint for the kernel debugger. While the machine is
// stopped this endpoint speaks enough Ethernet/IPv4/TCP to carry the GDB byte
// stream: one fixed listening port, one connection, no allocation, one data
// segment in flight, fixed in-window input reassembly, ordered peer-window
// flow control with zero-window persistence, bounded backoff retransmission
// plus exact fast-retransmit loss evidence, exactly attributed ICMP error
// evidence, RFC 1191 path-MTU resegmentation of the connection's output,
// RFC 5961 challenge-acknowledgement hardening, RFC 6298 round-trip
// measurement with Karn's retransmission exclusion, a bounded retransmission
// timeout ceiling, the RFC's SYN-loss reinitialization rule, an exact MSS
// advertisement in the synchronizing acknowledgement, RFC 1122 keep-alive
// probes with bounded silence evidence for half-open connection cleanup and
// canonical refusal of wire forms the endpoint did not negotiate. The
// network stack of the stopped kernel is never touched.

public struct DebugNetworkConfiguration: Sendable, Equatable {
  /// The endpoint's only station identity. It must be a nonzero unicast MAC
  /// and unicast IPv4 address and `port` must be nonzero; a composition that
  /// cannot prove those facts has no usable debug socket. The endpoint then
  /// fails closed by ignoring wire input rather than answering with a forged
  /// or ambiguous identity.
  public let localMAC: DebugMacAddress
  public let localIPv4: UInt32
  public let port: UInt16
  /// The connection's initial sequence number. The composition supplies it;
  /// the endpoint does not pretend a fixed value is random.
  public let initialSequence: UInt32
  /// Initial retransmission interval. Every timer-driven retransmission of
  /// one unacknowledged frame doubles the following interval under RFC 6298
  /// binary backoff; a newly tracked frame starts again at this value except
  /// where rule 5.7 reinitializes data transmission to three seconds after
  /// loss of the handshake synchronizer.
  public let retransmitNanoseconds: UInt64
  /// Lower bound applied to the measured retransmission timeout of RFC 6298
  /// rule 2.4. The composition knows the link's worst acceptable latency
  /// scale before any measurement exists, so zero — the default — uses the
  /// initial interval itself as that floor: round-trip evidence can raise
  /// the timeout above the composition's conservative starting point but
  /// never drop it into spurious-retransmission territory the composition
  /// did not accept. A nonzero value is an explicit floor instead.
  public let retransmitMinimumNanoseconds: UInt64
  /// Clock granularity G of RFC 6298 rule 2.4 in the `now` clock's units.
  /// The endpoint cannot know how finely its composition's monotonic clock
  /// advances, so the composition supplies it; zero means the measured
  /// variance term alone guards against underestimation.
  public let retransmitGranularityNanoseconds: UInt64
  /// Upper bound of every actual retransmission deadline interval after
  /// round-trip measurement or rule 5.7 selection and after binary backoff.
  /// RFC 6298 permits a maximum only when it is at least 60 seconds; the
  /// default is exactly that least standard ceiling, and a nonzero smaller
  /// composition value is raised to 60 seconds rather than making recovery
  /// more aggressive than the standard allows. Zero is an explicit
  /// composition opt-out meaning no maximum. The measured lower bound
  /// remains safety evidence when the two compose inconsistently: a maximum
  /// below that floor is raised to the floor rather than causing spurious
  /// retransmission.
  public let retransmitMaximumNanoseconds: UInt64
  /// Minimum interval between emitted ICMP destination-unreachable errors.
  /// The first validated error is emitted immediately; zero deliberately
  /// disables rate limiting. Echo replies are mandatory host service, not
  /// errors, and are not charged against this interval.
  public let icmpErrorNanoseconds: UInt64
  /// Maximum age of one partially reassembled IPv4 datagram. The cache has
  /// one fixed slot, so later fragments must not be able to extend the first
  /// fragment's deadline indefinitely.
  public let fragmentReassemblyNanoseconds: UInt64
  /// Length of the fixed accounting interval for RFC 5961 challenge
  /// acknowledgements. The default is five seconds; zero deliberately
  /// disables throttling, while `challengeAcknowledgementsPerInterval` zero
  /// disables challenge acknowledgements entirely.
  public let challengeAckNanoseconds: UInt64
  /// Maximum number of challenge acknowledgements emitted in one accounting
  /// interval. The default is RFC 5961's example of ten in five seconds.
  public let challengeAcknowledgementsPerInterval: UInt64
  /// Idle interval after which the endpoint probes an otherwise silent
  /// established connection with the RFC 1122 section 4.2.3.6 keep-alive
  /// form: a no-data acknowledgement one sequence position below SND.NXT,
  /// which a live peer answers with a current-state acknowledgement and a
  /// rebooted peer answers with a reset. Zero — the default — disables the
  /// mechanism entirely, as the RFC requires of every default. The interval
  /// is per-emission rather than cumulative: each probe re-arms one further
  /// interval of silence. The RFC names two hours the least default when an
  /// implementation enables the mechanism itself; the composition owns the
  /// choice because only it knows whether a stateful middlebox sits on the
  /// debug network's path.
  public let keepAliveNanoseconds: UInt64
  /// Number of consecutive unanswered keep-alive probes after which the
  /// connection is dropped as half-open evidence, freeing the one connection
  /// for a living debugger. Zero — the default — probes indefinitely and
  /// never drops on silence alone, exactly as the RFC permits an
  /// implementation to leave the connection up. The count restarts with
  /// every validated segment the peer sends.
  public let keepAliveProbeMaximum: UInt64

  public init(
    localMAC: DebugMacAddress, localIPv4: UInt32, port: UInt16,
    initialSequence: UInt32, retransmitNanoseconds: UInt64 = 200_000_000,
    retransmitMinimumNanoseconds: UInt64 = 0,
    retransmitGranularityNanoseconds: UInt64 = 0,
    retransmitMaximumNanoseconds: UInt64 = 60_000_000_000,
    icmpErrorNanoseconds: UInt64 = 1_000_000_000,
    fragmentReassemblyNanoseconds: UInt64 = 15_000_000_000,
    challengeAckNanoseconds: UInt64 = 5_000_000_000,
    challengeAcknowledgementsPerInterval: UInt64 = 10,
    keepAliveNanoseconds: UInt64 = 0,
    keepAliveProbeMaximum: UInt64 = 0
  ) {
    self.localMAC = localMAC
    self.localIPv4 = localIPv4
    self.port = port
    self.initialSequence = initialSequence
    self.retransmitNanoseconds = retransmitNanoseconds
    self.retransmitMinimumNanoseconds = retransmitMinimumNanoseconds
    self.retransmitGranularityNanoseconds = retransmitGranularityNanoseconds
    self.retransmitMaximumNanoseconds = retransmitMaximumNanoseconds
    self.icmpErrorNanoseconds = icmpErrorNanoseconds
    self.fragmentReassemblyNanoseconds = fragmentReassemblyNanoseconds
    self.challengeAckNanoseconds = challengeAckNanoseconds
    self.challengeAcknowledgementsPerInterval = challengeAcknowledgementsPerInterval
    self.keepAliveNanoseconds = keepAliveNanoseconds
    self.keepAliveProbeMaximum = keepAliveProbeMaximum
  }
}

public enum DebugNetworkPhase: UInt8, Sendable, Equatable {
  case listen
  case synReceived
  case established
  /// The peer's FIN was acknowledged; the last debugger bytes still drain
  /// before this endpoint's FIN.
  case closeWait
  /// This endpoint's FIN is in flight.
  case lastAck
}

private enum DebugTCPAcknowledgementState: UInt8 {
  case duplicate
  case complete
  case invalid
}

public enum DebugNetworkICMPErrorSeverity: UInt8, Sendable, Equatable {
  case soft
  case hard
}

/// ICMP error evidence attributed to the debugger's TCP connection. The
/// endpoint stores only the newest validated error: it is diagnostic
/// evidence for the transport owner, not a queue whose growth a remote
/// network could control. Counters saturate rather than wrapping.
public struct DebugNetworkICMPErrorEvidence: Sendable, Equatable {
  public let severity: DebugNetworkICMPErrorSeverity
  public let type: UInt8
  public let code: UInt8
  /// The outer IPv4 source of the ICMP message, normally a router rather
  /// than the TCP peer.
  public let reportingIPv4: UInt32
  /// The first sequence number of the exact in-flight segment quoted by the
  /// error.
  public let sequence: UInt32
  /// RFC 1191's next-hop MTU when `type`/`code` is fragmentation-needed;
  /// every other error carries zero here.
  public let nextHopMTU: UInt16
  /// The endpoint's monotonic receive clock when the error was attributed.
  public let at: UInt64

  public init(
    severity: DebugNetworkICMPErrorSeverity, type: UInt8, code: UInt8,
    reportingIPv4: UInt32, sequence: UInt32, nextHopMTU: UInt16, at: UInt64
  ) {
    self.severity = severity
    self.type = type
    self.code = code
    self.reportingIPv4 = reportingIPv4
    self.sequence = sequence
    self.nextHopMTU = nextHopMTU
    self.at = at
  }
}

/// TCP sequence ordering modulo 2^32. `left` is after `right` when their
/// wrapping distance is positive and inside the half-range TCP can order.
private func debugTCPSequenceAfter(_ left: UInt32, _ right: UInt32) -> Bool {
  let distance = left &- right
  return distance != 0 && distance < 0x8000_0000
}

/// TCP sequence ordering modulo 2^32: `left` is equal to or before `right`.
private func debugTCPSequenceAtOrBefore(_ left: UInt32, _ right: UInt32) -> Bool {
  left == right || debugTCPSequenceAfter(right, left)
}

/// A source Ethernet address is station evidence only when it is a canonical
/// 48-bit nonzero unicast address. The integer spelling's first wire byte is
/// bits 40–47; bits above the wire width cannot ever match a parsed frame.
private func debugNetworkUnicastMAC(_ address: DebugMacAddress) -> Bool {
  address != 0 && address < (UInt64(1) << 48) && address & (UInt64(1) << 40) == 0
}

/// The endpoint has no DHCP, loopback or multicast semantics. Without a
/// netmask it cannot know a subnet broadcast address, but the zero,
/// loopback, multicast, broadcast and reserved ranges are never unicast peer
/// evidence on this wire.
private func debugNetworkUnicastIPv4(_ address: UInt32) -> Bool {
  let first = address >> 24
  return first != 0 && first != 127 && first < 224
}

/// A synchronizer may offer ECN with exactly the RFC 3168 ECE+CWR spelling.
/// This endpoint does not implement ECN and answers without ECE, so the offer
/// does not become connection state; every other control spelling is damage.
private func debugTCPSynchronizingFlags(_ flags: UInt8) -> Bool {
  flags == DebugTCPFlag.syn || flags == (DebugTCPFlag.syn | DebugTCPFlag.ece | DebugTCPFlag.cwr)
}

/// The one-connection TCP endpoint. It is deliberately stop-and-wait: a
/// debugger exchange is synchronous, and keeping exactly one sequence-consuming
/// segment in fixed storage makes loss recovery exact without a reassembly or
/// retransmission heap. Input larger than the bounded frame is dropped before
/// parsing; output larger than the stream buffer resets the connection rather
/// than truncating a debugger reply.
public struct DebugNetworkEndpoint: ~Copyable {
  public let configuration: DebugNetworkConfiguration
  public private(set) var phase: DebugNetworkPhase = .listen

  private var peerMAC: DebugMacAddress = 0
  private var peerIPv4: UInt32 = 0
  private var peerPort: UInt16 = 0
  private var peerNext: UInt32 = 0
  private var localNext: UInt32 = 0
  private var maximumSegmentBytes: UInt64 = 536
  private var peerWindowBytes: UInt32 = 0
  /// Largest peer receive window ever accepted on this connection. RFC 5961
  /// uses that maximum, not the possibly retracted current window, to scope
  /// which old acknowledgement numbers can still be connection evidence.
  private var maximumPeerWindowBytes: UInt32 = 0
  private var peerWindowUpdateSequence: UInt32 = 0
  private var peerWindowUpdateAcknowledgement: UInt32 = 0
  private var acknowledgementPending = false
  private var finPending = false
  private var peerInputClosed = false
  private var disconnectReported = false
  /// Fixed receive reassembly for the advertised 4,096-byte window. Data is
  /// indexed by sequence number modulo the power-of-two window; because only
  /// positions inside one window are ever stored, one slot cannot name two
  /// live positions. Coverage is cleared as bytes are delivered in order.
  private var inputData = InlineArray<4_096, UInt8>(repeating: 0)
  private var inputDataCoverage = InlineArray<512, UInt8>(repeating: 0)
  private var inputFinBuffered = false
  private var inputFinSequence: UInt32 = 0
  private var icmpErrorAt: UInt64 = 0
  private var icmpErrorEmitted = false
  /// Endpoint-wide RFC 5961 challenge-ACK throttle state. It deliberately
  /// survives connection teardown: the limit exists because control traffic
  /// may be forged or reference a stale control block, so making a new
  /// connection must not reset the budget.
  private var challengeAckWindowStartedAt: UInt64 = 0
  private var challengeAckWindowActive = false
  private var challengeAcknowledgementsInWindow: UInt64 = 0
  /// Newest RFC 9293 soft/hard ICMP error exactly attributed to this TCP
  /// connection. It survives connection teardown precisely so the transport
  /// owner can inspect why the byte stream disappeared; a later error
  /// replaces it rather than allocating history.
  public private(set) var lastTCPICMPError: DebugNetworkICMPErrorEvidence?
  public private(set) var softTCPICMPErrorCount: UInt64 = 0
  public private(set) var hardTCPICMPErrorCount: UInt64 = 0
  /// Number of RFC 1191 path-MTU tightenings this endpoint has applied to
  /// connection output. The count saturates rather than wrapping; it is
  /// endpoint-wide evidence because the discovery state itself is per
  /// connection and dies with it.
  public private(set) var pathMTUClampCount: UInt64 = 0
  /// Unsent payload recovered when path-MTU discovery resegmented the frame
  /// in flight. These bytes own sequence positions immediately after the
  /// resegmented head, so they must drain before anything the byte pump
  /// writes later; fixed storage is exact because the one in-flight frame
  /// bounds the total unsent payload this buffer can ever hold.
  private var pendingOutput = InlineArray<1_460, UInt8>(repeating: 0)
  private var pendingOutputBytes: UInt64 = 0

  private var fragmentActive = false
  private var fragmentSource: UInt32 = 0
  private var fragmentDestination: UInt32 = 0
  private var fragmentProto: UInt8 = 0
  private var fragmentIdentification: UInt16 = 0
  private var fragmentStartedAt: UInt64 = 0
  private var fragmentHeaderBytes: UInt64 = 0
  private var fragmentPayloadEnd: UInt64 = 0
  private var fragmentEndKnown = false
  private var fragmentHeader = InlineArray<60, UInt8>(repeating: 0)
  private var fragmentPayload = InlineArray<2_048, UInt8>(repeating: 0)
  /// Exact per-byte coverage of the fixed 2,048-byte reassembly payload.
  /// Fragment offsets are eight-byte units, but a final fragment may end at
  /// any byte; unit-granular evidence cannot represent that end exactly.
  private var fragmentCoverage = InlineArray<256, UInt8>(repeating: 0)
  /// Number of distinct payload positions covered in the fixed slot. Once
  /// the final length is known and no coverage exists beyond it, equality
  /// with that length is exact contiguous coverage: every covered position
  /// is below the end, there are no duplicates in the count, and only
  /// `end` distinct positions exist below `end`.
  private var fragmentCoveredBytes: UInt64 = 0
  /// Highest covered payload position. Together with the distinct-position
  /// count this proves the absence of trailing coverage without an audit:
  /// once the final end is known, every covered position has to lie below it.
  private var fragmentMaximumCoveredPosition: UInt64 = 0
  private var fragmentWire = InlineArray<2_108, UInt8>(repeating: 0)

  private var inFlightFrame = InlineArray<1514, UInt8>(repeating: 0)
  private var inFlightFrameBytes: UInt64 = 0
  private var inFlightStart: UInt32 = 0
  private var inFlightEnd: UInt32 = 0
  private var inFlightAt: UInt64 = 0
  private var inFlightRetries: UInt64 = 0
  /// Binary backoff exponent for timer-driven retransmission of this exact
  /// frame. Unlike `inFlightRetries` — the silence streak live zero-window
  /// refusals may restart — this count survives them because they prove the
  /// peer responsive without proving that the retransmitted frame arrived.
  private var inFlightBackoff: UInt64 = 0
  private var inFlightZeroWindowProbe = false
  /// Karn's retransmission exclusion for the current in-flight frame: once
  /// any emission after the first has carried these bytes — timer-driven,
  /// fast-retransmit, repeated-synchronizer or path-MTU loss evidence alike
  /// — an acknowledgement can no longer be attributed to one emission, so
  /// completing the frame contributes no round-trip sample.
  private var inFlightRetransmitted = false
  /// Count of consecutive exact pure duplicate acknowledgements for the
  /// current in-flight frame. RFC 5681 fast retransmission uses the third;
  /// zero-window refusals and window-carrying progress evidence never count.
  private var inFlightDuplicateAcknowledgements: UInt8 = 0
  private var hasInFlight = false

  /// RFC 6298 round-trip estimators in fixed point: the smoothed round-trip
  /// time scaled by eight and its mean variation scaled by four, so the
  /// 7/8–1/8 and 3/4–1/4 integrators are exact integer arithmetic.
  /// Measurement is per-connection state and resets with it; the endpoint
  /// serves whichever peer connects and cannot assume a later peer shares
  /// the earlier one's path. No measurement exists until the first frame
  /// completes without retransmission, and the initial interval governs
  /// until one does.
  private var rttMeasured = false
  private var rttSmoothedX8: UInt64 = 0
  private var rttVariationX4: UInt64 = 0
  /// RFC 6298 rule 5.7 connection state: a timer expiry while the SYN+ACK
  /// was unacknowledged means data transmission starts with the reinitialized
  /// three-second timeout rather than the shorter pre-loss interval. The
  /// state lasts until a valid unretransmitted segment supplies a round-trip
  /// measurement on this connection.
  private var retransmitAfterSynLoss = false

  /// Keep-alive silence evidence. `keepAliveSilenceSince` is the clock value
  /// of the newest peer activity — connection establishment or any validated
  /// synchronized-state segment — or of the newest probe emission, so one
  /// field times both the first probe and the per-emission re-arming.
  /// `keepAliveProbesSent` counts only probes with no intervening peer
  /// activity. Both are connection state: a later connection inherits
  /// neither silence nor a probe count from a dead one.
  private var keepAliveSilenceSince: UInt64 = 0
  private var keepAliveProbesSent: UInt64 = 0

  private static let maximumFrameBytes: UInt64 = 1514
  private static let tcpHeaderAndIPv4AndEthernetBytes: UInt64 = 14 + 20 + 20
  private static let maximumRetries: UInt64 = 8
  /// RFC 6298 rule 2.5 permits an RTO maximum only when it is at least this
  /// large. Zero configuration means no maximum; every nonzero maximum is
  /// normalized upward to this floor before use.
  private static let minimumRetransmissionMaximumNanoseconds: UInt64 =
    60_000_000_000
  /// RFC 6298 rule 5.7's reinitialized timeout after loss of the handshake
  /// synchronizer when the pre-loss timeout was shorter than three seconds.
  private static let synLossRetransmissionNanoseconds: UInt64 = 3_000_000_000
  /// RFC 1191 never discovers a path MTU under the 68-byte minimum
  /// reassembly size, so the tightened segment never goes under 68 - 40.
  private static let minimumSegmentBytes: UInt64 = 28
  private static let receiveWindow: UInt16 = 4096
  private static let receiveWindowSlots: UInt32 = 4096
  private static let receiveWindowSlotMask: UInt32 = 4095

  public init(configuration: DebugNetworkConfiguration) {
    self.configuration = configuration
  }

  public var connected: Bool {
    phase == .established || phase == .closeWait || phase == .lastAck
  }

  /// Forget any connection or half-finished handshake without emitting another
  /// frame. The device composition uses this when the polled NIC itself has
  /// failed: no TCP reset can be trusted to reach the peer, and keeping local
  /// sequence state would make a later connection inherit a broken byte stream.
  /// Retransmission storage is erased with the connection state.
  public mutating func discardConnection() {
    resetState()
  }

  /// True while a sequence-consuming TCP segment waits for its ACK.
  public var outputInFlight: Bool { hasInFlight }

  /// Receive one Ethernet frame. `connect` runs exactly when the TCP handshake
  /// establishes, before any byte of that connection is delivered; its false
  /// answer resets the TCP connection. `disconnect` runs when an established
  /// connection is reset or the peer closes it. `receiveByte` is invoked in
  /// TCP order and writes debugger replies into `stream` through its own
  /// closure. `emitFrame(length, byte)` synchronously publishes one frame.
  public mutating func receiveFrame(
    length: UInt64,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard configurationUsable, length <= Self.maximumFrameBytes,
      let ethernet = parseDebugEthernetFrame(length: length, byte: byte)
    else { return }
    guard ethernet.destination == configuration.localMAC
      || (ethernet.etherType == DebugEtherType.arp && isBroadcast(ethernet.destination))
    else { return }

    if ethernet.etherType == DebugEtherType.arp {
      receiveArp(ethernet: ethernet, byte: byte, emitFrame: emitFrame)
      return
    }
    receiveIPv4(
      ethernet: ethernet, byte: byte, now: now, stream: &stream,
      connect: connect, disconnect: disconnect, receiveByte: receiveByte,
      emitFrame: emitFrame)
  }

  /// Retransmit the one unacknowledged segment when its deadline passes and
  /// drain output that became available outside a receive call (for example
  /// an asynchronous stop reply). Exceeding the bounded retry count resets the
  /// connection; silence must never leave a half-usable debugger stream.
  public mutating func poll(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    // Output can also be produced between receives (notably by an
    // asynchronous stop reply). The same no-truncation rule applies there.
    if stream.overflowed {
      if connected { reportDisconnect(disconnect) }
      stream.removeAll()
      sendReset(emitFrame: emitFrame)
      return
    }
    let expiredInterval = retransmissionInterval()
    if hasInFlight, now &- inFlightAt >= expiredInterval {
      guard inFlightRetries < Self.maximumRetries else {
        if connected { reportDisconnect(disconnect) }
        stream.removeAll()
        sendReset(emitFrame: emitFrame)
        return
      }
      inFlightRetries += 1
      if inFlightBackoff < Self.maximumRetries { inFlightBackoff += 1 }
      // Rule 5.7 keys on expiry while awaiting the handshake acknowledgement,
      // not on a later inference from the retransmitted frame. In this
      // endpoint `synReceived` has exactly one tracked sequence-consuming
      // frame, the SYN+ACK, so the phase is the exact wire evidence.
      if phase == .synReceived,
        expiredInterval < Self.synLossRetransmissionNanoseconds
      {
        retransmitAfterSynLoss = true
      }
      emitStoredFrame(now: now, emitFrame: emitFrame)
    }
    drainOutput(now: now, stream: &stream, emitFrame: emitFrame)
    serviceKeepAlive(now: now, stream: &stream, disconnect: disconnect, emitFrame: emitFrame)
  }

  /// RFC 1122 section 4.2.3.6 keep-alive service for an otherwise silent
  /// connection. A probe is due only while nothing else can be in flight —
  /// no tracked frame, no stream or recovered output awaiting transmission,
  /// no pending close or acknowledgement — because a connection that is
  /// transferring anything already receives its liveness evidence from the
  /// transfer itself. Silence is measured from the newest validated peer
  /// activity, and each probe re-arms one further interval. After the
  /// configured count of consecutive unanswered probes the connection is
  /// half-open evidence rather than a living stream: it is dropped exactly
  /// like retransmission-exhaustion silence, so the endpoint's one
  /// connection becomes available to a living debugger again. Probing
  /// forever is the RFC-conformant zero-maximum behavior and never drops on
  /// silence alone.
  private mutating func serviceKeepAlive(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    let interval = configuration.keepAliveNanoseconds
    guard interval != 0, phase == .established || phase == .closeWait,
      !hasInFlight, pendingOutputBytes == 0, stream.count == 0,
      !finPending, !acknowledgementPending,
      now &- keepAliveSilenceSince >= interval
    else { return }
    let maximum = configuration.keepAliveProbeMaximum
    if maximum != 0, keepAliveProbesSent >= maximum {
      reportDisconnect(disconnect)
      stream.removeAll()
      sendReset(emitFrame: emitFrame)
      return
    }
    sendKeepAliveProbe(now: now, emitFrame: emitFrame)
  }

  /// Emit the RFC 1122 keep-alive probe: a no-data acknowledgement whose
  /// sequence number is one position below SND.NXT, deliberately inside no
  /// current send window. A live peer answers with its current
  /// acknowledgement state; a peer that rebooted and no longer owns the
  /// connection answers with a reset; silence answers nothing. The probe
  /// consumes no sequence space and is never retransmitted — a lost probe
  /// is indistinguishable from continued silence, and the next interval's
  /// probe is the retransmission. Its emission is not peer activity for the
  /// silence count but does re-arm the per-emission interval.
  private mutating func sendKeepAliveProbe(
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: peerMAC, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    _ = writeDebugTCPHeader(
      sourcePort: configuration.port, destinationPort: peerPort,
      sequence: localNext &- 1, acknowledgement: peerNext,
      flags: DebugTCPFlag.ack, window: Self.receiveWindow,
      source: configuration.localIPv4, destination: peerIPv4,
      payloadBytes: 0, payload: { _ in 0 }
    ) { frame[Int($0) + 34] = $1 }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: peerIPv4, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: DebugNetworkLayout.tcpHeaderBytes
    ) { frame[Int($0) + 14] = $1 }
    keepAliveSilenceSince = now
    if keepAliveProbesSent != UInt64.max { keepAliveProbesSent += 1 }
    emitFrame(max(Self.tcpHeaderAndIPv4AndEthernetBytes, 60)) { frame[Int($0)] }
  }

  /// Close the debugger's side after the byte pump detached. Already queued
  /// output is still delivered first; the FIN consumes sequence only after
  /// those bytes are in flight and acknowledged as TCP requires.
  public mutating func close(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    switch phase {
    case .established, .closeWait:
      // Detach does not make an overlarge partially written reply valid.
      if stream.overflowed {
        stream.removeAll()
        sendReset(emitFrame: emitFrame)
      } else {
        finPending = true
        drainOutput(now: now, stream: &stream, emitFrame: emitFrame)
      }
    case .synReceived:
      resetState()
    case .listen, .lastAck:
      break
    }
  }

  private var configurationUsable: Bool {
    debugNetworkUnicastMAC(configuration.localMAC)
      && debugNetworkUnicastIPv4(configuration.localIPv4)
      && configuration.port != 0
  }

  private func isBroadcast(_ address: DebugMacAddress) -> Bool {
    address & 0xffff_ffff_ffff == 0xffff_ffff_ffff
  }

  private mutating func resetState() {
    eraseInFlightFrame()
    phase = .listen
    peerMAC = 0
    peerIPv4 = 0
    peerPort = 0
    peerNext = 0
    localNext = 0
    maximumSegmentBytes = 536
    peerWindowBytes = 0
    maximumPeerWindowBytes = 0
    peerWindowUpdateSequence = 0
    peerWindowUpdateAcknowledgement = 0
    acknowledgementPending = false
    finPending = false
    peerInputClosed = false
    disconnectReported = false
    clearInputReassembly()
    // Recovered output belongs to this connection's sequence space; a later
    // connection must never inherit it. The bytes themselves are
    // unreachable once the count is zero, exactly like input reassembly.
    pendingOutputBytes = 0
    hasInFlight = false
    inFlightFrameBytes = 0
    inFlightStart = 0
    inFlightEnd = 0
    inFlightAt = 0
    inFlightRetries = 0
    inFlightBackoff = 0
    inFlightZeroWindowProbe = false
    inFlightRetransmitted = false
    inFlightDuplicateAcknowledgements = 0
    rttMeasured = false
    rttSmoothedX8 = 0
    rttVariationX4 = 0
    retransmitAfterSynLoss = false
    keepAliveSilenceSince = 0
    keepAliveProbesSent = 0
  }

  /// Record liveness evidence of the peer. Only validated connection input
  /// — the completing handshake acknowledgement and synchronized-state
  /// segments past every control, reset and acknowledgement-scope refusal —
  /// reaches here: a challenge-refused or damaged segment is exactly the
  /// forged or stale wire noise the silence measurement exists to see
  /// through, so it must not postpone the probes.
  private mutating func notePeerActivity(now: UInt64) {
    keepAliveSilenceSince = now
    keepAliveProbesSent = 0
  }

  /// Clear all undelivered input evidence. Consumed bytes have already had
  /// their coverage bits cleared; this operation is for connection teardown
  /// and deliberately leaves the payload bytes themselves inaccessible rather
  /// than spending teardown time erasing memory nothing can reach.
  private mutating func clearInputReassembly() {
    inputDataCoverage = InlineArray<512, UInt8>(repeating: 0)
    inputFinBuffered = false
    inputFinSequence = 0
  }

  private func inputSlot(_ sequence: UInt32) -> UInt32 {
    sequence & Self.receiveWindowSlotMask
  }

  private func inputDataCovered(sequence: UInt32) -> Bool {
    let slot = inputSlot(sequence)
    return inputDataCoverage[Int(slot / 8)] & (UInt8(1) << UInt8(slot & 7)) != 0
  }

  private mutating func clearInputDataCoverage(sequence: UInt32) {
    let slot = inputSlot(sequence)
    inputDataCoverage[Int(slot / 8)] &= ~(UInt8(1) << UInt8(slot & 7))
  }

  /// True when `sequence` lies inside the receive window currently advertised
  /// to the peer. Modular subtraction makes positions already consumed by the
  /// byte stream appear far behind `peerNext`, while a position within the
  /// window is a small forward distance even across sequence-number wrap.
  private func inputSequenceInWindow(_ sequence: UInt32) -> Bool {
    sequence &- peerNext < Self.receiveWindowSlots
  }

  /// Store one in-window payload byte without overwriting contradictory
  /// evidence. Exact retransmissions are harmless duplicates; a different byte
  /// at the same sequence position cannot be ordered or trusted, so the caller
  /// treats it as connection-ending wire damage. Bytes after a buffered FIN
  /// are equally impossible in one TCP sequence space.
  private mutating func storeInputDataByte(sequence: UInt32, value: UInt8) -> Bool {
    if inputFinBuffered,
      debugTCPSequenceAtOrBefore(inputFinSequence, sequence)
    { return false }
    let slot = inputSlot(sequence)
    let mask = UInt8(1) << UInt8(slot & 7)
    if inputDataCoverage[Int(slot / 8)] & mask != 0 {
      return inputData[Int(slot)] == value
    }
    inputData[Int(slot)] = value
    inputDataCoverage[Int(slot / 8)] |= mask
    return true
  }

  /// A FIN is one sequence position, not a bit of payload storage. Keeping its
  /// exact position lets a FIN retransmission be recognized as duplicate while
  /// a FIN at any other position is contradictory sequence evidence.
  private mutating func storeInputFin(sequence: UInt32) -> Bool {
    if inputFinBuffered { return inputFinSequence == sequence }
    var offset: UInt32 = 0
    while offset < Self.receiveWindowSlots {
      let at = peerNext &+ offset
      if inputDataCovered(sequence: at),
        debugTCPSequenceAtOrBefore(sequence, at)
      { return false }
      offset += 1
    }
    inputFinBuffered = true
    inputFinSequence = sequence
    return true
  }

  private func fragmentCovered(_ position: UInt64) -> Bool {
    fragmentCoverage[Int(position / 8)] & (UInt8(1) << UInt8(position & 7)) != 0
  }

  private mutating func coverFragment(_ position: UInt64) {
    fragmentCoverage[Int(position / 8)] |= UInt8(1) << UInt8(position & 7)
  }

  private mutating func clearFragmentCache() {
    fragmentActive = false
    fragmentSource = 0
    fragmentDestination = 0
    fragmentProto = 0
    fragmentIdentification = 0
    fragmentStartedAt = 0
    fragmentHeaderBytes = 0
    fragmentPayloadEnd = 0
    fragmentEndKnown = false
    fragmentCoverage = InlineArray<256, UInt8>(repeating: 0)
    fragmentCoveredBytes = 0
    fragmentMaximumCoveredPosition = 0
  }

  /// Add one validated IPv4 fragment to the single fixed reassembly slot.
  /// The slot is keyed by the RFC 791 datagram tuple (source, destination,
  /// protocol and identification); one slot is sufficient for this polled
  /// endpoint and bounds worst-case memory exactly. Out-of-order pieces are
  /// accepted, exact retransmissions are ignored, and partially overlapping
  /// pieces contribute their new bytes only after every repeated byte has
  /// been proven identical. One contradictory byte or contradictory final
  /// length fails closed by discarding the whole datagram, and the deadline
  /// runs from the first piece rather than being renewed by later pieces.
  /// Coverage is byte-exact because a final fragment can end at any byte.
  /// On completion `fragmentWire` contains one
  /// canonical unfragmented IPv4 datagram whose total length and header
  /// checksum describe the reassembled payload.
  private mutating func receiveIPv4Fragment(
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    byte: (UInt64) -> UInt8,
    now: UInt64
  ) -> DebugIPv4Packet? {
    if fragmentActive,
      now &- fragmentStartedAt >= configuration.fragmentReassemblyNanoseconds
    { clearFragmentCache() }

    let matches = fragmentActive && fragmentSource == ipv4.source
      && fragmentDestination == ipv4.destination && fragmentProto == ipv4.proto
      && fragmentIdentification == ipv4.identification
    if !matches {
      fragmentActive = true
      fragmentSource = ipv4.source
      fragmentDestination = ipv4.destination
      fragmentProto = ipv4.proto
      fragmentIdentification = ipv4.identification
      fragmentStartedAt = now
      fragmentHeaderBytes = 0
      fragmentPayloadEnd = 0
      fragmentEndKnown = false
      fragmentCoverage = InlineArray<256, UInt8>(repeating: 0)
      fragmentCoveredBytes = 0
      fragmentMaximumCoveredPosition = 0
    }

    let end = ipv4.fragmentOffset + ipv4.payloadBytes
    guard end <= 2_048 else {
      clearFragmentCache()
      return nil
    }
    if !ipv4.moreFragments {
      if fragmentEndKnown, fragmentPayloadEnd != end {
        clearFragmentCache()
        return nil
      }
    }
    if fragmentEndKnown, end > fragmentPayloadEnd {
      // No fragmentation pattern can put payload past the final end already
      // proven for this datagram tuple.
      clearFragmentCache()
      return nil
    }

    // Compare overlap as bytes, not as eight-byte fragment units. A partial
    // overlap is ordinary loss or refragmentation evidence when every
    // repeated byte is identical; only the new bytes need storing. One
    // different byte at the same datagram position is contradiction evidence
    // and poisons the whole reassembly rather than letting arrival order
    // choose a byte stream. Validation completes before any new byte is
    // copied, so a contradictory suffix cannot leave a half-mutated datagram.
    var addsBytes = false
    var contradictory = false
    var index: UInt64 = 0
    while index < ipv4.payloadBytes {
      let at = ipv4.fragmentOffset + index
      let value = byte(ethernet.payloadOffset + ipv4.payloadOffset + index)
      if fragmentCovered(at) {
        if fragmentPayload[Int(at)] != value {
          contradictory = true
          break
        }
      } else {
        addsBytes = true
      }
      index += 1
    }
    if contradictory {
      clearFragmentCache()
      return nil
    }

    let contributesEnd = !ipv4.moreFragments && !fragmentEndKnown
    if !addsBytes, !contributesEnd {
      // A complete duplicate carries no new payload evidence. When it is the
      // first fragment, its header must also be byte-identical: the fixed
      // slot has only one datagram header, and a different first-fragment
      // spelling is not harmless network duplication here.
      if ipv4.fragmentOffset == 0, fragmentHeaderBytes != 0 {
        var equal = fragmentHeaderBytes == ipv4.headerBytes
        index = 0
        while equal, index < ipv4.headerBytes {
          equal = fragmentHeader[Int(index)] == byte(ethernet.payloadOffset + index)
          index += 1
        }
        if !equal { clearFragmentCache() }
      }
      return nil
    }

    if ipv4.fragmentOffset == 0 {
      // Once a first fragment has named the datagram header, a different
      // nonzero-extent first fragment is alternative reassembly evidence
      // rather than overlap of the same piece. Refuse it as one datagram;
      // partial-overlap acceptance applies to payload positions whose bytes
      // can be compared exactly.
      guard fragmentHeaderBytes == 0 else {
        clearFragmentCache()
        return nil
      }
      index = 0
      while index < ipv4.headerBytes {
        fragmentHeader[Int(index)] = byte(ethernet.payloadOffset + index)
        index += 1
      }
      fragmentHeaderBytes = ipv4.headerBytes
    }
    index = 0
    while index < ipv4.payloadBytes {
      let at = ipv4.fragmentOffset + index
      fragmentPayload[Int(at)] =
        byte(ethernet.payloadOffset + ipv4.payloadOffset + index)
      if !fragmentCovered(at) {
        fragmentCoveredBytes += 1
        if fragmentCoveredBytes == 1 || at > fragmentMaximumCoveredPosition {
          fragmentMaximumCoveredPosition = at
        }
      }
      coverFragment(at)
      index += 1
    }
    if !ipv4.moreFragments {
      fragmentPayloadEnd = end
      fragmentEndKnown = true
    }

    // Coverage at or after the final end cannot belong to this datagram. The
    // highest-position watermark makes that contradiction one comparison even
    // when the trailing positions arrived before the end was known; after the
    // end exists, the fragment-end refusal above makes later trailing coverage
    // impossible.
    if fragmentEndKnown, fragmentCoveredBytes != 0,
      fragmentMaximumCoveredPosition >= fragmentPayloadEnd
    {
      clearFragmentCache()
      return nil
    }

    guard fragmentHeaderBytes != 0, fragmentEndKnown else { return nil }
    // Because duplicate positions are not counted and the watermark proves
    // none lies at or after the final end, `end` distinct covered positions
    // are exactly positions zero through end-minus-one. Completeness therefore
    // costs two comparisons instead of rescans of the whole fixed payload
    // window after every fragment.
    guard fragmentCoveredBytes == fragmentPayloadEnd else { return nil }

    var headerIndex: UInt64 = 0
    while headerIndex < fragmentHeaderBytes {
      fragmentWire[Int(headerIndex)] = fragmentHeader[Int(headerIndex)]
      headerIndex += 1
    }
    let total = fragmentHeaderBytes + fragmentPayloadEnd
    fragmentWire[2] = UInt8(total >> 8)
    fragmentWire[3] = UInt8(total & 0xff)
    fragmentWire[6] = 0
    fragmentWire[7] = 0
    fragmentWire[10] = 0
    fragmentWire[11] = 0
    let checksum = debugInternetChecksum(bytes: fragmentHeaderBytes) {
      fragmentWire[Int($0)]
    }
    fragmentWire[10] = UInt8(checksum >> 8)
    fragmentWire[11] = UInt8(checksum & 0xff)
    index = 0
    while index < fragmentPayloadEnd {
      fragmentWire[Int(fragmentHeaderBytes + index)] = fragmentPayload[Int(index)]
      index += 1
    }

    let assembled = DebugIPv4Packet(
      source: fragmentSource, destination: fragmentDestination, proto: fragmentProto,
      identification: fragmentIdentification, timeToLive: fragmentHeader[8],
      headerBytes: fragmentHeaderBytes, payloadOffset: fragmentHeaderBytes,
      payloadBytes: fragmentPayloadEnd, fragmentOffset: 0, moreFragments: false)
    clearFragmentCache()
    return assembled
  }

  private mutating func receiveArp(
    ethernet: DebugEthernetFrame,
    byte: (UInt64) -> UInt8,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard let arp = parseDebugArpPacket(length: ethernet.payloadBytes, byte: {
      byte(ethernet.payloadOffset + $0)
    }), arp.operation == .request, arp.targetIPv4 == configuration.localIPv4,
      arp.senderMAC == ethernet.source,
      arp.senderMAC != configuration.localMAC, arp.senderIPv4 != configuration.localIPv4,
      debugNetworkUnicastMAC(arp.senderMAC), debugNetworkUnicastIPv4(arp.senderIPv4)
    else { return }

    var frame = InlineArray<60, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: arp.senderMAC, source: configuration.localMAC,
      etherType: DebugEtherType.arp
    ) { frame[Int($0)] = $1 }
    writeDebugArpPacket(
      operation: .reply, senderMAC: configuration.localMAC,
      senderIPv4: configuration.localIPv4, targetMAC: arp.senderMAC,
      targetIPv4: arp.senderIPv4
    ) { frame[Int($0) + 14] = $1 }
    // Ethernet pads a short ARP frame to the medium's 60-byte minimum before
    // the FCS. Emitting the padding here keeps the polled NIC writer free of
    // implicit frame-size policy.
    emitFrame(60) { frame[Int($0)] }
  }

  /// Answer one valid ICMPv4 echo request with its exact data returned.
  /// RFC 1122 makes the echo server mandatory for every IP host: it is how
  /// the debugger operator proves the stopped machine's link and station
  /// identity before attaching, and the reply costs one bounded synchronous
  /// frame with no connection state. Only exact unicast requests reach here
  /// — the IPv4 admission above has already proven the destination is this
  /// station and the source a unicast address — so RFC 1122's broadcast and
  /// multicast echo silence is satisfied by construction rather than by a
  /// separate test. Requests with a damaged checksum, a nonzero code or any
  /// type other than echo request are not echo evidence and are dropped
  /// exactly like every other wire form the endpoint does not speak.
  private mutating func receiveICMPv4(
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    let icmpBase = ethernet.payloadOffset + ipv4.payloadOffset
    guard ipv4.payloadBytes <= Self.maximumFrameBytes - 14 - 20 else { return }
    if let echo = parseDebugICMPv4EchoRequest(
      length: ipv4.payloadBytes, byte: { byte(icmpBase + $0) })
    {
      var frame = InlineArray<1514, UInt8>(repeating: 0)
      writeDebugEthernetHeader(
        destination: ethernet.source, source: configuration.localMAC,
        etherType: DebugEtherType.ipv4
      ) { frame[Int($0)] = $1 }
      writeDebugICMPv4EchoReply(
        identifier: echo.identifier, sequence: echo.sequence,
        dataBytes: echo.dataBytes,
        data: { byte(icmpBase + 8 + $0) }
      ) { frame[Int($0) + 34] = $1 }
      _ = writeDebugIPv4Header(
        source: configuration.localIPv4, destination: ipv4.source, proto: 1,
        identification: 0, timeToLive: 64,
        payloadBytes: 8 + echo.dataBytes
      ) { frame[Int($0) + 14] = $1 }
      // Ethernet's 60-byte minimum before the FCS applies here exactly as in
      // the TCP emission paths; bytes past the IPv4 total length are the zero
      // padding the frame storage started with.
      emitFrame(max(14 + 20 + 8 + echo.dataBytes, 60)) { frame[Int($0)] }
      return
    }

    guard let error = parseDebugICMPv4TCPError(
      length: ipv4.payloadBytes, byte: { byte(icmpBase + $0) })
    else { return }
    receiveTCPICMPError(
      error, reportingIPv4: ipv4.source, now: now, stream: &stream,
      disconnect: disconnect, emitFrame: emitFrame)
  }

  /// Apply one validated ICMP error to the one connection this endpoint can
  /// own. RFC 9293 requires TCP to act on errors passed up by IPv4, but the
  /// quote alone is not enough authority: the endpoint additionally requires
  /// the quoted addresses, port pair, fixed IPv4 header shape, identification,
  /// total length and first sequence number to equal the one
  /// sequence-consuming frame actually in flight. Source Quench is silently
  /// discarded as RFC 9293 requires.
  /// Soft errors are recorded without aborting; hard errors are recorded and
  /// abort the narrow debug connection instead of leaving its peer to wait
  /// for retransmissions the network has already refused.
  private mutating func receiveTCPICMPError(
    _ error: DebugICMPv4TCPError,
    reportingIPv4: UInt32,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    // Source Quench is deprecated wire noise under RFC 9293, not congestion
    // or connection evidence. Even a perfectly quoted message has no effect.
    guard error.type != 4 else { return }
    guard phase != .listen, hasInFlight,
      error.source == configuration.localIPv4,
      error.destination == peerIPv4,
      error.sourcePort == configuration.port,
      error.destinationPort == peerPort,
      error.sequence == inFlightStart
    else { return }

    let inFlightIPv4Total = UInt64(inFlightFrame[16]) << 8 | UInt64(inFlightFrame[17])
    let inFlightIdentification = UInt16(inFlightFrame[18]) << 8 | UInt16(inFlightFrame[19])
    let inFlightFragmentField = UInt16(inFlightFrame[20]) << 8 | UInt16(inFlightFrame[21])
    guard error.totalBytes == inFlightIPv4Total,
      error.identification == inFlightIdentification,
      error.headerBytes == UInt64(inFlightFrame[14] & 0x0f) * 4,
      error.typeOfService == inFlightFrame[15],
      error.fragmentField == inFlightFragmentField,
      error.timeToLive == inFlightFrame[22]
    else { return }

    let severity: DebugNetworkICMPErrorSeverity
    if error.type == 3 {
      switch error.code {
      case 0, 1, 5:
        severity = .soft
      case 4:
        // Fragmentation-needed is RFC 1191 path-MTU discovery evidence,
        // not a refusal of the connection: because every output frame
        // carries DF, treating it as a hard error would make any smaller
        // path permanently fatal to the debugger stream. It is recorded
        // with the soft errors because the connection survives it, while
        // its resegmentation action happens below.
        severity = .soft
      case 2, 3:
        severity = .hard
      default:
        // RFC 9293 names the exact TCP treatment only for the code classes
        // above. Additional unreachable codes are validated wire forms but
        // have no defined debugger-stream action here.
        return
      }
    } else {
      // Time Exceeded and Parameter Problem are RFC 9293 soft errors.
      severity = .soft
    }

    let evidence = DebugNetworkICMPErrorEvidence(
      severity: severity, type: error.type, code: error.code,
      reportingIPv4: reportingIPv4, sequence: error.sequence,
      nextHopMTU: error.nextHopMTU, at: now)
    lastTCPICMPError = evidence
    if severity == .soft {
      if softTCPICMPErrorCount != UInt64.max { softTCPICMPErrorCount += 1 }
      if error.type == 3, error.code == 4 {
        applyFragmentationNeeded(
          nextHopMTU: error.nextHopMTU, now: now, emitFrame: emitFrame)
      }
      return
    }
    if hardTCPICMPErrorCount != UInt64.max { hardTCPICMPErrorCount += 1 }
    if connected { reportDisconnect(disconnect) }
    stream.removeAll()
    sendReset(emitFrame: emitFrame)
  }

  /// RFC 1191 path-MTU discovery for the one connection. A validated
  /// fragmentation-needed error proves the quoted in-flight datagram was
  /// dropped for its size, so it is certain loss evidence rather than a
  /// timeout guess. The discovered size only tightens within the
  /// connection: a later error quoting a larger MTU is inconsistent with
  /// the discovery already made and cannot reopen it. A nonzero next-hop
  /// MTU names the new ceiling directly; the obsolete zero form halves the
  /// current segment instead, and neither form goes below the 28-byte
  /// segment of RFC 1191's 68-byte minimum path MTU. When the in-flight
  /// frame's payload exceeds the tightened ceiling its head is resegmented
  /// into a new smaller frame — stop-and-wait output makes the rewind of
  /// the connection's unsent sequence positions exact — while the tail
  /// joins the front of fixed recovered-output storage, because every byte
  /// already recovered there belongs to a later sequence position. The resized frame is emitted immediately as loss-evidence
  /// retransmission: the deadline reanchors without touching the RFC 6298
  /// backoff exponent, exactly as fast retransmission does.
  private mutating func applyFragmentationNeeded(
    nextHopMTU: UInt16,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    let candidate: UInt64
    if nextHopMTU != 0 {
      let mtu = UInt64(nextHopMTU)
      candidate = max(
        Self.minimumSegmentBytes,
        mtu > Self.tcpHeaderAndIPv4AndEthernetBytes - 14
          ? mtu - (Self.tcpHeaderAndIPv4AndEthernetBytes - 14) : 0)
    } else {
      candidate = max(Self.minimumSegmentBytes, maximumSegmentBytes / 2)
    }
    guard candidate < maximumSegmentBytes else { return }
    maximumSegmentBytes = candidate
    if pathMTUClampCount != UInt64.max { pathMTUClampCount += 1 }

    guard hasInFlight, inFlightFrameBytes != 0 else { return }
    let ipv4Total = UInt64(inFlightFrame[16]) << 8 | UInt64(inFlightFrame[17])
    guard ipv4Total >= 40 else { return }
    let payloadBytes = ipv4Total - 40
    guard payloadBytes > candidate else {
      // The frame already fits the tightened path; its certain loss is
      // still evidence, so retransmit it immediately without resegmenting.
      inFlightDuplicateAcknowledgements = 0
      emitStoredFrame(now: now, emitFrame: emitFrame)
      return
    }

    let head = candidate
    let tail = payloadBytes - head
    // The tail owns the earliest unsent sequence positions: output is
    // stop-and-wait, so everything already recovered belongs to later
    // positions and must shift behind the new tail. The one in-flight frame
    // bounds total unsent payload at the frame maximum, so this fixed
    // storage can never overflow.
    var shift = pendingOutputBytes
    while shift != 0 {
      shift -= 1
      pendingOutput[Int(tail + shift)] = pendingOutput[Int(shift)]
    }
    var copy: UInt64 = 0
    while copy < tail {
      pendingOutput[Int(copy)] =
        inFlightFrame[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + head + copy)]
      copy += 1
    }
    pendingOutputBytes += tail
    // Nothing else can have consumed the sequence positions after the head:
    // stop-and-wait output means the rewound positions name exactly the
    // recovered tail bytes.
    localNext = inFlightStart &+ UInt32(truncatingIfNeeded: head)

    let old = inFlightFrame
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: peerMAC, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    var index: UInt64 = 0
    while index < head {
      frame[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + index)] =
        old[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + index)]
      index += 1
    }
    _ = writeDebugTCPHeader(
      sourcePort: configuration.port, destinationPort: peerPort,
      sequence: inFlightStart, acknowledgement: peerNext,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, window: Self.receiveWindow,
      source: configuration.localIPv4, destination: peerIPv4,
      payloadBytes: head,
      payload: { old[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + $0)] }
    ) { frame[Int($0) + 34] = $1 }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: peerIPv4, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: DebugNetworkLayout.tcpHeaderBytes + head
    ) { frame[Int($0) + 14] = $1 }
    let total = max(Self.tcpHeaderAndIPv4AndEthernetBytes + head, 60)
    inFlightFrame = frame
    inFlightFrameBytes = total
    inFlightEnd = localNext
    inFlightDuplicateAcknowledgements = 0
    emitStoredFrame(now: now, emitFrame: emitFrame)
  }

  /// Admit one ICMP error emission under the endpoint-wide rate limit. RFC
  /// 1122 requires errors to be rate limited; the stopped machine has no
  /// timer wheel or peer-table allocation here, so one fixed token applies
  /// across error kinds and peers. Only a validated error consumes the token:
  /// malformed input, echo service and TCP resets are not ICMP errors. The
  /// state deliberately survives connection reset because it is network-layer
  /// behavior, not connection state. Wrapping subtraction follows the same
  /// monotonic nanosecond clock as retransmission.
  private mutating func admitICMPError(now: UInt64) -> Bool {
    if icmpErrorEmitted,
      now &- icmpErrorAt < configuration.icmpErrorNanoseconds
    { return false }
    icmpErrorEmitted = true
    icmpErrorAt = now
    return true
  }

  /// Emit one bounded IPv4 destination-unreachable refusal. RFC 792's quote
  /// is the original IPv4 header and the first sixty-four bits of its payload;
  /// a shorter proven payload contributes all its bytes. Variable IPv4 options
  /// are part of the quoted header. The answer reverses only the Internet and
  /// link tuple and touches no TCP connection state. Exact unicast admission
  /// above supplies RFC 1122's broadcast and multicast error silence by
  /// construction.
  private mutating func sendIPv4Unreachable(
    code: UInt8,
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard admitICMPError(now: now) else { return }
    let quotedBytes = ipv4.headerBytes + min(ipv4.payloadBytes, 8)
    var frame = InlineArray<128, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: ethernet.source, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    writeDebugICMPv4DestinationUnreachable(
      code: code, quotedBytes: quotedBytes,
      quote: { byte(ethernet.payloadOffset + $0) }
    ) { frame[Int($0) + 34] = $1 }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: ipv4.source, proto: 1,
      identification: 0, timeToLive: 64,
      payloadBytes: 8 + quotedBytes
    ) { frame[Int($0) + 14] = $1 }
    emitFrame(max(14 + 20 + 8 + quotedBytes, 60)) { frame[Int($0)] }
  }

  /// Emit RFC 1122's port-unreachable refusal for valid UDP input. The
  /// endpoint has no UDP listener at all, so every nonzero destination port
  /// is closed evidence. A validated UDP datagram always has the eight payload
  /// bytes RFC 792 asks the error quote to carry. A damaged datagram is not
  /// proof of closed-port input and remains silent.
  private mutating func sendUDPPortUnreachable(
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    sendIPv4Unreachable(
      code: 3, ethernet: ethernet, ipv4: ipv4, byte: byte, now: now,
      emitFrame: emitFrame)
  }

  /// Emit RFC 9293's reset for TCP input that has no connection control
  /// block. A reset-bearing input is never answered; otherwise an ACK-bearing
  /// offender is answered at its acknowledgement number, while a non-ACK
  /// offender is answered with sequence zero and an acknowledgement covering
  /// its data, SYN and FIN sequence consumption. The answer reverses exactly
  /// the offending segment's port pair, so a closed-port probe is refused by
  /// the port it addressed rather than by the debugger's listener.
  private func sendNoConnectionReset(
    _ tcp: DebugTCPSegment,
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard tcp.flags & DebugTCPFlag.rst == 0 else { return }
    var sequence: UInt32 = 0
    var acknowledgement: UInt32 = 0
    var flags = DebugTCPFlag.rst
    if tcp.flags & DebugTCPFlag.ack != 0 {
      sequence = tcp.acknowledgement
    } else {
      var end = tcp.sequence &+ UInt32(truncatingIfNeeded: tcp.payloadBytes)
      if tcp.flags & DebugTCPFlag.syn != 0 { end &+= 1 }
      if tcp.flags & DebugTCPFlag.fin != 0 { end &+= 1 }
      acknowledgement = end
      flags |= DebugTCPFlag.ack
    }

    var frame = InlineArray<60, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: ethernet.source, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: ipv4.source, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: DebugNetworkLayout.tcpHeaderBytes
    ) { frame[Int($0) + 14] = $1 }
    _ = writeDebugTCPHeader(
      sourcePort: tcp.destinationPort, destinationPort: tcp.sourcePort,
      sequence: sequence, acknowledgement: acknowledgement, flags: flags,
      window: 0, source: configuration.localIPv4, destination: ipv4.source,
      payloadBytes: 0, payload: { _ in 0 }
    ) { frame[Int($0) + 34] = $1 }
    emitFrame(60) { frame[Int($0)] }
  }

  private mutating func receiveIPv4(
    ethernet: DebugEthernetFrame,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard ethernet.destination == configuration.localMAC,
      ethernet.source != configuration.localMAC,
      debugNetworkUnicastMAC(ethernet.source),
      let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
        byte(ethernet.payloadOffset + $0)
      }), ipv4.destination == configuration.localIPv4,
      ipv4.source != configuration.localIPv4,
      debugNetworkUnicastIPv4(ipv4.source)
    else { return }

    if ipv4.fragmented {
      guard let assembled = receiveIPv4Fragment(
        ethernet: ethernet, ipv4: ipv4, byte: byte, now: now)
      else { return }
      // The logical datagram begins at byte zero of the fixed reassembly
      // wire. Its Ethernet evidence remains that of the completing fragment:
      // link identity is path state rather than part of the IPv4 datagram
      // tuple, and replies use the freshest path to the peer.
      let wire = fragmentWire
      let logicalEthernet = DebugEthernetFrame(
        destination: ethernet.destination, source: ethernet.source,
        etherType: ethernet.etherType, payloadOffset: 0,
        payloadBytes: assembled.headerBytes + assembled.payloadBytes)
      receiveIPv4Datagram(
        ethernet: logicalEthernet, ipv4: assembled, byte: { wire[Int($0)] },
        now: now, stream: &stream, connect: connect, disconnect: disconnect,
        receiveByte: receiveByte, emitFrame: emitFrame)
      return
    }

    receiveIPv4Datagram(
      ethernet: ethernet, ipv4: ipv4, byte: byte, now: now, stream: &stream,
      connect: connect, disconnect: disconnect, receiveByte: receiveByte,
      emitFrame: emitFrame)
  }

  /// Process one complete unicast IPv4 datagram. `byte` is indexed exactly
  /// like an Ethernet frame whose IPv4 payload begins at
  /// `ethernet.payloadOffset`; reassembly passes a fixed logical wire rather
  /// than re-exposing individual fragments to transport parsing.
  private mutating func receiveIPv4Datagram(
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    if ipv4.proto == 1 {
      receiveICMPv4(
        ethernet: ethernet, ipv4: ipv4, byte: byte, now: now, stream: &stream,
        disconnect: disconnect, emitFrame: emitFrame)
      return
    }

    if ipv4.proto == 17 {
      // The debug endpoint listens only for its TCP byte stream. Valid UDP
      // input therefore has no user-datagram socket behind it; RFC 1122 makes
      // the bounded ICMP port-unreachable answer the closed-port evidence
      // rather than silent retransmission. Malformed UDP is not input to a
      // port at all and is dropped.
      guard parseDebugUDPv4Datagram(
        length: ipv4.payloadBytes, source: ipv4.source, destination: ipv4.destination,
        byte: { byte(ethernet.payloadOffset + ipv4.payloadOffset + $0) }) != nil
      else { return }
      sendUDPPortUnreachable(
        ethernet: ethernet, ipv4: ipv4, byte: byte, now: now, emitFrame: emitFrame)
      return
    }

    if ipv4.proto != 6 {
      // ICMP is spoken above and UDP has its port-specific error above. Every
      // other valid unicast IPv4 protocol number names transport machinery the
      // stopped endpoint does not have. RFC 1122 makes protocol-unreachable
      // the exact refusal; unlike malformed UDP there is no protocol payload
      // grammar here to validate before the refusal.
      sendIPv4Unreachable(
        code: 2, ethernet: ethernet, ipv4: ipv4, byte: byte, now: now,
        emitFrame: emitFrame)
      return
    }

    guard let tcp = parseDebugTCPSegment(
      length: ipv4.payloadBytes, source: ipv4.source, destination: ipv4.destination,
      byte: { byte(ethernet.payloadOffset + ipv4.payloadOffset + $0) }),
      tcp.sourcePort != 0
    else { return }

    // TCP input for a port with no listener is in the protocol's CLOSED
    // state even while the debugger's one listener is open. RFC 9293's
    // closed-state reset tells scan and connect probes that refusal is final
    // instead of letting them retransmit until their own timeout.
    if tcp.destinationPort != configuration.port {
      sendNoConnectionReset(tcp, ethernet: ethernet, ipv4: ipv4, emitFrame: emitFrame)
      return
    }

    let tcpBase = ethernet.payloadOffset + ipv4.payloadOffset
    switch phase {
    case .listen:
      // RFC 9293 LISTEN input order: ignore RST, reset ACK-bearing input,
      // then synchronize. A non-ACK control or data segment that is not a
      // synchronizer is dropped. A data-bearing synchronizer is a connection
      // request this narrow endpoint refuses, so it receives the same
      // closed-connection refusal rather than silent retransmission.
      if tcp.flags & DebugTCPFlag.rst != 0 { return }
      if tcp.flags & DebugTCPFlag.ack != 0 {
        sendNoConnectionReset(tcp, ethernet: ethernet, ipv4: ipv4, emitFrame: emitFrame)
        return
      }
      if !debugTCPSynchronizingFlags(tcp.flags) || tcp.payloadBytes != 0 {
        if tcp.flags & DebugTCPFlag.syn != 0 {
          sendNoConnectionReset(tcp, ethernet: ethernet, ipv4: ipv4, emitFrame: emitFrame)
        }
        return
      }
      guard let options = inspectTCPOptions(
        tcp, byte: byte, base: tcpBase, syn: true)
      else { return }
      receiveListen(
        tcp, optionsMSS: options, ethernet: ethernet, ipv4: ipv4, now: now,
        emitFrame: emitFrame)
    case .synReceived:
      // A different Internet protocol/source-port pair has no TCB here and
      // is reset as closed input. The Ethernet address is deliberately not
      // part of that identity: it is only this station's current peer-link
      // evidence, and conflicting link evidence is dropped rather than
      // allowed to reset a TCP tuple it cannot disprove.
      if ipv4.source != peerIPv4 || tcp.sourcePort != peerPort {
        sendNoConnectionReset(tcp, ethernet: ethernet, ipv4: ipv4, emitFrame: emitFrame)
        return
      }
      guard ethernet.source == peerMAC else { return }
      guard inspectTCPOptions(
        tcp, byte: byte, base: tcpBase, syn: tcp.flags & DebugTCPFlag.syn != 0) != nil
      else { return }
      receiveSynReceived(
        tcp, frameByte: byte, tcpBase: tcpBase, ethernet: ethernet, ipv4: ipv4, now: now, stream: &stream,
        connect: connect, disconnect: disconnect, receiveByte: receiveByte,
        emitFrame: emitFrame)
    case .established, .closeWait, .lastAck:
      if ipv4.source != peerIPv4 || tcp.sourcePort != peerPort {
        sendNoConnectionReset(tcp, ethernet: ethernet, ipv4: ipv4, emitFrame: emitFrame)
        return
      }
      guard ethernet.source == peerMAC else { return }
      guard inspectTCPOptions(
        tcp, byte: byte, base: tcpBase, syn: tcp.flags & DebugTCPFlag.syn != 0) != nil
      else { return }
      receiveEstablished(
        tcp, frameByte: byte, tcpBase: tcpBase, now: now, stream: &stream, disconnect: disconnect,
        receiveByte: receiveByte, emitFrame: emitFrame)
    }
  }

  /// Parse TCP options far enough to know what was negotiated. Offered
  /// options in a SYN are not interpreted unless this endpoint uses them
  /// (MSS); because the SYN+ACK carries only this endpoint's MSS
  /// advertisement, timestamp, window-scale, SACK and every other extension
  /// is absent for the connection's life. Their later use is therefore
  /// refused here instead of being half-read.
  private func inspectTCPOptions(
    _ tcp: DebugTCPSegment, byte: (UInt64) -> UInt8, base: UInt64, syn: Bool
  ) -> UInt64? {
    var mss: UInt64 = 536
    var offset: UInt64 = DebugNetworkLayout.tcpHeaderBytes
    while offset < tcp.headerBytes {
      let kind = byte(base + offset)
      if kind == 0 {
        // End-of-options padding is zero. Nonzero bytes are not canonical
        // padding and may hide an option the endpoint did not parse.
        var rest = offset + 1
        while rest < tcp.headerBytes {
          guard byte(base + rest) == 0 else { return nil }
          rest += 1
        }
        return mss
      }
      if kind == 1 {
        offset += 1
        continue
      }
      guard offset + 1 < tcp.headerBytes else { return nil }
      let length = UInt64(byte(base + offset + 1))
      guard length >= 2, offset + length <= tcp.headerBytes else { return nil }
      if kind == 2 {
        // MSS is meaningful only as a well-formed nonzero SYN offer.
        guard syn, length == 4 else { return nil }
        let offered = UInt64(byte(base + offset + 2)) << 8 | UInt64(byte(base + offset + 3))
        guard offered != 0 else { return nil }
        mss = min(offered, Self.maximumFrameBytes - Self.tcpHeaderAndIPv4AndEthernetBytes)
      } else if !syn {
        return nil
      }
      offset += length
    }
    return mss
  }

  private mutating func receiveListen(
    _ tcp: DebugTCPSegment,
    optionsMSS: UInt64,
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    // A listener answers exactly a synchronizer. An ECN-setup SYN is still
    // ordinary synchronization here because the SYN+ACK declines ECN;
    // ACK-bearing or data-bearing synchronizers are not the narrow debug
    // server socket.
    guard debugTCPSynchronizingFlags(tcp.flags), tcp.payloadBytes == 0 else { return }
    peerMAC = ethernet.source
    peerIPv4 = ipv4.source
    peerPort = tcp.sourcePort
    peerNext = tcp.sequence &+ 1
    localNext = configuration.initialSequence
    maximumSegmentBytes = max(1, optionsMSS)
    peerWindowBytes = UInt32(tcp.window)
    maximumPeerWindowBytes = UInt32(tcp.window)
    peerWindowUpdateSequence = tcp.sequence
    peerWindowUpdateAcknowledgement = 0
    acknowledgementPending = false
    finPending = false
    disconnectReported = false
    phase = .synReceived
    sendTrackedControl(
      flags: DebugTCPFlag.syn | DebugTCPFlag.ack, sequenceBytes: 1,
      now: now, emitFrame: emitFrame)
  }

  private mutating func receiveSynReceived(
    _ tcp: DebugTCPSegment,
    frameByte: (UInt64) -> UInt8,
    tcpBase: UInt64,
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard ethernet.source == peerMAC, ipv4.source == peerIPv4,
      tcp.sourcePort == peerPort
    else { return }
    // A repeated synchronizer is answered by retransmitting the same
    // SYN+ACK. Every other SYN-bearing segment is handshake damage: this
    // narrow server does not implement simultaneous open or late SYN reuse.
    if tcp.flags & DebugTCPFlag.syn != 0 {
      if debugTCPSynchronizingFlags(tcp.flags), tcp.payloadBytes == 0,
        tcp.sequence &+ 1 == peerNext, hasInFlight
      {
        emitStoredFrame(now: now, emitFrame: emitFrame)
      }
      return
    }
    // The SYN+ACK carries no ECN negotiation. Outside the synchronizer
    // itself, ECE or CWR cannot acquire meaning during the handshake by
    // riding on a reset or completing ACK.
    guard tcp.flags & (DebugTCPFlag.ece | DebugTCPFlag.cwr) == 0 else { return }
    if tcp.flags & DebugTCPFlag.rst != 0 {
      // An exact-sequence reset is still not stronger than TCP's output
      // acknowledgement evidence when it carries an ACK. A partial or future
      // acknowledgement cannot prove this connection's SYN+ACK state and so
      // cannot tear it down.
      guard tcp.sequence == peerNext else { return }
      if tcp.flags & DebugTCPFlag.ack != 0,
        tcpAcknowledgementState(tcp.acknowledgement) == .invalid
      { return }
      resetState()
      return
    }
    guard tcp.flags & DebugTCPFlag.ack != 0,
      tcp.sequence == peerNext, tcp.acknowledgement == inFlightEnd
    else { return }

    updatePeerWindow(tcp)
    // The completing handshake acknowledgement is the connection's first
    // round-trip evidence: the synchronizer was tracked exactly like data,
    // and measuring it lets the first data frame already time out on the
    // measured path rather than on the composition's pre-evidence guess.
    measureRoundTrip(now: now)
    clearInFlight()
    notePeerActivity(now: now)
    phase = .established
    guard connect() else {
      phase = .established
      sendReset(emitFrame: emitFrame)
      return
    }
    receiveEstablished(
      tcp, frameByte: frameByte, tcpBase: tcpBase, now: now, stream: &stream, disconnect: disconnect,
      receiveByte: receiveByte, emitFrame: emitFrame)
  }

  private mutating func receiveEstablished(
    _ tcp: DebugTCPSegment,
    frameByte: (UInt64) -> UInt8,
    tcpBase: UInt64,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard tcp.sourcePort == peerPort else { return }
    // RFC 5961 makes every SYN in a synchronized state challenge evidence,
    // irrespective of its sequence number. The acknowledgement carries the
    // endpoint's current SND.NXT/RCV.NXT and no connection state changes;
    // only a genuine peer that no longer owns its old control block can use
    // that evidence to return an exact reset. This rule deliberately runs
    // before the endpoint's urgent/ECN control refusal because even a SYN
    // combined with otherwise unsupported control evidence is still a blind
    // reset attempt against the connection tuple.
    if tcp.flags & DebugTCPFlag.syn != 0 {
      sendChallengeAcknowledgement(now: now, emitFrame: emitFrame)
      return
    }
    // Established-input control validation comes before reset handling. An
    // urgent segment and unnegotiated ECE/CWR are forms this endpoint refuses
    // as a whole; setting RST in the same damaged segment cannot promote it
    // into teardown evidence. The urgent pointer is zero even when URG is
    // clear because this endpoint has no use for nonzero bytes it would
    // otherwise have to remember were meaningless.
    guard tcp.flags & (DebugTCPFlag.urg | DebugTCPFlag.ece | DebugTCPFlag.cwr) == 0,
      tcp.urgent == 0
    else { return }

    // A pure reset carries no acknowledgement and is validated by sequence
    // alone. When ACK is present, however, impossible partial or future output
    // evidence invalidates the complete segment before its reset bit is read.
    let acknowledgementState = tcp.flags & DebugTCPFlag.ack != 0
      ? tcpAcknowledgementState(tcp.acknowledgement) : .duplicate
    guard acknowledgementState != .invalid else { return }
    // RFC 5961's optional data-injection mitigation narrows duplicate
    // acknowledgement evidence to ACKs no older than SND.UNA - MAX.SND.WND.
    // The endpoint's exact partial/future acknowledgement refusal above is
    // unchanged: this check only rejects otherwise duplicate evidence too
    // old for the largest receive window the peer has ever advertised. Such
    // a segment receives the same current-state challenge acknowledgement
    // and no stream processing.
    if tcp.flags & DebugTCPFlag.ack != 0,
      !tcpAcknowledgementWithinMaximumWindow(tcp.acknowledgement)
    {
      sendChallengeAcknowledgement(now: now, emitFrame: emitFrame)
      return
    }

    // FIN is the end of the peer's sequence space. Once it has been accepted,
    // bytes or another FIN at the exact next sequence are not retransmission
    // or reordering: they are sequence-consuming input after end-of-stream
    // and the complete segment is wire damage. Pure acknowledgements and pure
    // resets remain valid because they consume no input sequence.
    if peerInputClosed, tcp.sequence == peerNext,
      tcp.payloadBytes != 0 || tcp.flags & DebugTCPFlag.fin != 0
    { return }

    if tcp.flags & DebugTCPFlag.rst != 0 {
      // RFC 5961 reset validation: exact RCV.NXT is connection-ending
      // evidence; a later sequence inside the advertised receive window is
      // not ignored silently but answered with one current-state challenge
      // ACK. If the reset was genuine stale-control-block evidence, that
      // challenge is what lets the peer answer with an exact reset. A reset
      // outside the window remains wire noise and is dropped silently.
      if tcp.sequence == peerNext {
        if connected { reportDisconnect(disconnect) }
        // TCP never answers a reset with another reset. Whatever output still
        // waited on this connection is undeliverable as a byte stream because
        // earlier bytes may have been lost; a later connection starts clean.
        stream.removeAll()
        resetState()
      } else if inputSequenceInWindow(tcp.sequence) {
        sendChallengeAcknowledgement(now: now, emitFrame: emitFrame)
      }
      return
    }
    guard tcp.flags & DebugTCPFlag.ack != 0 else { return }

    // Everything past the control, reset and acknowledgement-scope refusals
    // above is validated input of this exact connection: its sequence and
    // acknowledgement values are bound to connection state a blind sender
    // cannot know, so even a segment that stores no new reassembly byte is
    // peer liveness evidence for keep-alive silence measurement.
    notePeerActivity(now: now)

    // RFC 5681 fast retransmission is exact loss evidence only for a pure
    // duplicate acknowledgement: no sequence-consuming input, no reset, the
    // next expected input sequence, the first sequence number of the one
    // frame in flight and an unchanged advertised window. Input-bearing
    // acknowledgements and window updates are progress evidence rather than
    // the receiver's repeated report of a hole. Only the third consecutive
    // duplicate retransmits; because this endpoint never has a second
    // sequence-consuming frame outstanding, later duplicates add no new loss
    // evidence and must not turn the recovery heuristic into a packet train.
    let exactPureDuplicateAcknowledgement = hasInFlight
      && !inFlightZeroWindowProbe
      && acknowledgementState == .duplicate
      && tcp.acknowledgement == inFlightStart
      && tcp.sequence == peerNext
      && tcp.payloadBytes == 0
      && tcp.flags & DebugTCPFlag.fin == 0
      && peerWindowBytes == UInt32(tcp.window)
    if exactPureDuplicateAcknowledgement {
      if inFlightDuplicateAcknowledgements != UInt8.max {
        inFlightDuplicateAcknowledgements += 1
      }
      if inFlightDuplicateAcknowledgements == 3 {
        emitStoredFrame(now: now, emitFrame: emitFrame)
      }
    } else {
      inFlightDuplicateAcknowledgements = 0
    }

    // A zero-window probe is retransmitted to learn whether the peer can
    // accept its sequence-consuming byte or FIN; a duplicate ACK at its first
    // sequence number is the expected live refusal, not silence or loss. The
    // acknowledgement starts a new silence streak, but it is not an emission
    // and therefore does not move the probe's retransmission deadline.
    if inFlightZeroWindowProbe, acknowledgementState == .duplicate,
      tcp.acknowledgement == inFlightStart
    {
      inFlightRetries = 0
    }
    // A FIN-completing acknowledgement may itself carry the peer's remaining
    // input or FIN in simultaneous close. Sequence input must therefore be
    // consumed and acknowledged before returning the endpoint to listen.
    let completedClose = acknowledgementState == .complete && phase == .lastAck
    if acknowledgementState == .complete {
      measureRoundTrip(now: now)
      clearInFlight()
    }
    updatePeerWindow(tcp)

    // Copy the sequence-consuming part into fixed window-indexed reassembly
    // storage first, then drain exactly the contiguous prefix. This preserves
    // TCP's ordered byte-stream semantics when frames arrive out of order and
    // clips retransmitted leading/trailing bytes by sequence position rather
    // than by trusting segment boundaries. Positions outside the advertised
    // window and positions already consumed are not stored at all.
    if !peerInputClosed {
      var index: UInt64 = 0
      var contradiction = false
      while index < tcp.payloadBytes {
        let sequence = tcp.sequence &+ UInt32(truncatingIfNeeded: index)
        if inputSequenceInWindow(sequence),
          !storeInputDataByte(
            sequence: sequence,
            value: frameByte(tcpBase + tcp.payloadOffset + index))
        {
          contradiction = true
          break
        }
        index += 1
      }
      if !contradiction, tcp.flags & DebugTCPFlag.fin != 0 {
        let finSequence = tcp.sequence
          &+ UInt32(truncatingIfNeeded: tcp.payloadBytes)
        if inputSequenceInWindow(finSequence), !storeInputFin(sequence: finSequence) {
          contradiction = true
        }
      }
      if contradiction {
        // Identical overlap is ordinary retransmission, but contradictory
        // bytes or two different end-of-stream positions mean there is no one
        // byte stream this connection can be said to carry. Refuse the whole
        // connection rather than choosing whichever wire copy arrived first.
        reportDisconnect(disconnect)
        stream.removeAll()
        sendReset(emitFrame: emitFrame)
        return
      }
    }

    var acceptedBytes = false
    while inputDataCovered(sequence: peerNext) {
      let slot = inputSlot(peerNext)
      let value = inputData[Int(slot)]
      clearInputDataCoverage(sequence: peerNext)
      receiveByte(value, &stream)
      peerNext = peerNext &+ 1
      acceptedBytes = true
    }
    if inputFinBuffered, inputFinSequence == peerNext {
      inputFinBuffered = false
      inputFinSequence = 0
      peerNext = peerNext &+ 1
      acceptedBytes = true
      peerInputClosed = true
      if phase == .established {
        phase = .closeWait
        reportDisconnect(disconnect)
        finPending = true
      }
    }
    if acceptedBytes || tcp.sequence != peerNext || tcp.payloadBytes != 0 {
      acknowledgementPending = true
    }

    if stream.overflowed {
      reportDisconnect(disconnect)
      stream.removeAll()
      sendReset(emitFrame: emitFrame)
      return
    }
    drainOutput(now: now, stream: &stream, emitFrame: emitFrame)
    if completedClose {
      // The transport was already disconnected when the close began;
      // returning to listen must not report it again.
      resetState()
    }
  }


  /// RFC 9293 send-window update ordering. SEG.SEQ is the peer's generation
  /// order and SEG.ACK breaks ties for pure acknowledgements; accepting the
  /// pair only in that order prevents a retransmitted or reordered segment
  /// from reopening or retracting the send window with stale evidence. The
  /// update is independent of input acceptance because a future segment can
  /// be unusable reassembly input here while still carrying fresh flow-control
  /// evidence for the reverse direction.
  private mutating func updatePeerWindow(_ tcp: DebugTCPSegment) {
    guard debugTCPSequenceAfter(tcp.sequence, peerWindowUpdateSequence)
      || (tcp.sequence == peerWindowUpdateSequence
        && debugTCPSequenceAtOrBefore(
          peerWindowUpdateAcknowledgement, tcp.acknowledgement))
    else { return }
    peerWindowBytes = UInt32(tcp.window)
    if maximumPeerWindowBytes < peerWindowBytes {
      maximumPeerWindowBytes = peerWindowBytes
    }
    peerWindowUpdateSequence = tcp.sequence
    peerWindowUpdateAcknowledgement = tcp.acknowledgement
  }

  /// RFC 5961 ACK-scope test. `SND.UNA` is the first byte of the one frame
  /// in flight, or `localNext` when nothing is unacknowledged; `SND.NXT` is
  /// always `localNext` because stop-and-wait output never creates a second
  /// unsent sequence-consuming range. The lower edge is exactly
  /// `SND.UNA - MAX.SND.WND` in TCP's modulo sequence arithmetic. Since the
  /// unscaled window and one frame are both far below half the sequence
  /// space, inclusive wrapping distances decide membership without a branch
  /// on sequence-number wrap.
  private func tcpAcknowledgementWithinMaximumWindow(_ acknowledgement: UInt32) -> Bool {
    let una = hasInFlight ? inFlightStart : localNext
    let lower = una &- maximumPeerWindowBytes
    let upperDistance = localNext &- lower
    return acknowledgement &- lower <= upperDistance
  }

  /// Admit one RFC 5961 challenge acknowledgement under the composition's
  /// fixed count-per-interval throttle. The accounting interval begins at
  /// the first challenge rather than consuming timer work; wrapping elapsed
  /// arithmetic matches the endpoint's other monotonic deadlines. A zero
  /// interval is deliberate composition policy for no throttling, while a
  /// zero count fails closed by suppressing challenge acknowledgements.
  private mutating func admitChallengeAcknowledgement(now: UInt64) -> Bool {
    let limit = configuration.challengeAcknowledgementsPerInterval
    guard limit != 0 else { return false }
    let interval = configuration.challengeAckNanoseconds
    guard interval != 0 else { return true }
    if !challengeAckWindowActive
      || now &- challengeAckWindowStartedAt >= interval
    {
      challengeAckWindowActive = true
      challengeAckWindowStartedAt = now
      challengeAcknowledgementsInWindow = 0
    }
    guard challengeAcknowledgementsInWindow < limit else { return false }
    challengeAcknowledgementsInWindow += 1
    return true
  }

  /// Emit RFC 5961's current-state challenge acknowledgement,
  /// `<SEQ=SND.NXT><ACK=RCV.NXT><CTL=ACK>`, when the endpoint-wide throttle
  /// admits it. The frame is untracked exactly like every other pure
  /// acknowledgement: it neither consumes sequence nor disturbs
  /// retransmission ownership of the one frame that may already be in flight.
  private mutating func sendChallengeAcknowledgement(
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard admitChallengeAcknowledgement(now: now) else { return }
    sendUntrackedControl(flags: DebugTCPFlag.ack, emitFrame: emitFrame)
  }

  private mutating func reportDisconnect(_ disconnect: () -> Void) {
    guard !disconnectReported else { return }
    disconnectReported = true
    disconnect()
  }

  /// Classify the peer's cumulative acknowledgement against the one
  /// sequence-consuming segment this endpoint can have outstanding. An ACK
  /// at or before the segment's first sequence number is ordinary duplicate
  /// loss evidence. One inside the segment is impossible for the indivisible
  /// frame that was sent, and one beyond its end acknowledges bytes the peer
  /// was never sent; both are wire damage rather than stream input.
  private func tcpAcknowledgementState(
    _ acknowledgement: UInt32
  ) -> DebugTCPAcknowledgementState {
    if hasInFlight {
      if acknowledgement == inFlightEnd { return .complete }
      if debugTCPSequenceAfter(acknowledgement, inFlightEnd) { return .invalid }
      if debugTCPSequenceAfter(acknowledgement, inFlightStart),
        debugTCPSequenceAfter(inFlightEnd, acknowledgement)
      {
        return .invalid
      }
      return .duplicate
    }
    return debugTCPSequenceAfter(acknowledgement, localNext) ? .invalid : .duplicate
  }

  private mutating func clearInFlight() {
    eraseInFlightFrame()
    hasInFlight = false
    inFlightStart = 0
    inFlightEnd = 0
    inFlightRetries = 0
    inFlightBackoff = 0
    inFlightZeroWindowProbe = false
    inFlightRetransmitted = false
    inFlightDuplicateAcknowledgements = 0
  }

  private mutating func eraseInFlightFrame() {
    var index: UInt64 = 0
    while index < inFlightFrameBytes {
      inFlightFrame[Int(index)] = 0
      index += 1
    }
    inFlightFrameBytes = 0
  }

  private mutating func sendReset(
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    if peerMAC != 0 {
      sendUntrackedControl(flags: DebugTCPFlag.rst | DebugTCPFlag.ack, emitFrame: emitFrame)
    }
    resetState()
  }

  private mutating func drainOutput(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard !hasInFlight else {
      if acknowledgementPending {
        sendUntrackedControl(flags: DebugTCPFlag.ack, emitFrame: emitFrame)
        acknowledgementPending = false
      }
      return
    }

    if phase == .established || phase == .closeWait,
      stream.count != 0 || pendingOutputBytes != 0
    {
      let probingZeroWindow = peerWindowBytes == 0
      let amount = probingZeroWindow
        ? 1 : min(
          pendingOutputBytes + stream.count, maximumSegmentBytes,
          UInt64(peerWindowBytes))
      sendData(
        bytes: amount, zeroWindowProbe: probingZeroWindow, stream: stream,
        now: now, emitFrame: emitFrame)
      consumeOutput(amount, stream: &stream)
      acknowledgementPending = false
      return
    }

    // FIN consumes one sequence number. When the window is zero it is still
    // the connection's persist probe: the same FIN, never invented payload,
    // is retransmitted until the peer accepts or silence exhausts recovery.
    // Recovered resegmentation output is part of the byte stream, so end of
    // stream cannot consume sequence while any of it remains unsent.
    if finPending, stream.count == 0, pendingOutputBytes == 0,
      phase == .closeWait || phase == .established
    {
      finPending = false
      phase = .lastAck
      sendTrackedControl(
        flags: DebugTCPFlag.fin | DebugTCPFlag.ack, sequenceBytes: 1,
        zeroWindowProbe: peerWindowBytes == 0,
        now: now, emitFrame: emitFrame)
      acknowledgementPending = false
      return
    }

    if acknowledgementPending {
      sendUntrackedControl(flags: DebugTCPFlag.ack, emitFrame: emitFrame)
      acknowledgementPending = false
    }
  }

  /// Consume output bytes in stream order: recovered resegmentation output
  /// owns the earlier sequence positions and is always consumed first.
  private mutating func consumeOutput(
    _ amount: UInt64, stream: inout DebugOutputBuffer
  ) {
    let pendingConsumed = min(amount, pendingOutputBytes)
    if pendingConsumed != 0 {
      var index: UInt64 = 0
      while index < pendingOutputBytes - pendingConsumed {
        pendingOutput[Int(index)] = pendingOutput[Int(pendingConsumed + index)]
        index += 1
      }
      pendingOutputBytes -= pendingConsumed
    }
    let streamConsumed = amount - pendingConsumed
    if streamConsumed != 0 { stream.dropFirst(streamConsumed) }
  }

  private mutating func sendData(
    bytes amount: UInt64,
    zeroWindowProbe: Bool,
    stream: borrowing DebugOutputBuffer,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard amount != 0,
      amount <= Self.maximumFrameBytes - Self.tcpHeaderAndIPv4AndEthernetBytes
    else { return }
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: peerMAC, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    // Copy the payload before writing the TCP header: the checksum closure
    // then reads the exact wire bytes whether they came from recovered
    // resegmentation storage or from the byte pump's stream.
    var index: UInt64 = 0
    while index < amount {
      frame[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + index)] =
        index < pendingOutputBytes
        ? pendingOutput[Int(index)]
        : stream.byte(index - pendingOutputBytes)
      index += 1
    }
    _ = writeDebugTCPHeader(
      sourcePort: configuration.port, destinationPort: peerPort,
      sequence: localNext, acknowledgement: peerNext,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, window: Self.receiveWindow,
      source: configuration.localIPv4, destination: peerIPv4,
      payloadBytes: amount,
      payload: { frame[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + $0)] }
    ) { frame[Int($0) + 34] = $1 }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: peerIPv4, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: DebugNetworkLayout.tcpHeaderBytes + amount
    ) { frame[Int($0) + 14] = $1 }
    let total = max(Self.tcpHeaderAndIPv4AndEthernetBytes + amount, 60)
    inFlightFrame = frame
    inFlightFrameBytes = total
    inFlightStart = localNext
    inFlightEnd = localNext &+ UInt32(truncatingIfNeeded: amount)
    localNext = inFlightEnd
    hasInFlight = true
    inFlightAt = now
    inFlightRetries = 0
    inFlightBackoff = 0
    inFlightZeroWindowProbe = zeroWindowProbe
    inFlightRetransmitted = false
    inFlightDuplicateAcknowledgements = 0
    // Emit Ethernet's 60-byte minimum before the FCS; bytes past the IPv4
    // total length are zero padding because the frame storage started zeroed.
    emitFrame(max(total, 60)) { frame[Int($0)] }
  }

  private mutating func sendTrackedControl(
    flags: UInt8,
    sequenceBytes: UInt32,
    zeroWindowProbe: Bool = false,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeControlFrame(flags: flags, frame: &frame)
    let total = max(Self.tcpHeaderAndIPv4AndEthernetBytes, 60)
    inFlightFrame = frame
    inFlightFrameBytes = total
    inFlightStart = localNext
    inFlightEnd = localNext &+ sequenceBytes
    localNext = inFlightEnd
    hasInFlight = true
    inFlightAt = now
    inFlightRetries = 0
    inFlightBackoff = 0
    inFlightZeroWindowProbe = zeroWindowProbe
    inFlightRetransmitted = false
    inFlightDuplicateAcknowledgements = 0
    emitFrame(max(total, 60)) { frame[Int($0)] }
  }

  private mutating func sendUntrackedControl(
    flags: UInt8,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeControlFrame(flags: flags, frame: &frame)
    emitFrame(max(Self.tcpHeaderAndIPv4AndEthernetBytes, 60)) { frame[Int($0)] }
  }

  private func writeControlFrame(flags: UInt8, frame: inout InlineArray<1514, UInt8>) {
    writeDebugEthernetHeader(
      destination: peerMAC, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    let synchronizing = flags == (DebugTCPFlag.syn | DebugTCPFlag.ack)
    let tcpBytes: UInt64
    if synchronizing {
      // Advertise exactly the largest TCP payload one unpadded Ethernet
      // frame can carry to this endpoint. The MSS option is word-aligned by
      // itself and does not negotiate timestamps, window scaling, SACK or
      // any other extension.
      _ = writeDebugTCPSynAckHeader(
        sourcePort: configuration.port, destinationPort: peerPort,
        sequence: localNext, acknowledgement: peerNext,
        window: Self.receiveWindow,
        source: configuration.localIPv4, destination: peerIPv4,
        maximumSegmentBytes: UInt16(
          Self.maximumFrameBytes - Self.tcpHeaderAndIPv4AndEthernetBytes)
      ) { frame[Int($0) + 34] = $1 }
      tcpBytes = 24
    } else {
      _ = writeDebugTCPHeader(
        sourcePort: configuration.port, destinationPort: peerPort,
        sequence: localNext, acknowledgement: peerNext,
        flags: flags, window: Self.receiveWindow,
        source: configuration.localIPv4, destination: peerIPv4,
        payloadBytes: 0, payload: { _ in 0 }
      ) { frame[Int($0) + 34] = $1 }
      tcpBytes = DebugNetworkLayout.tcpHeaderBytes
    }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: peerIPv4, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: tcpBytes
    ) { frame[Int($0) + 14] = $1 }
  }

  /// RFC 6298 round-trip measurement for the completing in-flight frame.
  /// Karn's exclusion is exact here because output is stop-and-wait: any
  /// re-emission of the frame — timer, fast retransmit, repeated
  /// synchronizer or path-MTU evidence — makes the completing
  /// acknowledgement unattributable to one emission, and the frame is then
  /// the only sequence-consuming output outstanding, so no older ambiguity
  /// survives its completion either. The first sample seeds the smoothed
  /// estimate and half of it seeds the variation (rule 2.2); later samples
  /// use the rule 2.3 integrators in fixed point. Saturating arithmetic
  /// keeps even a composition clock that wrapped between emission and
  /// completion total rather than trapping.
  private mutating func measureRoundTrip(now: UInt64) {
    guard hasInFlight, !inFlightRetransmitted else { return }
    let sample = now &- inFlightAt
    if !rttMeasured {
      rttMeasured = true
      retransmitAfterSynLoss = false
      rttSmoothedX8 = sample > UInt64.max / 8 ? UInt64.max : sample * 8
      rttVariationX4 = sample > UInt64.max / 2 ? UInt64.max : sample * 2
      return
    }
    let smoothed = rttSmoothedX8 / 8
    let delta = smoothed > sample ? smoothed - sample : sample - smoothed
    // RTTVAR <- (3/4) RTTVAR + (1/4) |SRTT - R'|; in units scaled by four
    // the integrator is V <- V - V/4 + delta.
    let variation = rttVariationX4 - rttVariationX4 / 4
    rttVariationX4 = variation > UInt64.max - delta ? UInt64.max : variation + delta
    // SRTT <- (7/8) SRTT + (1/8) R'; in units scaled by eight the
    // integrator is S <- S - S/8 + R'.
    let decayed = rttSmoothedX8 - rttSmoothedX8 / 8
    rttSmoothedX8 = decayed > UInt64.max - sample ? UInt64.max : decayed + sample
  }

  /// The measured retransmission timeout of RFC 6298 rule 2.4 before
  /// backoff: SRTT + max(G, 4·RTTVAR), bounded below by the composition's
  /// floor. The floor defaults to the initial interval itself, so
  /// measurement can raise the timeout above the latency scale the
  /// composition already accepted as safe but never drop below it into
  /// spurious retransmission.
  private func measuredRetransmissionTimeout() -> UInt64 {
    let floor = configuration.retransmitMinimumNanoseconds == 0
      ? configuration.retransmitNanoseconds
      : configuration.retransmitMinimumNanoseconds
    let smoothed = rttSmoothedX8 / 8
    let variation = rttVariationX4 / 4
    let quadrupled = variation > UInt64.max / 4 ? UInt64.max : variation * 4
    let margin = max(configuration.retransmitGranularityNanoseconds, quadrupled)
    let timeout = smoothed > UInt64.max - margin ? UInt64.max : smoothed + margin
    return max(floor, timeout)
  }

  /// RFC 6298 binary backoff for the current retransmission generation. The
  /// base interval is the measured timeout once any unretransmitted frame
  /// has completed on this connection, rule 5.7's three-second reinitialized
  /// timeout after handshake-synchronizer loss before such a measurement,
  /// and otherwise the composition's initial interval. Rule 5.7 names data
  /// transmission as its reinitialization point, so the still-unacknowledged
  /// synchronizer itself continues backing off from the pre-loss base. Each
  /// timer-driven emission doubles the next interval, while the
  /// eight-generation cap keeps the exponent itself bounded. Saturating
  /// doubling makes even an extreme composition value total rather than
  /// wrapping into immediate retransmission. The composition ceiling is the
  /// last arithmetic step, so it bounds the backed-off interval rather than
  /// merely the unexpired base; a nonzero ceiling below the measured floor is
  /// raised to that floor because underestimating round-trip time is the
  /// unsafe direction.
  private func retransmissionInterval() -> UInt64 {
    var interval: UInt64
    if rttMeasured {
      interval = measuredRetransmissionTimeout()
    } else if retransmitAfterSynLoss, phase != .synReceived {
      interval = Self.synLossRetransmissionNanoseconds
    } else {
      interval = configuration.retransmitNanoseconds
    }
    var doublings = inFlightBackoff
    while doublings != 0 {
      if interval > UInt64.max / 2 {
        interval = UInt64.max
        doublings = 0
      } else {
        interval *= 2
        doublings -= 1
      }
    }
    let configuredCeiling = configuration.retransmitMaximumNanoseconds
    guard configuredCeiling != 0 else { return interval }
    let ceiling = max(configuredCeiling, Self.minimumRetransmissionMaximumNanoseconds)
    guard interval > ceiling else { return interval }
    guard rttMeasured else { return ceiling }
    let floor = configuration.retransmitMinimumNanoseconds == 0
      ? configuration.retransmitNanoseconds
      : configuration.retransmitMinimumNanoseconds
    return max(floor, ceiling)
  }

  private mutating func emitStoredFrame(
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard hasInFlight, inFlightFrameBytes != 0 else { return }
    let frame = inFlightFrame
    // Every emission, whether timer-driven or loss-evidence-driven, starts
    // the interval the next retransmission deadline measures. Because this
    // storage only ever emits again after the first transmission tracked
    // it, every emission through here is a retransmission in Karn's sense:
    // the completing acknowledgement can no longer be attributed to one
    // emission and contributes no round-trip sample.
    inFlightAt = now
    inFlightRetransmitted = true
    emitFrame(inFlightFrameBytes) { frame[Int($0)] }
  }
}
