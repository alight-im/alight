/// An established route is supplied by the network policy/route owner. It
/// reserves the source port and prevents reuse of a live or TIME-WAIT tuple.
public struct TcpPath: Equatable {
  /// Offload-consumption state is a property of the interface generation,
  /// never of the connection's identity: two paths with the same tuple and
  /// route facts are the same path whether or not hardware completes their
  /// checksums.
  public static func == (a: TcpPath, b: TcpPath) -> Bool {
    a.local == b.local && a.remote == b.remote && a.localPort == b.localPort
      && a.remotePort == b.remotePort && a.mtu == b.mtu && a.hops == b.hops && a.dscp == b.dscp
  }
  public let local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16, mtu: Int
  /// Endpoint-controlled emission fields. They are mutable because Ttl and
  /// TypeOfService are live endpoint options; addresses, ports and MTU are
  /// connection identity or route facts and remain fixed.
  public var hops: UInt8
  /// DSCP in the upper six bits of the IP traffic class. The low two ECN
  /// bits belong to congestion control and are never part of this value.
  public var dscp: UInt8
  /// Transmit checksum-offload consumption for this path: when set, encode
  /// writes only the pseudo-header partial sum and the interface hardware
  /// completes it (same contract as UDP, EX-103). Composition stamps it
  /// once per connection when the egress interface has the capability.
  public var checksumOffload = false
  /// Largest IP packet bytes the composition's transmit path can hand to a
  /// TCP-segmentation-capable interface, zero when TSO is unavailable. The
  /// connection still tracks ordinary MSS-sized flights; this cap only lets
  /// contiguous first transmissions share one hardware-segmented superframe.
  /// It is offload-consumption state, never path identity.
  public var tcpSegmentationFrameBytes = 0
  public init?(
    local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16, mtu: Int,
    hops: UInt8 = 64, dscp: UInt8 = 0
  ) {
    func unicast(_ ip: [UInt8]) -> Bool {
      ip.count == 4
        ? ip[0] > 0 && ip[0] < 224 : ip.count == 16 && ip[0] != 255 && ip.contains { $0 != 0 }
    }
    guard local.count == remote.count, unicast(local), unicast(remote), localPort > 0,
      remotePort > 0,
      mtu >= (local.count == 4 ? 68 : 1280), mtu <= 65535, hops > 0, dscp <= 63
    else { return nil }
    self.local = local
    self.remote = remote
    self.localPort = localPort
    self.remotePort = remotePort
    self.mtu = mtu
    self.hops = hops
    self.dscp = dscp
  }
  var ip: Int { local.count == 4 ? 20 : 40 }
  var mss: Int { mtu - ip - 20 }
  func matches(_ p: TcpSegment) -> Bool {
    p.source == remote && p.destination == local && p.sourcePort == remotePort
      && p.destinationPort == localPort
  }
  /// The caller has already bounded data and options to the path MTU.
  /// `ae` sets the RFC 9768 AE flag in byte 12; `mark` writes the IP-ECN
  /// field (nil leaves it Not-ECT, which is correct for SYNs and for
  /// connections where ECN negotiation did not complete).
  func encode(
    _ seq: UInt32, _ ack: UInt32, _ flags: UInt8, _ win: UInt32, _ options: [UInt8], _ data: [UInt8],
    ae: Bool = false, mark: IpEcn? = nil, segmentedChecksumSeed: Bool = false,
    referencedBytes: Int = 0
  ) -> [UInt8] {
    let opt = (options.count + 3) & ~3
    let header = 20 + opt
    let tcp = header + data.count + referencedBytes
    var b = [UInt8](repeating: 0, count: ip + header)
    let addr: Int
    // DSCP occupies the upper six traffic-class bits; congestion-control
    // ECN owns only the low two. IPv6 splits the resulting byte across the
    // version/flow-label boundary exactly as RFC 8200 lays out the field.
    let trafficClass = (dscp << 2) | (mark?.rawValue ?? 0)
    if ip == 20 {
      addr = 12
      b[0] = 0x45
      b[1] = trafficClass
      putWord(&b, 2, UInt32(ip + tcp))
      b[6] = 0x40
      b[8] = hops
      b[9] = 6
    } else {
      addr = 8
      b[0] = 0x60 | (trafficClass >> 4)
      b[1] = (trafficClass & 0x0f) << 4
      putWord(&b, 4, UInt32(tcp))
      b[6] = 6
      b[7] = hops
    }
    b.replaceSubrange(addr..<addr + local.count, with: local)
    b.replaceSubrange(addr + local.count..<addr + 2 * local.count, with: remote)
    if ip == 20 { putWord(&b, 10, 0xffff ^ sumBytes(b, 0, 20, 0)) }
    putWord(&b, ip, UInt32(localPort))
    putWord(&b, ip + 2, UInt32(remotePort))
    putWord(&b, ip + 4, seq >> 16)
    putWord(&b, ip + 6, seq)
    putWord(&b, ip + 8, ack >> 16)
    putWord(&b, ip + 10, ack)
    b[ip + 12] = UInt8(header / 4) << 4 | (ae ? TcpEcnBit.ae : 0)
    b[ip + 13] = flags
    putWord(&b, ip + 14, win)
    b.replaceSubrange(ip + 20..<ip + 20 + options.count, with: options)
    b.append(contentsOf: data)
    let pseudo = sumBytes(b, addr, local.count * 2, 0) + UInt32(tcp) + 6
    if checksumOffload || segmentedChecksumSeed {
      // TSO needs the same seed even when the interface did not advertise
      // ordinary checksum offload: segmentation hardware rewrites sequence
      // numbers and lengths per emitted segment, so it necessarily owns the
      // transport checksum completion for a superframe.
      putWord(&b, ip + 16, (pseudo & 0xffff) + (pseudo >> 16) & 0xffff)
    } else if referencedBytes > 0 {
      // The payload is not here to sum. Leave the folded sum of the pseudo
      // header and TCP header, not complemented; the publisher adds the
      // payload's sum. The header is a whole number of 16-bit words, so the
      // payload sum joins on a word boundary.
      let partial = sumBytes(b, ip, header + data.count, (pseudo & 0xffff) + (pseudo >> 16))
      putWord(&b, ip + 16, partial & 0xffff)
    } else {
      putWord(&b, ip + 16, 0xffff ^ sumBytes(b, ip, tcp, (pseudo & 0xffff) + (pseudo >> 16)))
    }
    return b
  }
}
private func delta(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }
func tcpLater(_ now: UInt64, _ delay: UInt64) -> UInt64 {
  now > UInt64.max - delay ? .max : now + delay
}
/// RFC 9293's sender silly-window override timeout may be anywhere in
/// 0.1...1.0 seconds. The sender uses the same bounded 200 ms scale as the
/// endpoint corking policy; the timer is a liveness backstop, not the normal
/// emission path.
private let tcpSenderSwsOverrideNanos: UInt64 = 200_000_000
func tcpWindowShift(_ bytes: Int) -> UInt8 {
  var shift: UInt8 = 0
  while (65535 << shift) < bytes { shift += 1 }
  return shift
}
func tcpTimestamp(_ stamp: UInt32?, echo: UInt32) -> [UInt8] {
  guard let stamp else { return [] }
  var opt: [UInt8] = [1, 1, 8, 10]
  for v in [stamp, echo] {
    for shift in [24, 16, 8, 0] { opt.append(UInt8(truncatingIfNeeded: v >> shift)) }
  }
  return opt
}
func tcpSynOptions(_ path: TcpPath, sack: Bool, shift: UInt8?, timestamp: UInt32?, echo: UInt32)
  -> [UInt8]
{
  var opts: [UInt8] = [2, 4, UInt8(path.mss >> 8), UInt8(truncatingIfNeeded: path.mss)]
  if sack { opts += [4, 2] }
  if let shift { opts += [3, 3, shift] }
  return opts + tcpTimestamp(timestamp, echo: echo)
}

/// Congestion control selection. Prague implies L4S: AccECN negotiation on
/// the handshake, ECT(1) on data, and CE-driven window control. Cubic is
/// the classic loss-driven default with no ECN.
public enum TcpControlLaw: Equatable {
  case cubic
  case prague
  /// BBRv3 (draft-cardwell-ccwg-bbr): model-based bandwidth×RTT control.
  /// The spec default per §21.1. Requires pacing enforcement — composing
  /// without it breaks the model's core assumption.
  case bbr
}

public enum TcpState: Equatable {
  case idle, synSent, synReceived, established, closeWait, finWait1, finWait2, closing, lastAck,
    timeWait,
    closed, reset, timedOut
}
private struct Flight {
  var sequence: UInt32, data: [UInt8], flags: UInt8, deadline: UInt64, first: UInt64,
    retries: Int = 0
  var lastSent: UInt64, stamp: UInt32?
  var probed = false
  var sacked = false
  /// BBRv3 rate-sample stamps at first transmission: the connection's
  /// delivery counter then, and whether the send drained the application
  /// bubble (BBR never raises its bandwidth estimate on bubble samples).
  var deliveredAtFirst: UInt64 = 0
  var appLimited = false
  /// RACK declared this flight lost; a retransmission is owed.
  var lost = false
  /// Retained TCP Fast Open suffix whose post-handshake transmission has not
  /// yet been segmented onto the wire. The sequence range was committed in
  /// the SYN, so emitting it is continuation, not fresh admission.
  var fastOpenContinuation = false
  /// Payload held as a range of a pinned source instead of `data`, which
  /// is then empty.
  var reference: TcpReference?
  /// Payload bytes, owned or referenced.
  var payloadBytes: Int { data.count + (reference?.count ?? 0) }
  /// Sequence space occupied: payload plus one each for SYN and FIN.
  var length: Int { payloadBytes + (flags & 3 != 0 ? 1 : 0) }
}
private enum DeferredSend {
  case byte(UInt8)
  /// One byte of a pinned source, held for a zero-window probe.
  case referenced(TcpReference)
  case fin
  var flags: UInt8 {
    if case .fin = self { return 17 }
    return 0x18
  }
  var data: [UInt8] {
    if case .byte(let b) = self { return [b] }
    return []
  }
  var reference: TcpReference? {
    if case .referenced(let r) = self { return r }
    return nil
  }
  var payloadBytes: Int { data.count + (reference?.count ?? 0) }
}
private struct PersistTimer {
  var deadline: UInt64, interval: UInt64, unanswered = 0
}
/// Active-open Fast Open intent. `requestCookie` is the empty-cookie RFC 7413
/// request; `cookie` is a previously issued server cookie. The mechanism does
/// not cache cookies itself — composition owns the cache keyed by peer.
public enum TcpFastOpenStart: Equatable {
  case disabled, requestCookie, cookie([UInt8])
}

/// Conservative active opener: one unacknowledged segment. Serialize on
/// one lock; callbacks never reenter. The caller authorizes the interface
/// and epoch at ingress and on *every* egress, including retransmissions.
/// Supply an unpredictable kernel-generated ISS and a monotonic clock in ns.
/// Synchronous publication facts shared with the pump's emit closure.
/// TcpConnection methods are mutating, so the closure cannot safely read the
/// connection while publication is in progress; this one-word side channel is
/// written immediately before the synchronous emit call and read only there.
final class TcpTransmitMetadata {
  var segmentBytes = 0
  /// The published bytes are headers only and this source range is the
  /// payload that follows them. Set only for the duration of one emit.
  var reference: TcpReference?
  /// The header's TCP checksum field holds the folded sum of the pseudo
  /// header and TCP header, not complemented: the publisher adds the
  /// payload's sum and complements. False when the interface completes the
  /// checksum from the usual seed.
  var referenceChecksumPartial = false
}

public struct TcpConnection: ~Copyable {
  /// A connection discarded with sources still held reports them, so their
  /// pins never outlive it.
  deinit {
    for hold in referenceHolds { referenceSink?.released.append((hold.source, false)) }
  }
  private let transmitMetadata = TcpTransmitMetadata()
  var tcpTransmitMetadata: TcpTransmitMetadata { transmitMetadata }
  public private(set) var state: TcpState = .idle
  public private(set) var path: TcpPath
  private let capacity: Int, retryLimit: Int
  private var next: UInt32, una: UInt32, wl1: UInt32 = 0, wl2: UInt32 = 0, peerWindow = 0,
    peerMss = 0
  private var rx: TcpReceiveWindow, flights: [Flight] = [], ackPending = false, clock: UInt64 = 0,
    expires: UInt64 = 0
  /// A previously attempted ACK was rejected by the egress queue.
  private var ackRetryPending = false
  /// RFC 1122 delayed-acknowledgement state. `delayedAcknowledgementDelay`
  /// is composition policy in nanoseconds: zero is the mechanism's immediate-
  /// ACK compatibility mode, while the worker composition installs a positive
  /// delay below RFC 1122's 500 ms ceiling. `ackNotBefore` is the deadline for
  /// a lone in-order segment; `delayedAckSegments` counts contiguous payload
  /// segments since the last acknowledgment so the second one is never delayed.
  private var delayedAcknowledgementDelayValue: UInt64 = 0
  var delayedAcknowledgementDelay: UInt64 {
    get { delayedAcknowledgementDelayValue }
    // RFC 1122's ceiling is strict: below 500 ms, never at it.
    set { delayedAcknowledgementDelayValue = min(newValue, 499_999_999) }
  }
  private var delayedAckPending = false
  private var ackNotBefore: UInt64?
  private var delayedAckSegments = 0
  private var rto: UInt64 = 1_000_000_000, srtt: UInt64?, rttvar: UInt64 = 0
  private var deferred: DeferredSend?, persist: PersistTimer?
  /// The last output-drain publication attempt reached egress and was refused.
  /// This is distinct from Nagle/congestion inhibition: composition must retry
  /// the already accepted bytes when transmit space returns.
  private(set) var outputEgressBackpressured = false
  private var crossed: TcpPeerSyn?
  private var output = TcpOutputQueue(), corkUntil: UInt64?
  /// Sources with bytes not yet acknowledged, oldest first, and where their
  /// release is reported. Acknowledgment is cumulative, so sources finish in
  /// the order they were written.
  private var referenceHolds: [(source: UInt64, remaining: Int)] = []
  private var referenceSink: TcpReferenceSink?
  private var fastOpenStart: TcpFastOpenStart = .disabled
  /// Cookie learned from the SYN/ACK, for the composition-owned cache.
  public private(set) var fastOpenCookieReceived: [UInt8]?
  /// SYN payload bytes cumulatively acknowledged by the SYN/ACK.
  public private(set) var fastOpenAcceptedBytes = 0
  /// Accepted SYN payload not yet read by the application or session.
  private var fastOpenReceiveRemaining = 0
  /// RFC 1191/4443 PMTUD: a discovered ceiling on the effective MSS, only
  /// ever tightened by ICMP too-big errors. Raising requires fresh probing,
  /// which is caller policy — nothing here inflates the ceiling back.
  private var pmtuCap: Int?
  private var readShut = false
  private(set) var writeShut = false
  private let timestampOffset: UInt32?, offeredShift: UInt8
  private var recent: UInt32?, recentAt: UInt64 = 0, lastAckSent: UInt32 = 0
  /// Highest echoed send timestamp observed on an acceptable ACK (RFC 9768
  /// Appendix A: new time can distinguish a fresh duplicate ACK from a
  /// superseded one when the cumulative ACK number does not advance).
  private var latestTimestampEcho: UInt32?
  private var sendShift: UInt8 = 0, receiveShift: UInt8 = 0, maxPeerWindow = 0
  /// RFC 9293 sender silly-window avoidance override deadline. Armed only
  /// while kernel-owned output is buffered and the offered window is too
  /// small for rules 1–3; exact one-shot writes stay retryable backpressure
  /// instead of entering TCP before they can be emitted.
  private var senderSwsOverrideDeadline: UInt64?
  /// The same override for an exact one-shot write repeatedly refused by
  /// sender SWS. The bytes remain outside TCP, so there is no timer-driven
  /// emission; the deadline only makes a later retry admissible. It is not
  /// part of nextDeadline because no kernel-owned output exists to emit.
  private var senderSwsExactOverrideDeadline: UInt64?
  /// RFC 9438 congestion law. Bytes in flight are measured in sequence space;
  /// the window is the law's segment count times the effective peer MSS.
  private var cubic: CubicControl
  /// Consecutive duplicate acknowledgments for fast retransmit.
  private var dupAcks = 0
  /// RFC 8985 RACK state: send time and end sequence of the most recently
  /// delivered flight, plus the minimum round-trip time the reordering
  /// window derives from.
  private var rackAdvanced: UInt64 = 0, rackDelivered: UInt32 = 0
  private var minRtt: UInt64 = 0
  /// RFC 8985 TLP probe timeout; nil disarms until the next new-data
  /// acknowledgment rearms it. Never armed while the persist timer runs.
  private var probeDeadline: UInt64?
  /// RFC 1122 §4.2.3.6 keep-alive configuration in nanoseconds; nil (the
  /// default) disables probes entirely, as the RFC requires. `idle` is the
  /// quiet time before the first probe, `interval` the spacing of later
  /// probes, `count` the unanswered probes before the connection dies.
  public var keepalive: (idle: UInt64, interval: UInt64, count: Int)?
  /// The §15.2 NoDelay knob at mechanism level: when false, the 200 ms
  /// small-write cork never arms and every committed write is pump-eligible
  /// immediately. Default true — corking is the spec'd behavior.
  public var corkSmallWrites = true
  /// RFC 5482 TCP_USER_TIMEOUT at mechanism level (§15.2 TcpUserTimeout):
  /// the ceiling in nanoseconds on anything — data, SYN, FIN — remaining
  /// unacknowledged. Nil (the default) means no ceiling: the retry budget
  /// alone bounds the connection, as before.
  public var userTimeout: UInt64?
  /// Endpoint SendBuffer at mechanism level: the largest amount of
  /// application payload this stream may hold unacknowledged or not yet
  /// committed to sequence space. A live shrink never discards old bytes;
  /// it only stops fresh admission until acknowledgment drains the excess.
  /// The endpoint-standard default is one MiB, matching datagram endpoints.
  public private(set) var sendBufferLimit = 1 << 20
  /// Receive capacity fixed for this connection's handshake window scaling.
  /// Endpoint getOption reports it; mutation after negotiation is impossible
  /// without changing already wire-bound window scaling, so no setter exists.
  public var receiveBufferBytes: Int { capacity }
  /// EndpointInfo counters (§15.2): application-level payload bytes.
  /// bytesSent counts what write/enqueue accepted from the application —
  /// retransmission never inflates it; bytesReceived counts what read
  /// delivered. FIN/SYN carry no payload and count nothing.
  public private(set) var bytesSent: UInt64 = 0, bytesReceived: UInt64 = 0
  /// Mutate endpoint-controlled IP emission fields on every later segment.
  /// Returns false rather than clamping an out-of-contract value.
  @discardableResult
  public mutating func setPathEmission(hops: UInt8, dscp: UInt8) -> Bool {
    guard hops > 0, dscp <= 63 else { return false }
    path.hops = hops
    path.dscp = dscp
    return true
  }

  /// Resize the stream payload budget. Zero is exact — it admits no new
  /// payload — while bytes already accepted remain owned until acknowledged.
  @discardableResult
  public mutating func setSendBufferLimit(_ bytes: Int) -> Bool {
    guard (0...16 * 1024 * 1024).contains(bytes) else { return false }
    sendBufferLimit = bytes
    return true
  }

  /// Application payload bytes currently owned by the stream. Control-only
  /// sequence space (SYN/FIN) is not application memory and does not count;
  /// retransmission never duplicates a byte because flights partition the
  /// unacknowledged payload sequence exactly.
  var sendBufferedBytes: Int {
    // Flights partition committed sequence space exactly. Their payload total
    // is therefore next-una minus the at-most-two control units (SYN/FIN),
    // which are ordered at the head and tail when still unacknowledged. This
    // keeps every write-admission query independent of flight count.
    var controlUnits = 0
    if (flights.first?.flags ?? 0) & 2 != 0 { controlUnits += 1 }
    if (flights.last?.flags ?? 0) & 1 != 0 { controlUnits += 1 }
    let committedPayload = max(0, Int(next &- una) - controlUnits)
    return output.count + (deferred?.payloadBytes ?? 0) + committedPayload
  }
  var sendBufferRemaining: Int { max(0, sendBufferLimit - sendBufferedBytes) }

  /// Time of the last acceptable peer segment, never our own output.
  private var lastInput: UInt64 = 0
  private(set) var peerActivityGeneration: UInt64 = 0
  private var keepaliveUnanswered = 0, keepaliveProbeDue: UInt64?
  /// SND.NXT at the last fast retransmit; acknowledgments beyond it end
  /// fast recovery. Zero when not in recovery.
  private var recoveryPoint: UInt32 = 0
  /// Fast retransmit scheduled for the next pump.
  private var retransmitNeeded = false
  /// RFC 9768 feedback state and the L4S control law. `prague` non-nil
  /// selects the law at construction; `accurate` flips true only when the
  /// handshake confirms AccECN on both half-connections.
  private var prague: PragueControl?
  private var accurate = false
  /// BBRv3 model when selected; the delivery counter feeding its rate
  /// samples counts sequence space confirmed delivered (cumulative ack or
  /// SACK), each flight at most once.
  private var bbr: BbrControl?
  private var deliveredTotal: UInt64 = 0
  /// Loss bytes proven since the last BBR sample, drained per acknowledgment.
  private var newlyLost: UInt64 = 0
  /// The newest delivery this input produced, for the rate sample.
  private var sampleDelivery: (flight: Flight, now: UInt64)?
  private var ecnRx = AccEcnReceiver()
  private var ecnTx = AccEcnSender()
  private var ecnRxBytes = AccEcnByteReceiver()
  private var ecnTxBytes = AccEcnByteSender()
  private var accEcnInitialSent = false
  /// Active-open client path probe owed again on the first data segment:
  /// the pure handshake ACK is unreliable, so RFC 9768 repeats the probe
  /// when forward data first leaves.
  private var accEcnDataProbePending = false
  /// Sequence span of the client first-data probe after its first emission.
  /// A retransmission overlapping it suppresses the option as possible
  /// evidence that a middlebox drops packets carrying unknown TCP options.
  private var accEcnProbeDataRange: (start: UInt32, end: UInt32)?
  /// RFC 9768 §3.2.3.2.4: incorrectly zeroed initial EE0B/EE1B values are
  /// middlebox-mangling evidence. Once detected, this half-connection uses
  /// conservative ACE-only interpretation and never consumes later options.
  private var accEcnOptionsIgnored = false
  /// Feedback mangling proof: CE bytes advanced while the reconciled CE
  /// packet counter did not. RFC 9768 §3.2.3.2.5 then requires Not-ECT
  /// for the remainder of this half-connection.
  private var ecnCapableSendingDisabled = false
  /// The IP-ECN field that arrived on the SYN/ACK, for the Table 3
  /// handshake encoding on its pure ACK.
  private var synAckMark: IpEcn = .notEct
  private var handshakeAcePending = false
  /// Server side of Table 4: the first pure ACK after promotion carries
  /// the handshake encoding, not a counter. Internal for test inspection.
  var expectHandshakeAce = false
  /// CE experience inferred from the handshake encoding, merged into the
  /// next acknowledgment's control-law feedback.
  private var pendingCeBytes: Int64 = 0
  /// Round delimiting for Prague: the round ends when the acknowledgment
  /// passes the sequence space tip recorded at the last round boundary.
  private var roundSeq: UInt32 = 0
  /// MP_CAPABLE negotiation (RFC 8684 §3.1) when the endpoint asked for
  /// multipath. Silent fallback leaves this nil-effect: no options emit.
  private var multipath: MpHandshake?
  /// Passive-side negotiation when accepted through a multipath listener.
  private var mpPassive: MpResponder?
  /// Validated passive join admission, when this connection is a joined
  /// subflow. Composition reads the peer's backup request and address id
  /// for session bookkeeping; arming stays composition-driven because the
  /// session's IDSNs live above the connection.
  private var mpJoinPassive: MpJoinResponder?
  /// Active MP_JOIN machine when this connection is a new subflow of an
  /// existing session. Mutually exclusive with MP_CAPABLE negotiation.
  private var mpJoin: MpJoinHandshake?
  private enum JoinConfirmation {
    case inactive, proofOwed, confirmed
    case awaiting(deadline: UInt64, interval: UInt64, retries: Int)
  }
  private var joinConfirmation = JoinConfirmation.inactive
  private var joinReplyPending = false
  /// A rejected active MP_JOIN must publish its reset before teardown.
  private var mpJoinRejectPending = false
  /// DSS single-subflow data plane (RFC 8684 §3.3). On the first subflow
  /// connection-level order is the subflow's own order, so mappings are
  /// linear: dsn = idsn + (seq - dataBase). The session scheduler takes
  /// over this arithmetic when MP_JOIN adds subflows — the wire image the
  /// peer sees is identical either way.
  private var mpSendBase: UInt32 = 0, mpRecvBase: UInt32 = 0
  /// Next expected connection position on receive, and the highest the
  /// peer has data-acknowledged on send. Both start at the respective
  /// IDSns once negotiation completes.
  private var mpRecvTip: UInt64 = 0, mpSendAcked: UInt64 = 0
  private var mpPeerFin = false
  /// Connection-level receive plane. On the first subflow its input is
  /// strictly in-order so it is a passthrough, but it is the authoritative
  /// data-ack position and fin state — the session's reordering across
  /// subflows plugs into exactly this object.
  private var mpPlane: MpReceivePlane?
  /// Subflow-sequence-keyed mapping table: the source of truth for DSS
  /// emission. First-subflow mode populates it linearly at first emission;
  /// session mode installs mappings from the scheduler. Retransmissions
  /// look up by sequence — a mapping, once bound, never changes (RFC 8684
  /// §3.3.1 first-copy binding).
  private var mpMappings: [(ssn: UInt32, dsn: UInt64, length: UInt32, fin: Bool)] = []
  /// Session mode: mappings arrive from the scheduler instead of being
  /// derived linearly. Set once by composition before data flows.
  private var mpExternalMappings = false
  /// Outbound infinite-mapping fallback. Pending mappings ride data or FIN
  /// segments until TCP acknowledgment proves one carrier arrived; active
  /// means MPTCP signaling has ended for the remainder of the connection.
  private enum MpInfiniteSend {
    case pending(dsn: UInt64, subflowSequence: UInt32)
    case signaled(dsn: UInt64, subflowSequence: UInt32, carrierEnd: UInt32)
    case active
  }
  private var mpInfiniteSend: MpInfiniteSend?
  /// Inbound infinite-mapping anchor, translated to absolute subflow TCP
  /// sequence space. Later plain-TCP payload synthesizes linear mapping
  /// events from this single wire fact.
  private var mpInfiniteReceive: (ssn: UInt32, dsn: UInt64)?
  private var mpInfiniteFallbackNoticed = false
  /// Inbound mapping events for the session's receive plane, drained by
  /// composition after input(). Only collected in session mode — the
  /// first-subflow linear plane handles everything internally.
  private var mpInbound: [(dsn: UInt64, ssn: UInt32, length: UInt16, fin: Bool)] = []
  /// A finite inbound mapping whose payload spans several contiguous TCP
  /// segments. Payload copies are bounded by the 16-bit wire length and
  /// retained only until the checksum can be validated; no byte enters the
  /// session plane before the whole mapping proves intact.
  private var mpSpanInbound:
    (startSsn: UInt32, dsn: UInt64, ssn: UInt32, length: UInt16, fin: Bool,
      checksum: UInt16?, validatePath: Bool)?
  /// Session-plane acknowledgment position overriding the connection's
  /// own when the session reassembles across subflows.
  private var mpDataAckOverride: UInt64?
  /// Inbound MP_TCPRST events: the peer tore this subflow down at the
  /// multipath level. Composition drains and treats the subflow as failed
  /// — data on it unbinds back to the schedulable set per RFC 8684 §3.6.
  private var mpTcpRstEvents: [(transient: Bool, reason: UInt8)] = []
  /// Inbound control options beyond DSS and handshake subtypes: ADD_ADDR,
  /// REMOVE_ADDR, MP_PRIO, MP_FAIL, MP_FASTCLOSE. Bodies exactly as wired,
  /// subtype-tagged; session composition decodes and decides policy.
  private var mpControlEvents: [(subtype: UInt8, body: [UInt8])] = []
  private var mpSendIdsn: UInt64 = 0, mpRecvIdsn: UInt64 = 0
  private var mpChecksum = false
  /// The negotiated MP_CAPABLE ACK option is owed once, on the first pure
  /// ACK after the handshake completes.
  private var mpAckOwed = false
  private struct EmptyCloseProof {
    let started: UInt64
    var deadline: UInt64
    var interval: UInt64
    var retries: Int
    var probePending: Bool
  }
  private var emptyCloseProof: EmptyCloseProof?
  /// Supply a private per-connection timestamp offset to offer timestamps.
  public init?(
    path: TcpPath, initialSequence: UInt32, receiveBytes: Int, retries: Int = 5,
    timestampOffset: UInt32? = nil, control: TcpControlLaw = .bbr,
    multipathKey: UInt64? = nil, multipathRequireChecksum: Bool = false,
    multipathJoin: MpJoinHandshake? = nil
  ) {
    guard multipathKey == nil || multipathJoin == nil, !multipathRequireChecksum || multipathKey != nil,
      (1...1_048_576).contains(receiveBytes), (1...12).contains(retries),
      let window = TcpReceiveWindow(next: 0, capacity: receiveBytes, sackNegotiated: false)
    else { return nil }
    if control == .prague { prague = PragueControl(initialCwndSegments: 2) }
    if control == .bbr { bbr = BbrControl(mss: max(1, path.mss)) }
    if let multipathKey {
      multipath = MpHandshake(key: multipathKey, requireChecksum: multipathRequireChecksum)
    }
    mpJoin = multipathJoin
    mpSendBase = initialSequence &+ 1
    roundSeq = initialSequence
    self.path = path
    next = initialSequence
    una = initialSequence
    capacity = receiveBytes
    retryLimit = retries
    self.timestampOffset = timestampOffset
    offeredShift = tcpWindowShift(receiveBytes)
    rx = window
    // RFC 5681 initial window of two segments is the conservative floor the
    // law supports; loss reduces it from there.
    cubic = CubicControl(initialSegments: 2)!
  }
  // Called only after the bounded listener validates the third handshake
  // segment. No full-sized receive buffer is allocated for the initial SYN.
  init?(
    accepted path: TcpPath, localNext: UInt32, peer: TcpPeerSyn, capacity: Int,
    timestampOffset: UInt32?, now: UInt64, control: TcpControlLaw = .bbr,
    multipathResponder: MpResponder? = nil,
    multipathJoinResponder: MpJoinResponder? = nil,
    earlySynReceived: Bool = false
  ) {
    mpPassive = multipathResponder
    mpJoinPassive = multipathJoinResponder
    mpSendBase = localNext
    mpRecvBase = peer.sequence &+ 1 &+ UInt32(peer.fastOpenAcceptedBytes)
    if control == .prague { prague = PragueControl(initialCwndSegments: 2) }
    if control == .bbr { bbr = BbrControl(mss: max(1, path.mss)) }
    roundSeq = localNext
    // Server side of Table 2: an AccECN SYN (1,1,1) answered in kind puts
    // both half-connections in AccECN mode. CE on the SYN never counts
    // toward r.cep — it is fed back reliably in the SYN/ACK itself.
    if control == .prague, peer.ace == 0b111 {
      accurate = true
      expectHandshakeAce = true
    }
    guard
      let window = TcpReceiveWindow(
        next: peer.sequence &+ 1,
        capacity: peer.scale == nil ? min(65535, capacity) : capacity, sackNegotiated: peer.sack,
        swsMss: min(Int(peer.mss ?? UInt16(path.ip == 20 ? 536 : 1220)), path.mss))
    else { return nil }
    self.path = path
    self.capacity = capacity
    self.timestampOffset = timestampOffset
    retryLimit = 5
    offeredShift = tcpWindowShift(capacity)
    rx = window
    una = earlySynReceived ? localNext &- 1 : localNext
    next = localNext
    lastAckSent = peer.sequence &+ 1
    wl1 = peer.sequence
    wl2 = localNext
    peerMss = Int(peer.mss ?? (path.ip == 20 ? 536 : 1220))
    peerWindow = Int(peer.window)
    maxPeerWindow = peerWindow
    if let s = peer.scale {
      sendShift = s
      receiveShift = offeredShift
    }
    recent = timestampOffset == nil ? nil : peer.timestamp
    recentAt = now
    state = earlySynReceived ? .synReceived : .established
    if !earlySynReceived, multipathJoinResponder?.outcome == .joined {
      joinReplyPending = true
      ackPending = true
    }
    clock = now
    lastInput = now
    cubic = CubicControl(initialSegments: 2)!
    if peer.fastOpenAcceptedBytes > 0 {
      rx.acceptInitialContiguous(Array(peer.payload.prefix(peer.fastOpenAcceptedBytes)))
      fastOpenReceiveRemaining = peer.fastOpenAcceptedBytes
    }
    lastAckSent = rx.acknowledgement.next
    if earlySynReceived {
      crossed = peer
      var synAck = Flight(
        sequence: una, data: [], flags: 18, deadline: tcpLater(now, rto), first: now,
        lastSent: now, stamp: localTimestamp)
      synAck.deliveredAtFirst = deliveredTotal
      flights.append(synAck)
    } else {
      armPassiveMultipath()
    }
  }
  public var readable: Int { state == .reset || state == .timedOut ? 0 : rx.readable }
  public var endOfInput: Bool { readShut || rx.atEnd }
  var inputFinished: Bool { readShut || rx.finished }
  var inputLimit: Int { rx.capacity }
  func peek(upTo: Int, copy: (ArraySlice<UInt8>) -> Void) -> Int {
    guard state != .reset, state != .timedOut else { return 0 }
    return rx.peek(upTo: upTo, copy: copy)
  }
  public var unacknowledged: UInt32 { next &- una }
  /// Last serialized transport event time, for session control retries.
  var serviceClock: UInt64 { clock }
  var removalProbeInterval: UInt64 { rto }
  /// RFC 7413 server Fast Open: a cookie-validated passive connection may
  /// send response data before the final ACK. Ordinary simultaneous-open
  /// SYN-RECEIVED state does not gain this permission.
  private var fastOpenServerDataAllowed: Bool {
    state == .synReceived && (crossed?.fastOpenAcceptedBytes ?? 0) > 0
  }
  /// Endpoint sends may enter the TCP output plane in synchronized states,
  /// plus the RFC 7413 cookie-validated server Fast Open case before the
  /// final ACK. SYN-RECEIVED without Fast Open data remains unwritable.
  var outputStateAllowed: Bool {
    state == .established || state == .closeWait || fastOpenServerDataAllowed
  }
  /// Bytes a write() would accept right now: zero when corked, shut, or
  /// the congestion/peer windows close. Session composition sizes chunk
  /// assignments by this so writes always consume their full slice —
  /// partial writes corrupt DSS mapping bindings.
  public var writableBytes: Int {
    guard joinCanSend, !mpJoinRejectPending, !multipathProtocolResetPending, emptyCloseProof == nil,
      !writeShut, output.isEmpty,
      outputStateAllowed,
      deferred == nil, !retransmitNeeded
    else { return 0 }
    let payload = tcpSegmentationActive ? tcpSegmentationPayloadLimit : outputLimit
    return nagleEmission(max(0, min(sendAllowance, payload, sendBufferRemaining)))
  }
  /// Bytes a buffered endpoint write can accept into kernel ownership right
  /// now. Unlike `writableBytes` this is not a one-shot transmission size:
  /// Nagle or congestion may keep already accepted bytes in `output`, while
  /// the application-facing send buffer can continue to admit memory up to
  /// its configured occupancy budget.
  var bufferedWritableBytes: Int { outputRoom }
  /// One byte can be retained for a zero-window probe without publishing
  /// it yet. The ordinary persist timer owns subsequent retransmissions.
  var canQueuePersistByte: Bool {
    joinCanSend && !mpJoinRejectPending && !multipathProtocolResetPending && emptyCloseProof == nil
      && !writeShut && output.isEmpty && outputStateAllowed
      && deferred == nil && flights.isEmpty && !retransmitNeeded && peerWindow == 0 && outputLimit > 0
      && sendBufferRemaining > 0
  }
  private mutating func clearDelayedAck() {
    delayedAckPending = false
    ackNotBefore = nil
    delayedAckSegments = 0
  }

  /// An event that protocol correctness requires be acknowledged now:
  /// loss evidence, a window update, FIN, a challenge response, or control
  /// state. Immediate acknowledgment also cancels any lone-segment delay.
  private mutating func acknowledgeImmediately() {
    ackPending = true
    clearDelayedAck()
  }

  /// One contiguous payload segment under RFC 1122's delayed-ACK rule. The
  /// first segment may wait for the composition's bounded delay; the second
  /// contiguous segment must be acknowledged without waiting longer. Small
  /// segments count too — that is stricter than the full-segment minimum and
  /// keeps interactive streams from depending on sender sizing.
  private mutating func acknowledgeDelayedSegment(at now: UInt64, segments: Int = 1) {
    ackPending = true
    guard delayedAcknowledgementDelay > 0 else {
      clearDelayedAck()
      return
    }
    delayedAckPending = true
    // A receive-coalesced train is the run of segments the peer sent, so
    // it alone can reach the every-second-segment rule.
    delayedAckSegments += max(1, segments)
    if delayedAckSegments >= 2 {
      // The second segment is due now, but it remains a delayed-ACK
      // obligation so a data reply can still piggyback and cancel it.
      ackNotBefore = nil
    } else if ackNotBefore == nil {
      ackNotBefore = tcpLater(now, delayedAcknowledgementDelay)
    }
  }

  /// The earliest time at which pump() can produce new work, for the
  /// composition runtime's timer registry. Deliberately conservative: a
  /// spurious early wakeup costs one idempotent pump, a missed deadline
  /// stalls the connection, so anything uncertain is included. Immediate
  /// work (output drain, pending ACK) is not a deadline — the runtime pumps
  /// on the events that create it.
  public var nextDeadline: UInt64? {
    var best: UInt64?
    func consider(_ t: UInt64?) {
      guard let t else { return }
      if best == nil || t < best! { best = t }
    }
    if state == .timeWait { consider(expires) }
    if ackPending, let due = ackNotBefore { consider(due) }
    if ackPending && ackRetryPending { consider(clock) }
    if mpJoinRejectPending || multipathProtocolResetPending { consider(clock) }
    if joinReplyPending { consider(clock) }
    consider(emptyCloseProof?.deadline)
    if let proof = emptyCloseProof, let timeout = userTimeout {
      consider(tcpLater(proof.started, timeout))
    }
    switch joinConfirmation {
    case .proofOwed: consider(clock)
    case .awaiting(let deadline, _, _): consider(deadline)
    case .inactive, .confirmed: break
    }
    if persist == nil, let f = flights.first { consider(f.deadline) }
    consider(persist?.deadline)
    if persist == nil { consider(probeDeadline) }
    consider(corkUntil)
    if !output.isEmpty { consider(senderSwsOverrideDeadline) }
    if let ka = keepalive, ka.count > 0, ka.interval > 0,
      state == .established || state == .closeWait
    {
      consider(keepaliveProbeDue ?? tcpLater(lastInput, ka.idle))
    }
    return best
  }
  /// Sequence a keep-alive probe carries: one octet below SND.UNA (RFC 1122
  /// §4.2.3.6). Internal; tests and composition verification use it.
  var unaMinusOne: UInt32 { una &- 1 }
  /// Policy revocation or interface removal cancels the connection locally.
  /// Set when the abort reason was an ICMP hard error in SYN-SENT —
  /// connect completion maps it to Unreachable rather than Refused.
  public private(set) var unreachableAbort = false

  /// Active close abort: emit one RST at the current send sequence when the
  /// state is live, then drop all local retransmission state. Emission failure
  /// is ordinary network loss; the local connection cannot remain half-owned.
  @discardableResult
  public mutating func reset(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      guard stamp(now) else { return false }
      _ = publish(next, 0x04, [], emit)
      abort()
      return true
    }
  }

  public mutating func abort(unreachable: Bool = false) {
    unreachableAbort = unreachableAbort || unreachable
    output.removeAll()
    if deferred?.reference != nil { deferred = nil }
    releaseAllReferences()
    corkUntil = nil
    senderSwsOverrideDeadline = nil
    senderSwsExactOverrideDeadline = nil
    flights.removeAll()
    crossed = nil
    deferred = nil
    persist = nil
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    mpJoinRejectPending = false
    multipathProtocolResetPending = false
    joinConfirmation = .inactive
    joinReplyPending = false
    emptyCloseProof = nil
    una = next
    state = .reset
  }
  private mutating func stamp(_ now: UInt64) -> Bool {
    guard now >= clock else { return false }
    clock = now
    return true
  }
  /// The ACE field for the next outgoing segment with SYN=0: the handshake
  /// encoding while it is owed, the receiver counter afterwards. Only
  /// consulted in AccECN mode.
  private func aceBits() -> UInt8 {
    handshakeAcePending ? accEcnHandshakeAce(synAckMark) : ecnRx.ace
  }
  private mutating func validateInitialAccEcnOption(_ option: AccEcnOption?) {
    guard let option else { return }
    if option.e0b == 0 || option.e1b == 0 { accEcnOptionsIgnored = true }
  }
  private func synBaseOptions() -> [UInt8] {
    var options = tcpSynOptions(
      path, sack: true, shift: offeredShift, timestamp: localTimestamp, echo: 0)
    if let multipath, multipath.outcome == .proposed {
      let body = multipath.synOptionBody()
      options += [30, UInt8(2 + body.count)] + body
    }
    if let mpJoin, mpJoin.outcome == .proposed {
      let body = mpJoin.synOptionBody()
      options += [30, UInt8(2 + body.count)] + body
    }
    return options
  }
  private func fastOpenSynOption() -> [UInt8]? {
    switch fastOpenStart {
    case .disabled: return nil
    case .requestCookie: return tcpFastOpenOption(cookie: nil)
    case .cookie(let cookie): return tcpFastOpenOption(cookie: cookie)
    }
  }
  /// The initiator's first data retransmits the MP_CAPABLE proof until a
  /// valid Data ACK confirms that the peer received it.
  private var needsFirstCapableData: Bool {
    multipath != nil && mpSendIdsn != 0 && !mpCapableConfirmed && mpInfiniteSend == nil
  }
  var needsInitialCapableData: Bool { needsFirstCapableData && next == mpSendBase }
  private func firstCapableData(seq: UInt32, data: [UInt8]) -> [UInt8]? {
    guard mpInfiniteSend == nil, needsFirstCapableData, seq == mpSendBase, !data.isEmpty,
      data.count <= Int(UInt16.max), let multipath
    else { return nil }
    var covered = data
    var coveredLength = data.count
    if let mapping = mpMappings.first(where: { $0.ssn == seq }) {
      guard mapping.dsn == mpSendIdsn &+ 1, !mapping.fin else { return nil }
      coveredLength = Int(mapping.length)
      if coveredLength != data.count {
        guard let original = flights.first(where: { $0.sequence == seq }),
          original.data.count == coveredLength
        else { return nil }
        covered = original.data
      }
    } else if mpExternalMappings {
      return nil
    }
    guard coveredLength <= Int(UInt16.max) else { return nil }
    let length = UInt16(coveredLength)
    let sum = mpChecksum
      ? mpDssChecksum(dsn: mpSendIdsn &+ 1, subflowSequence: 1, dataLevelLength: length, payload: covered)
      : nil
    return multipath.firstDataOptionBody(length: length, checksum: sum)
  }
  private mutating func packet(
    _ seq: UInt32, _ flags: UInt8, _ data: [UInt8], omitFastOpen: Bool = false,
    joinProof: Bool = false, capableProof: Bool = false, segmentedChecksumSeed: Bool = false,
    referencedBytes: Int = 0
  ) -> [UInt8] {
    // Payload length on the wire: owned bytes that follow the header here,
    // or a source range the publisher attaches.
    let payloadBytes = data.count + referencedBytes
    let noPayload = payloadBytes == 0
    if flags == 18, let peer = crossed {
      return peer.reply(
        path: path, sequence: seq, capacity: capacity, stamp: localTimestamp,
        accurate: accurate,
        mpBody: mpPassive?.synAckOptionBody() ?? mpJoinPassive?.synAckOptionBody(),
        omitFastOpen: true, omitAccEcn: true)
    }
    if flags == 2 {
      // SYN: AccECN-capable openers request with (AE,CWR,ECE) = (1,1,1).
      let ecnFlags: UInt8 = prague != nil ? TcpEcnBit.cwr | TcpEcnBit.ece : 0
      var options = synBaseOptions()
      if !omitFastOpen, let fastOpen = fastOpenSynOption() { options += fastOpen }
      return path.encode(
        seq, 0, 2 | ecnFlags, UInt32(min(65535, capacity)), options, data, ae: prague != nil)
    }
    let ack = rx.acknowledgement
    let ts = recent.map { tcpTimestamp(localTimestamp, echo: $0) } ?? []
    // In a hardware-segmented superframe the payload length does not consume
    // one segment's option space: the interface replicates the header with
    // every emitted segment. Measure option room against one logical segment,
    // never against the concatenated payload, and clamp rather than letting a
    // negative length become a large bit-masked option budget.
    let segmentReference = segmentedChecksumSeed ? max(0, outputLimit) : payloadBytes
    let room = max(0, min(40, (noPayload ? path.mss : effectiveMss) - segmentReference))
    var opts = ts + ack.sackOption(available: (room & ~3) - ts.count)
    // Congestion feedback has priority over optional signaling after loss
    // feedback. A full three-field option is always used: truncation is an
    // option-space optimization, never a wire requirement.
    let optionLimit = min(40, room & ~3)
    let probeOwed = !accEcnInitialSent || (accEcnDataProbePending && !noPayload)
    let dataEnd = seq &+ UInt32(payloadBytes)
    let probeRetransmission =
      accEcnProbeDataRange.map { range in
        delta(seq, range.end) < 0 && delta(dataEnd, range.start) > 0
      } ?? false
    if accurate, !probeRetransmission, let acc = ecnRxBytes.option(force: probeOwed),
      opts.count + acc.count <= optionLimit
    {
      opts += acc
      ecnRxBytes.noteOptionSent()
      accEcnInitialSent = true
      if accEcnDataProbePending, !noPayload {
        accEcnProbeDataRange = (start: seq, end: dataEnd)
        accEcnDataProbePending = false
      }
    }
    // Repeat the negotiated keys on pure ACKs while their delivery is
    // unconfirmed, including the response to a retransmitted SYN/ACK.
    if let body = firstCapableData(seq: seq, data: data) {
      if opts.count + body.count + 2 > min(40, room & ~3) { opts = ts }
      opts += [30, UInt8(2 + body.count)] + body
    } else if mpInfiniteSend == nil,
      (mpAckOwed || capableProof || (needsInitialCapableData && seq == next)),
      noPayload, flags & 0x3f == 16,
      let body = multipath?.ackOptionBody()
    {
      if opts.count + body.count + 2 > min(40, room & ~3) { opts = ts }
      opts += [30, UInt8(2 + body.count)] + body
    } else if (joinProofOwed || joinProof), noPayload, flags & 0x3f == 16,
      let body = mpJoin?.ackOptionBody()
    {
      opts += [30, UInt8(2 + body.count)] + body
    } else if mpSendIdsn != 0, flags & 2 == 0,
      let dss = dssBytes(seq: seq, payloadBytes: payloadBytes, fin: flags & 1 != 0, payload: data)
    {
      // DSS is mandatory for session data; discard optional SACK blocks
      // rather than sending an oversized packet or omitting the mapping.
      let optionLimit = min(40, room & ~3)
      if opts.count + dss.count > optionLimit { opts = ts }
      if opts.count + dss.count <= optionLimit { opts += dss }
    }
    // Post-handshake: ACE rides every segment in AccECN mode, and L4S data
    // leaves as ECT(1). Pure control segments carry the field too — CE
    // counts them on the way in, so they must be marked on the way out.
    let ace = accurate ? aceBits() : 0
    let ecnFlags: UInt8 = accurate ? (ace & 2 != 0 ? TcpEcnBit.cwr : 0) | (ace & 1 != 0 ? TcpEcnBit.ece : 0) : 0
    return path.encode(
      seq, ack.next, flags | ecnFlags, min(65535, ack.window >> receiveShift), opts, data,
      ae: accurate && ace & 4 != 0, mark: accurate && !ecnCapableSendingDisabled ? .ect1 : nil,
      segmentedChecksumSeed: segmentedChecksumSeed, referencedBytes: referencedBytes)
  }
  /// Fix the data-plane constants once negotiation completed. Idempotent.
  private mutating func armMultipath() {
    let outcome = multipath?.outcome ?? mpPassive?.outcome
    guard case .capable(let checksum) = outcome else { return }
    guard mpSendIdsn == 0 else { return }
    let localIdsn = multipath?.localIdsn ?? mpPassive?.localIdsn
    let peerIdsn = multipath?.peerIdsn ?? mpPassive?.peerIdsn
    guard let localIdsn, let peerIdsn else { return }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpReceivePlane(idsn: peerIdsn &+ 1)
  }
  /// Passive arming runs in the accepted init, not at establish — accepted
  /// connections are born established and never pass through it. The
  /// responder validated the third ACK before admission, so the outcome
  /// is already final here.
  private mutating func armPassiveMultipath() {
    guard let mpPassive, case .capable(let checksum) = mpPassive.outcome,
      mpSendIdsn == 0, let localIdsn = mpPassive.localIdsn, let peerIdsn = mpPassive.peerIdsn
    else { return }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpReceivePlane(idsn: peerIdsn &+ 1)
  }
  /// Connection-level sequence of a subflow position, linear on the first
  /// subflow. nil when not capable.
  private func mpDsn(forSubflowSeq seq: UInt32) -> UInt64? {
    guard mpSendIdsn != 0 else { return nil }
    let low = UInt32(truncatingIfNeeded: mpSendIdsn &+ 1 &+ UInt64(seq &- mpSendBase))
    return expandDss32(UInt64(low), reference: mpSendAcked)
  }
  /// The DSS option bytes for an outgoing segment: mapping when it carries
  /// payload, always the current data acknowledgment. nil when the data
  /// plane is not armed. Infinite fallback supersedes finite table entries:
  /// its zero-length mapping covers the remainder of the subflow, repeats
  /// until one carrier is TCP-acknowledged, and then all DSS emission ends.
  private func dssBytes(seq: UInt32, payloadBytes: Int, fin: Bool = false, payload: [UInt8] = []) -> [UInt8]? {
    guard mpSendIdsn != 0 else { return nil }
    let ackNow = mpDataAckOverride ?? mpRecvTip
    if mpInfiniteSend != nil {
      if case .active = mpInfiniteSend { return nil }
      guard payloadBytes > 0 || fin else { return nil }
      let infiniteDsn: UInt64
      let infiniteSsn: UInt32
      switch mpInfiniteSend {
      case .pending(let dsn, let ssn), .signaled(let dsn, let ssn, _):
        infiniteDsn = dsn
        infiniteSsn = ssn
      case .active, nil:
        return nil
      }
      // RFC 8684 §3.3.1: length zero is the reserved infinite mapping and
      // its checksum field, when present, is zero rather than computed.
      // Once the peer has fallen back too, Data ACK generation stops here.
      let dss = DssOption(
        dataAck: mpInfiniteReceive == nil ? ackNow : nil,
        dataSequence: infiniteDsn, subflowSequence: infiniteSsn,
        dataLevelLength: 0, checksum: mpChecksum ? 0 : nil, dataFin: false)
      let ack64 = ackNow > UInt64(UInt32.max)
      let dsn64 = infiniteDsn > UInt64(UInt32.max)
      let body = dss.encode(ack64: ack64, dsn64: dsn64)
      return [30, UInt8(2 + body.count)] + body
    }
    // The table is authoritative: first-subflow entries are linear because
    // start() made them so, not because the wire format cares.
    let entry = mpMappings.first { $0.ssn == seq }
    // Session mode never guesses: no table entry means no mapping — but
    // the data acknowledgment rides regardless. The table entry is
    // authoritative for length and fin when present: a DATA_FIN riding
    // a data chunk is the entry's truth, not the segment's TCP flags —
    // write() emits data frames without the FIN flag even when the chunk
    // carries the connection-level fin.
    let insidePublishedMapping =
      entry == nil
      && mpMappings.contains {
        let offset = delta(seq, $0.ssn)
        return offset > 0 && offset < Int($0.length)
      }
    let mapping = (payloadBytes > 0 || fin) && !(mpExternalMappings && entry == nil)
      && !insidePublishedMapping
    let dsn = entry?.dsn ?? (mapping ? mpDsn(forSubflowSeq: seq) : nil)
    let length = entry.map { Int($0.length) } ?? (payloadBytes + (fin ? 1 : 0))
    let dataFin = entry?.fin ?? fin
    // DSS subflow sequence numbers are relative to the subflow SYN, not
    // the absolute TCP sequence numbers kept in the retransmission table.
    let relativeSeq: UInt32 =
      mapping && dataFin && length == 1 && payloadBytes == 0 ? 0 : seq &- mpSendBase &+ 1
    // RFC 8684 §3.3.1: when negotiated, every mapping carries the checksum
    // of its pseudo-header and whole covered payload. A persist probe or
    // other partial retransmission repeats the immutable full mapping; its
    // checksum therefore comes from the original flight bytes, not from the
    // partial payload carried by this segment.
    var checksumPayload = payload
    if mapping, let entry, payloadBytes < length - (entry.fin ? 1 : 0),
      let original = flights.first(where: { $0.sequence == seq }),
      original.data.count == length - (entry.fin ? 1 : 0)
    {
      checksumPayload = original.data
    }
    let checksum: UInt16? =
      mpChecksum && mapping
      ? mpDssChecksum(
        dsn: dsn ?? 0, subflowSequence: relativeSeq, dataLevelLength: UInt16(length),
        payload: checksumPayload)
      : nil
    let dss = DssOption(
      dataAck: ackNow,
      dataSequence: mapping ? dsn : nil,
      subflowSequence: mapping ? relativeSeq : nil,
      dataLevelLength: mapping ? UInt16(length) : nil,
      checksum: checksum, dataFin: mapping ? dataFin : false)
    // 64-bit widths once either space outgrows 32 bits; 32-bit otherwise.
    let ack64 = ackNow > UInt64(UInt32.max)
    let dsn64 = (dsn ?? 0) > UInt64(UInt32.max)
    let body = dss.encode(ack64: ack64, dsn64: dsn64)
    return [30, UInt8(2 + body.count)] + body
  }
  /// Parse and apply the peer's DSS: advance our send acknowledgment and
  /// validate the receive mapping's linearity. False on a wire violation
  /// the connection cannot continue — composition treats it as fallback
  /// input, never a reset (RFC 8684 leaves the fallback decision open;
  /// continuing as plain TCP on the same subflow is the safe reading for
  /// the first-subflow case).
  /// Widen a 32-bit wire value against a reference position: the high bits
  /// of the reference complete it, wrapping at the half-space boundary as
  /// in TCP sequence arithmetic.
  private func expandDss32(_ wire: UInt64, reference: UInt64) -> UInt64 {
    var v = (reference & ~UInt64(0xffff_ffff)) | (wire & 0xffff_ffff)
    if v > reference, v - reference > 0x8000_0000 { v = v &- 0x1_0000_0000 }
    else if reference > v, reference - v > 0x8000_0000 { v = v &+ 0x1_0000_0000 }
    return v
  }
  private func advanceDsn(_ dsn: UInt64, by offset: Int) -> UInt64 {
    offset >= 0 ? dsn &+ UInt64(offset) : dsn &- UInt64(-offset)
  }
  /// Convert newly contiguous plain-TCP sequence space after an infinite
  /// mapping into the session plane's mapping-event shape. `before` is the
  /// cumulative subflow receive position before TCP ingestion; afterward,
  /// the advancement may include bytes that arrived out of order earlier and
  /// were unlocked by this segment. A newly contiguous TCP FIN becomes
  /// connection-level end-of-stream because fallback restores regular TCP
  /// close semantics.
  private mutating func appendInfiniteInboundContiguous(before: UInt32, finishedBefore: Bool) {
    guard let anchor = mpInfiniteReceive else { return }
    let acknowledgment = rx.acknowledgement
    let advancement = delta(acknowledgment.next, before)
    guard advancement > 0 else { return }
    let fin = acknowledgment.finished && !finishedBefore
    let payloadBytes = advancement - (fin ? 1 : 0)
    guard payloadBytes >= 0 else { return }
    guard payloadBytes > 0 || fin else { return }
    // Mapping-event lengths are 16-bit. A hole fill may unlock far more
    // than one wire chunk, so split the linear range; only the final event
    // carries the FIN mark.
    var sequence = before
    var dsn = advanceDsn(anchor.dsn, by: delta(before, anchor.ssn))
    var left = payloadBytes
    while left > 0 {
      let n = min(left, Int(UInt16.max) - 1)
      let final = left == n && fin
      mpInbound.append(
        (dsn: dsn, ssn: sequence &- mpRecvBase &+ 1,
          length: UInt16(n + (final ? 1 : 0)), fin: final))
      sequence = sequence &+ UInt32(n)
      dsn = dsn &+ UInt64(n)
      left -= n
    }
    if payloadBytes == 0, fin {
      mpInbound.append(
        (dsn: dsn, ssn: sequence &- mpRecvBase &+ 1, length: 1, fin: true))
    }
  }
  /// Complete a spanning finite mapping once the TCP receive window holds
  /// its whole payload contiguously. Bytes remain unread until this point:
  /// validating only a prefix could expose data the mapping checksum later
  /// condemns. The first contiguous byte must be the mapping start; pipe
  /// input drains prior mappings before later input arrives.
  private mutating func completeSpanningInbound() {
    guard let span = mpSpanInbound else { return }
    let payloadLength = max(0, Int(span.length) - (span.fin ? 1 : 0))
    guard payloadLength > 0, delta(span.startSsn, rx.firstSequence) == 0,
      rx.readable >= payloadLength
    else { return }
    var bytes: [UInt8] = []
    _ = rx.peek(upTo: payloadLength) { bytes.append(contentsOf: $0) }
    guard bytes.count == payloadLength else { return }
    var intact = true
    if mpChecksum, let wired = span.checksum {
      intact = wired == mpDssChecksum(
        dsn: span.dsn, subflowSequence: span.ssn,
        dataLevelLength: span.length, payload: bytes)
    }
    if intact {
      mpInbound.append((dsn: span.dsn, ssn: span.ssn, length: span.length, fin: span.fin))
      if span.validatePath { multipathDssValidated = true }
    } else {
      mpChecksumFailures.append(span.dsn)
      mpChecksumFailed = true
    }
    mpSpanInbound = nil
  }
  private mutating func inputDss(_ p: TcpSegment) {
    guard mpSendIdsn != 0 else { return }
    if let rst = p.options.multipath.first(where: { $0.subtype == 8 }),
      let decoded = MpTcpRst.decode(rst.body)
    {
      mpTcpRstEvents.append((transient: decoded.transient, reason: decoded.reason))
    }
    for opt in p.options.multipath where [3, 4, 5, 6, 7].contains(opt.subtype) {
      mpControlEvents.append((subtype: opt.subtype, body: Array(opt.body)))
    }
    if mpSpanInbound != nil {
      // A new finite mapping cannot begin before the prior span completes:
      // the wire's sequence-space binding would be ambiguous. ACK-only DSS
      // remains ordinary reverse-direction signaling, and the reserved
      // infinite mapping is the fallback escape that may supersede the span.
      if let option = p.options.multipath.first(where: { $0.subtype == 2 }) {
        guard let dss = DssOption.decode(option.body, checksumNegotiated: mpChecksum)
        else {
          mpSegmentRejected = true
          mpSpanInbound = nil
          return
        }
        if let dsn = dss.dataSequence, let ssn = dss.subflowSequence,
          let length = dss.dataLevelLength, length != 0, let span = mpSpanInbound
        {
          // TCP retransmission may repeat the original immutable mapping
          // while the span is still incomplete. That repeat is the same wire
          // fact, not a competing mapping; TCP reassembly owns the duplicate
          // payload bytes. Any different finite mapping remains ambiguous.
          let flags = option.body.count > 1 ? option.body[option.body.index(option.body.startIndex, offsetBy: 1)] : 0
          let fullDsn = flags & DssOption.flagDsn64 != 0
            ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
          let payloadLength = max(0, Int(length) - (dss.dataFin ? 1 : 0))
          let start = mpRecvBase &+ ssn &- 1
          let offset = delta(p.sequence, start)
          if fullDsn == span.dsn, ssn == span.ssn, length == span.length,
            dss.dataFin == span.fin, dss.checksum == span.checksum,
            start == span.startSsn, offset >= 0, offset < payloadLength
          {
            return
          }
          mpSegmentRejected = true
          mpSpanInbound = nil
          return
        }
        if dss.dataSequence != nil {
          guard dss.dataLevelLength == 0 else {
            mpSegmentRejected = true
            mpSpanInbound = nil
            return
          }
          mpSpanInbound = nil
        }
      } else {
        // Continuation bytes are reassembled from the TCP receive window
        // after in-order ingestion below, so out-of-order fragments held by
        // TCP complete when their hole fills.
        return
      }
    }
    // After the peer's infinite mapping, ordinary DSS processing is over:
    // Data ACKs are no longer meaningful and the linear anchor alone maps
    // the plain-TCP remainder. Control options above still surface because
    // a reordered reverse MP_FAIL may complete the fallback exchange.
    if mpInfiniteReceive != nil { return }
    let dss: DssOption
    let flags: UInt8
    let initialCapable: Bool
    if let mp = p.options.multipath.first(where: { $0.subtype == 2 }) {
      guard let decoded = DssOption.decode(mp.body, checksumNegotiated: mpChecksum) else {
        if let wrong = DssOption.decode(mp.body, checksumNegotiated: !mpChecksum),
          wrong.dataSequence != nil
        {
          multipathProtocolResetPending = true
        }
        return
      }
      dss = decoded
      flags = mp.body.count > 1 ? mp.body[mp.body.index(mp.body.startIndex, offsetBy: 1)] : 0
      initialCapable = false
    } else if let option = p.options.multipath.first(where: { $0.subtype == 0 }),
      !p.payload.isEmpty
    {
      guard let capable = MpCapable.decode(option.body),
        mpPassive?.verifiesRepeatedAck(capable) == true,
        let length = capable.dataLevelLength
      else {
        mpSegmentRejected = true
        return
      }
      guard (capable.dataChecksum != nil) == mpChecksum else {
        multipathProtocolResetPending = true
        return
      }
      // A first-data mapping may span TCP segments just like a DSS mapping.
      // The first fragment must start the mapping and never overrun it; the
      // spanning accumulator below owns validation until the suffix arrives.
      guard p.sequence == mpRecvBase, p.payload.count <= Int(length),
        Int(length) <= Int(rx.acknowledgement.window)
      else {
        mpSegmentRejected = true
        return
      }
      dss = DssOption(
        dataAck: nil, dataSequence: mpRecvIdsn &+ 1, subflowSequence: 1,
        dataLevelLength: length, checksum: capable.dataChecksum, dataFin: false)
      flags = DssOption.flagDsn64
      initialCapable = true
    } else {
      return
    }
    let standaloneFin = dss.dataFin && dss.dataLevelLength == 1 && p.payload.isEmpty
    if standaloneFin && dss.subflowSequence != 0 {
      mpSegmentRejected = true
      return
    }
    // RFC 8684 §3.3.1: a checksum mismatch means middlebox corruption —
    // the mapping must not ingest, and the failure surfaces for the
    // session's fallback machine. The peer never gets a data ack for
    // corrupt space, so honest peers retransmit; the MP_FAIL decision
    // itself is the integrity machine's.
    if mpChecksum, let dsn = dss.dataSequence, let ssn = dss.subflowSequence,
      let length = dss.dataLevelLength, length != 0, let wired = dss.checksum
    {
      let payloadLength = max(0, Int(length) - (dss.dataFin ? 1 : 0))
      // A spanning mapping cannot be validated yet. Its accumulator below
      // performs exactly this check once the final contiguous byte arrives.
      if payloadLength <= p.payload.count {
        let fullDsn =
          flags & DssOption.flagDsn64 != 0
          ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
        let expect = mpDssChecksum(
          dsn: fullDsn, subflowSequence: ssn, dataLevelLength: length,
          payload: Array(p.payload.prefix(payloadLength)))
        if wired != expect {
          mpChecksumFailures.append(fullDsn)
          mpChecksumFailed = true
          return
        }
      }
    }
    // Widths come from the flags octet; 32-bit values widen against the
    // positions they acknowledge or map.
    if let ack = dss.dataAck {
      let full = flags & DssOption.flagAck64 != 0 ? ack : expandDss32(ack, reference: mpSendAcked)
      if mpExternalMappings {
        mpDataAckCandidates.append(full)
      } else if Int64(bitPattern: full &- mpSendAcked) >= 0,
        let sentEnd = mpDsn(forSubflowSeq: next),
        Int64(bitPattern: sentEnd &- full) >= 0
      {
        acceptMultipathDataAck(full)
      }
    }
    guard let dsn = dss.dataSequence, let ssn = dss.subflowSequence else { return }
    guard let mappingLength = dss.dataLevelLength else { return }
    if mappingLength == 0 {
      // RFC 8684 §3.3.1: length zero is the reserved infinite mapping; its
      // checksum is zero when the checksum field exists. It is the one
      // mapping accepted after a checksum failure because it re-establishes
      // linear sequence truth instead of trusting the corrupted finite one.
      guard ssn != 0, !dss.dataFin, !mpChecksum || dss.checksum == 0 else {
        mpSegmentRejected = true
        return
      }
      let fullDsn =
        flags & DssOption.flagDsn64 != 0
        ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
      mpInfiniteReceive = (ssn: mpRecvBase &+ ssn &- 1, dsn: fullDsn)
      mpInfiniteFallbackNoticed = true
      mpChecksumFailed = false
      return
    }
    // Finite mappings after an unresolved checksum failure remain poisoned.
    // They cannot re-ingest the stream; only the infinite fallback above or
    // subflow teardown may resolve the failure.
    if mpChecksumFailed, !p.payload.isEmpty { return }
    let spanningPayloadLength = max(0, Int(mappingLength) - (dss.dataFin ? 1 : 0))
    if spanningPayloadLength > p.payload.count {
      // Hold every spanning mapping before role-specific ingestion. This
      // matters for MP_CAPABLE first data, which is decoded before listener
      // promotion installs session mode but must still enter the pipe as one
      // checksummed mapping after its final contiguous TCP byte arrives.
      guard delta(p.sequence, rx.acknowledgement.next) == 0 else { return }
      let fullDsn = flags & DssOption.flagDsn64 != 0 ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
      mpSpanInbound = (
        startSsn: mpRecvBase &+ ssn &- 1, dsn: fullDsn, ssn: ssn,
        length: mappingLength, fin: dss.dataFin, checksum: dss.checksum,
        validatePath: !initialCapable && dss.dataAck == nil
          && ssn == p.sequence &- mpRecvBase &+ 1
          && Int(mappingLength) > 0 && p.payload.count <= Int(rx.acknowledgement.window))
      return
    }
    if mpExternalMappings {
      // Session mode: cross-subflow ordering is the session plane's
      // business, but within the subflow only bytes accepted exactly in
      // order surface — duplicates, drops and PAWS rejects would
      // desynchronize the event stream from the receive window the
      // composition drains. Retransmitted-in-order data surfaces when it
      // genuinely arrives, never twice.
      guard let length = dss.dataLevelLength else { return }
      guard delta(p.sequence, rx.acknowledgement.next) == 0 else { return }
      let fullDsn = flags & DssOption.flagDsn64 != 0 ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
      let payloadLength = max(0, Int(length) - (dss.dataFin ? 1 : 0))
      let validatePath = !initialCapable && dss.dataAck == nil
        && ssn == p.sequence &- mpRecvBase &+ 1
        && Int(length) > 0 && p.payload.count <= Int(rx.acknowledgement.window)
      if payloadLength > p.payload.count {
        mpSpanInbound = (
          startSsn: mpRecvBase &+ ssn &- 1, dsn: fullDsn, ssn: ssn,
          length: length, fin: dss.dataFin, checksum: dss.checksum,
          validatePath: validatePath)
        return
      }
      mpInbound.append((dsn: fullDsn, ssn: ssn, length: length, fin: dss.dataFin))
      if !initialCapable, dss.dataAck == nil,
        (standaloneFin || ssn == p.sequence &- mpRecvBase &+ 1),
        Int(length) == p.payload.count + (dss.dataFin ? 1 : 0),
        Int(length) > 0, p.payload.count <= Int(rx.acknowledgement.window)
      {
        multipathDssValidated = true
      }
      return
    }
    // Linearity check: the mapping must be the linear one of the first
    // subflow. A nonlinear mapping means the peer is scheduling across
    // subflows we do not have — out of scope for this plane, ignored.
    guard standaloneFin || ssn == p.sequence &- mpRecvBase &+ 1 else { return }
    let fullDsn = flags & DssOption.flagDsn64 != 0 ? dsn : expandDss32(dsn, reference: mpRecvTip)
    guard standaloneFin || UInt32(truncatingIfNeeded: fullDsn &- mpRecvIdsn &- 1) == ssn &- 1
    else { return }
    guard let length = dss.dataLevelLength else { return }
    // The connection plane ingests only bytes the subflow accepted in
    // order: drops, PAWS rejects and overlaps never data-acknowledge.
    guard delta(p.sequence, rx.acknowledgement.next) == 0 else { return }
    guard fullDsn == mpRecvTip, mpPlane != nil else { return }
    // First-subflow invariant: the accepted payload is exactly the mapping
    // payload, the fin its trailing position. The plane's emit is discarded
    // — the subflow's own rx window delivers these same bytes to the
    // endpoint, and multi-subflow reordering is the session layer's input
    // path, not this one.
    if mpPlane?.receive(
      dsn: fullDsn, payload: p.payload, dataFin: dss.dataFin, capacity: capacity,
      emit: { _ in }) == true
    {
      mpPeerFin = true
    }
    if let position = mpPlane?.dataAck { mpRecvTip = position }
    if !initialCapable, dss.dataAck == nil,
      Int(length) == p.payload.count + (dss.dataFin ? 1 : 0),
      Int(length) > 0, p.payload.count <= Int(rx.acknowledgement.window)
    {
      multipathDssValidated = true
    }
    if initialCapable {
      // Listener promotion processes this segment before session adoption.
      // Retain its mapping so the new session can take over the bytes.
      mpInbound.append((dsn: fullDsn, ssn: ssn, length: length, fin: false))
    }
  }

  /// Negotiated multipath state, nil when the endpoint never asked.
  public var multipathOutcome: MpHandshake.Outcome? { multipath?.outcome ?? mpPassive?.outcome }
  /// Both session keys once MP_CAPABLE validated, whichever role this
  /// connection played. Composition builds MpSession from exactly this —
  /// never from separately tracked material that could diverge.
  public var multipathSessionKeys: (localKey: UInt64, peerKey: UInt64)? {
    multipath?.sessionKeys ?? mpPassive?.sessionKeys
  }
  /// The local key while this connection's multipath negotiation is live.
  /// Fallback connections do not reserve a token because they never sent it.
  var multipathLocalKey: UInt64? {
    if let mpJoinPassive { return mpJoinPassive.localKey }
    guard multipathOutcome != .fallback else { return nil }
    return multipath?.localKey ?? mpPassive?.localKey
  }
  var multipathPeerProhibitsSourceJoins: Bool {
    multipath?.peerProhibitsSourceJoins ?? mpPassive?.peerProhibitsSourceJoins ?? false
  }
  /// True when this connection is the passive side of a multipath
  /// negotiation (accepted through a listener).
  public var multipathIsPassive: Bool { mpPassive != nil || mpJoinPassive != nil }
  /// Joined-subflow session keys from the validated passive join, nil for
  /// first subflows and non-multipath connections. Joined subflows share
  /// the session's keys — this is how composition correlates them to the
  /// existing session object.
  public var multipathJoinSessionKeys: (localKey: UInt64, peerKey: UInt64)? {
    if let mpJoinPassive, mpJoinPassive.outcome == .joined {
      return (localKey: mpJoinPassive.localKey, peerKey: mpJoinPassive.peerKey)
    }
    if let mpJoin, case .joined = mpJoin.outcome, case .confirmed = joinConfirmation {
      return mpJoin.sessionKeys
    }
    return nil
  }
  var multipathJoinAddressIds: (local: UInt8, remote: UInt8)? {
    if let mpJoinPassive, mpJoinPassive.outcome == .joined {
      return (mpJoinPassive.responderAddressId, mpJoinPassive.initiatorAddressId)
    }
    if let mpJoin, case .joined = mpJoin.outcome, case .confirmed = joinConfirmation,
      let remote = mpJoin.peerAddressId
    {
      return (mpJoin.addressId, remote)
    }
    return nil
  }
  /// The session may disappear after a passive JOIN SYN passed lookup.
  mutating func rejectUnattachedJoin() {
    guard mpJoinPassive?.outcome == .joined else { return }
    joinReplyPending = false
    mpJoinRejectPending = true
  }
  /// The handshake's key derivations once negotiated; composition feeds
  /// these to the token/idsn-indexed session layer.
  public var multipathHandshake: MpHandshake? { multipath }
  /// Arm the data plane for a joined subflow: the session's IDSns come
  /// from the original MP_CAPABLE exchange, not from anything this
  /// subflow negotiated. Composition calls this right after the join
  /// handshake completes, before any data flows.
  @discardableResult
  mutating func armJoinedSubflow(localIdsn: UInt64, peerIdsn: UInt64, checksum: Bool) -> Bool {
    guard mpSendIdsn == 0, mpJoin != nil else { return false }
    guard case .joined = mpJoin?.outcome else { return false }
    guard case .confirmed = joinConfirmation else { return false }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpReceivePlane(idsn: peerIdsn &+ 1)
    return true
  }
  /// Passive-side arming of a joined subflow: the listener validated the
  /// join proof before admission; composition knows the admission was a
  /// join from the SYN it demultiplexed and supplies session IDSns.
  @discardableResult
  mutating func armJoinedPassive(localIdsn: UInt64, peerIdsn: UInt64, checksum: Bool) -> Bool {
    guard mpSendIdsn == 0 else { return false }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpReceivePlane(idsn: peerIdsn &+ 1)
    return true
  }
  /// Join handshake outcome for composition/tests.
  public var multipathJoinOutcome: MpJoinHandshake.Outcome? { mpJoin?.outcome }
  /// Passive join admission: the peer's backup request from its MP_JOIN
  /// SYN, nil when this is not a joined subflow or the join never
  /// validated. Composition feeds it to the session scheduler — the
  /// sender asked that we prefer other subflows for data we send.
  public var multipathJoinPeerBackup: Bool? {
    guard let mpJoinPassive, mpJoinPassive.outcome == .joined else { return nil }
    return mpJoinPassive.peerBackup
  }

  /// Start RFC 8684 §3.7 infinite-mapping fallback for this subflow's
  /// outbound direction. The anchor is the current data-acknowledged
  /// position; on a contiguous single subflow its linear subflow position
  /// is exact, and mapping from there onward duplicates no ordering fact.
  /// The final mapping is carried by data or FIN segments until one such
  /// carrier is TCP-acknowledged, after which no MPTCP options are emitted.
  @discardableResult
  mutating func beginMultipathInfiniteFallback() -> Bool {
    guard mpSendIdsn != 0 else { return false }
    if mpInfiniteSend != nil { return true }
    let first = mpSendIdsn &+ 1
    guard Int64(bitPattern: mpSendAcked &- first) >= 0 else { return false }
    let relative = UInt32(truncatingIfNeeded: (mpSendAcked &- first) &+ 1)
    mpInfiniteSend = .pending(dsn: mpSendAcked, subflowSequence: relative)
    return true
  }
  /// Whether the infinite mapping is confirmed on the wire and MPTCP
  /// signaling has ended outbound.
  var multipathInfiniteFallbackActive: Bool {
    if case .active = mpInfiniteSend { return true }
    return false
  }
  /// Inbound infinite mappings are session decisions, drained once by the
  /// pipe even though the connection retains the translation anchor.
  mutating func drainMultipathInfiniteFallback() -> Bool {
    let out = mpInfiniteFallbackNoticed
    mpInfiniteFallbackNoticed = false
    return out
  }

  /// Install a scheduler-assigned mapping and switch the connection to
  /// session mode: emission from here on consults the table only. Must
  /// happen before any data emission; the first subflow never needs this.
  /// False when the connection is not multipath-capable or data already
  /// flowed linearly.
  @discardableResult
  mutating func installScheduler() -> Bool {
    guard mpSendIdsn != 0, mpMappings.isEmpty, !mpExternalMappings else { return false }
    mpExternalMappings = true
    return true
  }
  /// The unacknowledged portion of a TFO SYN becomes ordinary mapped data.
  var fastOpenMappingCandidate: (sequence: UInt32, payload: [UInt8])? {
    guard multipath != nil, fastOpenDataBytes > fastOpenAcceptedBytes,
      let flight = flights.first, flight.sequence == mpSendBase, !flight.data.isEmpty
    else { return nil }
    return (flight.sequence, flight.data)
  }
  mutating func bindFastOpenMapping(dsn: UInt64) -> Bool {
    guard mpExternalMappings, mpMappings.isEmpty, let flight = fastOpenMappingCandidate else { return false }
    mpMappings.append((ssn: flight.sequence, dsn: dsn, length: UInt32(flight.payload.count), fin: false))
    return true
  }
  mutating func takeFastOpenPrefix() -> [UInt8] {
    var prefix: [UInt8] = []
    _ = read(upTo: fastOpenReceiveRemaining) {
      prefix.append(contentsOf: $0)
      return true
    }
    return prefix
  }
  /// Assign one outbound chunk its connection position. The chunk's
  /// subflow sequence must be exactly `next` — scheduling is append-only
  /// per subflow. False on any inconsistency.
  @discardableResult
  mutating func assignMapping(dsn: UInt64, payloadBytes: Int, fin: Bool) -> Bool {
    guard mpExternalMappings, payloadBytes >= 0 else { return false }
    mpMappings.append(
      (ssn: next, dsn: dsn, length: UInt32(payloadBytes + (fin ? 1 : 0)), fin: fin))
    return true
  }
  private func unsentMappingIndex(_ mapping: MpMapping) -> Int? {
    mpMappings.firstIndex {
      $0.ssn == next && $0.dsn == mapping.dsn && $0.length == UInt32(mapping.dataLength)
        && $0.fin == mapping.dataFin
    }
  }
  func hasUnsentMapping(_ mapping: MpMapping) -> Bool {
    unsentMappingIndex(mapping) != nil
  }
  mutating func shortenUnsentMapping(_ mapping: MpMapping, to length: Int) {
    guard let index = unsentMappingIndex(mapping) else {
      preconditionFailure("unpublished mapping changed during serialized service")
    }
    mpMappings[index].length = UInt32(length)
    mpMappings[index].fin = false
  }

  private var mpAckFacts: [(hasDataAck: Bool, forData: Bool)] = []
  /// Session-mode Data ACKs require validation by the session send plane.
  private var mpDataAckCandidates: [UInt64] = []
  mutating func drainMultipathDataAckCandidates() -> [UInt64] {
    let out = mpDataAckCandidates
    mpDataAckCandidates.removeAll()
    return out
  }
  mutating func acceptMultipathDataAck(_ value: UInt64) {
    mpSendAcked = value
    multipathDssValidated = true
    if multipath != nil, Int64(bitPattern: value &- (mpSendIdsn &+ 1)) >= 0 {
      mpCapableConfirmed = true
      emptyCloseProof = nil
    }
  }
  /// Full data sequence numbers of inbound DSS checksum failures since the
  /// last drain. RFC 8684 §3.7 requires MP_FAIL to name the failing
  /// segment's exact start, not a count or the receiver's ack position.
  private var mpChecksumFailures: [UInt64] = []
  /// No later payload on this subflow is trustworthy after a checksum
  /// failure; fallback or subflow teardown must settle it first.
  private var mpChecksumFailed = false
  /// A complete mapping or a validated Data ACK arrived in a DSS option.
  private(set) var multipathDssValidated = false
  private var mpCapableConfirmed = false
  private var fastOpenDataBytes = 0
  /// A malformed or not-yet-complete MP_CAPABLE mapping must not advance
  /// the subflow receive sequence.
  private var mpSegmentRejected = false
  /// The peer supplied or omitted a DSS checksum contrary to negotiation.
  /// No subsequent data may be accepted before the required RST is sent.
  private(set) var multipathProtocolResetPending = false
  /// Drain checksum failure positions for the session integrity machine.
  mutating func drainMultipathChecksumFailures() -> [UInt64] {
    let out = mpChecksumFailures
    mpChecksumFailures.removeAll()
    return out
  }
  /// Drain acknowledgment facts for the fallback integrity machine.
  mutating func drainMultipathAckFacts() -> [(hasDataAck: Bool, forData: Bool)] {
    let out = mpAckFacts
    mpAckFacts.removeAll()
    return out
  }
  /// Drain inbound MP_TCPRST events.
  mutating func drainTcpRst() -> [(transient: Bool, reason: UInt8)] {
    let out = mpTcpRstEvents
    mpTcpRstEvents.removeAll()
    return out
  }
  /// Emit one MP_TCPRST on this subflow, carrying the DSS data ack along
  /// when capable. Reason codes per RFC 8684 §3.6. The subflow itself
  /// stays open at TCP level — composition closes it; the option is the
  /// multipath-level teardown signal, not a TCP reset.
  mutating func sendTcpRst(transient: Bool, reason: UInt8, at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    guard mpSendIdsn != 0, !multipathProtocolResetPending else { return false }
    let body = MpTcpRst(transient: transient, reason: reason).encode()
    var opts: [UInt8] = [30, UInt8(2 + body.count)] + body
    while opts.count % 4 != 0 { opts.append(1) }
    let ack = rx.acknowledgement
    return emit(
      path.encode(
        una, ack.next, 16, UInt32(min(65535, ack.window >> receiveShift)), opts, [],
        ae: false))
  }
  /// Emit one multipath control option on a pure ACK: ADD_ADDR,
  /// REMOVE_ADDR, MP_PRIO, MP_FASTCLOSE — the session's signaling. The
  /// body must be the fully encoded subtype content (first octet carries
  /// the subtype nibble); composition uses the per-option encoders.
  mutating func sendMultipathControl(
    body: [UInt8], at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0, !multipathProtocolResetPending, body.count + 2 <= 40,
      stamp(now)
    else { return false }
    // Fallback permits only the required MP_FAIL exchange. Address and
    // priority signaling belong to MPTCP operation that the infinite
    // mapping has ended.
    if mpInfiniteSend != nil, body.first.map({ $0 & 0xf0 != 0x60 }) ?? true { return false }
    var opts: [UInt8] = [30, UInt8(2 + body.count)] + body
    if let recent {
      let timestamp = tcpTimestamp(localTimestamp, echo: recent)
      if opts.count + timestamp.count <= 40 {
        opts += timestamp
      } else {
        // The two alignment NOPs are optional and can make room for IPv6 ADD_ADDR.
        opts += timestamp.dropFirst(2)
      }
    }
    while opts.count % 4 != 0 { opts.append(1) }
    guard opts.count <= min(40, path.mss) else { return false }
    let ack = rx.acknowledgement
    return emit(
      path.encode(
        next, ack.next, 16, UInt32(min(65535, ack.window >> receiveShift)), opts, [],
        ae: false))
  }
  /// Request checksum fallback on the remaining subflow without closing it.
  mutating func sendMultipathFail(
    dataSequence: UInt64, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    let body = MpFail(dataSequence: dataSequence).encode()
    return sendMultipathControl(body: body, at: now, emit: emit)
  }
  /// Probe a withdrawn peer path without closing a potentially live subflow.
  mutating func sendRemovalProbe(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    guard canProbeRemovalPath, stamp(now) else { return false }
    return publish(una &- 1, 16, [], emit)
  }
  var canProbeRemovalPath: Bool {
    switch state {
    case .established, .closeWait, .finWait1, .finWait2, .closing, .lastAck: return true
    case .idle, .synSent, .synReceived, .timeWait, .closed, .reset, .timedOut: return false
    }
  }
  /// Close this subflow with a TCP RST carrying MP_FAIL (RFC 8684 §3.7).
  /// This is the multi-subflow checksum-fallback action: the affected
  /// subflow cannot recover because middlebox payload mutation desynchronized
  /// subflow sequence truth. Emission failure leaves local state untouched
  /// so composition retries the required signal; once emitted, ordinary TCP
  /// reset loss is indistinguishable from network loss and the subflow is
  /// already closed locally.
  @discardableResult
  mutating func resetWithMultipathFail(
    dataSequence: UInt64, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0 else { return false }
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    guard stamp(now) else { return false }
    let body = MpFail(dataSequence: dataSequence).encode()
    var opts: [UInt8] = [30, UInt8(2 + body.count)] + body
    while opts.count % 4 != 0 { opts.append(1) }
    let ack = rx.acknowledgement
    let frame = path.encode(
      next, ack.next, 0x04, UInt32(min(65535, ack.window >> receiveShift)), opts, [], ae: false)
    guard emit(frame) else { return false }
    abort()
    return true
  }

  /// Publish a permanent MPTCP-specific subflow reset before teardown.
  mutating func resetForMultipathError(
    reason: UInt8, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0 else { return false }
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    guard stamp(now) else { return false }
    let body = MpTcpRst(transient: false, reason: reason).encode()
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let ack = rx.acknowledgement
    let frame = path.encode(
      next, ack.next, 0x04, UInt32(min(65535, ack.window >> receiveShift)), options, [], ae: false)
    guard emit(frame) else { return false }
    abort()
    return true
  }

  /// A required subflow reset remains pending on publication failure.
  mutating func resetForSubflow(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    guard stamp(now) else { return false }
    let ack = rx.acknowledgement
    let frame = path.encode(
      next, ack.next, 0x04, UInt32(min(65535, ack.window >> receiveShift)), [], [], ae: false)
    guard emit(frame) else { return false }
    abort()
    return true
  }

  /// RFC 8684 §3.5 option R: send the peer's key on a TCP RST and retain
  /// the subflow on publication failure so the required reset can retry.
  mutating func resetWithMultipathFastClose(
    receiverKey: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0 else { return false }
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    let body = MpFastClose(receiverKey: receiverKey).encode()
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let ack = rx.acknowledgement
    let frame = path.encode(
      next, ack.next, 0x04, UInt32(min(65535, ack.window >> receiveShift)), options, [], ae: false)
    guard emit(frame) else { return false }
    abort()
    return true
  }

  /// Drain inbound control options (subtypes 3–7) in wire order.
  mutating func drainMultipathControl() -> [(subtype: UInt8, body: [UInt8])] {
    let out = mpControlEvents
    mpControlEvents.removeAll()
    return out
  }
  /// Drain inbound mapping events (session mode only). Composition feeds
  /// these — with the payload bytes the segment carried — into the
  /// session's receive plane.
  mutating func drainMultipathInbound() -> [(dsn: UInt64, ssn: UInt32, length: UInt16, fin: Bool)] {
    let out = mpInbound
    mpInbound.removeAll()
    return out
  }
  /// Mappings whose subflow sequence span the peer's TCP acknowledgment
  /// now fully covers, reported once each. The pipe feeds these to the
  /// scheduler's per-chunk subflow acknowledgment — the send plane's
  /// both-levels freeing rule depends on them. A standalone DATA_FIN
  /// rides a TCP FIN, which does consume one subflow sequence position;
  /// a DATA_FIN attached to payload consumes no additional TCP position.
  mutating func drainMultipathSubflowAcked() -> [UInt64] {
    var out: [UInt64] = []
    var keep: [(ssn: UInt32, dsn: UInt64, length: UInt32, fin: Bool)] = []
    for entry in mpMappings {
      let span = entry.fin && entry.length > 1 ? entry.length - 1 : entry.length
      let covered = delta(una, entry.ssn &+ UInt32(span)) >= 0
      // Fully acknowledged entries never retransmit — the subflow owes
      // nothing more for those positions, so the table entry is dead
      // weight. Dropping it here is what bounds the table across a long
      // session.
      if covered { out.append(entry.dsn) }
      else { keep.append(entry) }
    }
    mpMappings = keep
    return out
  }
  /// Override the data acknowledgment emitted in DSS: the session plane's
  /// reassembly position. Session mode only.
  mutating func overrideDataAck(_ value: UInt64) {
    if mpExternalMappings { mpDataAckOverride = value }
  }

  /// Data-plane counters for composition/tests: connection positions.
  public var multipathDataAckSent: UInt64 { mpRecvTip }
  public var multipathDataAcked: UInt64 { mpSendAcked }
  public var multipathPeerFinished: Bool { mpPeerFin }

  private var localTimestamp: UInt32? {
    timestampOffset.map { $0 &+ UInt32(truncatingIfNeeded: clock / 1_000_000) }
  }
  private var joinProofOwed: Bool {
    if case .proofOwed = joinConfirmation { return true }
    return false
  }
  private var joinCanSend: Bool {
    guard mpJoin != nil else { return true }
    if case .confirmed = joinConfirmation { return true }
    return false
  }
  private mutating func publish(
    _ seq: UInt32, _ flags: UInt8, _ bytes: [UInt8], _ emit: ([UInt8]) -> Bool,
    omitFastOpen: Bool = false, joinProof: Bool = false, capableProof: Bool = false,
    segmentedChecksumSeed: Bool = false, reference: TcpReference? = nil
  ) -> Bool {
    let feedbackBefore = ecnRxBytes
    let initialProbeBefore = accEcnInitialSent
    let dataProbeBefore = accEcnDataProbePending
    let probeRangeBefore = accEcnProbeDataRange
    transmitMetadata.segmentBytes = segmentedChecksumSeed ? max(0, outputLimit) : 0
    let wire = packet(
      seq, flags, bytes, omitFastOpen: omitFastOpen, joinProof: joinProof, capableProof: capableProof,
      segmentedChecksumSeed: segmentedChecksumSeed, referencedBytes: reference?.count ?? 0)
    transmitMetadata.reference = reference
    transmitMetadata.referenceChecksumPartial =
      reference != nil && !path.checksumOffload && !segmentedChecksumSeed
    let emitted = emit(wire)
    transmitMetadata.reference = nil
    transmitMetadata.referenceChecksumPartial = false
    guard emitted else {
      // A frame declined by egress was never feedback. Keep the byte-counter
      // deltas pending so the next emitted ACK carries the most recent values.
      ecnRxBytes = feedbackBefore
      accEcnInitialSent = initialProbeBefore
      accEcnDataProbePending = dataProbeBefore
      accEcnProbeDataRange = probeRangeBefore
      return false
    }
    let payloadBytes = bytes.count + (reference?.count ?? 0)
    if payloadBytes > 0 || flags & 1 != 0,
      case .pending(let dsn, let subflowSequence) = mpInfiniteSend
    {
      let end = seq &+ UInt32(payloadBytes + (flags & 1 != 0 ? 1 : 0))
      mpInfiniteSend = .signaled(
        dsn: dsn, subflowSequence: subflowSequence, carrierEnd: end)
    }
    if flags & 16 != 0 {
      lastAckSent = rx.acknowledgement.next
      // Any successfully emitted ACK-carrying segment discharges a delayed
      // TCP acknowledgment by piggybacking it. This deliberately applies
      // only to the delayed state: special immediate control obligations
      // remain owned by their callers.
      if delayedAckPending {
        ackPending = false
        ackRetryPending = false
        clearDelayedAck()
      }
    }
    // RFC 9768 §3.2.2.1: the handshake encoding is owed once, on the first
    // pure ACK of the SYN/ACK. Later segments carry the live counter.
    if handshakeAcePending, flags & 0x3f == 16, payloadBytes == 0 { handshakeAcePending = false }
    if mpAckOwed,
      (flags & 0x3f == 16 && payloadBytes == 0) || firstCapableData(seq: seq, data: bytes) != nil
    {
      mpAckOwed = false
    }
    if joinProofOwed, flags & 0x3f == 16, payloadBytes == 0 {
      joinConfirmation = .awaiting(deadline: tcpLater(clock, rto), interval: rto, retries: 0)
    }
    return true
  }
  private mutating func start(
    _ flags: UInt8, _ bytes: [UInt8], _ now: UInt64, _ emit: ([UInt8]) -> Bool,
    reference: TcpReference? = nil
  ) -> Bool {
    let firstCapable = firstCapableData(seq: next, data: bytes) != nil
    guard publish(next, flags, bytes, emit, reference: reference) else { return false }
    var flight = Flight(
      sequence: next, data: bytes, flags: flags, deadline: tcpLater(now, rto), first: now,
      lastSent: now, stamp: localTimestamp)
    flight.reference = reference
    flight.deliveredAtFirst = deliveredTotal
    flight.appLimited = output.isEmpty
    flights.append(flight)
    if mpSendIdsn != 0, (!bytes.isEmpty || reference != nil || flags & 1 != 0), flags & 2 == 0,
      !mpMappings.contains(where: { $0.ssn == next })
    {
      mpMappings.append(
        (ssn: next, dsn: mpDsn(forSubflowSeq: next) ?? 0,
         length: UInt32(bytes.count + (reference?.count ?? 0) + (flags & 1 != 0 ? 1 : 0)), fin: flags & 1 != 0))
    }
    next = next &+ UInt32(bytes.count + (reference?.count ?? 0) + (flags & 3 != 0 ? 1 : 0))
    ackPending = firstCapable
    if !ackPending {
      ackRetryPending = false
      clearDelayedAck()
    }
    return true
  }
  public mutating func connect(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    connect(at: now, fastOpen: .disabled, data: ArraySlice<UInt8>(), emit: emit)
  }
  /// Active open. Fast Open data is bounded by the conservative pre-MSS RFC
  /// limit and is sequence-space committed even if a SYN retransmission omits
  /// it. If the SYN/ACK does not cumulatively acknowledge it, the suffix is
  /// retransmitted as ordinary data in the first post-handshake segment.
  public mutating func connect(
    at now: UInt64, fastOpen startKind: TcpFastOpenStart, data: ArraySlice<UInt8>,
    emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard state == .idle, mpJoin == nil || data.isEmpty else { return false }
    let limit = path.ip == 20 ? 536 : 1220
    guard data.count <= limit else { return false }
    switch startKind {
    case .disabled, .requestCookie:
      guard data.isEmpty else { return false }
    case .cookie(let cookie):
      guard tcpFastOpenOption(cookie: cookie) != nil else { return false }
    }
    fastOpenStart = startKind
    if let fastOpen = fastOpenSynOption() {
      guard synBaseOptions().count + fastOpen.count <= 40 else {
        fastOpenStart = .disabled
        return false
      }
    }
    guard data.count <= sendBufferLimit else { return false }
    fastOpenDataBytes = data.count
    guard stamp(now), start(2, Array(data), now, emit) else {
      fastOpenStart = .disabled
      fastOpenDataBytes = 0
      return false
    }
    bytesSent += UInt64(data.count)
    state = .synSent
    return true
  }
  /// Publish one first-transmission TSO superframe while retaining ordinary
  /// MSS-sized flight records underneath it. This split is the core offload
  /// contract: the device may emit many wire segments, but acknowledgment,
  /// SACK, RACK, congestion accounting and retransmission continue to see the
  /// same per-segment sequence ranges they would have seen without TSO.
  /// Publication is atomic at the transport boundary — if egress refuses the
  /// superframe no flight or sequence state advances.
  private mutating func startTsoBatch(
    _ bytes: [UInt8], reference: TcpReference? = nil, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    let segment = outputLimit
    let total = bytes.count + (reference?.count ?? 0)
    guard tcpSegmentationActive, segment > 0, total > segment,
      total <= tcpSegmentationPayloadLimit,
      publish(next, 0x18, bytes, emit, segmentedChecksumSeed: true, reference: reference)
    else { return false }
    var offset = 0
    while offset < total {
      let count = min(segment, total - offset)
      var flight = Flight(
        sequence: next &+ UInt32(offset),
        data: reference == nil ? Array(bytes[offset..<offset + count]) : [],
        flags: 0x18, deadline: tcpLater(now, rto), first: now, lastSent: now,
        stamp: localTimestamp)
      flight.reference = reference?.dropFirst(offset).prefix(count)
      flight.deliveredAtFirst = deliveredTotal
      flight.appLimited = offset + count == total
      flights.append(flight)
      offset += count
    }
    next = next &+ UInt32(total)
    // The superframe carries the current cumulative ACK in every emitted
    // wire segment, so it discharges the same acknowledgment obligation as
    // an ordinary data segment.
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    return true
  }

  /// Return the accepted prefix length. It is retained until cumulatively ACKed.
  public mutating func write(_ bytes: ArraySlice<UInt8>, at now: UInt64, emit: ([UInt8]) -> Bool)
    -> Int
  {
    guard joinCanSend, !mpJoinRejectPending, !multipathProtocolResetPending, emptyCloseProof == nil,
      !writeShut, output.isEmpty,
      outputStateAllowed,
      deferred == nil, !retransmitNeeded, stamp(now)
    else { return 0 }
    let payload = tcpSegmentationActive ? tcpSegmentationPayloadLimit : outputLimit
    if peerWindow == 0, payload > 0, sendBufferRemaining > 0, let byte = bytes.first {
      deferred = .byte(byte)
      updatePersist(now)
      bytesSent += 1
      return 1
    }
    let offered = min(payload, bytes.count, sendBufferRemaining)
    let usable = usablePeerWindowBytes
    var permitted = senderSwsWindowPermits(queued: offered, usable: usable)
    if !permitted, offered > 0, usable > 0 {
      if let deadline = senderSwsExactOverrideDeadline, now >= deadline {
        permitted = true
      } else if senderSwsExactOverrideDeadline == nil {
        senderSwsExactOverrideDeadline = tcpLater(now, tcpSenderSwsOverrideNanos)
      }
    }
    let swsPermitted = permitted ? offered : 0
    let n = nagleEmission(min(sendAllowance, swsPermitted))
    guard n > 0 else { return 0 }
    if tcpSegmentationActive, n > outputLimit {
      guard startTsoBatch(Array(bytes.prefix(n)), at: now, emit: emit) else { return 0 }
      senderSwsExactOverrideDeadline = nil
      bytesSent += UInt64(n)
      return n
    }
    guard start(0x18, Array(bytes.prefix(n)), now, emit) else { return 0 }
    senderSwsExactOverrideDeadline = nil
    bytesSent += UInt64(n)
    return n
  }

  /// Endpoint-facing buffered write. Acceptance means the kernel owns the
  /// prefix independent of immediate wire emission; RFC 9293 small-segment
  /// avoidance may hold it in `output` behind unacknowledged payload. This
  /// is deliberately separate from `write`, whose exact one-shot emission
  /// contract MPTCP uses to preserve DSS mapping boundaries.
  public mutating func writeBuffered(
    _ bytes: ArraySlice<UInt8>, at now: UInt64, drain: Bool = true, emit: ([UInt8]) -> Bool
  ) -> Int {
    // Session subflows assign DSS mappings to the exact sequence span a
    // one-shot write publishes. They must never mix with arbitrarily
    // resegmented buffered output. A negotiation that already fell back to
    // plain TCP has no such boundary and uses the ordinary buffered path.
    if mpJoin != nil || mpJoinPassive != nil || mpExternalMappings || mpSendIdsn != 0
      || (multipathOutcome != nil && multipathOutcome != .fallback)
    {
      return write(bytes, at: now, emit: emit)
    }
    guard outputStateAllowed, !writeShut, stamp(now) else { return 0 }
    let n = min(bytes.count, outputRoom)
    guard n > 0 else { return 0 }
    enqueueOutput(bytes.prefix(n), flags: 0, at: now)
    if drain { _ = drainOutput(at: now, emit: emit) }
    return n
  }

  public mutating func finish(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    if !output.isEmpty {
      corkUntil = nil
      return false
    }
    guard joinCanSend, !mpJoinRejectPending, !multipathProtocolResetPending,
      state == .established || state == .closeWait,
      deferred == nil, stamp(now)
    else { return false }
    if needsInitialCapableData {
      if emptyCloseProof == nil {
        emptyCloseProof = EmptyCloseProof(
          started: now, deadline: now, interval: rto, retries: 0, probePending: false)
      }
      return false
    }
    if peerWindow == 0 {
      deferred = .fin
      updatePersist(now)
    } else if !start(17, [], now, emit) {
      return false
    }
    state = state == .established ? .finWait1 : .lastAck
    return true
  }
  mutating func shutdown(_ how: StreamShutdown) {
    if how != .write {
      readShut = true
      discardShutInput()
    }
    if how != .read {
      writeShut = true
      corkUntil = nil
    }
  }
  private mutating func discardShutInput() {
    if rx.read(upTo: rx.readable, copy: { _ in true }) > 0 { acknowledgeImmediately() }
    fastOpenReceiveRemaining = 0
  }
  public mutating func read(upTo: Int, copy: (ArraySlice<UInt8>) -> Bool) -> Int {
    guard state != .reset, state != .timedOut else { return 0 }
    let n = rx.read(upTo: upTo, copy: copy)
    fastOpenReceiveRemaining = max(0, fastOpenReceiveRemaining - n)
    if n > 0 && !rx.acknowledgement.finished { acknowledgeImmediately() }
    bytesReceived += UInt64(n)
    return n
  }
  private mutating func sample(_ elapsed: UInt64) {
    let r = min(elapsed, 60_000_000_000)
    if minRtt == 0 || r < minRtt { minRtt = r }
    if let s = srtt {
      rttvar = (3 * rttvar + (r > s ? r - s : s - r)) / 4
      srtt = (7 * s + r) / 8
    } else {
      srtt = r
      rttvar = r / 2
    }
    rto = min(60_000_000_000, max(1_000_000_000, srtt! + max(1_000_000, 4 * rttvar)))
  }
  private mutating func timeWait(_ now: UInt64) {
    state = .timeWait
    expires = tcpLater(now, 120_000_000_000)
  }
  private mutating func acknowledged(_ f: Flight, _ echo: UInt32?, _ now: UInt64) {
    guard !f.probed else { return }
    if recent != nil {
      if let stamp = f.stamp, echo == stamp, now - f.first < 2_073_600_000_000_000 {
        sample(now - f.lastSent)
      }
    } else if f.retries == 0 {
      sample(now - f.first)
    }
  }
  private mutating func establish(
    _ p: TcpSegment, una acknowledged: UInt32? = nil, retainedFlight: Flight? = nil,
    fastOpenDelivered: Int = 0, preserveFlightsForAcknowledgment: Bool = false
  ) {
    if let f = flights.first, f.retries > 0 { rto = max(rto, 3_000_000_000) }
    armMultipath()
    wl1 = p.sequence
    wl2 = p.ack
    if !preserveFlightsForAcknowledgment {
      una = acknowledged ?? next
      flights.removeAll()
    }
    if let retainedFlight {
      flights.append(retainedFlight)
      retransmitNeeded = true
    }
    deliveredTotal &+= UInt64(fastOpenDelivered)
    crossed = nil
    state = .established
    ackPending = p.flags & 2 != 0
    recordPeerActivity(clock)
  }
  private mutating func recordPeerActivity(_ now: UInt64) {
    lastInput = now
    peerActivityGeneration &+= 1
    keepaliveUnanswered = 0
    keepaliveProbeDue = nil
  }
  /// Process one already checksum-validated segment. ACK output is scheduled
  /// through pump; a full transmit ring never loses the obligation to ACK.
  public mutating func input(_ p: TcpSegment, at now: UInt64, admit: (TcpSegment) -> Bool) -> Bool {
    guard path.matches(p), state != .idle, state != .closed, state != .timedOut, state != .reset,
      admit(p), stamp(now)
    else { return false }
    if state == .synSent {
      let ack = p.flags & 16 != 0
      let ackAdvance = delta(p.ack, una)
      // Fast Open permits the SYN/ACK to acknowledge the SYN alone, a
      // prefix of SYN data, or the whole data flight. Sequence wrap uses
      // the same signed delta arithmetic as established ACK processing.
      guard !ack || (ackAdvance >= 1 && ackAdvance <= delta(next, una))
      else { return false }
      if p.flags & 4 != 0 {
        guard ack else { return false }
        abort()
        return true
      }
      guard p.flags & 0x3f == (ack ? 18 : 2), p.payload.isEmpty, let f = flights.first,
        let w = TcpReceiveWindow(
          next: p.sequence &+ 1, capacity: p.options.scale == nil ? min(capacity, 65535) : capacity,
          sackNegotiated: p.options.sackPermitted,
          swsMss: min(Int(p.options.mss ?? UInt16(path.ip == 20 ? 536 : 1220)), path.mss))
      else { return false }
      rx = w
      mpRecvBase = p.sequence &+ 1
      peerMss = Int(p.options.mss ?? (path.ip == 20 ? 536 : 1220))
      peerWindow = Int(p.window)
      maxPeerWindow = peerWindow
      if let shift = p.options.scale {
        receiveShift = offeredShift
        sendShift = shift
      }
      if timestampOffset != nil {
        recent = p.options.timestamp
        recentAt = now
      }
      lastAckSent = p.sequence
      if ack {
        if multipath != nil {
          let body = p.options.multipath.first(where: { $0.subtype == 0 })?.body
          multipath?.receiveSynAck(body)
          if multipath?.ackOptionBody() != nil { mpAckOwed = true }
        }
        if mpJoin != nil {
          let body = p.options.multipath.first(where: { $0.subtype == 1 })?.body
          mpJoin?.receiveSynAck(body)
          if mpJoin?.ackOptionBody() != nil { joinConfirmation = .proofOwed }
          if mpJoin?.outcome == .failed { mpJoinRejectPending = true }
        }
        if let echo = p.options.timestampEcho { latestTimestampEcho = echo }
        acknowledged(f, p.options.timestampEcho, now)
        var retained: Flight?
        var fastOpenDelivered = 0
        if f.flags & 2 != 0 {
          let dataStart = f.sequence &+ 1
          fastOpenDelivered = max(0, min(f.data.count, delta(p.ack, dataStart)))
          fastOpenAcceptedBytes = fastOpenDelivered
          mpSendBase = mpSendBase &+ UInt32(fastOpenDelivered)
          if fastOpenDelivered < f.data.count {
            var g = f
            g.sequence = p.ack
            g.data = Array(f.data.dropFirst(fastOpenDelivered))
            g.flags = 0x18
            g.deadline = tcpLater(now, rto)
            g.lost = false
            g.sacked = false
            g.fastOpenContinuation = true
            retained = g
          }
        }
        fastOpenCookieReceived = p.options.fastOpenCookie
        // RFC 9768 Table 2: the SYN/ACK's three flags decide the feedback
        // mode for both half-connections. CE on the SYN/ACK itself counts
        // once; the pure ACK of it owes the Table 3 handshake encoding.
        if prague != nil {
          let synAckAce = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
          if case .accurate = AccEcnNegotiation.clientMode(synAckAce: synAckAce) {
            accurate = true
            accEcnDataProbePending = true
            validateInitialAccEcnOption(p.options.accEcn)
            synAckMark = p.ecn
            if p.ecn == .ce { ecnRx.ceSynAck() }
            handshakeAcePending = true
          }
        }
        establish(
          p, una: p.ack, retainedFlight: retained, fastOpenDelivered: fastOpenDelivered)
      } else {
        crossed = TcpPeerSyn(p)
        state = .synReceived
      }
      return true
    }
    if state == .synReceived {
      guard let peer = crossed, let f = flights.first else { return false }
      let seq = peer.sequence &+ 1 &+ UInt32(peer.fastOpenAcceptedBytes)
      if p.flags & 4 != 0 {
        guard p.sequence == seq, p.flags & 16 == 0 || p.ack == next else { return false }
        abort()
        return true
      }
      if p.flags & 0x3f == 2 {
        // Keep the original deadline and receive state on a duplicate SYN.
        return p.sequence == peer.sequence && p.payload.isEmpty
      }
      guard p.flags & 16 != 0 else { return false }
      if let ts = recent {
        guard let stamp = p.options.timestamp, delta(stamp, ts) >= 0 else { return false }
      }
      if p.flags & 2 != 0 {
        guard p.flags & 0x3f == 18, p.sequence == peer.sequence, p.payload.isEmpty else {
          return false
        }
        peerWindow = Int(p.window)  // SYN windows never use the scale factor.
        maxPeerWindow = max(maxPeerWindow, peerWindow)
        if recent != nil {
          recent = p.options.timestamp
          recentAt = now
        }
        establish(p)
        return true
      }
      let earlyResponseInFlight = fastOpenServerDataAllowed && next != mpSendBase
      let ackAdvance = delta(p.ack, una)
      let maximumAckAdvance = earlyResponseInFlight ? delta(next, una) : 1
      guard f.flags == 18, p.flags & 0x10 == 0x10, p.sequence == seq,
        ackAdvance >= 1, ackAdvance <= maximumAckAdvance,
        p.payload.count + (p.flags & 1 != 0 ? 1 : 0) <= min(capacity, 65535)
      else { return false }
      if mpPassive != nil {
        mpPassive?.receiveAck(p.options.multipath.first(where: { $0.subtype == 0 })?.body)
      }
      if mpJoinPassive != nil {
        mpJoinPassive?.receiveAck(p.options.multipath.first(where: { $0.subtype == 1 })?.body)
        if mpJoinPassive?.outcome == .failed {
          abort()
          return true
        }
      }
      // The peer may have established on our SYN-ACK. Its final ACK can
      // carry data and FIN; process those below in synchronized state.
      // Preserve the SYN/ACK and any early Fast Open response flights so
      // ordinary established-state ACK processing below settles exactly the
      // cumulative range the final ACK names. RFC 7413 permits that ACK to
      // acknowledge only the SYN even when response data is already owed.
      establish(p, preserveFlightsForAcknowledgment: earlyResponseInFlight)
      armPassiveMultipath()
      if mpJoinPassive?.outcome == .joined {
        joinReplyPending = true
        acknowledgeImmediately()
      }
    }
    let rc = rx.acknowledgement
    let offset = delta(p.sequence, rc.next)
    let len = p.payload.count + (p.flags & 1 != 0 ? 1 : 0) + (p.flags & 2 != 0 ? 1 : 0)
    if let last = recent, p.flags & 4 == 0 {
      // Negotiated TSopt is mandatory on non-RST segments; a missing one
      // is silently discarded. PAWS rejects are ACKed without moving state.
      guard let timestamp = p.options.timestamp else { return true }
      if delta(timestamp, last) < 0, now - recentAt < 2_073_600_000_000_000 {
        acknowledgeImmediately()
        return true
      }
    }
    if state == .timeWait {
      if p.flags & 0x17 == 17, p.sequence &+ UInt32(len) == rc.next {
        timeWait(now)
        acknowledgeImmediately()
      }
      return true
    }
    let acceptable =
      len == 0
      ? offset == 0 || (offset > 0 && offset < Int(rc.window))
      : rc.window > 0 && offset < Int(rc.window) && offset + len > 0
    if !acceptable {
      if p.flags & 4 == 0 { acknowledgeImmediately() }
      return true
    }
    if p.flags & 4 != 0 {
      if offset == 0 {
        if mpSendIdsn != 0 {
          for option in p.options.multipath {
            if option.subtype == 6, MpFail.decode(option.body) != nil {
              mpControlEvents.append((subtype: 6, body: Array(option.body)))
            } else if option.subtype == 7, MpFastClose.decode(option.body) != nil {
              mpControlEvents.append((subtype: 7, body: Array(option.body)))
            } else if option.subtype == 8, let rst = MpTcpRst.decode(option.body) {
              mpTcpRstEvents.append((transient: rst.transient, reason: rst.reason))
            }
          }
        }
        abort()
      } else {
        acknowledgeImmediately()
      }
      return true
    }
    if p.flags & 2 != 0 {
      acknowledgeImmediately()
      return true
    }
    // URG is not masked: in-stream composition semantics (RFC 9293 urgent
    // processing with no out-of-band surface) treat urgent-marked bytes as
    // ordinary sequence space; the pointer itself is advisory-only and the
    // wire codec does not even surface it.
    guard p.flags & 0x10 == 0x10 else { return false }
    if joinProofOwed || mpJoinRejectPending || multipathProtocolResetPending { return true }
    // RFC 9768 §3.2: every CE-marked Acceptable segment counts, control
    // packets and retransmissions included. SYN-bearing segments returned
    // above, so everything reaching here is countable.
    if accurate {
      ecnRxBytes.data(p.ecn, bytes: len)
      if p.ecn == .ce { ecnRx.cePacket() }
    }
    let advance = delta(p.ack, una)
    if advance > Int(unacknowledged) || advance < -maxPeerWindow {
      acknowledgeImmediately()
      return true
    }
    if let probe = accEcnProbeDataRange, delta(p.ack, probe.end) >= 0 {
      accEcnProbeDataRange = nil
    }
    var newlyAckedTime = false
    if let echo = p.options.timestampEcho {
      if let latest = latestTimestampEcho {
        newlyAckedTime = delta(echo, latest) > 0
      } else {
        newlyAckedTime = true
      }
      if newlyAckedTime { latestTimestampEcho = echo }
    }
    // Decode byte-counter feedback once per non-superseded ACK. Presence of
    // ECEB is exact byte feedback (including an exact zero); absent fields
    // leave the ACE estimator as fallback.
    var accByteDecode: (e0Bytes: UInt64?, ceBytes: UInt64?, e1Bytes: UInt64?)?
    if accurate, !accEcnOptionsIgnored, let option = p.options.accEcn {
      accByteDecode = ecnTxBytes.decode(
        option, newlyAckedBytes: max(0, advance), newlyAckedTime: newlyAckedTime)
    }
    recordPeerActivity(now)
    if case .awaiting = joinConfirmation, p.ack == next {
      joinConfirmation = .confirmed
      // Composition must attach the subflow before consuming session data.
      if len > 0 {
        acknowledgeImmediately()
        return true
      }
    }
    if let responder = mpJoinPassive, responder.outcome == .joined,
      responder.verifiesAck(p.options.multipath.first(where: { $0.subtype == 1 })?.body)
    {
      joinReplyPending = true
      acknowledgeImmediately()
    }
    if advance >= 0, delta(p.sequence, wl1) > 0 || (p.sequence == wl1 && delta(p.ack, wl2) >= 0) {
      peerWindow = Int(p.window) << sendShift
      persist?.unanswered = 0
      maxPeerWindow = max(maxPeerWindow, peerWindow)
      wl1 = p.sequence
      wl2 = p.ack
    }
    if recent != nil, let stamp = p.options.timestamp, delta(p.sequence, lastAckSent) <= 0 {
      recent = stamp
      recentAt = now
    }
    mpSegmentRejected = false
    let infiniteReceiveBefore = rx.acknowledgement.next
    let infiniteFinishedBefore = rx.acknowledgement.finished
    // DSS parsing must remain live after a checksum failure: the infinite
    // fallback mapping is precisely the wire signal that can restore linear
    // sequence truth. Finite mappings stay poisoned inside inputDss.
    inputDss(p)
    if multipathProtocolResetPending { return true }
    if mpSegmentRejected { acknowledgeImmediately(); return true }
    // Fallback detection facts (RFC 8684 §3.7): an acknowledgment of new
    // data that carried no DSS is evidence of a middlebox stripping
    // options — but only the session composition can judge, so the facts
    // surface raw.
    if mpSendIdsn != 0, advance > 0 {
      let hasDataAck = p.options.multipath.contains {
        $0.subtype == 2
          && DssOption.decode($0.body, checksumNegotiated: mpChecksum)?.dataAck != nil
      }
      mpAckFacts.append(
        (hasDataAck: hasDataAck, forData: true))
    }
    if advance == 0, len == 0, p.ack == una, una != next, !flights.isEmpty, peerWindow > 0 {
      // RFC 5681 duplicate acknowledgment. The third one fast-retransmits
      // the oldest outstanding flight at the next pump and opens recovery.
      // Zero-window replies are persist-probe answers, not loss evidence:
      // the persist timer owns retransmission while the window is closed.
      dupAcks += 1
      if dupAcks == 3, recoveryPoint == 0 {
        if prague != nil {
          prague?.onLoss()
        } else if bbr == nil {
          cubic.congestion(now: now)
        }
        recoveryPoint = next
        retransmitNeeded = true
      }
    }
    // RFC 9768 Table 4: the handshake-completing ACK never advances una —
    // establish() already accounts the SYN — so this inference cannot live
    // inside the advance-positive branch. It fires exactly once, on the
    // first ACK the established connection validates; anything but a pure
    // ACK is undecodable and conservatively drops the inference.
    if accurate, expectHandshakeAce {
      expectHandshakeAce = false
      validateInitialAccEcnOption(p.options.accEcn)
      if len == 0, p.options.sacks.isEmpty {
        let ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
        if case .some(.ce) = ecnTx.serverHandshake(ace: ace) {
          pendingCeBytes = Int64(max(1, effectiveMss))
        }
      }
    }
    if advance > 0 {
      if recoveryPoint != 0, delta(p.ack, recoveryPoint) > 0 {
        recoveryPoint = 0
        dupAcks = 0
        cubic.resume(now: now)
      }
      if recoveryPoint == 0 {
        // Growth credit in scaled segments for the newly acknowledged bytes.
        let mss = max(1, effectiveMss - (recent == nil ? 0 : 12))
        if prague != nil {
          // RFC 9768 §3.2.2.2: decode the ACE delta once per non-superseded
          // ACK. `newlyAckedTime` is the strict advance of the highest echoed
          // send timestamp, the RFC's freshness tie-break when bytes do not advance.
          var ceBytes = pendingCeBytes
          pendingCeBytes = 0
          var aceMarks: Int?
          if accurate {
            let ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
            aceMarks = ecnTx.decode(
              ace: ace, newlyAckedBytes: advance, newlyAckedTime: newlyAckedTime, mss: mss)
          }
          if let byteDelta = accByteDecode, let exact = byteDelta.ceBytes {
            ceBytes += Int64(exact)
            if exact > 0, aceMarks == .some(0) { ecnCapableSendingDisabled = true }
          } else if let delta = aceMarks {
            ceBytes += Int64(delta) * Int64(mss)
          }
          let roundEnd = delta(p.ack, roundSeq) >= 0
          if roundEnd { roundSeq = next }
          prague?.onAck(
            ackedBytes: Int64(advance), ceBytes: ceBytes, mss: Int64(mss),
            srtt: (srtt ?? 1_000_000_000) / 1_000_000, roundEnd: roundEnd)
        } else if bbr == nil {
          cubic.acknowledge(
            scaledAcked: UInt64(advance) * CubicControl.scale / UInt64(mss),
            rtt: srtt ?? 1_000_000_000, now: now)
        }
        dupAcks = 0
      }
    }
    // RFC 9768 Appendix A: a duplicate ACK is not superseded when its
    // timestamp echo proves that it answers newly received forward data.
    // Decode its ACE feedback without crediting cumulative bytes a second
    // time. Loss recovery suppresses duplicate-ACK retransmission accounting,
    // not AccECN decoding: RFC 9768 has no recovery exemption.
    if prague != nil, advance <= 0, accurate, newlyAckedTime {
      let mss = max(1, effectiveMss - (recent == nil ? 0 : 12))
      let ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
      let marks = ecnTx.decode(
        ace: ace, newlyAckedBytes: 0, newlyAckedTime: true, mss: mss)
      if let byteDelta = accByteDecode, let exact = byteDelta.ceBytes {
        if exact > 0, marks == .some(0) { ecnCapableSendingDisabled = true }
        if exact > 0 {
          prague?.onAck(
            ackedBytes: 0, ceBytes: Int64(exact), mss: Int64(mss),
            srtt: (srtt ?? 1_000_000_000) / 1_000_000, roundEnd: false)
        }
      } else if let marks, marks > 0 {
        prague?.onAck(
          ackedBytes: 0, ceBytes: Int64(marks) * Int64(mss), mss: Int64(mss),
          srtt: (srtt ?? 1_000_000_000) / 1_000_000, roundEnd: false)
      }
    }
    if advance > 0, !flights.isEmpty {
      una = p.ack
      if case .signaled(_, _, let carrierEnd) = mpInfiniteSend, delta(una, carrierEnd) >= 0 {
        mpInfiniteSend = .active
      }
      var finAcked = false
      while let f = flights.first {
        let end = f.sequence &+ UInt32(f.length)
        if delta(end, una) <= 0 {
          acknowledged(f, p.options.timestampEcho, now)
          rackDeliver(f)
          if f.flags & 1 != 0 { finAcked = true }
          // BBRv3: sequence space confirmed delivered, counted once — a
          // flight SACK already marked is not counted again here.
          if !f.sacked { deliveredTotal &+= UInt64(f.length) }
          recordDelivery(f, now: now)
          flights.removeFirst()
          if let range = f.reference { referenceAcknowledged(range.source, bytes: range.count) }
        } else {
          let trim = delta(una, f.sequence)
          if trim > 0 {
            var g = f
            if let range = g.reference {
              let acked = min(trim, range.count)
              g.reference = range.dropFirst(acked)
              referenceAcknowledged(range.source, bytes: acked)
            }
            g.data.removeFirst(min(trim, g.data.count))
            g.sequence = una
            g.deadline = tcpLater(now, rto)
            if !g.sacked {
              deliveredTotal &+= UInt64(trim)
              g.deliveredAtFirst &+= UInt64(trim)
            }
            flights[0] = g
          }
          break
        }
      }
      if finAcked {
        if state == .finWait1 {
          state = .finWait2
        } else if state == .closing {
          timeWait(now)
        } else if state == .lastAck {
          state = .closed
          persist = nil
          ackPending = false
          return true
        }
      }
    }
    if !p.options.sacks.isEmpty, !flights.isEmpty {
      // RFC 8985 step 1: SACK blocks are deliveries. First block is the
      // most recent; all of them mark sequence space proven received.
      for block in p.options.sacks {
        for i in flights.indices {
          let f = flights[i]
          let end = f.sequence &+ UInt32(f.length)
          // Strict interior overlap: the block covers some of this flight.
          if delta(f.sequence, block.right) < 0, delta(end, block.left) > 0 {
            if !flights[i].sacked {
              flights[i].sacked = true
              deliveredTotal &+= UInt64(f.length)
              rackDeliver(f)
              recordDelivery(f, now: now)
            }
          }
        }
      }
    }
    rackScan(now)
    if advance > 0 {
      // TLP: quiet spells end here; the probe timeout rearms against the
      // next silence. RFC 8985 PTO is max(2 x SRTT, 10 ms) and must stay
      // below the retransmission timeout.
      if !flights.isEmpty {
        let base = srtt ?? rto / 2
        probeDeadline = tcpLater(now, max(10_000_000, min(2 * base, rto)))
      } else {
        probeDeadline = nil
      }
    }
    updatePersist(now)
    if len > 0 {
      let receiveNextBefore = rx.acknowledgement.next
      if !mpChecksumFailed {
        _ = rx.receive(p) { _ in true }
        completeSpanningInbound()
        appendInfiniteInboundContiguous(
          before: infiniteReceiveBefore, finishedBefore: infiniteFinishedBefore)
        if readShut { discardShutInput() }
      }
      let advancedReceiveEdge = delta(rx.acknowledgement.next, receiveNextBefore) > 0
      if rx.acknowledgement.finished || p.flags & 1 != 0 || offset != 0 || mpChecksumFailed
        || (!p.payload.isEmpty && !advancedReceiveEdge)
      {
        // Holes, FIN/control input, checksum failure and in-order duplicates
        // are feedback the sender uses immediately; none may wait behind the
        // delayed-ACK timer.
        acknowledgeImmediately()
      } else if !p.payload.isEmpty {
        acknowledgeDelayedSegment(at: now, segments: p.coalescedSegments)
      }
      if rx.acknowledgement.finished {
        if state == .established {
          state = .closeWait
        } else if state == .finWait1 {
          state = .closing
        } else if state == .finWait2 {
          timeWait(now)
        }
      }
    }
    if var model = bbr {
      // Round trips are counted in the acknowledgment stream: an ACK for
      // data sent after the round began ends it.
      if advance > 0, delta(p.ack, roundSeq) >= 0 {
        roundSeq = next
        model.endRound(now: now)
      }
      if let (flight, _) = sampleDelivery {
        sampleDelivery = nil
        let interval = now > flight.first ? now - flight.first : 0
        let delivered = deliveredTotal &- flight.deliveredAtFirst
        // Scaled bytes/second in overflow-safe integer order: millisecond
        // resolution is fine for a control law whose RTTs are milliseconds.
        let scaledBandwidth: UInt64 =
          interval > 0 && delivered > 0
          ? delivered * BbrControl.scale * 1_000_000 / max(1, interval / 1_000_000)
          : 0
        let lost = newlyLost
        newlyLost = 0
        model.acknowledge(
          BbrControl.Sample(
            scaledBandwidth: scaledBandwidth, deliveredBytes: delivered,
            lostBytes: lost, inflightBytes: UInt64(max(0, congestionInflight)),
            rtt: srtt ?? max(1, interval), appLimited: flight.appLimited, now: now))
      } else if newlyLost > 0 {
        // Loss-only acknowledgment: the model still needs the signal.
        model.acknowledge(
          BbrControl.Sample(
            scaledBandwidth: 0, deliveredBytes: 0, lostBytes: newlyLost,
            inflightBytes: UInt64(max(0, congestionInflight)),
            rtt: srtt ?? 1_000_000, appLimited: false, now: now))
        newlyLost = 0
      }
      bbr = model
    }
    return true
  }
  /// RFC 8985 step 2: record the newest delivery. Retransmitted deliveries
  /// carry their latest send time so reordering comparisons stay ordered.
  /// BBRv3: remember the newest delivery of this acknowledgment so the
  /// input tail can build one rate sample per ACK. Cheap overwrite — the
  /// newest stamp carries the best information.
  private mutating func recordDelivery(_ f: Flight, now: UInt64) {
    guard bbr != nil else { return }
    sampleDelivery = (f, now)
  }

  private mutating func rackDeliver(_ f: Flight) {
    let end = f.sequence &+ UInt32(f.length)
    if delta(end, rackDelivered) > 0 {
      rackDelivered = end
      rackAdvanced = f.lastSent
    } else if end == rackDelivered, f.lastSent > rackAdvanced {
      rackAdvanced = f.lastSent
    }
  }
  /// RFC 8985 step 3-4: a flight is lost when a flight sent after it has
  /// been delivered and it has now been outstanding longer than the
  /// reordering window. The window is a quarter of the minimum RTT. Entry
  /// into recovery is one congestion response per episode, as with fast
  /// retransmit.
  private mutating func rackScan(_ now: UInt64) {
    guard minRtt > 0, !flights.isEmpty else { return }
    let reoWnd = minRtt / 4
    for i in flights.indices {
      let f = flights[i]
      if f.sacked || f.lost { continue }
      // RFC 8985 step 3 ordering: strictly earlier transmission, or the
      // same transmission instant with strictly earlier sequence space.
      // Batched sends share a timestamp and stay distinguishable.
      let end = f.sequence &+ UInt32(f.length)
      let before = f.lastSent < rackAdvanced
        || (f.lastSent == rackAdvanced && delta(end, rackDelivered) < 0)
      guard before, now >= f.lastSent, now - f.lastSent > reoWnd else { continue }
      flights[i].lost = true
      newlyLost &+= UInt64(f.length)
      if recoveryPoint == 0 {
        if prague != nil {
          prague?.onLoss()
        } else if bbr == nil {
          cubic.congestion(now: now)
        }
        recoveryPoint = next
      }
    }
  }
  // Keep the timer independent of loss recovery. A responsive receiver may
  // keep its window closed indefinitely. Its replies do not restart the clock.
  private mutating func updatePersist(_ now: UInt64) {
    if peerWindow == 0 && (!flights.isEmpty || deferred != nil) {
      if persist == nil { persist = PersistTimer(deadline: tcpLater(now, rto), interval: rto) }
    } else {
      if persist != nil, peerWindow > 0, flights.first?.probed == true {
        flights[0].deadline = now
        flights[0].retries = 0
      }
      persist = nil
    }
  }
  private mutating func sendDeferred(_ now: UInt64, _ emit: ([UInt8]) -> Bool) -> Bool {
    guard let d = deferred, start(d.flags, d.data, now, emit, reference: d.reference) else {
      return false
    }
    deferred = nil
    return true
  }
  /// The effective maximum segment: peer advertisement, path MTU and the
  /// PMTUD ceiling, whichever is tightest.
  var effectiveMss: Int {
    min(peerMss, path.mss, pmtuCap ?? Int.max)
  }
  var outputLimit: Int {
    let multipathBytes =
      needsFirstCapableData && next == mpSendBase ? 24 : (mpSendIdsn != 0 ? 28 : 0)
    // Reserve the padded length-11 AccECN option whenever this data segment
    // must carry feedback or the client first-data path probe. Otherwise a
    // full-sized payload would leave no MTU bytes for the required option.
    let accEcnBytes =
      accurate && (accEcnDataProbePending || ecnRxBytes.hasPendingFeedback) ? 12 : 0
    return max(0, effectiveMss - (recent == nil ? 0 : 12) - multipathBytes - accEcnBytes)
  }

  /// Largest concatenated payload this connection may publish as one TSO
  /// superframe. The 60-byte TCP-header reservation is deliberately the
  /// maximum header, not the current one: composition's frame capacity is a
  /// hard memory fact while option use can vary with acknowledgment state.
  /// Zero means no useful superframe can exist on this path.
  private var tcpSegmentationPayloadLimit: Int {
    guard path.tcpSegmentationFrameBytes > 0 else { return 0 }
    let frameCap = min(path.tcpSegmentationFrameBytes, 65_535)
    return max(0, frameCap - path.ip - 60)
  }

  /// TSO is only safe for the plain-TCP data plane. Multipath DSS mappings
  /// bind exact payload spans and AccECN feedback can vary per segment, so
  /// those modes keep independent MSS-sized wire packets. Loss recovery also
  /// keeps ordinary segment-sized retransmission frames; TSO batches only
  /// first transmissions whose flight records remain MSS-granular below.
  private var tcpSegmentationActive: Bool {
    let noMultipath = multipath == nil && mpPassive == nil
    // A failed MP_CAPABLE negotiation leaves a plain-TCP wire connection;
    // TSO is safe there. Proposed or successful multipath is not: DSS bytes
    // bind exact sequence spans and hardware cannot rewrite them per emitted
    // segment.
    let plainAfterFallback = multipathOutcome == .fallback
    guard path.tcpSegmentationFrameBytes > 0, noMultipath || plainAfterFallback,
      mpJoin == nil, mpJoinPassive == nil, mpSendIdsn == 0, mpInfiniteSend == nil, !accurate
    else { return false }
    let segment = outputLimit
    return segment > 0 && tcpSegmentationPayloadLimit > segment
  }


  /// RFC 1191/4443 path-MTU feedback from an ICMP error quoting one of this
  /// connection's own packets. Only decreases apply; errors quoting ancient
  /// larger MTUs or garbage are ignored. Returns the new effective ceiling
  /// when it changed.
  @discardableResult public mutating func reduceMtu(_ mtu: Int) -> Int? {
    let candidate = mtu - path.ip - 20
    guard candidate > 0, candidate < path.mss, pmtuCap == nil || candidate < pmtuCap!
    else { return nil }
    pmtuCap = candidate
    return effectiveMss
  }
  /// Congestion window in bytes.
  var congestionBytes: Int {
    if let bbr { return bbr.congestionBytes }
    let segments = prague != nil ? max(1, prague!.cwndSegmentsX1024 / 1024) : max(1, cubic.segments)
    return segments * max(1, effectiveMss - (recent == nil ? 0 : 12))
  }
  /// Bytes of sequence space sent but not yet cumulatively acknowledged.
  var inFlightBytes: Int { Int(next &- una) }
  /// Bytes still consuming congestion-window budget: outstanding flights
  /// minus what SACK proved delivered and what RACK declared lost.
  var congestionInflight: Int {
    var n = 0
    for f in flights where !f.sacked && !f.lost { n += f.length }
    return n
  }
  /// RFC 9438 admission: the lesser of the peer window and the congestion
  /// window bounds what may be outstanding, minus what already is.
  /// Congestion-window pacing rate in bytes per second: the window the
  /// control law currently admits over the smoothed RTT. Zero means no
  /// estimate yet (no RTT sample) — the pacer treats it as disarmed rather
  /// than inventing a rate. Headroom policy belongs to the control law and
  /// is not applied here.
  public var pacingBytesPerSecond: UInt64 {
    if let bbr { return bbr.pacingRate / BbrControl.scale }
    guard let srtt, srtt > 0 else { return 0 }
    let segments = prague != nil ? max(1, prague!.cwndSegmentsX1024 / 1024) : max(1, cubic.segments)
    return pacingRate(windowBytes: UInt64(segments) * UInt64(max(1, outputLimit)), srttNanos: srtt)
  }

  /// RFC 9293's usable window U = SND.UNA + SND.WND - SND.NXT in
  /// connection-local arithmetic. Since `peerWindow` is already the window
  /// relative to the latest cumulative acknowledgment, U is what remains
  /// after all outstanding sequence space, including SYN/FIN units.
  private var usablePeerWindowBytes: Int {
    max(0, peerWindow - inFlightBytes)
  }

  var sendAllowance: Int {
    // The receiver window is a hard sequence-space bound. Congestion
    // recovery may subtract SACKed or lost flights from the congestion
    // inflation measure, but it can never create usable receiver window
    // beyond SND.UNA + SND.WND.
    min(usablePeerWindowBytes, max(0, congestionBytes - congestionInflight))
  }

  /// RFC 9293 §3.8.6.2.1 rules 1–3 for data already queued in TCP. Every
  /// data frame this connection publishes carries PSH, so rule 2 applies
  /// when the whole queued amount fits in the usable window. The half-window
  /// comparison rounds up because the rule is a fraction of a byte-counted
  /// window; using floor arithmetic would permit a one-octet emission when
  /// Max(SND.WND) is three.
  private func senderSwsWindowPermits(queued: Int, usable: Int) -> Bool {
    guard queued > 0, usable > 0 else { return false }
    let covered = min(queued, usable)
    let segment = outputLimit
    if segment > 0, covered >= segment { return true }
    // RFC 9293 puts the SND.NXT = SND.UNA conditions in brackets because
    // they are imposed by Nagle. TCP_NODELAY disables exactly that inhibition;
    // it does not relax the usable-window arithmetic itself.
    // SYN/FIN control units occupy sequence space for window arithmetic but
    // are not outstanding payload for Nagle. Fast Open depends on this
    // distinction: a cookie-validated server may send a small response while
    // its SYN/ACK is still the only unacknowledged sequence unit.
    guard !corkSmallWrites || !hasUnacknowledgedPayload else { return false }
    if queued <= usable { return true }
    return covered >= max(1, (maxPeerWindow + 1) / 2)
  }

  /// Sender-SWS admission for kernel-owned buffered output. Rule 4's
  /// override timer starts only when output is actually inside the TCP
  /// sender; exact one-shot writes remain outside until they can publish.
  private mutating func senderSwsOutputAllowance(at now: UInt64) -> Int {
    let queued = output.count
    guard queued > 0 else {
      senderSwsOverrideDeadline = nil
      return 0
    }
    let usable = usablePeerWindowBytes
    if senderSwsWindowPermits(queued: queued, usable: usable) {
      senderSwsOverrideDeadline = nil
      return min(queued, usable)
    }
    guard usable > 0 else { return 0 }
    if let deadline = senderSwsOverrideDeadline, now >= deadline {
      // Keep the fired deadline latched until consumeOutput proves emission.
      // Congestion control can independently make sendAllowance zero exactly
      // when the override fires; rearming then would defeat the RFC's
      // deadlock-avoidance purpose even though no byte could legally leave.
      return min(queued, usable)
    }
    if senderSwsOverrideDeadline == nil {
      senderSwsOverrideDeadline = tcpLater(now, tcpSenderSwsOverrideNanos)
    }
    return 0
  }

  /// RFC 9293's small-segment avoidance (the Nagle algorithm) as an
  /// emission rule: while any payload byte remains unacknowledged, fresh
  /// output is emitted only in whole effective-MSS segments. A writer can
  /// always start a small first flight when nothing is outstanding, and
  /// TCP_NODELAY (`corkSmallWrites == false`) disables the inhibition.
  /// Bytes that fail this test stay kernel-owned in `output`; they are not
  /// rejected back to the endpoint after acceptance.
  private var hasUnacknowledgedPayload: Bool {
    flights.contains { $0.payloadBytes > 0 }
  }
  private func nagleEmission(_ bytes: Int) -> Int {
    guard bytes > 0, corkSmallWrites, hasUnacknowledgedPayload else { return bytes }
    let segment = outputLimit
    guard segment > 0 else { return 0 }
    return bytes - bytes % segment
  }
  var outputRoom: Int {
    // SendBuffer is a payload-occupancy budget, so already staged bytes count
    // once and only the remaining budget admits fresh application bytes. An
    // ArraySlice can append after a nonzero start index, and keeping partially
    // drained output does not duplicate occupancy: output and flights are
    // disjoint ownership stages, both counted in sendBufferedBytes.
    joinCanSend && !mpJoinRejectPending && !multipathProtocolResetPending
      && emptyCloseProof == nil && outputStateAllowed && !writeShut ? sendBufferRemaining : 0
  }
  /// Called only at send commit under the stream lock. No transport callback
  /// runs while the client's completion port is locked.
  mutating func enqueueOutput<C: Collection>(_ bytes: C, flags: UInt32, at now: UInt64)
  where C.Element == UInt8 {
    precondition(bytes.count <= outputRoom)
    if bytes.isEmpty { return }
    let fresh = output.isEmpty
    output.append(contentsOf: bytes)
    bytesSent += UInt64(bytes.count)
    if flags & 2 == 0 || flags & 1 != 0 || output.count == outputLimit {
      corkUntil = nil
    } else if fresh, corkSmallWrites {
      corkUntil = tcpLater(now, 200_000_000)
    }
  }
  private mutating func consumeOutput(_ count: Int) {
    output.removeFirst(count)
    senderSwsOverrideDeadline = nil
  }
  /// Whether a send may hand the stream a range of pinned memory instead of
  /// bytes. Multipath mappings and Fast Open carry payload the stream must
  /// read, so those connections copy.
  var acceptsReferencedOutput: Bool {
    mpJoin == nil && mpJoinPassive == nil && !mpExternalMappings && mpSendIdsn == 0
      && (multipathOutcome == nil || multipathOutcome == .fallback)
      && state != .synSent && state != .synReceived && outputRoom > 0
  }
  /// Queue a whole range of a pinned source behind the output already
  /// accepted. The stream holds the source until every byte is acknowledged
  /// or given up, then reports it to `sink`. The send buffer budget admits
  /// the range when it has any room: the memory is the sender's own.
  mutating func enqueueReferencedOutput(
    _ range: TcpReference, sink: TcpReferenceSink, at now: UInt64
  ) -> Bool {
    guard range.count > 0, range.offset >= 0, acceptsReferencedOutput, stamp(now) else {
      return false
    }
    referenceSink = sink
    referenceHolds.append((range.source, range.count))
    output.append(range)
    bytesSent += UInt64(range.count)
    corkUntil = nil
    return true
  }
  /// Queue a source range and drain what the windows admit.
  mutating func writeReferenced(
    _ range: TcpReference, sink: TcpReferenceSink, at now: UInt64, emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard enqueueReferencedOutput(range, sink: sink, at: now) else { return false }
    _ = drainOutput(at: now, emit: emit)
    return true
  }
  /// Sources this connection still holds.
  var heldReferenceCount: Int { referenceHolds.count }
  /// Bytes of the oldest held source were acknowledged.
  private mutating func referenceAcknowledged(_ source: UInt64, bytes: Int) {
    guard bytes > 0, let head = referenceHolds.first, head.source == source else { return }
    if head.remaining > bytes {
      referenceHolds[0].remaining = head.remaining - bytes
    } else {
      referenceHolds.removeFirst()
      referenceSink?.released.append((source, true))
    }
  }
  /// The connection gives up every source it holds. Flights keep their
  /// sequence space but no longer name released memory.
  private mutating func releaseAllReferences() {
    guard !referenceHolds.isEmpty else { return }
    for hold in referenceHolds { referenceSink?.released.append((hold.source, false)) }
    referenceHolds.removeAll()
  }
  /// Stop reading `source`: copy the bytes of it that are queued or not yet
  /// acknowledged into the stream, which then owns them like any written
  /// bytes. Used when the sender withdraws its memory before the bytes are
  /// acknowledged. False when the memory could not be read: sequence
  /// space the connection committed then has no bytes and the caller must
  /// reset it.
  mutating func adoptReferences(_ source: UInt64, read: (Int, Int) -> [UInt8]?) -> Bool {
    guard let index = referenceHolds.firstIndex(where: { $0.source == source }) else {
      return true
    }
    var readable = output.adopt(source, read: read)
    if readable, case .referenced(let range)? = deferred, range.source == source {
      if let copy = read(range.offset, 1), copy.count == 1 {
        deferred = .byte(copy[0])
      } else {
        readable = false
      }
    }
    var i = flights.startIndex
    while readable, i < flights.endIndex {
      if let range = flights[i].reference, range.source == source {
        if let copy = read(range.offset, range.count), copy.count == range.count {
          flights[i].data = copy
          flights[i].reference = nil
        } else {
          readable = false
        }
      }
      i += 1
    }
    guard readable else { return false }
    referenceHolds.remove(at: index)
    referenceSink?.released.append((source, false))
    return true
  }
  /// Frame one retransmission within the current MTU and option budget. A
  /// previously published MPTCP mapping remains immutable when this splits
  /// its payload: the first fragment repeats the original full mapping and
  /// checksum, while the immutable binding lets later contiguous fragments
  /// complete the same mapping. Clearing FIN on a truncated frame preserves
  /// TCP sequence-space truth; the final fragment carries it.
  private func retransmissionFrame(_ f: Flight) -> (
    flags: UInt8, data: [UInt8], reference: TcpReference?
  )? {
    guard f.flags & 2 == 0 else { return (f.flags, [], nil) }
    guard f.payloadBytes > 0 else { return (f.flags, [], nil) }
    let limit = outputLimit
    guard limit > 0 else { return nil }
    if let range = f.reference {
      let count = min(range.count, limit)
      var flags = f.flags
      if count < range.count { flags &= ~1 }
      return (flags, [], range.prefix(count))
    }
    let count = min(f.data.count, limit)
    var flags = f.flags
    if count < f.data.count { flags &= ~1 }
    return (flags, Array(f.data.prefix(count)), nil)
  }

  /// Drain kernel-owned output as wire transmissions permit. Returning false
  /// means nothing new published; accepted bytes can remain buffered by Nagle,
  /// congestion, the peer window or egress backpressure.
  @discardableResult
  private mutating func drainOutput(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    outputEgressBackpressured = false
    guard deferred == nil, !output.isEmpty, now >= (corkUntil ?? 0) else { return false }
    if peerWindow == 0 {
      if let range = output.headReference {
        deferred = .referenced(range.prefix(1))
      } else if let first = output.firstByte {
        deferred = .byte(first)
      } else {
        return false
      }
      consumeOutput(1)
      updatePersist(now)
      return false
    }
    // Pipeline: drain as much of the backing store as the lesser of the
    // peer and congestion windows admits. Without segmentation offload
    // each flight is one segment. With TSO the first publication may be
    // one superframe, but startTsoBatch still installs MSS-granular
    // flights underneath it, preserving loss and acknowledgment behavior.
    let payload = max(1, outputLimit)
    var progressed = false
    while !output.isEmpty {
      let tsoLimit = tcpSegmentationActive ? tcpSegmentationPayloadLimit : payload
      let swsAllowance = senderSwsOutputAllowance(at: now)
      let allowance = min(sendAllowance, tsoLimit, swsAllowance)
      // One segment is owned bytes or one source range, so emission stops
      // at the end of the head run.
      let n = min(nagleEmission(min(allowance, output.count)), output.headRun)
      guard n > 0 else { break }
      let range = output.headReference
      if tcpSegmentationActive, n > payload {
        guard
          startTsoBatch(
            range == nil ? output.prefixBytes(n) : [], reference: range?.prefix(n), at: now,
            emit: emit)
        else {
          outputEgressBackpressured = true
          return progressed
        }
        consumeOutput(n)
        progressed = true
        continue
      }
      let ordinary = min(n, payload)
      guard ordinary > 0,
        start(
          0x18, range == nil ? output.prefixBytes(ordinary) : [], now, emit,
          reference: range?.prefix(ordinary))
      else {
        outputEgressBackpressured = true
        return progressed
      }
      consumeOutput(ordinary)
      progressed = true
    }
    return progressed
  }

  /// Called at incoming events, writable-device notifications and timer expiry.
  /// Egress policy, pacing and challenge-ACK rate limiting precede publication.
  @discardableResult public mutating func pump(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    guard stamp(now) else { return false }
    if mpJoinRejectPending {
      let body = MpTcpRst(transient: false, reason: 1).encode()
      let options: [UInt8] = [30, UInt8(2 + body.count)] + body
      let ack = rx.acknowledgement
      let frame = path.encode(
        next, ack.next, 0x04, UInt32(min(65535, ack.window >> receiveShift)), options, [], ae: false)
      guard emit(frame) else { return false }
      abort()
      return true
    }
    if multipathProtocolResetPending {
      return resetForMultipathError(reason: 1, at: now, emit: emit)
    }
    if joinProofOwed {
      guard publish(next, 16, [], emit) else { return false }
      ackPending = false
      return true
    }
    if case .awaiting(let deadline, let interval, let retries) = joinConfirmation {
      guard now >= deadline else { return false }
      if retries >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      guard publish(next, 16, [], emit, joinProof: true) else { return false }
      let nextInterval = min(60_000_000_000, interval * 2)
      joinConfirmation = .awaiting(
        deadline: tcpLater(now, nextInterval), interval: nextInterval, retries: retries + 1)
      return true
    }
    if joinReplyPending {
      guard publish(next, 16, [], emit) else { return false }
      joinReplyPending = false
      ackPending = false
      return true
    }
    if let proof = emptyCloseProof, let timeout = userTimeout,
      now >= tcpLater(proof.started, timeout)
    {
      abort()
      state = .timedOut
      return false
    }
    if var proof = emptyCloseProof, now >= proof.deadline {
      if proof.retries >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      if !proof.probePending {
        // The proof establishes the listener; the out-of-window probe
        // requests a DSS ACK without consuming TCP or data sequence space.
        guard publish(next, 16, [], emit, capableProof: true) else {
          proof.deadline = tcpLater(now, 1)
          emptyCloseProof = proof
          return false
        }
        proof.probePending = true
      }
      guard publish(una &- 1, 16, [], emit) else {
        proof.deadline = tcpLater(now, 1)
        emptyCloseProof = proof
        return false
      }
      ackPending = false
      proof.probePending = false
      proof.retries += 1
      proof.deadline = tcpLater(now, proof.interval)
      proof.interval = min(60_000_000_000, proof.interval * 2)
      emptyCloseProof = proof
      return true
    }
    // RFC 5482: unacknowledged output outlived the user timeout. Checked
    // before any retransmission — death is death, and the retry budget does
    // not extend a ceiling the application set.
    if let timeout = userTimeout, let first = flights.first,
      now >= tcpLater(first.first, timeout), state != .closed, state != .reset,
      state != .timedOut
    {
      abort()
      state = .timedOut
      return false
    }
    if state == .timeWait, now >= expires {
      state = .closed
      ackPending = false
    }
    if state == .synReceived, var f = flights.first, f.flags == 2 {
      // A crossed SYN changes the response, not SND.NXT. Keep the same
      // outstanding sequence position even if publication has to retry.
      guard publish(f.sequence, 18, [], emit) else { return false }
      f.flags = 18
      f.deadline = tcpLater(now, rto)
      flights[0] = f
      return true
    }
    if var timer = persist, now >= timer.deadline {
      if timer.unanswered >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      if let f = flights.first {
        // Never resend an entire old flight through a newly closed window.
        guard
          publish(
            f.sequence, f.flags, Array(f.data.prefix(1)), emit, reference: f.reference?.prefix(1))
        else { return false }
      } else if !sendDeferred(now, emit) {
        return false
      }
      if !flights.isEmpty { flights[0].probed = true }
      ackPending = false
      timer.interval = min(60_000_000_000, timer.interval * 2)
      timer.deadline = tcpLater(now, timer.interval)
      timer.unanswered += 1
      persist = timer
      return true
    }
    if peerWindow > 0, deferred != nil { return sendDeferred(now, emit) }
    if retransmitNeeded {
      // Fast retransmit: one resend of the oldest outstanding flight, no
      // backoff, no retry-count cost.
      guard var f = flights.first else {
        retransmitNeeded = false
        return pumpTail(at: now, emit: emit)
      }
      if f.fastOpenContinuation {
        // RFC 7413 §5.1: data after SND.UNA belongs in the first ACK. That
        // sequence space was already committed in the SYN, so when it is
        // larger than one post-handshake segment the continuation drains in
        // consecutive MSS-sized packets rather than becoming loss recovery.
        var offset = 0
        var emitted = false
        var firstCapable = false
        while offset < f.data.count {
          guard outputLimit > 0 else {
            flights[0] = f
            ackPending = firstCapable
            return emitted
          }
          let count = min(outputLimit, f.data.count - offset)
          let end = offset + count
          var flags = f.flags
          if end < f.data.count { flags &= ~1 }
          let sequence = f.sequence &+ UInt32(offset)
          let chunk = Array(f.data[offset..<end])
          if firstCapableData(seq: sequence, data: chunk) != nil { firstCapable = true }
          guard publish(sequence, flags, chunk, emit) else {
            // A publisher refusal after earlier chunks leaves the marker set;
            // retrying from the head duplicates already emitted bytes, which
            // TCP permits and is safer than skipping unemitted suffix bytes.
            if emitted {
              flights[0] = f
              ackPending = firstCapable
              return true
            }
            return false
          }
          emitted = true
          offset = end
        }
        f.fastOpenContinuation = false
        flights[0] = f
        retransmitNeeded = false
        ackPending = firstCapable
        return emitted
      }
      guard let frame = retransmissionFrame(f) else {
        retransmitNeeded = false
        return pumpTail(at: now, emit: emit)
      }
      let firstCapable = firstCapableData(seq: f.sequence, data: frame.data) != nil
      guard publish(f.sequence, frame.flags, frame.data, emit, reference: frame.reference) else {
        return false
      }
      retransmitNeeded = false
      ackPending = firstCapable
      return true
    }
    // RFC 8985 loss repair: RACK-declared flights rejoin the congestion
    // budget as they retransmit, so the same admission math bounds repair
    // and new data. Sequence order is flight order.
    var rackProgress = false
    for i in flights.indices {
      let f = flights[i]
      if !f.lost { continue }
      if f.length > sendAllowance { break }
      guard let frame = retransmissionFrame(f),
        publish(f.sequence, frame.flags, frame.data, emit, reference: frame.reference)
      else { return rackProgress }
      var g = f
      g.lost = false
      g.lastSent = now
      g.deadline = tcpLater(now, rto)
      flights[i] = g
      rackProgress = true
    }
    if rackProgress { return true }
    if let probe = probeDeadline, now >= probe, persist == nil, !flights.isEmpty,
      let head = flights.first, now < head.deadline
    {
      // RFC 8985 TLP: the timeout fired before any retransmission deadline,
      // so loss is uncertain rather than sure. Prefer new data when the
      // drain below can publish it; otherwise resend the tail flight to
      // force an acknowledgment that feeds RACK.
      probeDeadline = nil
      if output.isEmpty || sendAllowance <= 0 {
        guard let last = flights.last, let frame = retransmissionFrame(last),
          publish(last.sequence, frame.flags, frame.data, emit, reference: frame.reference)
        else { return false }
        var g = last
        let stamp = localTimestamp
        g.stamp = stamp == g.stamp ? nil : stamp
        g.lastSent = now
        flights[flights.count - 1] = g
        ackPending = false
        return true
      }
    }
    if persist == nil, var f = flights.first, now >= f.deadline {
      if f.retries >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      let synResend = f.flags & 2 != 0
      // RFC 7413 compatibility: SYN retransmissions omit Fast Open data and
      // cookie options. The original data remains sequence-space committed
      // in the flight and falls back to post-handshake retransmission.
      let frame =
        synResend ? (flags: f.flags, data: [UInt8](), reference: nil) : retransmissionFrame(f)
      guard let frame,
        publish(
          f.sequence, frame.flags, frame.data, emit, omitFastOpen: synResend,
          reference: frame.reference)
      else { return false }
      let stamp = localTimestamp
      f.stamp = stamp == f.stamp ? nil : stamp
      f.lastSent = now
      f.retries += 1
      rto = min(60_000_000_000, rto * 2)
      f.deadline = tcpLater(now, rto)
      flights[0] = f
      if prague != nil {
        prague?.onTimeout()
      } else {
        if var model = bbr {
          model.timeout(inflight: UInt64(max(0, congestionInflight)))
          bbr = model
        } else {
          cubic.timeout(now: now)
        }
      }
      probeDeadline = nil
      ackPending = false
      return true
    }
    if drainOutput(at: now, emit: emit) { return true }
    if writeShut, output.isEmpty, flights.isEmpty, deferred == nil,
      state == .established || state == .closeWait
    {
      return finish(at: now, emit: emit)
    }
    if let r = keepaliveProbe(at: now, emit: emit) { return r }
    guard ackPending else { return false }
    if delayedAckPending, let due = ackNotBefore, now < due { return false }
    guard publish(next, 16, [], emit) else {
      ackRetryPending = true
      return false
    }
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    return true
  }
  /// Reentered when a scheduled fast retransmit finds nothing outstanding.
  /// RFC 1122 §4.2.3.6: a probe is a bare acknowledgment one octet below
  /// SND.UNA — stale enough that a live peer must answer with a fresh ACK
  /// and a half-open peer must reset, without consuming sequence space.
  /// Probes run only while nothing is owed in either direction: a busy or
  /// retransmitting connection is already bounded by its own timers.
  private mutating func keepaliveProbe(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool? {
    guard let ka = keepalive, ka.count > 0, ka.interval > 0,
      state == .established || state == .closeWait,
      flights.isEmpty, deferred == nil, persist == nil, output.isEmpty
    else { return nil }
    guard now - lastInput >= ka.idle else { return nil }
    let due = keepaliveProbeDue ?? lastInput &+ ka.idle
    guard now >= due else { return nil }
    if keepaliveUnanswered >= ka.count {
      abort()
      state = .timedOut
      return false
    }
    guard publish(una &- 1, 16, [], emit) else { return false }
    keepaliveUnanswered += 1
    keepaliveProbeDue = tcpLater(now, ka.interval)
    ackPending = false
    return true
  }
  private mutating func pumpTail(at now: UInt64, emit: ([UInt8]) -> Bool) -> Bool {
    guard ackPending else { return false }
    if delayedAckPending, let due = ackNotBefore, now < due { return false }
    guard publish(next, 16, [], emit) else {
      ackRetryPending = true
      return false
    }
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    return true
  }
}
