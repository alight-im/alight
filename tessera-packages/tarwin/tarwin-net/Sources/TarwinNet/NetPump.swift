import TarwinNetIPv6
/// Timer-driven connection pump core (COMPOSITION.md §4): the serialized
/// coordination point between the connection table, the deadline registry
/// and per-connection pacing. Owns no rings and no endpoints — the owner
/// publishes egress into the interface queue with the `notBefore` this
/// computes, feeds input segments in, and drives cycles on timers, writable
/// notifications and inbound traffic.
///
/// Pacing model: a paced packet is never delayed here. It is published
/// immediately into the interface queue carrying its departure time, and
/// the queue's fair scheduler holds it until due (§21.5). Congestion-
/// control rate computation is the control law's integration problem —
/// this layer only applies rates it is given.

/// One published packet with its scheduling metadata.
public struct NetEgress: Equatable {
  public let connection: UInt64
  public let bytes: [UInt8]
  public let notBefore: UInt64
  /// 5-tuple flow identity for the fair queue.
  public let flow: UInt64
  /// QoS background marking (§21.5): traffic of an endpoint a `Background`
  /// thread created yields on congested links. The worker marks the
  /// endpoint's connection or listener (`NetPump.setBackground`); streams
  /// a marked listener establishes and subflows joining a marked session
  /// inherit the mark.
  public let background: Bool
  /// TCP payload bytes in each hardware-emitted segment when `bytes` is a
  /// TSO superframe; zero for an ordinary packet. The transport keeps its
  /// own loss state MSS-granular — this field is only the interface action.
  public let tcpSegmentSize: UInt32
  /// Opaque kernel packet metadata produced by a packet-filter mark verdict.
  /// Zero means unmarked. The mark is kernel policy metadata, not wire bytes
  /// or driver-ring offload state; tunnel handoff preserves it exactly.
  public let packetMark: UInt64
  /// When set, the UDP checksum field is only the pseudo-header seed owed
  /// to checksum hardware. Software-fragmented datagrams always carry the
  /// complete checksum: their non-first fragments contain no UDP header for
  /// hardware to find, so no checksum offload may touch any fragment.
  public let udpChecksumPartial: Bool
  /// When set, `bytes` is the IP and TCP headers only and this range of a
  /// pinned source is the payload that follows them (§21.2).
  public let payloadReference: TcpReference?
  /// The TCP checksum field in `bytes` is the folded, not complemented sum
  /// of the pseudo header and TCP header; the payload's sum is still owed.
  public let referenceChecksumPartial: Bool
  /// Bytes this packet occupies on the wire before any segmentation.
  public var frameBytes: Int { bytes.count + (payloadReference?.count ?? 0) }

  public init(
    connection: UInt64, bytes: [UInt8], notBefore: UInt64, flow: UInt64, background: Bool,
    tcpSegmentSize: UInt32 = 0, packetMark: UInt64 = 0, payloadReference: TcpReference? = nil,
    referenceChecksumPartial: Bool = false, udpChecksumPartial: Bool = false
  ) {
    self.payloadReference = payloadReference
    self.referenceChecksumPartial = referenceChecksumPartial
    self.udpChecksumPartial = udpChecksumPartial
    self.connection = connection
    self.bytes = bytes
    self.notBefore = notBefore
    self.flow = flow
    self.background = background
    self.tcpSegmentSize = tcpSegmentSize
    self.packetMark = packetMark
  }
}

/// Transport-state object whose endpoint-visible state may have changed.
/// The pump records object identity at the mutation point so the worker's
/// readiness renderer never scans unrelated endpoints to discover input,
/// timer or error effects. Ids are typed: connection/listener ids live in
/// the transport namespace while datagram/raw ids are endpoint koids.
public enum PumpSignalObject: Hashable {
  case connection(UInt64)
  case listener(UInt64)
  /// A multipath session whose endpoint-visible receive plane may have
  /// changed through any subflow. Session input is connection-addressed;
  /// without this identity the worker would have to scan endpoints to find
  /// the one session owning an internal joined subflow.
  case session(UInt64)
  case datagram(UInt64)
  case raw(UInt64)
}

public final class NetPump {
  public let table: ConnectionTable
  /// Connection and listener deadlines in fixed owner memory (decision
  /// NET-153). The two id namespaces are disjoint, so connection capacity
  /// plus listener capacity is the exact worst simultaneous arming count.
  private let timerStore: TimerHeapStore
  private let timers: TimerHeap
  /// Timer-pass snapshot memory in the same exact object geometry as the
  /// registry itself (decision NET-175). Servicing one initially due object
  /// can arm its immediate retry; keeping the pass snapshot in fixed owner
  /// memory makes that retry boundary exact without a pass allocation.
  private let objectSnapshotStore: PumpObjectListStore
  private let timerDueObjects: PumpObjectList
  /// Egress-retry and subflow-service pass snapshots in fixed owner memory
  /// (decision NET-175). Service mutates the indexed state being walked, so
  /// each pass first snapshot exactly the live objects it may service. The
  /// retry list is bounded by connection-table geometry and the subflow list
  /// by the pipe's fixed subflow geometry.
  private let egressRetryObjectStore: PumpObjectListStore
  private let egressRetryObjects: PumpObjectList
  private let subflowServiceObjectStore: PumpObjectListStore
  private let subflowServiceObjects: PumpObjectList
  /// Session-service pass snapshot in exact session-table geometry
  /// (decision NET-175). Servicing one session re-arms its subflows after
  /// the session borrow, and that re-arm can adopt a newly established
  /// multipath connection — inserting another session object. The pass
  /// therefore walks pass-start ids from fixed memory rather than visiting
  /// the object table while service mutates it.
  private let sessionServiceObjectStore: PumpObjectListStore
  private let sessionServiceObjects: PumpObjectList
  /// Per-connection/listener departure pacing in the same exact object
  /// geometry as the timer registry (decision NET-155). UDP and ICMP flow
  /// keys are endpoint-addressed rather than object ids and remain separate.
  private let pacerStore: FlowPacerTableStore
  private let pacers: FlowPacerTable
  /// Last-reported state per connection, for transition notification.
  /// Endpoint completions (§15 connect/accept) and waitAsync signals are
  /// composition's rendering of these transitions.
  private let stateStore: TcpStateTableStore
  private let states: TcpStateTable
  /// Ordered transition backlog in fixed owner memory (decision NET-147).
  /// Composition's drain still returns hosted arrays at the API boundary;
  /// the pump's own backlog can no longer grow with repeated input and timer
  /// events behind kernel composition.
  private let transitionStore: TcpTransitionLogStore
  private let transitions: TcpTransitionLog
  /// Conservative endpoint-readiness invalidations since composition last
  /// drained them, in fixed owner memory (decision NET-150). A mark is
  /// enough: duplicate input events do not change the answer, and even if a
  /// user of NetPump never drains, storage is bounded by the registered
  /// objects rather than by packet count. Explicit session geometry makes
  /// that object population exact (decision NET-157).
  private let signalObjects: FixedPumpSignalMarks
  /// Loopback reinjection queue: frames published onto a loopback
  /// interface return as input on the next cycle, per the interface
  /// kind's contract (driverless, no rings — input reinjection IS the
  /// transmit path). Composition routes them back through inputWire,
  /// which is the only correct re-entry: demux, reassembly and listener
  /// scan all apply to looped traffic exactly as to wire traffic. The
  /// queue itself is fixed memory (decision NET-133); the hosted owner
  /// below only retains that memory while the pump lives.
  private let loopbackStore: LoopbackQueueStore
  private let loopbackQueue: LoopbackQueue
  /// Fixed contiguous input scratch for the rare reinjected frame split by
  /// the end of the loopback byte ring (decision NET-186). Frames already
  /// contiguous in the ring are parsed where they lie and never touch this.
  private let loopbackInputStore: LoopbackInputScratchStore
  /// Registered UDP mailboxes by koid. Input demux indexes them by
  /// family+destination port in fixed owner memory (decision NET-151): a
  /// packet never scans unrelated endpoints, while each exact key's
  /// registration-order chain preserves overlapping-bind and multicast
  /// replication order exactly. Reverse koid lookup is a fixed reference
  /// table beside it (decision NET-166), so no dictionary grows behind the
  /// composition owner even though endpoint objects themselves belong to
  /// the hosted object system.
  private let mailboxObjectStore: PumpObjectReferenceStore<UdpMailbox>
  private let mailboxObjects: PumpObjectReferenceTable<UdpMailbox>
  private let datagramChainStore: PumpDatagramChainStore
  private let datagramChains: PumpDatagramChains
  /// Registered raw/ICMP endpoint mailboxes. These are independent taps:
  /// every matching endpoint receives a copy and normal protocol demux
  /// always continues afterward. Input indexes candidates by family,
  /// interface generation, transport protocol and bound local in fixed
  /// owner memory (decision NET-152); registration ordinals merge the
  /// exact/wildcard buckets in the original binding order without scanning
  /// unrelated taps. Reverse koid lookup uses the same fixed reference-table
  /// form as UDP endpoints (decision NET-166).
  private let rawMailboxObjectStore: PumpObjectReferenceStore<RawMailbox>
  private let rawMailboxObjects: PumpObjectReferenceTable<RawMailbox>
  private let rawChainStore: PumpRawChainStore
  private let rawChains: PumpRawChains
  private var nextRawMailboxOrdinal: UInt64 = 0
  /// Explicitly paced non-connection flow state by flow hash in fixed owner
  /// memory (decision NET-158). Datagrams, ICMP control traffic and other
  /// connectionless egress have no object id, but the fair queue still needs
  /// per-flow departure spacing once composition gives a flow a rate. An
  /// unconfigured flow is stateless: zero rate is exactly unpaced, so emitting
  /// it never consumes table capacity. `setDatagramRate` admits keyed state
  /// explicitly and reports refusal when this geometry is full; setting zero
  /// releases the state again.
  private let flowPacerStore: FlowPacerTableStore
  private let flowPacers: FlowPacerTable
  /// Interface checksum-offload consumption: composition sets this once
  /// when the worker's interface completes UDP checksums in hardware.
  /// Loopback-kind interfaces never set it — their frames are validated
  /// entirely in software.
  public var udpChecksumOffload = false
  /// Interface TCP checksum-offload consumption: composition sets this
  /// once when the worker's interface completes TCP checksums in hardware.
  /// Stamped onto every path the pump constructs or adopts and passed to
  /// reset encoding; loopback-kind interfaces never set it.
  public var tcpChecksumOffload = false
  /// Largest IP packet bytes the composition can publish to a TCP-
  /// segmentation-capable interface, zero when unavailable. Stamped onto
  /// connection paths; the value already accounts for the transmit bridge's
  /// copy-slot capacity so a superframe cannot become unpublishable after
  /// the transport accepted it.
  public var tcpSegmentationFrameBytes = 0
  /// Interface UDP-segmentation capability for explicit datagram trains.
  /// It is never a substitute for IP fragmentation of one endpoint datagram:
  /// segmentation creates independent UDP datagrams and would change the
  /// send's endpoint semantics. Composition sets this once per worker
  /// generation.
  public var udpSegmentationOffload = false
  /// Fragment reassembly in front of protocol demux. Bounded; expiry rides
  /// the input path and the pump's timer cycle.
  private var reassembler: IpReassembler
  /// Monotonic IPv6 fragment identification stream. One stream for every
  /// destination is stronger than the RFC 8200 per-(source,destination)
  /// uniqueness requirement; composition entropy chooses its starting point.
  private var ipv6FragmentIdentification: UInt32 = 0
  /// Fixed unfragmented-datagram and current-fragment scratch of source
  /// fragmentation (decision NET-180). Oversized UDP output streams one
  /// fragment at a time through this memory rather than materializing a
  /// vector whose size peer-visible payload length chooses.
  private let udpFragmentationStore: UdpFragmentationScratchStore
  /// Fixed current-packet scratch of UDP output (decisions NET-181 and
  /// NET-183). Singleton datagrams, referenced egress headers,
  /// software-segmentation output and receive-train re-heading stream one
  /// packet at a time through this memory rather than materializing a vector
  /// whose size peer-visible payload length chooses.
  private let udpSegmentationStore: UdpSegmentationScratchStore
  /// Fixed current-packet scratch of ICMP generation (decision NET-182).
  /// Echo requests and replies, port-unreachable and Parameter Problem
  /// packets are written directly into this memory and copied synchronously
  /// across the hosted egress boundary rather than first materializing as a
  /// temporary array.
  private let icmpGenerationStore: IcmpGenerationScratchStore
  /// Fixed current-packet scratch of TCP reset generation (decision
  /// NET-189). The reset writer uses this exact protocol-sized extent and
  /// the hosted boundary copies it synchronously; unmatched input therefore
  /// never allocates a temporary packet merely to construct the reply.
  private let tcpResetStore: TcpResetScratchStore
  /// IGMP/MLD host state per interface in fixed owner memory (decision
  /// NET-160). Tables are created lazily inside premeasured interface slots;
  /// reports and leaves emit paced like all egress, and an idle interface
  /// releases its slot without ever growing storage with group count.
  private let membershipStore: PumpMembershipStore
  private let membershipV4: GroupMembershipSet
  private let membershipV6: GroupMembershipSet
  /// Interfaces found idle while membership service is walking one family
  /// (decision NET-175). Releasing inside the walk would mutate the index
  /// being visited; the fixed snapshot's capacity is exactly the measured
  /// interface geometry of that family set.
  private let membershipIdleStore: PumpObjectListStore
  private let membershipIdleInterfaces: PumpObjectList
  /// Uniform value in [0, bound) for query-response delays (RFC 2236 §3,
  /// RFC 2710 §4). Composition installs its entropy source; the default
  /// spreads responses without one.
  public var membershipRandom: ((UInt64) -> UInt64)?
  private var membershipSequence: UInt64 = 0x9e37_79b9_7f4a_7c15
  private func membershipDelay(_ bound: UInt64) -> UInt64 {
    guard bound > 0 else { return 0 }
    if let membershipRandom { return membershipRandom(bound) % bound }
    // SplitMix64 step: spreads responses when no entropy source is set.
    membershipSequence &+= 0x9e37_79b9_7f4a_7c15
    var z = membershipSequence
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return (z ^ (z >> 31)) % bound
  }
  /// ICMP error generation rate limiter (RFC 1122/4443 both require one):
  /// token bucket, one error per refill interval, burst of capacity.
  /// Composition tunes both; the interval is in the pump's timebase.
  public var icmpErrorCapacity = 8, icmpErrorRefill: UInt64 = 1_000_000_000
  /// Whether echo requests are answered (the ping service). Composition's
  /// policy knob; default on per the ICMP host requirements.
  public var echoAnswers = true
  /// RFC 1122 delayed-acknowledgement policy for transport connections this
  /// composition creates. Zero preserves immediate-ACK mechanism behavior;
  /// NetWorker installs the positive bounded policy used by the kernel stack.
  var delayedAcknowledgementDelay: UInt64 = 0
  /// Outstanding ping echo requests and their completed outcomes in fixed
  /// owner memory (decisions NET-104 and NET-154): the composition ping
  /// client uses one fixed identifier, so sequence alone disambiguates, a
  /// keyed index finds one request at the same cost however many are
  /// outstanding, and expiry is a prefix sweep of the emission chain rather
  /// than a scan of everything waiting. Explicit capacity makes a burst of
  /// unanswered requests ordinary service refusal instead of growth behind
  /// kernel composition.
  private let pingStore: PingTrackerStore
  private let pings: PingTracker
  /// Completed pings in wire order: replies carry the round-trip time,
  /// timeouts the expired sequence.
  public enum PingResult: Equatable {
    case reply(sequence: UInt16, roundTrip: UInt64)
    case timeout(sequence: UInt16)
  }
  /// Ping replies are hopeless after three seconds: long past any
  /// reasonable path RTT, and bounded so the registry cannot grow without
  /// limit even if every request is lost.
  private static let pingTimeout: UInt64 = 3_000_000_000
  private static let pingIdentifier: UInt16 = 0x5457
  /// Entropy source for session creation (join nonces). Composition must
  /// inject cryptographic-quality material — the default is a counter
  /// correct only for single-host testing.
  public var sessionEntropy: () -> UInt64 = {
    var counter: UInt64 = 0x243f_6a88_85a3_08d3
    return {
      counter &+= 0x9e37_79b9_7f4a_7c15
      return counter
    }
  }()
  /// When true, accepted multipath connections adopt automatically:
  /// capable first subflows create their session, validated joins attach
  /// to the existing one. Endpoint integration drives everything through
  /// this; manual session management (tests) leaves it off.
  public var automaticSessions = false
  private var icmpTokens = 8, icmpLastRefill: UInt64 = 0
  /// Listener objects in fixed owner memory (decision NET-144). The table
  /// is indexed by exact listener id, so timer and packet service never scan
  /// unrelated listeners and no class box or dictionary grows behind the
  /// kernel composition owner. The hosted store only retains that memory.
  private let listenerObjectStore: TcpListenerObjectStore
  private let listenerObjects: TcpListenerObjectTable
  /// Registration-order intrusive chains in fixed owner memory (decision
  /// NET-142). Input walks only the chain of the segment's destination port;
  /// unrelated listener population never enters that traversal.
  private let listenerChainStore: PumpListenerChainStore
  private let listenerChains: PumpListenerChains
  /// Exact Background membership in fixed owner memory (decision NET-145).
  /// Connection and listener ids are disjoint, so one image bounded by both
  /// object capacities carries every mark without a Swift `Set` growing
  /// behind kernel composition.
  private let trafficMarkStore: PumpTrafficMarkStore
  private let trafficMarks: PumpTrafficMarks
  private var nextListenerOrdinal: UInt64 = 0
  /// MPTCP session state: the pipe owns scheduling/reassembly, the pump
  /// owns the subflow↔connection binding. Session ids are their own
  /// namespace — composition addresses sessions through the session
  /// surface, never through connection ids. Session objects live inline in
  /// fixed owner slots (decision NET-164); no dictionary or per-session
  /// reference box grows behind kernel composition.

  /// Shared MP_JOIN resolution state handed to listeners. Token correlation
  /// itself is fixed owner memory (decision NET-162): a lookup walks exactly
  /// the live session ids of the token in registration order, never unrelated
  /// session population. Addresses cross this seam as inline `NetAddress`
  /// values (decision NET-176), so listener resolution never materializes
  /// the fixed wire form as hosted bytes. The lookup closures reach the pump
  /// weakly so a listener retaining this directory cannot retain the pump
  /// through it. The worker's serialized pass is the only mutation context,
  /// so no locking belongs here.
  private final class JoinDirectory {
    private let tokenStore: PumpJoinTokenStore
    private let tokens: PumpJoinTokens
    private var factsLookup: ((UInt64) -> (
      fastClosed: Bool, hasSubflows: Bool, localKey: UInt64, peerKey: UInt64
    )?)?
    private var joinLookup: ((UInt64, NetAddress) -> (nonce: UInt32, addressId: UInt8)?)?

    init(tokenStore: PumpJoinTokenStore) {
      self.tokenStore = tokenStore
      tokens = tokenStore.chains
    }

    func setFactsLookup(
      _ lookup: @escaping (UInt64) -> (
        fastClosed: Bool, hasSubflows: Bool, localKey: UInt64, peerKey: UInt64
      )?
    ) {
      factsLookup = lookup
    }

    func setJoinLookup(
      _ lookup: @escaping (UInt64, NetAddress) -> (nonce: UInt32, addressId: UInt8)?
    ) {
      joinLookup = lookup
    }

    @discardableResult
    func add(_ id: UInt64, token: UInt32) -> Bool {
      tokens.insert(id, token: token)
    }

    func remove(_ id: UInt64) {
      _ = tokens.remove(id)
    }

    private func uniqueLiveSession(forToken token: UInt32) -> (
      id: UInt64, localKey: UInt64, peerKey: UInt64
    )? {
      var match: (id: UInt64, localKey: UInt64, peerKey: UInt64)?
      var ambiguous = false
      tokens.forEach(token: token) { id in
        guard let facts = factsLookup?(id), !facts.fastClosed && facts.hasSubflows
        else { return }
        if match != nil {
          ambiguous = true
        } else {
          match = (id: id, localKey: facts.localKey, peerKey: facts.peerKey)
        }
      }
      return ambiguous ? nil : match
    }

    func sessionKeys(forToken token: UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
      guard let session = uniqueLiveSession(forToken: token) else { return nil }
      return (localKey: session.localKey, peerKey: session.peerKey)
    }

    func joinParameters(forToken token: UInt32, localAddress: NetAddress)
      -> (nonce: UInt32, addressId: UInt8)?
    {
      guard let session = uniqueLiveSession(forToken: token) else { return nil }
      return joinLookup?(session.id, localAddress)
    }
  }
  private let joinTokenStore: PumpJoinTokenStore
  private let joinDirectory: JoinDirectory
  /// The fixed simultaneous multipath-session geometry of this pump
  /// (decision NET-157). It is independent of connection capacity because
  /// an endpoint-owned session can outlive every subflow and later accept a
  /// newly joined path.
  private let sessionCapacity: Int
  /// Session objects in fixed owner memory (decision NET-164). Exact ids
  /// probe one object slot; the hosted store only retains that memory.
  private let sessionObjectStore: PumpSessionObjectStore
  private let sessionObjects: PumpSessionObjectTable
  /// Fixed connection-local indexes (decision NET-141): session bindings,
  /// pending joins, token attribution, egress-retry membership and adoption
  /// notifications live in one owner-measured image bounded by the connection
  /// table rather than in dictionaries, sets and arrays that grow behind the
  /// composition owner. The hosted store only retains that memory.
  private let connectionTablesStore: PumpConnectionTablesStore
  private let connectionTables: PumpConnectionTables
  private var nextSessionOrdinal: UInt64 = 0
  /// Listener ids carry the top bit so they can never collide with
  /// connection-table ids (generation occupies at most bits 32...62).
  private static var listenerBit: UInt64 { 0x8000_0000_0000_0000 }

  /// Exact multiset of receiver tokens reserved by live connections,
  /// half-open listener negotiations and sessions in fixed owner memory
  /// (decision NET-165). Key uniqueness checks read only this index; they
  /// never scan unrelated transport state, and the index can no longer grow
  /// lazily behind kernel composition. The hosted store only retains it.
  private let multipathTokenStore: PumpMultipathTokenStore
  private let multipathTokens: MultipathTokenCounts
  /// Half-open negotiations may use only token slots beyond the exact
  /// worst-case mandatory population of one token per connection slot and
  /// one per session slot. That separation keeps promotion/adoption memory
  /// exact no matter how much peer pressure the half-open surface absorbs.
  private let halfOpenMultipathTokenCapacity: Int
  private var halfOpenMultipathTokenCount = 0
  /// Session ids by immutable key pair in fixed owner memory (decision
  /// NET-161). MP_JOIN adoption correlates through this index rather than
  /// scanning unrelated sessions for every join; the registration-order
  /// chain of one exact local key preserves the collision candidates the
  /// dictionary form retained. The hosted store only retains that memory.
  private let sessionKeyStore: PumpSessionKeyStore
  private let sessionKeyChains: PumpSessionKeys

  /// Number of indexed candidates for one immutable MP_JOIN key pair.
  /// Internal so the scale benchmark exercises the same lookup as adoption
  /// without allocating a candidate array merely to count it.
  func sessionIdCount(forJoinKeys localKey: UInt64, peerKey: UInt64) -> Int {
    var count = 0
    sessionKeyChains.forEach(localKey: localKey, peerKey: peerKey) { _ in count += 1 }
    return count
  }

  /// First live session indexed for one immutable MP_JOIN key pair, or nil
  /// when no such session exists. Key registration is session-table exact,
  /// so missing objects cannot occur in a correct pump; checking them here
  /// keeps this helper honest if owner memory is misused. The collision
  /// chain is bounded by session geometry and remains the lookup itself —
  /// adoption does not materialize it.
  private func firstLiveSessionId(forJoinKeys localKey: UInt64, peerKey: UInt64) -> UInt64? {
    var first: UInt64?
    sessionKeyChains.forEach(localKey: localKey, peerKey: peerKey) { id in
      if first == nil, withSession(id, { _ in true }) == true { first = id }
    }
    return first
  }

  /// Mutating or reading access to one fixed session slot, flattened so an
  /// optional mechanism answer stays one optional at the pump surface.
  private func withSession<T>(_ session: UInt64, _ body: (inout PumpSessionObject) -> T?) -> T? {
    guard let value = sessionObjects.withSession(session, body) else { return nil }
    return value
  }

  /// `demuxKey` keys the connection table's tuple hash. Composition draws
  /// it from its entropy source, so a peer cannot choose tuples that share
  /// one probe run. `connectionReceiveBytes` and `connectionScratchBytes`
  /// size the table's uniform per-slot slabs; a connection whose creation
  /// parameters exceed them is refused rather than reallocating a slot.
  /// `loopbackPackets` and `loopbackBytes` are the fixed reinjection memory
  /// of this pump (decision NET-133). A loopback composition sizes them from
  /// its transmit queue's worst simultaneous frame occupancy; publication
  /// beyond them is ordinary backpressure. `loopbackInputBytes` is the fixed
  /// contiguous scratch used only when a frame crosses the end of that byte
  /// ring (decision NET-186); the default admits every non-jumbogram packet.
  ///
  /// `listenerCapacity` is the fixed simultaneous-listener geometry of the
  /// demultiplexing chains and object table (decisions NET-142 and NET-144).
  /// Worker composition passes twice endpoint admission because one
  /// dual-stack endpoint can own a primary and an IPv4-shadow listener.
  /// Direct hosted composition should pass its measured listener population;
  /// `tryAddListener` refuses beyond this explicit memory rather than
  /// growing it dynamically. Background membership uses the same measured
  /// listener geometry beside connection capacity (decision NET-145).
  ///
  /// `datagramCapacity` is the fixed simultaneous-mailbox geometry of UDP
  /// demultiplexing and reverse object lookup (decisions NET-151 and
  /// NET-166). Worker composition passes endpoint
  /// admission exactly, so endpoint geometry makes registration failure
  /// impossible; direct hosted composition must pass its measured mailbox
  /// population and observe `addMailbox`'s refusal.
  ///
  /// `rawCapacity` is the fixed simultaneous-tap geometry of raw/ICMP
  /// demultiplexing and reverse object lookup (decisions NET-152 and
  /// NET-166), under the same worker geometry as
  /// the datagram chains: direct hosted composition must pass its measured
  /// tap population and observe `addRawMailbox`'s refusal.
  ///
  /// `pingCapacity` is the fixed simultaneous-echo-request geometry of the
  /// composition ping client (decision NET-154). A request beyond it is
  /// refused before emission; timeout or reply frees its slot.
  ///
  /// `pacingFlowCapacity` is the fixed simultaneous explicitly paced
  /// non-connection flow geometry (decision NET-158). Flows without a
  /// configured rate are stateless and consume none of it; rate admission
  /// beyond it is refused honestly rather than growing storage behind kernel
  /// composition.
  ///
  /// `sessionCapacity` is the fixed simultaneous multipath-session geometry
  /// (decision NET-157). `tryAddSession` refuses beyond it. Worker
  /// composition passes endpoint admission plus connection capacity:
  /// endpoint-owned sessions can outlive every subflow while the connection
  /// table additionally holds unaccepted or joined sessions. The same
  /// geometry measures the MP_JOIN key-pair and receiver-token correlation
  /// chains (decisions NET-161 and NET-162) and the session object table
  /// (decision NET-164): one session carries exactly one immutable key pair
  /// and receiver token and occupies exactly one object slot, so neither
  /// index nor object storage needs a node, chain or slot beyond it.
  ///
  /// `multipathTokenCapacity` is the fixed distinct-receiver-token geometry
  /// of live connections, half-open listener negotiations and sessions
  /// (decision NET-165). One token per connection slot and one per session
  /// slot are mandatory worst-case geometry; every slot beyond that sum is
  /// available to half-open listener negotiations. The default therefore
  /// measures two token-owning generations per connection slot plus one per
  /// session slot. A composition with a deliberately larger half-open
  /// multipath population passes that measured larger bound explicitly.
  /// Saturation never mutates existing state: fresh key drawing simply has
  /// no unique owner memory and the protocol answer falls back to ordinary
  /// TCP until a reservation is released.
  ///
  /// `membershipInterfaceCapacity`, `membershipGroupCapacity` and
  /// `membershipSourceCapacity` are the fixed wire-side multicast-control
  /// geometry (decision NET-160). The first is simultaneous interfaces per
  /// address family, not interface-family pairs; a worker serving one
  /// interface passes one. Group capacity counts distinct joined groups in
  /// one interface's host table, not endpoint membership references; joining
  /// beyond it is refused honestly. Source capacity bounds the addresses a
  /// group-and-source query can carry before the table answers for the whole
  /// group, and 1024 is the mechanism's completeness threshold.
  ///
  /// `udpFragmentationBytes` is the capacity of each of the two fixed packet
  /// extents used for UDP/IPv6 source fragmentation (decision NET-180), at
  /// most `UdpFragmentation.packetByteLimit`. The default admits every
  /// non-jumbogram UDP/IPv6 datagram; a smaller explicit composition bound
  /// honestly refuses what its scratch cannot encode.
  ///
  /// `udpSegmentationBytes` is the capacity of the fixed packet extent used
  /// for singleton UDP output, referenced egress header generation, software
  /// UDP segmentation and receive-train re-heading (decisions NET-181 and
  /// NET-183), at most `UdpSegmentation.packetByteLimit`. The default admits
  /// every datagram or segment train the non-jumbogram profile can encode; a
  /// smaller explicit composition bound honestly refuses what its scratch
  /// cannot encode.
  ///
  /// `icmpGenerationBytes` is the capacity of the fixed packet extent used
  /// for ICMP echo and error generation (decision NET-182), at most
  /// `IcmpGeneration.packetByteLimit`. The default admits every
  /// non-jumbogram echo packet and every RFC-sized error the writers can
  /// encode; a smaller explicit composition bound honestly refuses what its
  /// scratch cannot encode.
  public init(
    capacity: Int, demuxKey: (UInt64, UInt64) = (0, 0),
    connectionReceiveBytes: Int = 1_048_576,
    connectionScratchBytes: Int = TcpConnection.maximumSegmentScratchBytes,
    loopbackPackets: Int = 64, loopbackBytes: Int = 64 * 2048,
    loopbackInputBytes: Int = IpReassembly.largestDatagram,
    listenerCapacity: Int = 1024, datagramCapacity: Int = 1024, rawCapacity: Int = 1024,
    pingCapacity: Int = 64, pacingFlowCapacity: Int = 1024, sessionCapacity: Int = 1024,
    multipathTokenCapacity requestedMultipathTokenCapacity: Int? = nil,
    membershipInterfaceCapacity: Int = 8, membershipGroupCapacity: Int = 1024,
    membershipSourceCapacity: Int = 1024,
    udpFragmentationBytes: Int = UdpFragmentation.packetByteLimit,
    udpSegmentationBytes: Int = UdpSegmentation.packetByteLimit,
    icmpGenerationBytes: Int = IcmpGeneration.packetByteLimit
  ) {
    self.sessionCapacity = sessionCapacity
    let multipathTokenCapacity: Int
    if let requestedMultipathTokenCapacity {
      multipathTokenCapacity = requestedMultipathTokenCapacity
    } else {
      // Hosted compatibility geometry: every connection-table slot can be
      // live while another half-open multipath negotiation is in flight,
      // beside every endpoint-owned session. A composition that deliberately
      // admits a larger half-open multipath population passes its measured
      // capacity explicitly; when this index is full a new key draw falls
      // back to plain TCP rather than growing memory.
      let (liveAndHalfOpen, liveOverflow) = capacity.addingReportingOverflow(capacity)
      let (derived, sessionOverflow) = liveAndHalfOpen.addingReportingOverflow(sessionCapacity)
      guard !liveOverflow && !sessionOverflow else { preconditionFailure() }
      multipathTokenCapacity = derived
    }
    let (mandatoryTokenCapacity, mandatoryTokenOverflow) =
      capacity.addingReportingOverflow(sessionCapacity)
    guard !mandatoryTokenOverflow, multipathTokenCapacity >= mandatoryTokenCapacity
    else { preconditionFailure("pump multipath-token capacity is below connection and session geometry") }
    halfOpenMultipathTokenCapacity = multipathTokenCapacity - mandatoryTokenCapacity
    guard let multipathTokenStore = PumpMultipathTokenStore(capacity: multipathTokenCapacity)
    else { preconditionFailure("pump multipath-token memory does not format") }
    self.multipathTokenStore = multipathTokenStore
    multipathTokens = multipathTokenStore.counts
    table = ConnectionTable(
      capacity: capacity, key: demuxKey, receiveBytes: connectionReceiveBytes,
      scratchBytes: connectionScratchBytes)
    guard let stateStore = TcpStateTableStore(capacity: capacity)
    else { preconditionFailure("connection-state memory does not format") }
    self.stateStore = stateStore
    states = stateStore.table
    guard let transitionStore = TcpTransitionLogStore(connections: capacity)
    else { preconditionFailure("pump transition memory does not format") }
    self.transitionStore = transitionStore
    transitions = transitionStore.log
    reassembler = IpReassembler(key: demuxKey)!
    guard let udpFragmentationStore = UdpFragmentationScratchStore(bytes: udpFragmentationBytes)
    else { preconditionFailure("pump UDP fragmentation memory does not format") }
    self.udpFragmentationStore = udpFragmentationStore
    guard let udpSegmentationStore = UdpSegmentationScratchStore(bytes: udpSegmentationBytes)
    else { preconditionFailure("pump UDP segmentation memory does not format") }
    self.udpSegmentationStore = udpSegmentationStore
    guard let icmpGenerationStore = IcmpGenerationScratchStore(bytes: icmpGenerationBytes)
    else { preconditionFailure("pump ICMP generation memory does not format") }
    self.icmpGenerationStore = icmpGenerationStore
    guard let tcpResetStore = TcpResetScratchStore()
    else { preconditionFailure("pump TCP reset memory does not format") }
    self.tcpResetStore = tcpResetStore
    let foldedEntropy = demuxKey.0 ^ (demuxKey.1 &* 0x9e37_79b9_7f4a_7c15)
    ipv6FragmentIdentification = UInt32(
      truncatingIfNeeded: foldedEntropy ^ (foldedEntropy >> 32))
    guard
      let membershipStore = PumpMembershipStore(
        interfaces: membershipInterfaceCapacity, groups: membershipGroupCapacity,
        sources: membershipSourceCapacity, seed: foldedEntropy)
    else { preconditionFailure("pump multicast memory does not format") }
    self.membershipStore = membershipStore
    membershipV4 = membershipStore.set(for: .v4)
    membershipV6 = membershipStore.set(for: .v6)
    guard let membershipIdleStore = PumpObjectListStore(capacity: membershipInterfaceCapacity)
    else { preconditionFailure("pump multicast service memory does not format") }
    self.membershipIdleStore = membershipIdleStore
    membershipIdleInterfaces = membershipIdleStore.list
    guard let loopbackStore = LoopbackQueueStore(
      packets: loopbackPackets, byteCapacity: loopbackBytes)
    else { preconditionFailure("loopback reinjection memory does not format") }
    self.loopbackStore = loopbackStore
    loopbackQueue = loopbackStore.queue
    guard let loopbackInputStore = LoopbackInputScratchStore(bytes: loopbackInputBytes)
    else { preconditionFailure("loopback input memory does not format") }
    self.loopbackInputStore = loopbackInputStore
    guard let connectionTablesStore = PumpConnectionTablesStore(capacity: capacity)
    else { preconditionFailure("pump connection-index memory does not format") }
    self.connectionTablesStore = connectionTablesStore
    connectionTables = connectionTablesStore.tables
    guard let listenerChainStore = PumpListenerChainStore(capacity: listenerCapacity)
    else { preconditionFailure("pump listener-chain memory does not format") }
    self.listenerChainStore = listenerChainStore
    listenerChains = listenerChainStore.chains
    guard let listenerObjectStore = TcpListenerObjectStore(capacity: listenerCapacity)
    else { preconditionFailure("pump listener-object memory does not format") }
    self.listenerObjectStore = listenerObjectStore
    listenerObjects = listenerObjectStore.table
    guard let trafficMarkStore = PumpTrafficMarkStore(
      connections: capacity, listeners: listenerCapacity)
    else { preconditionFailure("pump traffic-mark memory does not format") }
    self.trafficMarkStore = trafficMarkStore
    trafficMarks = trafficMarkStore.marks
    guard let datagramChainStore = PumpDatagramChainStore(capacity: datagramCapacity),
      let mailboxObjectStore = PumpObjectReferenceStore<UdpMailbox>(capacity: datagramCapacity)
    else { preconditionFailure("pump datagram memory does not format") }
    self.datagramChainStore = datagramChainStore
    datagramChains = datagramChainStore.chains
    self.mailboxObjectStore = mailboxObjectStore
    mailboxObjects = mailboxObjectStore.table
    guard let rawChainStore = PumpRawChainStore(capacity: rawCapacity, key: demuxKey),
      let rawMailboxObjectStore = PumpObjectReferenceStore<RawMailbox>(capacity: rawCapacity)
    else { preconditionFailure("pump raw memory does not format") }
    self.rawChainStore = rawChainStore
    rawChains = rawChainStore.chains
    self.rawMailboxObjectStore = rawMailboxObjectStore
    rawMailboxObjects = rawMailboxObjectStore.table
    let (objectCapacity, objectCapacityOverflow) = capacity.addingReportingOverflow(listenerCapacity)
    guard !objectCapacityOverflow, let timerStore = TimerHeapStore(capacity: objectCapacity),
      let objectSnapshotStore = PumpObjectListStore(capacity: objectCapacity),
      let egressRetryObjectStore = PumpObjectListStore(capacity: capacity),
      let subflowServiceObjectStore = PumpObjectListStore(capacity: MpSubflowBindings.capacity),
      let sessionServiceObjectStore = PumpObjectListStore(capacity: sessionCapacity),
      let pacerStore = FlowPacerTableStore(capacity: objectCapacity)
    else { preconditionFailure("pump object-service memory does not format") }
    self.timerStore = timerStore
    timers = timerStore.heap
    self.objectSnapshotStore = objectSnapshotStore
    timerDueObjects = objectSnapshotStore.list
    self.egressRetryObjectStore = egressRetryObjectStore
    egressRetryObjects = egressRetryObjectStore.list
    self.subflowServiceObjectStore = subflowServiceObjectStore
    subflowServiceObjects = subflowServiceObjectStore.list
    self.sessionServiceObjectStore = sessionServiceObjectStore
    sessionServiceObjects = sessionServiceObjectStore.list
    self.pacerStore = pacerStore
    pacers = pacerStore.table
    guard let flowPacerStore = FlowPacerTableStore(capacity: pacingFlowCapacity)
    else { preconditionFailure("pump flow-pacing memory does not format") }
    self.flowPacerStore = flowPacerStore
    flowPacers = flowPacerStore.table
    guard let pingStore = PingTrackerStore(capacity: pingCapacity)
    else { preconditionFailure("pump ping-tracker memory does not format") }
    self.pingStore = pingStore
    pings = pingStore.tracker
    guard let sessionKeyStore = PumpSessionKeyStore(capacity: sessionCapacity)
    else { preconditionFailure("pump session-key memory does not format") }
    self.sessionKeyStore = sessionKeyStore
    sessionKeyChains = sessionKeyStore.chains
    guard let joinTokenStore = PumpJoinTokenStore(capacity: sessionCapacity)
    else { preconditionFailure("pump join-token memory does not format") }
    self.joinTokenStore = joinTokenStore
    guard let sessionObjectStore = PumpSessionObjectStore(capacity: sessionCapacity)
    else { preconditionFailure("pump session-object memory does not format") }
    self.sessionObjectStore = sessionObjectStore
    sessionObjects = sessionObjectStore.table
    let (withDatagrams, datagramSumOverflow) = objectCapacity.addingReportingOverflow(datagramCapacity)
    let (withRaw, rawSumOverflow) = withDatagrams.addingReportingOverflow(rawCapacity)
    let (signalCapacity, sessionSumOverflow) = withRaw.addingReportingOverflow(sessionCapacity)
    guard !datagramSumOverflow, !rawSumOverflow, !sessionSumOverflow,
      let signalObjects = FixedPumpSignalMarks(capacity: signalCapacity)
    else { preconditionFailure("pump signal memory does not format") }
    self.signalObjects = signalObjects
    let joinDirectory = JoinDirectory(tokenStore: joinTokenStore)
    self.joinDirectory = joinDirectory
    joinDirectory.setFactsLookup { [weak self] id in
      guard let pump = self else { return nil }
      var facts: (fastClosed: Bool, hasSubflows: Bool, localKey: UInt64, peerKey: UInt64)?
      _ = pump.sessionObjects.withSession(id) { box in
        facts = (
          fastClosed: box.pipe.fastClosed, hasSubflows: !box.subflows.isEmpty,
          localKey: box.pipe.session.localKey, peerKey: box.pipe.session.peerKey)
      }
      return facts
    }
    joinDirectory.setJoinLookup { [weak self] id, localAddress in
      guard let pump = self else { return nil }
      var parameters: (nonce: UInt32, addressId: UInt8)?
      _ = pump.sessionObjects.withSession(id) { box in
        parameters = box.pipe.joinParameters(localAddress: localAddress)
      }
      return parameters
    }
  }

  /// Insert a connection and arm its first timer. `background` is the QoS
  /// attribution of the thread that created the endpoint.
  public func add(_ connection: consuming TcpConnection, background: Bool = false) -> UInt64? {
    guard let id = table.insert(consume connection) else { return nil }
    ensurePacer(id)
    if background { trafficMarks.insert(id) }
    if let state = table.withConnection(id, { $0.state }) {
      precondition(states.upsert(id, state), "connection states fit the connection table they mirror")
    }
    rearm(id)
    return id
  }

  /// Mark or unmark a connection's or a listener's traffic as `Background`
  /// (§21.5). A listener's mark covers its own handshake output and is
  /// inherited by every stream it establishes afterwards.
  public func setBackground(_ id: UInt64, _ on: Bool) {
    let live =
      NetPump.isListener(id) ? listenerObjects.contains(id) : table.withConnection(id, { _ in true }) == true
    if on && live { trafficMarks.insert(id) } else { trafficMarks.remove(id) }
  }

  /// Whether a connection's or a listener's traffic is marked `Background`.
  public func isBackground(_ id: UInt64) -> Bool { trafficMarks.contains(id) }

  /// Connections the table holds, in any state.
  public var connectionCount: Int { table.count }

  /// Remove and discard a connection: pacing state and timer die with it.
  public func remove(_ id: UInt64) {
    if let binding = connectionTables.subflows[id] {
      _ = detachSubflow(session: binding.session, connection: id)
    }
    _ = table.remove(id)
    if let token = connectionTables.multipathTokens.take(id) {
      multipathTokens.release(token)
    }
    _ = connectionTables.pendingJoins.remove(id)
    _ = connectionTables.egressRetries.remove(id)
    pacers.remove(id)
    trafficMarks.remove(id)
    states.remove(id)
    timers.disarm(id)
    signalObjects.remove(.connection(id))
  }

  /// Set the pacing rate the control law computed (bytes per second).
  public func setRate(_ id: UInt64, bytesPerSecond: UInt64) {
    _ = pacers.setRate(id, bytesPerSecond: bytesPerSecond)
  }

  /// Keep the connection side of the token multiset exact. A key reserves
  /// its receiver token only while the connection using it is live: idle
  /// objects have not emitted or accepted multipath state yet, and terminal
  /// connections cannot be joined. Fallback connections reserve nothing.
  private func syncConnectionMultipathToken(_ id: UInt64, state: TcpState?, key: UInt64?) {
    let live: Bool
    switch state {
    case .synSent?, .synReceived?, .established?, .closeWait?, .finWait1?, .finWait2?, .closing?,
      .lastAck?, .timeWait?:
      live = true
    case .idle?, .closed?, .reset?, .timedOut?, .none:
      live = false
    }
    let token = live && key != nil ? mptcpToken(key!, sha256: sha256) : nil
    let old = connectionTables.multipathTokens[id]
    guard old != token else { return }
    if let old { multipathTokens.release(old) }
    if let token {
      // Correct composition geometry covers every live connection's token;
      // refusal means the owner under-measured memory, not wire pressure.
      guard multipathTokens.reserve(token) else { preconditionFailure() }
      connectionTables.multipathTokens[id] = token
    } else {
      _ = connectionTables.multipathTokens.remove(id)
    }
  }

  /// Re-arm the connection's deadline after any mutation. Cheap and
  /// idempotent: callers should invoke it liberally rather than track
  /// which mutations matter.
  public func rearm(_ id: UInt64) {
    // One synchronization point for everything the connection knows: the
    // deadline registry and the control law's current pacing rate both
    // refresh here, so no caller can update one and forget the other.
    let state = table.withConnection(id) {
      (
        deadline: $0.nextDeadline, rate: $0.pacingBytesPerSecond, tcpState: $0.state,
        multipathKey: $0.multipathLocalKey, outputRetry: $0.outputEgressBackpressured
      )
    }
    if let state {
      syncConnectionMultipathToken(id, state: state.tcpState, key: state.multipathKey)
    } else {
      syncConnectionMultipathToken(id, state: nil, key: nil)
    }
    if let state { _ = pacers.setRate(id, bytesPerSecond: state.rate) }
    if state?.outputRetry == true {
      _ = connectionTables.egressRetries.insert(id)
    } else {
      _ = connectionTables.egressRetries.remove(id)
    }
    if let current = state?.tcpState, let previous = states.state(of: id), previous != current {
      precondition(
        transitions.append(id: id, from: previous, to: current),
        "transition backlog exceeds the acyclic TCP state-machine bound")
      precondition(states.upsert(id, current), "connection states fit the connection table they mirror")
      if current == .established, automaticSessions { adoptMultipath(connectionId: id) }
    } else if state?.tcpState == .established, automaticSessions,
      table.withConnection(id, { !$0.multipathIsPassive && $0.multipathJoinSessionKeys != nil }) == true
    {
      adoptMultipath(connectionId: id)
    }
    if let binding = connectionTables.subflows[id] {
      let shouldDetach = withSession(binding.session) { box in
        let terminal = state.map {
          $0.tcpState == .closed || $0.tcpState == .reset || $0.tcpState == .timedOut
        } ?? true
        return terminal || !box.pipe.hasSubflow(binding.subflow)
      } ?? true
      if shouldDetach {
        _ = detachSubflow(session: binding.session, connection: id)
      }
    }
    var deadline = state?.deadline
    if let binding = connectionTables.subflows[id],
      let probe = withSession(binding.session, { $0.pipe.removalProbeDeadline(binding.subflow) })
    {
      deadline = deadline.map { min($0, probe) } ?? probe
    }
    if let binding = connectionTables.subflows[id],
      let failAck = withSession(binding.session, { $0.pipe.failAckDeadline(binding.subflow) })
    {
      deadline = deadline.map { min($0, failAck) } ?? failAck
    }
    if let binding = connectionTables.subflows[id],
      let retry = table.withConnection(id, { ($0.serviceClock, $0.writableBytes, $0.canQueuePersistByte) }),
      withSession(binding.session, {
        $0.pipe.hasPendingService(binding.subflow, writableBytes: retry.1, canPersist: retry.2)
      }) == true
    {
      deadline = deadline.map { min($0, retry.0) } ?? retry.0
    }
    if let deadline {
      // The exact object geometry proven at construction makes refusal
      // impossible: every live connection or listener owns at most one id.
      guard timers.arm(id, at: deadline) else { preconditionFailure() }
    } else {
      timers.disarm(id)
    }
  }

  /// Retry connections whose accepted output last reached a full transmit
  /// path. Each pass attempts them once; publication state in rearm removes
  /// connections that are now inhibited for ordinary transport reasons.
  @discardableResult
  public func serviceEgressRetry(at now: UInt64, publish: (NetEgress) -> Bool) -> Int {
    var serviced = 0
    precondition(egressRetryObjects.isEmpty)
    connectionTables.egressRetries.forEach {
      guard egressRetryObjects.append($0) else { preconditionFailure() }
    }
    while let id = egressRetryObjects.popFirst() {
      guard pump(id, at: now, publish: publish) || table.withConnection(id, { _ in true }) != nil else { continue }
      serviced += 1
    }
    return serviced
  }

  /// The earliest deadline across all connections — the runtime's next
  /// wakeup, or nil when nothing is pending.
  public func nextDeadline() -> UInt64? {
    let transport = timers.nextDeadline()
    guard let membership = nextMembershipDeadline() else { return transport }
    guard let transport else { return membership }
    return min(transport, membership)
  }

  /// Drain pending state transitions in order without materializing them.
  /// The closure runs at the pass boundary and must not mutate the pump.
  func drainTransitions(_ body: (UInt64, TcpState, TcpState) -> Void) {
    while let transition = transitions.popFirst() {
      body(transition.id, transition.from, transition.to)
    }
  }

  /// Drain pending state transitions in order. Composition renders these as
  /// endpoint completions: connect completing (.synSent → .established or
  /// .reset/.timedOut), peer close (.established → .closeWait) and so on.
  /// The collection remains the hosted custody surface; worker service uses
  /// the closure drain.
  public func drainTransitions() -> [(id: UInt64, from: TcpState, to: TcpState)] {
    var out: [(id: UInt64, from: TcpState, to: TcpState)] = []
    drainTransitions { id, from, to in out.append((id: id, from: from, to: to)) }
    return out
  }

  /// Drain endpoint-readiness invalidations without materializing them.
  /// Ordering is not semantic — the worker recomputes current bits after
  /// the serialized pass. The closure must not mutate the pump's signals.
  func drainSignalObjects(_ body: (PumpSignalObject) -> Void) {
    signalObjects.drain(body)
  }

  /// Drain endpoint-readiness invalidations. Ordering is not semantic — the
  /// worker recomputes current bits after the serialized pass — so returning
  /// the set directly avoids a second ordering structure. The collection
  /// remains the hosted custody surface.
  public func drainSignalObjects() -> Set<PumpSignalObject> {
    signalObjects.drain()
  }

  /// Drain completed automatic multipath adoptions in order without
  /// materializing them. The closure must not mutate the pump adoption
  /// queue.
  func drainMultipathAdoptions(_ body: (UInt64) -> Void) {
    while let id = connectionTables.multipathAdoptions.popFirst() { body(id) }
  }

  /// Drain connections whose automatic multipath adoption completed, in
  /// adoption order. Unlike state transitions this queue is owned by the
  /// endpoint-binding composition: only adopted connections can change an
  /// endpoint from plain-stream to session-stream shape, so passes never
  /// scan unrelated endpoints looking for adoption. The collection remains
  /// the hosted custody surface.
  public func drainMultipathAdoptions() -> [UInt64] {
    var out: [UInt64] = []
    drainMultipathAdoptions { out.append($0) }
    return out
  }

  /// Record one endpoint-visible adoption exactly once while it remains
  /// undrained. The worker reads current session state when it drains the
  /// notification, so a second adoption of the same connection before then
  /// carries no additional fact. Correct geometry makes append success a
  /// proof: live connection ids cannot outnumber the connection table whose
  /// capacity sized this FIFO.
  private func recordMultipathAdoption(_ connectionId: UInt64) {
    let adoptions = connectionTables.multipathAdoptions
    guard !adoptions.contains(connectionId) else { return }
    guard adoptions.append(connectionId) else { preconditionFailure() }
  }

  private func connectionFlow(of id: UInt64) -> TcpFlow? {
    table.withConnection(id) { TcpFlow(path: $0.path) }
  }

  /// The inline flow of array-spelled addresses, or nil when either address
  /// is not the 4 or 16 bytes of an IP address. Input that came through the
  /// wire parser always satisfies this; the check is for directly built
  /// hosted segments and keeps malformed input unclaimed rather than fatal.
  private func flow(local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16)
    -> TcpFlow?
  {
    guard let local = NetAddress(local), let remote = NetAddress(remote) else { return nil }
    return TcpFlow(local: local, remote: remote, localPort: localPort, remotePort: remotePort)
  }

  private func pacingFlow(of flow: TcpFlow) -> UInt64 {
    flowKey(
      source: flow.local, destination: flow.remote, sourcePort: flow.localPort,
      destinationPort: flow.remotePort, transportProtocol: 6)
  }

  /// Install one object's pacing state. Exact object geometry makes refusal
  /// impossible; a miss is owner-memory misuse rather than peer pressure.
  private func ensurePacer(_ id: UInt64) {
    guard pacers.insert(id) else { preconditionFailure() }
  }

  /// Schedule connectionless egress on its keyed pacer when composition has
  /// explicitly paced that flow. Absence is the unpaced state itself, not a
  /// missing table entry: installing one here would let arbitrary peer flow
  /// labels exhaust fixed memory without ever enabling shaping.
  private func scheduleFlowPacer(_ flow: UInt64, bytes: UInt32, now: UInt64) -> UInt64 {
    flowPacers.schedule(flow, bytes: bytes, now: now) ?? now
  }

  /// Flow identity and QoS for one connection's egress. Pacing only works
  /// if ALL emission routes through the paced closures built on this —
  /// connect, write, finish and pump alike — so composition never hands a
  /// connection a bare emit closure.
  private func egressContext(_ id: UInt64) -> (flow: UInt64, background: Bool)? {
    guard let flow = connectionFlow(of: id) else { return nil }
    return (pacingFlow(of: flow), trafficMarks.contains(id))
  }

  /// Publish one segment of a connection with what the connection said of
  /// it: the train it is for the interface to cut and the source range
  /// that follows its headers.
  private func emitPacket(
    _ id: UInt64, _ now: UInt64, _ flow: UInt64, _ isBackground: Bool, _ segment: TcpEmission,
    _ publish: (NetEgress) -> Bool
  ) -> Bool {
    emitPacket(
      id, now, flow, isBackground, packetCopy(segment.wire), publish,
      segmentBytes: segment.segmentBytes, reference: segment.reference,
      referenceChecksumPartial: segment.referenceChecksumPartial)
  }

  private func emitPacket(
    _ id: UInt64, _ now: UInt64, _ flow: UInt64, _ isBackground: Bool, _ bytes: [UInt8],
    _ publish: (NetEgress) -> Bool, segmentBytes: Int = 0, reference: TcpReference? = nil,
    referenceChecksumPartial: Bool = false
  ) -> Bool {
    let requestedSegmentSize = UInt32(segmentBytes)
    let frameBytes = bytes.count + (reference?.count ?? 0)
    let wireBytes = tcpSegmentationWireBytes(
      bytes, segmentSize: Int(requestedSegmentSize), referencedBytes: reference?.count ?? 0)
    let segmentSize: UInt32 =
      requestedSegmentSize > 0 && frameBytes <= 65_535 && wireBytes != nil
      ? requestedSegmentSize : 0
    let pacingBytes = UInt32(min(wireBytes ?? frameBytes, Int(UInt32.max)))
    let notBefore = pacers.schedule(id, bytes: pacingBytes, now: now) ?? now
    return publish(
      NetEgress(
        connection: id, bytes: bytes, notBefore: notBefore, flow: flow,
        background: isBackground,
        tcpSegmentSize: segmentSize, payloadReference: reference,
        referenceChecksumPartial: referenceChecksumPartial))
  }

  /// Pump one connection, tagging every emitted packet with departure-time
  /// pacing and flow identity. Returns false when the connection is gone
  /// or a packet could not be published (the publish closure's refusal —
  /// the connection keeps its output retryable).
  @discardableResult
  public func pump(_ id: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard let ctx = egressContext(id) else { return false }
    if let binding = connectionTables.subflows[id],
      withSession(binding.session, { $0.pipe.hasPendingControl(binding.subflow) }) == true
    {
      let drained = withSession(binding.session) { box in
        _ = table.withConnection(id) { conn in
          box.pipe.service(subflow: binding.subflow, connection: &conn, at: now, limit: 0) { (segment: TcpEmission) in
            self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
          }
        }
        return !box.pipe.hasPendingControl(binding.subflow)
      } ?? false
      rearm(id)
      return drained
    }
    let progressed = table.withConnection(id) { conn in
      conn.pump(at: now) { (segment: TcpEmission) in
        self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
      }
    } ?? false
    rearm(id)
    // Session subflows: every pump cycle services the session too.
    // Acknowledgments just opened windows and retransmission state just
    // settled — waiting for composition to notice would strand data the
    // scheduler already holds. Cheap when nothing is pending.
    if let binding = connectionTables.subflows[id] {
      _ = serviceSession(binding.session, at: now, publish: publish)
    }
    return progressed
  }

  /// Application-driven operations, routed through the same paced egress as
  /// pump output. These are the only correct connect/write/finish paths in
  /// composition — never hand a connection a bare emit closure.
  @discardableResult
  public func connect(
    _ id: UInt64, at now: UInt64, fastOpen: TcpFastOpenStart = .disabled,
    data: ArraySlice<UInt8> = [], publish: (NetEgress) -> Bool
  ) -> Bool {
    guard let ctx = egressContext(id) else { return false }
    if let session = connectionTables.pendingJoins[id] {
      let joinPermitted = withSession(session) { box in
        guard !box.pipe.fastClosed else { return false }
        return table.withConnection(id, {
          box.pipe.session.permitsPeerJoin(address: $0.path.remoteAddress, port: $0.path.remotePort)
        }) == true
      } ?? false
      guard joinPermitted else { return false }
    }
    defer { rearm(id) }
    let connected = table.withConnection(id) { conn in
      data.withPacketBytes { held in
        conn.connect(at: now, fastOpen: fastOpen, data: held) { (segment: TcpEmission) in
          self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
        }
      }
    } ?? false
    if connected { _ = connectionTables.pendingJoins.remove(id) }
    return connected
  }

  @discardableResult
  public func write(
    _ id: UInt64, _ bytes: ArraySlice<UInt8>, at now: UInt64, drain: Bool = true,
    publish: (NetEgress) -> Bool
  ) -> Int {
    guard let ctx = egressContext(id) else { return 0 }
    defer { rearm(id) }
    return table.withConnection(id) { conn in
      bytes.withPacketBytes { held in
        conn.writeBuffered(held, at: now, drain: drain) { (segment: TcpEmission) in
          self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
        }
      }
    } ?? 0
  }

  /// Queue a range of a pinned source on a stream (§21.2). The stream reads
  /// the source again for every transmission and reports it to `sink` when
  /// every byte is acknowledged or given up. False when this connection
  /// cannot take referenced payload now; nothing was queued.
  public func writeReferenced(
    _ id: UInt64, _ range: TcpReference, sink: TcpReferenceSink, at now: UInt64,
    publish: (NetEgress) -> Bool
  ) -> Bool {
    guard connectionTables.subflows[id] == nil, let ctx = egressContext(id) else { return false }
    defer { rearm(id) }
    return table.withConnection(id) { conn in
      conn.writeReferenced(range, release: { sink.report(source: $0, delivered: $1) }, at: now) { (segment: TcpEmission) in
        self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
      }
    } ?? false
  }

  /// Copy the bytes of `source` a stream still needs into the stream. False
  /// when they could not be read; the caller must reset the connection.
  public func adoptReferences(_ id: UInt64, source: UInt64, read: (Int, Int) -> [UInt8]?) -> Bool {
    defer { rearm(id) }
    return table.withConnection(id) { $0.adoptReferences(source, read: read) } ?? true
  }

  @discardableResult
  public func finish(_ id: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard let ctx = egressContext(id) else { return false }
    defer { rearm(id) }
    return table.withConnection(id) { conn in
      conn.finish(at: now) { (segment: TcpEmission) in
        self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
      }
    } ?? false
  }

  /// Graceful endpoint-object close: stop further writes immediately, then
  /// finish once already accepted output and flights drain. The first FIN
  /// attempt happens now; writeShut makes later pump cycles complete it.
  @discardableResult
  public func closeGracefully(_ id: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard let ctx = egressContext(id) else { return false }
    defer { rearm(id) }
    return table.withConnection(id) { conn in
      conn.shutdown(.write)
      return conn.pump(at: now) { (segment: TcpEmission) in
        self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
      }
    } ?? false
  }

  /// Service endpoint-independent work that no longer has an owner to pump
  /// it. TCP deliberately does not arm timers for immediate output drain;
  /// orphan close servicing is the event source for that work.
  @discardableResult
  public func serviceConnection(_ id: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard let ctx = egressContext(id) else { return false }
    defer { rearm(id) }
    return table.withConnection(id) { conn in
      conn.pump(at: now) { (segment: TcpEmission) in
        self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
      }
    } ?? false
  }

  /// Abortive close with one best-effort RST. Removal remains composition's
  /// decision because the caller owns endpoint lifetime.
  @discardableResult
  public func reset(_ id: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard let ctx = egressContext(id) else { return false }
    defer { rearm(id) }
    return table.withConnection(id) { conn in
      conn.reset(at: now) { (segment: TcpEmission) in
        self.emitPacket(id, now, ctx.flow, ctx.background, segment, publish)
      }
    } ?? false
  }

  /// Timer-driven cycle: pump every connection whose deadline passed, in
  /// deadline order.
  public func expire(at now: UInt64, publish: (NetEgress) -> Bool) {
    _ = reassembler.expire(at: now)
    // Snapshot the initially due ids before servicing any of them. Pumping
    // can rearm the same object at an immediate retry instant; those retries
    // belong to the next timer pass, not this one, especially while egress
    // backpressure keeps refusing the packet. The snapshot capacity is the
    // timer registry's exact object capacity, so exhaustiveness here is the
    // same owner invariant rather than peer-pressure growth.
    while let id = timers.popDue(now: now) {
      guard timerDueObjects.append(id) else { preconditionFailure() }
    }
    while let id = timerDueObjects.popFirst() {
      if NetPump.isListener(id) {
        signalObjects.insert(.listener(id))
        pumpListener(id, at: now, publish: publish)
      } else {
        signalObjects.insert(.connection(id))
        if let binding = connectionTables.subflows[id] { signalObjects.insert(.session(binding.session)) }
        pump(id, at: now, publish: publish)
      }
    }
    // Sessions carry their own pending state: bytes written to the pipe
    // arm no connection timer, so a pure deadline scan would strand them
    // on an otherwise-idle subflow. Service is a cheap no-op when the
    // scheduler holds nothing — correctness beats precision here. Snapshot
    // the pass-start population first: subflow re-arming can adopt a fresh
    // session, and additions belong to the next timer pass rather than the
    // walk already in progress.
    precondition(sessionServiceObjects.isEmpty)
    sessionObjects.forEach {
      guard sessionServiceObjects.append($0) else { preconditionFailure() }
    }
    while let sessionId = sessionServiceObjects.popFirst() {
      _ = serviceSession(sessionId, at: now, publish: publish)
    }
  }

  /// Mutating access for application-driven operations (connect, write,
  /// read, shutdown): the borrow is the table's, the timer re-arm is
  /// automatic afterwards. Composition uses this instead of touching the
  /// table directly.
  @discardableResult
  public func withConnectionAccess<T>(_ id: UInt64, _ body: (inout TcpConnection) -> T) -> T? {
    let result = table.withConnection(id, body)
    rearm(id)
    return result
  }

  public func state(of id: UInt64) -> TcpState? {
    table.withConnection(id) { $0.state }
  }

  /// True when the connection's reset originated in an ICMP hard error
  /// during SYN-SENT — the Unreachable connect-completion case (§15.3).
  public func unreachableAborted(of id: UInt64) -> Bool {
    table.withConnection(id) { $0.unreachableAbort } ?? false
  }

  /// Inbound segment demux: route by reversed tuple, then re-arm. The
  /// segment belongs to a connection when source matches the connection's
  /// remote and vice versa — exactly TcpPath.matches inverted into a key.
  @discardableResult
  public func input(
    _ segment: TcpSegment, at now: UInt64, admit: (TcpSegment) -> Bool = { _ in true }
  ) -> Bool {
    guard let flow = flow(
      local: segment.destination, remote: segment.source, localPort: segment.destinationPort,
      remotePort: segment.sourcePort)
    else { return false }
    return input(segment, flow: flow, at: now, admit: admit)
  }

  /// Inbound demux with the flow already resolved. Wire input parses and
  /// keys a segment once; the per-segment public entry does the same for
  /// callers that only have the segment. The array form borrows its own
  /// byte view for the arrival, so the hosted surface and the fixed wire
  /// path share exactly one demux implementation.
  private func input(
    _ segment: TcpSegment, flow: TcpFlow, at now: UInt64,
    admit: (TcpSegment) -> Bool
  ) -> Bool {
    segment.withArrival { arrival in
      inputArrival(arrival, flow: flow, at: now, admit: { (_: TcpArrival) in admit(segment) })
    }
  }

  /// Inbound demux of one segment standing in fixed packet memory
  /// (decision NET-184). The arrival views the packet it was parsed from;
  /// everything it causes — receive-queue copies, listener promotion,
  /// acknowledgment obligations — completes inside this serialized pass,
  /// so the pump never materializes the segment as hosted arrays.
  private func inputArrival(
    _ arrival: TcpArrival, flow: TcpFlow, at now: UInt64,
    admit: (TcpArrival) -> Bool
  ) -> Bool {
    guard let id = table.find(flow) else { return false }
    signalObjects.insert(.connection(id))
    if let binding = connectionTables.subflows[id] { signalObjects.insert(.session(binding.session)) }
    let result = table.withConnection(id) { conn in
      let accepted = conn.input(arrival, at: now, admit: admit)
      // Session subflows: every input drains mapping/control events into
      // the session pipe and pushes the plane's acknowledgment position
      // back down — the ordering contract MpPipe.input defines. From here
      // the connection's receive window belongs to the pipe; endpoints
      // read the session, never the connection.
      if accepted, let binding = connectionTables.subflows[id] {
        _ = withSession(binding.session) { box in
          box.pipe.input(subflow: binding.subflow, connection: &conn)
        }
      }
      return accepted
    } ?? false
    rearm(id)
    return result
  }

  // MARK: - MPTCP session integration

  /// Register one multipath session when the pump's explicit session
  /// geometry admits it: creates its pipe and returns the session id.
  /// Subflow connections attach with `attachSubflow`; data moves through
  /// the writeSession/readSession/serviceSession surface. Nil means the
  /// fixed composition population is full;
  /// automatic adoption then leaves the connection ordinary TCP rather than
  /// growing memory behind kernel composition.
  public func tryAddSession(_ session: MpSession) -> UInt64? {
    let token = session.receiverToken
    guard sessionObjects.count < sessionCapacity,
      multipathTokens.contains(token) || multipathTokens.count < multipathTokens.capacity
    else { return nil }
    nextSessionOrdinal &+= 1
    // The hosted pump is the composition owner of session pipe memory. It
    // uses the same default geometry as the compatibility constructor, while
    // the fixed session object binds that lifetime beside the pipe rather
    // than asking the pipe mechanism value to carry a hosted allocation owner.
    let receiveBytes = 1 << 20
    guard let layout = MpPipeLayout(receiveBytes: receiveBytes) else { preconditionFailure() }
    let owner = MpPipeMemoryOwner(layout: layout)
    guard let pipe = MpPipe(
      session: session, receiveBufferLimit: receiveBytes, layout: layout,
      words: owner.words, bytes: owner.bytes, paths: owner.paths)
    else { preconditionFailure() }
    let object = PumpSessionObject(pipe: pipe, memoryOwner: owner)
    guard joinDirectory.add(nextSessionOrdinal, token: token) else { return nil }
    guard sessionObjects.insert(nextSessionOrdinal, object) else {
      joinDirectory.remove(nextSessionOrdinal)
      return nil
    }
    // The admission guard above proves the session geometry, so the exact
    // key-pair index always accepts one more registration.
    if !sessionKeyChains.insert(
      nextSessionOrdinal, localKey: session.localKey, peerKey: session.peerKey)
    {
      preconditionFailure()
    }
    // The admission guard above proves the token multiset accepts this
    // reservation, whether as a new key or as a reference-counted duplicate.
    guard multipathTokens.reserve(token) else { preconditionFailure() }
    return nextSessionOrdinal
  }

  /// Register a session whose admission the composition has already proven
  /// fits its explicit geometry. `tryAddSession` is the honest failure
  /// surface; this compatibility operation traps only on owner-memory misuse.
  public func addSession(_ session: MpSession) -> UInt64 {
    guard let id = tryAddSession(session) else { preconditionFailure() }
    return id
  }

  public func removeSession(_ session: UInt64) {
    guard let token = withSession(session, { $0.pipe.session.receiverToken }) else { return }
    joinDirectory.remove(session)
    _ = sessionKeyChains.remove(session)
    multipathTokens.release(token)
    guard let box = sessionObjects.remove(session) else { preconditionFailure() }
    box.subflows.forEach { _, connection in connectionTables.subflows[connection] = nil }
    signalObjects.remove(.session(session))
  }

  /// Visit the connection ids currently attached to a session in attach
  /// order. The closure runs while the fixed session object is open and
  /// must not attach, detach or remove session state; callers that mutate
  /// use `copySessionConnections` instead.
  func forEachSessionConnection(_ session: UInt64, _ body: (UInt64) -> Void) {
    _ = withSession(session) { box in
      box.subflows.forEach { _, connection in body(connection) }
      return true
    }
  }

  /// Copy the session's attached connection ids into caller-owned fixed
  /// pass memory. False means the session is absent or the supplied list is
  /// smaller than the pipe's exact subflow geometry; a failed copy leaves
  /// the list empty so the next pass cannot inherit stale objects. The
  /// correct owner never observes the capacity failure.
  func copySessionConnections(_ session: UInt64, into list: PumpObjectList) -> Bool {
    precondition(list.isEmpty)
    let copied = withSession(session) { box in
      var complete = true
      box.subflows.forEach { _, connection in
        if complete && !list.append(connection) { complete = false }
      }
      return complete
    } ?? false
    if !copied { list.removeAll() }
    return copied
  }

  /// Connection ids currently attached to a session. This hosted query
  /// remains for callers outside the worker's service paths; hot lifecycle
  /// mutation inside the worker uses the fixed copy/visit forms above.
  public func sessionConnections(_ session: UInt64) -> [UInt64] {
    withSession(session) { box in
      var connections: [UInt64] = []
      box.subflows.forEach { _, connection in connections.append(connection) }
      return connections
    } ?? []
  }
  /// Address identities and tuples of the session's attached subflows.
  public func sessionSubflows(_ session: UInt64) -> [MpSession.Subflow] {
    withSession(session, { $0.pipe.session.subflows }) ?? []
  }
  /// Source addresses observed on the wire for a peer address ID.
  public func sessionPeerAddresses(_ session: UInt64, id: UInt8) -> [[UInt8]] {
    withSession(session, { $0.pipe.session.observedPeerAddresses(for: id) }) ?? []
  }
  /// Authenticated peer advertisements retained for one address ID.
  public func sessionPeerAdvertisements(_ session: UInt64, id: UInt8) -> [MpSession.PeerAdvertisement] {
    withSession(session, { $0.pipe.session.advertisedPeerAddresses(for: id) }) ?? []
  }

  /// Bind one established, scheduler-armed connection as a session
  /// subflow. The connection must already be in the table and armed
  /// (installScheduler / armJoinedSubflow) — the pipe assumes the wire
  /// contract, it does not create it.
  @discardableResult
  public func attachSubflow(session: UInt64, connection id: UInt64, subflow: UInt64, mss: UInt64) -> Bool {
    let outcome = withSession(session) { box in
      guard table.withConnection(id, { _ in true }) == true,
        !box.pipe.fastClosed, !box.pipe.fellBackToTcp, connectionTables.subflows[id] == nil,
        !box.subflows.contains(subflow: subflow)
      else { return (attached: false, adopted: false) }
      guard let identity = table.withConnection(id, { conn in
        let ids = conn.multipathJoinAddressIds
        return MpSubflowTuple(
          local: conn.path.localAddress, remote: conn.path.remoteAddress,
          localPort: conn.path.localPort, remotePort: conn.path.remotePort,
          localAddressId: subflow == 1 ? 0 : ids?.local,
          remoteAddressId: subflow == 1 ? 0 : ids?.remote,
          active: !conn.multipathIsPassive)
      }) else { return (attached: false, adopted: false) }
      // Duplicate detection consumes the pipe session's fixed tuple table
      // directly; rendering it to arrays just to compare would be hosted
      // adaptation inside mechanism composition.
      var duplicate = false
      box.pipe.session.forEachSubflow {
        if $0.local == identity.local && $0.remote == identity.remote
          && $0.localPort == identity.localPort && $0.remotePort == identity.remotePort
        {
          duplicate = true
        }
      }
      guard !duplicate else { return (attached: false, adopted: false) }
      // A registration the pipe's fixed subflow table cannot hold refuses
      // the join here, before anything binds: the peer's handshake simply
      // never completes, exactly as a full connection table refuses.
      guard box.pipe.addSubflow(subflow, mss: mss, first: subflow == 1)
      else { return (attached: false, adopted: false) }
      guard box.subflows.insert(subflow: subflow, connection: id) else {
        box.pipe.removeSubflow(subflow)
        return (attached: false, adopted: false)
      }
      connectionTables.subflows[id] = (session: session, subflow: subflow)
      // A listener may have accepted MP_CAPABLE and first data together,
      // before the session existed. Transfer that pending mapping now.
      let adopted = table.withConnection(id) { conn in
        if subflow == 1 {
          box.pipe.adoptReceiveBufferLimit(conn.receiveBufferBytes)
          guard box.pipe.setInitialLocalAddress(conn.path.localAddress) else { return false }
          if conn.multipathPeerProhibitsSourceJoins {
            box.pipe.restrictPeerSourceJoins(address: conn.path.remoteAddress, port: conn.path.remotePort)
          }
          let sent = conn.bytesSent, received = conn.bytesReceived
          guard box.pipe.adoptFastOpen(subflow: subflow, connection: &conn) else { return false }
          box.bytesSent += sent
          box.bytesReceived += received
        }
        guard box.pipe.attachSessionSubflow(identity, id: subflow) else { return false }
        box.pipe.input(subflow: subflow, connection: &conn)
        return true
      } ?? false
      return (attached: true, adopted: adopted)
    } ?? (attached: false, adopted: false)
    guard outcome.attached else { return false }
    guard outcome.adopted else {
      _ = detachSubflow(session: session, connection: id)
      return false
    }
    return true
  }

  /// Detach one subflow: scheduling stops, pending assignments die with
  /// it (same semantics as the pipe's MP_TCPRST handling).
  @discardableResult
  public func detachSubflow(session: UInt64, connection id: UInt64) -> Bool {
    guard let binding = connectionTables.subflows[id], binding.session == session,
      sessionObjects.contains(session)
    else { return false }
    _ = withSession(session) { box in
      _ = table.withConnection(id) { box.pipe.detachSessionSubflow(path: $0.path) }
      box.pipe.removeSubflow(binding.subflow)
      _ = box.subflows.remove(connection: id)
      return true
    }
    connectionTables.subflows[id] = nil
    return true
  }

  /// Session send-buffer budget inspection/mutation. These are endpoint
  /// backpressure facts; the pipe enforces them against unfreed connection-
  /// level payload, never against retransmitted subflow bytes.
  public func sessionSendBufferRemaining(_ session: UInt64) -> Int? {
    withSession(session, { $0.pipe.sendBufferRemaining })
  }
  public func sessionSendBufferLimit(_ session: UInt64) -> Int? {
    withSession(session, { $0.pipe.sendBufferLimit })
  }
  @discardableResult
  public func setSessionSendBufferLimit(_ session: UInt64, bytes: Int) -> Bool {
    withSession(session, { $0.pipe.setSendBufferLimit(bytes) }) ?? false
  }

  /// Endpoint surface: append connection-level bytes to the session's
  /// send buffer. False after fin/fast-close or when the whole slice does
  /// not fit the endpoint budget; composition sizes partial writes.
  @discardableResult
  public func writeSession(_ session: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool {
    withSession(session) { box in
      guard box.pipe.write(bytes) else { return false }
      box.bytesSent += UInt64(bytes.count)
      return true
    } ?? false
  }

  /// Rearm every connection a session pass serviced. The fixed scratch is
  /// filled inside session-memory access and drained only after that access
  /// ends because rearming itself may inspect or detach the same session.
  private func drainServicedSubflows() {
    while let connectionId = subflowServiceObjects.popFirst() { rearm(connectionId) }
  }

  /// Ordered connection-level bytes for the endpoint. Space the read
  /// releases is immediately offered back to every subflow: inbound mappings
  /// that receive-memory admission held inside TCP windows retry in the same
  /// serialized operation rather than waiting for unrelated wire input.
  public func readSession(_ session: UInt64, upTo limit: Int) -> [UInt8] {
    precondition(subflowServiceObjects.isEmpty)
    let bytes: [UInt8] = withSession(session) { box in
      let out = box.pipe.read(upTo: limit)
      box.bytesReceived += UInt64(out.count)
      if !out.isEmpty {
        box.subflows.forEach { subflow, connectionId in
          _ = table.withConnection(connectionId) { connection in
            box.pipe.input(subflow: subflow, connection: &connection)
          }
          guard subflowServiceObjects.append(connectionId) else { preconditionFailure() }
        }
        signalObjects.insert(.session(session))
      }
      return out
    } ?? []
    drainServicedSubflows()
    return bytes
  }

  /// Ordered connection-level bytes without consuming them or counting
  /// application delivery. EndpointInfo counts bytes the stream read
  /// consumed; repeated peeks of one byte must never inflate that total.
  public func peekSession(_ session: UInt64, upTo limit: Int) -> [UInt8] {
    withSession(session, { $0.pipe.peek(upTo: limit) }) ?? []
  }

  /// EndpointInfo counters and subflow cardinality for one session. These
  /// are session-surface totals, never a sum of subflow TCP counters:
  /// retransmission, redundancy and pipe-internal reads must not appear as
  /// application traffic.
  public func sessionInfo(_ session: UInt64) -> (bytesSent: UInt64, bytesReceived: UInt64, subflows: Int)? {
    withSession(session) { (bytesSent: $0.bytesSent, bytesReceived: $0.bytesReceived, subflows: $0.subflows.count) }
  }
  public func sessionReadable(_ session: UInt64) -> Int {
    withSession(session, { $0.pipe.readableBytes }) ?? 0
  }
  /// The endpoint receive-memory capacity adopted from the session's first
  /// subflow. This is surface geometry, never a sum over joined paths.
  public func sessionReceiveBufferLimit(_ session: UInt64) -> Int? {
    withSession(session, { $0.pipe.receiveBufferLimit })
  }
  /// Peer finished the connection-level stream (DATA_FIN fully
  /// reassembled). Endpoint close semantics build on this.
  public func sessionFinished(_ session: UInt64) -> Bool {
    withSession(session, { $0.pipe.finished }) ?? false
  }
  /// Whether the session was abruptly closed by MP_FASTCLOSE.
  public func sessionFastClosed(_ session: UInt64) -> Bool {
    withSession(session, { $0.pipe.fastClosed }) ?? false
  }
  /// Close the sending side of the session: the fin rides the scheduler
  /// as a DATA_FIN mapping like ordinary data.
  @discardableResult
  public func finishSession(_ session: UInt64) -> Bool {
    withSession(session, { $0.pipe.writeFin() }) ?? false
  }

  /// Drive session data onto every subflow: each grant moves through the
  /// owning connection's paced egress exactly like connection-level
  /// writes. Returns total bytes moved this cycle. Composition calls
  /// this on writable notifications, after input batches (acks open
  /// windows) and on timer cycles — it is cheap when nothing is pending.
  @discardableResult
  public func serviceSession(_ session: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Int {
    precondition(subflowServiceObjects.isEmpty)
    let moved = withSession(session) { box in
      var moved = 0
      box.subflows.forEach { subflow, connectionId in
        guard let ctx = egressContext(connectionId) else { return }
        // Drain per subflow until the pipe stalls: one service call moves
        // one chunk (cork semantics), so a multi-chunk backlog needs the
        // loop. Zero means corked or finished — never spin.
        while true {
          let n = table.withConnection(connectionId) { conn in
            box.pipe.service(subflow: subflow, connection: &conn, at: now, limit: 1 << 20) { (segment: TcpEmission) in
              self.emitPacket(connectionId, now, ctx.flow, ctx.background, segment, publish)
            }
          } ?? 0
          if n == 0 { break }
          moved += n
        }
        guard subflowServiceObjects.append(connectionId) else { preconditionFailure() }
      }
      return moved
    } ?? 0
    drainServicedSubflows()
    return moved
  }

  /// Mint and connect a joined subflow for the session (initiator side):
  /// the connection enters the table with its join handshake already
  /// loaded; composition then connects it like any other. Adoption into
  /// the session fires automatically when the handshake validates —
  /// provided the session already exists locally. Returns the new
  /// connection id, or nil if the session is unknown, the table is full,
  /// a nonce cannot be issued, or no valid DSS has arrived on the initial path.
  public func joinSubflow(
    session: UInt64, path: TcpPath, initialSequence: UInt32, receiveBytes: Int,
    backup: Bool = false
  ) -> UInt64? {
    var stampedPath = path
    stampedPath.checksumOffload = tcpChecksumOffload
    stampedPath.tcpSegmentationFrameBytes = tcpSegmentationFrameBytes
    guard let preparation = withSession(session, { box -> (machine: MpJoinHandshake, marked: Bool)? in
      guard !box.pipe.fastClosed, !box.pipe.fellBackToTcp,
        box.pipe.dssPathValidated,
        box.pipe.session.permitsPeerJoin(address: path.remoteAddress, port: path.remotePort),
        let machine = box.pipe.mintJoin(localAddress: path.localAddress, backup: backup)
      else { return nil }
      // A subflow carries its session's endpoint traffic, so it carries the
      // endpoint's QoS mark (§21.5); every subflow of a session has the same.
      let marked = box.subflows.first.map { trafficMarks.contains($0.connection) } ?? false
      return (machine: machine, marked: marked)
    }), var conn = table.makeConnection(
      path: stampedPath, initialSequence: initialSequence, receiveBytes: receiveBytes, retries: 5,
      multipathJoin: preparation.machine)
    else { return nil }
    conn.delayedAcknowledgementDelay = delayedAcknowledgementDelay
    guard let id = add(consume conn, background: preparation.marked) else { return nil }
    connectionTables.pendingJoins[id] = session
    return id
  }

  /// Typed session control events (fast-close, resets, address
  /// advertisements) in wire order across all subflows.
  public func drainSessionControl(_ session: UInt64) -> [MpPipe.ControlEvent] {
    withSession(session, { $0.pipe.drainControl() }) ?? []
  }

  /// The session a connection is bound to, nil for plain connections.
  /// Composition needs this when adoption is automatic: accept() reports
  /// connection ids, sessions are the data surface.
  public func sessionFor(connection id: UInt64) -> UInt64? {
    connectionTables.subflows[id]?.session
  }

  /// Resolve only an unambiguous, live receiver token. A collision must
  /// not attach a joining peer to an arbitrarily selected session. The
  /// token index confines the ambiguity check to sessions that can match;
  /// unrelated sessions are never visited.
  func sessionKeys(forToken token: UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    joinDirectory.sessionKeys(forToken: token)
  }

  /// Listener-consumable MP_JOIN token lookup retaining only the independent
  /// directory. The closure intentionally does not capture the pump: listeners
  /// are pump-owned, and capturing the pump would make interface-generation
  /// teardown depend on a reference cycle being broken by hand.
  func makeMultipathJoinLookup() -> (UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    let directory = joinDirectory
    return { token in directory.sessionKeys(forToken: token) }
  }

  /// Listener-consumable session-scoped nonce/address-ID resolver with the
  /// same ownership rule as makeMultipathJoinLookup.
  func makeMultipathJoinParameterResolver()
    -> (UInt32, NetAddress) -> (nonce: UInt32, addressId: UInt8)?
  {
    let directory = joinDirectory
    return { token, address in directory.joinParameters(forToken: token, localAddress: address) }
  }

  /// Whether any live multipath connection, half-open listener exchange or
  /// session already uses this receiver token. Sessions count even with no
  /// currently attached subflow: break-before-make may still rejoin them.
  /// The multiset is maintained at each owner's state transition, making
  /// the query constant-cost instead of a scan of unrelated transport state.
  func multipathTokenInUse(_ token: UInt32) -> Bool {
    multipathTokens.contains(token)
  }

  /// Draw a replacement until the token is unique. The bounded budget keeps
  /// a broken entropy source from suspending input processing; nil is the
  /// RFC 8684 no-alternative case and composition answers with plain TCP.
  func freshMultipathKey(draw: () -> UInt64) -> UInt64? {
    // Fixed token memory turns excess fresh multipath state into the
    // protocol's ordinary no-multipath answer. Existing reservations still
    // match exactly; only new key ownership is refused.
    guard multipathTokens.count < multipathTokens.capacity else { return nil }
    for _ in 0..<16 {
      let key = draw()
      if !multipathTokenInUse(mptcpToken(key, sha256: sha256)) { return key }
    }
    return nil
  }

  /// Fixed-address MP_JOIN session parameter lookup used by listener
  /// composition. The address is the inline wire identity all the way from
  /// the parsed join to the session's address table.
  func joinParameters(forToken token: UInt32, localAddress: NetAddress)
    -> (nonce: UInt32, addressId: UInt8)?
  {
    joinDirectory.joinParameters(forToken: token, localAddress: localAddress)
  }

  /// Emit one multipath control body on every subflow of the session.
  /// Shared transport for the address-management and priority signals.
  @discardableResult
  private func emitSessionControl(
    _ session: UInt64, body: [UInt8], at now: UInt64, publish: (NetEgress) -> Bool
  ) -> Bool {
    precondition(subflowServiceObjects.isEmpty)
    let any = withSession(session) { box in
      var any = false
      box.subflows.forEach { _, connectionId in
        guard let ctx = egressContext(connectionId) else { return }
        let sent = table.withConnection(connectionId) { conn in
          body.withPacketBytes { held in
            conn.sendMultipathControl(body: held, at: now) { (segment: TcpEmission) in
              self.emitPacket(connectionId, now, ctx.flow, ctx.background, segment, publish)
            }
          }
        } ?? false
        if sent { any = true }
        guard subflowServiceObjects.append(connectionId) else { preconditionFailure() }
      }
      return any
    } ?? false
    drainServicedSubflows()
    return any
  }

  /// Advertise one local address to the session peer (RFC 8684 §3.4.1):
  /// ADD_ADDR with the HMAC proof over id/address/port, emitted on every
  /// subflow. The explicit ID must agree with session-scoped MP_JOIN
  /// bindings and remains reserved even if publication is backpressured.
  @discardableResult
  public func advertiseAddress(
    session: UInt64, id: UInt8, address: [UInt8], port: UInt16?, at now: UInt64,
    publish: (NetEgress) -> Bool
  ) -> Bool {
    guard let advertised = address.withPacketBytes({ NetAddress($0) }),
      let keys = withSession(session, { box -> (localKey: UInt64, peerKey: UInt64)? in
        guard box.pipe.reserveLocalAddress(advertised, id: id) else { return nil }
        return (localKey: box.pipe.session.localKey, peerKey: box.pipe.session.peerKey)
      })
    else { return false }
    let hmac = mpAddAddrHmac(
      ownKey: keys.localKey, peerKey: keys.peerKey, addressId: id,
      address: advertised, port: port)
    let body = MpAddAddr(
      echoing: false, addressId: id, address: advertised, port: port, mac: hmac
    ).encode()
    return emitSessionControl(session, body: body, at: now, publish: publish)
  }

  /// Tell the peer how to treat one subflow for data IT sends (RFC 8684
  /// §3.3.4): MP_PRIO emitted on the subflow itself. Composition's policy
  /// decides which subflows are backup — the pump only carries the signal.
  @discardableResult
  public func markSubflowPriority(
    session: UInt64, subflow: UInt64, backup: Bool, at now: UInt64,
    publish: (NetEgress) -> Bool
  ) -> Bool {
    guard let connectionId = withSession(session, { $0.subflows.connection(forSubflow: subflow) }),
      let ctx = egressContext(connectionId)
    else { return false }
    let body = MpPrio(backup: backup).encode()
    let sent = table.withConnection(connectionId) { conn in
      body.withPacketBytes { held in
        conn.sendMultipathControl(body: held, at: now) { (segment: TcpEmission) in
          self.emitPacket(connectionId, now, ctx.flow, ctx.background, segment, publish)
        }
      }
    } ?? false
    rearm(connectionId)
    return sent
  }

  /// Withdraw addresses (RFC 8684 §3.4.2): REMOVE_ADDR carries no proof —
  /// the ids themselves are the whole option. Live local subflows using a
  /// removed address stop receiving new mappings and close with the ordinary
  /// TCP FIN exchange required for functioning paths.
  @discardableResult
  public func removeAddress(
    session: UInt64, ids: [UInt8], at now: UInt64, publish: (NetEgress) -> Bool
  ) -> Bool {
    // More identifiers than one option holds are refused whole.
    guard !ids.isEmpty, let option = MpRemoveAddr(addressIds: ids) else { return false }
    let sent = emitSessionControl(session, body: option.encode(), at: now, publish: publish)
    let withdrew = withSession(session, { !$0.pipe.withdrawLocalAddresses(option).isEmpty }) ?? false
    if withdrew {
      _ = serviceSession(session, at: now, publish: publish)
    }
    return sent
  }

  /// Begin RFC 8684 option R and attempt one MP_FASTCLOSE RST on each
  /// subflow. True means the close was accepted; backpressured resets
  /// remain queued for later service cycles.
  @discardableResult
  public func fastcloseSession(_ session: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard withSession(session, { $0.pipe.beginFastClose() }) == true else { return false }
    _ = serviceSession(session, at: now, publish: publish)
    return true
  }

  /// Multipath adoption: inspect a connection whose negotiation finished
  /// and wire it into session structure, whichever role it played.
  /// Capable first subflows birth their session; validated joins arm
  /// against the existing session's IDSNs and attach as the next subflow
  /// number. Idempotent — bound connections return immediately. Anything
  /// plain or unvalidated is left alone: plain TCP needs no session.
  private func adoptMultipath(connectionId: UInt64) {
    guard connectionTables.subflows[connectionId] == nil else { return }
    let info = table.withConnection(connectionId) { conn in
      let checksum: Bool
      if case .capable(let negotiated) = conn.multipathOutcome {
        checksum = negotiated
      } else {
        checksum = false
      }
      return (
        keys: conn.multipathSessionKeys,
        joinKeys: conn.multipathJoinSessionKeys,
        backup: conn.multipathJoinPeerBackup,
        passive: conn.multipathIsPassive,
        mss: conn.effectiveMss,
        checksum: checksum
      )
    }
    guard let info else { return }
    if let joinKeys = info.joinKeys {
      // Joined subflow: correlate to the session with the same key pair.
      // The chain itself is already the exact indexed candidate set, so the
      // adoption path probes it directly instead of copying it into an
      // allocation for one loop.
      guard let sessionId = firstLiveSessionId(forJoinKeys: joinKeys.localKey, peerKey: joinKeys.peerKey),
        let facts = withSession(sessionId, {
          (
            localIdsn: $0.pipe.session.localIdsn, peerIdsn: $0.pipe.session.peerIdsn,
            checksum: $0.pipe.session.checksumRequired, maximumSubflow: $0.subflows.maximumSubflow)
        })
      else { return }
      let passive = info.passive
      let armed = table.withConnection(connectionId) { conn in
        let arm =
          passive
          ? conn.armJoinedPassive(localIdsn: facts.localIdsn, peerIdsn: facts.peerIdsn, checksum: facts.checksum)
          : conn.armJoinedSubflow(localIdsn: facts.localIdsn, peerIdsn: facts.peerIdsn, checksum: facts.checksum)
        return arm && conn.installScheduler()
      } ?? false
      guard armed else { return }
      let nextSubflow = (facts.maximumSubflow ?? 0) + 1
      if attachSubflow(
        session: sessionId, connection: connectionId, subflow: nextSubflow,
        mss: UInt64(max(1, info.mss)))
      {
        recordMultipathAdoption(connectionId)
        // The backup bit is the JOINING host's request about data the
        // OTHER side sends — it binds the receiver's scheduler only.
        if passive, info.backup == true {
          _ = withSession(sessionId) { $0.pipe.setBackup(nextSubflow, true) }
        }
      }
      return
    }
    if let keys = info.keys {
      let session = MpSession(
        role: info.passive ? .responder : .initiator, localKey: keys.localKey,
        peerKey: keys.peerKey, entropy: sessionEntropy(), checksumRequired: info.checksum)
      guard let sessionId = tryAddSession(session) else { return }
      let armed = table.withConnection(connectionId) { conn in
        conn.installScheduler()
      } ?? false
      guard armed else {
        removeSession(sessionId)
        return
      }
      if attachSubflow(
        session: sessionId, connection: connectionId, subflow: 1, mss: UInt64(max(1, info.mss)))
      {
        recordMultipathAdoption(connectionId)
      } else {
        removeSession(sessionId)
      }
    }
  }


  // MARK: - Listener integration

  /// A listener's half-open handshake reserved a token (+1) or stopped
  /// reserving it (-1). The registry is an object of its own, so this is
  /// safe to call while the listener is being changed.
  private func applyMultipathTokenChange(_ token: UInt32, _ delta: Int) {
    if delta > 0 {
      // Admission refuses fresh key material once the half-open allowance
      // is full, so a reservation made after admission must fit. Refusal
      // here is an owner-accounting defect, never ordinary peer pressure.
      guard halfOpenMultipathTokenCount < halfOpenMultipathTokenCapacity,
        multipathTokens.reserve(token)
      else { preconditionFailure() }
      halfOpenMultipathTokenCount += 1
    } else if delta < 0 {
      multipathTokens.release(token)
      halfOpenMultipathTokenCount -= 1
    }
  }

  /// Register a listener when its fixed object and chain memory admit it.
  /// The id shares the timer registry and pacing infrastructure with
  /// connections but is disjoint from connection ids. Nil means the
  /// composition admitted more listeners than its explicit geometry; no
  /// listener or chain state changes in that case.
  public func tryAddListener(_ listener: consuming TcpListener) -> UInt64? {
    nextListenerOrdinal &+= 1
    let id = NetPump.listenerBit | nextListenerOrdinal
    let port = listener.localPort
    guard listenerObjects.insert(id, consume listener) else { return nil }
    guard listenerChains.append(id, port: port) else {
      if let orphaned = listenerObjects.remove(id) { _ = consume orphaned }
      return nil
    }
    listenerObjects.withListener(id) {
      $0.delayedAcknowledgementDelay = delayedAcknowledgementDelay
    }
    ensurePacer(id)
    rearmListener(id)
    return id
  }

  /// Register a listener whose admission the composition has already proven
  /// fits its fixed geometry. `tryAddListener` is the honest failure surface;
  /// this compatibility operation traps only on owner-memory misuse.
  public func addListener(_ listener: consuming TcpListener) -> UInt64 {
    guard let id = tryAddListener(consume listener) else { preconditionFailure() }
    return id
  }

  /// The accept backlog of one live listener, or nil when `id` is not a
  /// listener object in this pump. This is listener-owned state read in
  /// place, not a parallel registration fact.
  public func listenerBacklog(_ id: UInt64) -> Int? {
    listenerObjects.withListener(id) { $0.backlog }
  }

  public func removeListener(_ id: UInt64) {
    guard listenerObjects.contains(id) else { return }
    // Retiring the listener retires every half-open token reservation with
    // it, even when the composition removes it without a separate close.
    listenerObjects.withListener(id) {
      $0.close(multipathTokenChange: applyMultipathTokenChange)
    }
    guard listenerChains.remove(id) else { preconditionFailure() }
    guard let removed = listenerObjects.remove(id) else { preconditionFailure() }
    _ = consume removed
    pacers.remove(id)
    trafficMarks.remove(id)
    timers.disarm(id)
    signalObjects.remove(.listener(id))
  }

  private func rearmListener(_ id: UInt64) {
    guard let deadline = listenerObjects.withListener(id, { $0.nextDeadline }) else { return }
    if let deadline {
      // The exact object geometry proven at construction makes refusal
      // impossible: every live connection or listener owns at most one id.
      guard timers.arm(id, at: deadline) else { preconditionFailure() }
    } else {
      timers.disarm(id)
    }
  }

  private static func isListener(_ id: UInt64) -> Bool { id & listenerBit != 0 }

  private func flow(of path: TcpPath) -> UInt64 {
    flowKey(
      source: path.localAddress, destination: path.remoteAddress, sourcePort: path.localPort,
      destinationPort: path.remotePort, transportProtocol: 6)
  }

  /// Listener timer cycle: retransmitted SYN/ACKs route through the same
  /// paced egress as connection output.
  @discardableResult
  public func pumpListener(_ id: UInt64, at now: UInt64, publish: (NetEgress) -> Bool) -> Bool {
    guard listenerObjects.contains(id) else { return false }
    listenerObjects.withListener(id) { listener in
      listener.pump(
        at: now,
        emit: { path, bytes in
          self.emitPacket(id, now, self.flow(of: path), self.trafficMarks.contains(id), bytes, publish)
        }, multipathTokenChange: applyMultipathTokenChange)
    }
    rearmListener(id)
    return true
  }

  /// Inbound demux for segments that matched no connection: offer to each
  /// listener in registration order. Promotion inserts the established
  /// connection into the table and reports new streams through `accept`.
  /// An automatically attached MP_JOIN remains internal to its session.
  /// `initialForPath`, when supplied, chooses an ISS for the exact tuple;
  /// otherwise `initial` supplies the caller's unpredictable ISS.
  /// `canPromoteListener` is asked with the pump listener id a completed
  /// handshake belongs to: false leaves the handshake unfinished, so the
  /// owner of the accept queue can bound it per listener.
  /// `listenerFilter` is the endpoint filter of the listener that matched
  /// the segment: false consumes the segment as though it never arrived.
  @discardableResult
  public func inputListening(
    _ segment: TcpSegment, path: TcpPath, interface: UInt64, epoch: UInt64, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))? = nil, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)? = nil,
    accept: (UInt64, UInt64) -> Void, publish: (NetEgress) -> Bool,
    listenerFilter: ((UInt64) -> Bool)? = nil
  ) -> Bool {
    segment.withArrival { arrival in
      inputListeningArrival(
        arrival, policySegment: { segment }, path: path, interface: interface, epoch: epoch,
        at: now, permit: permit, initial: initial, initialForPath: initialForPath,
        canPromote: canPromote, canPromoteListener: canPromoteListener, accept: accept,
        publish: publish, listenerFilter: listenerFilter)
    }
  }

  /// Listener demux of one segment standing in fixed packet memory
  /// (decision NET-184): the arrival views the wire packet for the whole
  /// scan, and the array form the composition's admission policy consumes
  /// is rendered through `policySegment` only when a listener actually
  /// consults it. Promotion, refusal and accept behavior are exactly those
  /// of the array form above, which is now only its hosted adapter.
  private func inputListeningArrival(
    _ arrival: TcpArrival, policySegment: () -> TcpSegment, path: TcpPath, interface: UInt64,
    epoch: UInt64, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))?, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)?,
    accept: (UInt64, UInt64) -> Void, publish: (NetEgress) -> Bool,
    listenerFilter: ((UInt64) -> Bool)?
  ) -> Bool {
    // Token uniqueness queries hit the independent fixed multiset: no
    // snapshot, no scan, and no re-entry into the listener being mutated.
    // Reporting every fresh token as occupied once the half-open allowance
    // is full makes key drawing run out honestly, so the listener answers
    // plain TCP while mandatory connection/session headroom remains exact.
    let multipathTokens = self.multipathTokens
    var listenerCursor = listenerChains.head(forPort: path.localPort)
    while let id = listenerCursor {
      guard listenerObjects.contains(id) else {
        listenerCursor = listenerChains.next(after: id)
        continue
      }
      let nextListener = listenerChains.next(after: id)
      // The listener asks `permit` only for a segment it matched, so the
      // endpoint filter sees exactly the packets this listener would take.
      var filtered = false
      var promoted: TcpListenInput?
      listenerObjects.withListener(id) { listener in
        promoted = listener.inputPromoting(
          arrival, path: path, interface: interface, epoch: epoch, at: now,
          permit: { (_: TcpArrival) in
            if let permit, !permit(policySegment()) { return false }
            if let listenerFilter, !listenerFilter(id) {
              filtered = true
              return false
            }
            return true
          },
          initial: { initialForPath?(path) ?? initial() },
          canPromote: { canPromote() && (canPromoteListener?(id) ?? true) },
          emit: { p, bytes in
            self.emitPacket(
              id, now, self.flow(of: p), self.trafficMarks.contains(id), packetCopy(bytes), publish)
          },
          multipathTokenInUse: { token in
            self.halfOpenMultipathTokenCount >= self.halfOpenMultipathTokenCapacity
              || multipathTokens.contains(token)
          }, multipathTokenChange: applyMultipathTokenChange,
          makeConnection: {
            path, localNext, peer, payload, capacity, timestampOffset, now, control,
            multipathResponder, multipathJoinResponder, earlySynReceived in
            table.makeConnection(
              accepted: path, localNext: localNext, peer: peer, payload: payload,
              capacity: capacity, timestampOffset: timestampOffset, now: now, control: control,
              multipathResponder: multipathResponder,
              multipathJoinResponder: multipathJoinResponder,
              earlySynReceived: earlySynReceived)
          })
      }
      // Invariant: the listener operation ran its body, which assigned the
      // result.
      let result = promoted.take()!
      rearmListener(id)
      switch consume result {
      case .ignored:
        // A filtered segment was delivered and dropped: no other listener
        // sees it and the caller sends no reset.
        if filtered { return true }
        listenerCursor = nextListener
        continue
      case .pending:
        signalObjects.insert(.listener(id))
        return true
      case .full:
        signalObjects.insert(.listener(id))
        return true
      case .established(let connection):
        signalObjects.insert(.listener(id))
        if let connectionId = table.insert(consume connection) {
          signalObjects.insert(.connection(connectionId))
          ensurePacer(connectionId)
          if trafficMarks.contains(id) { trafficMarks.insert(connectionId) }
          if let state = table.withConnection(connectionId, { $0.state }) {
            precondition(
              states.upsert(connectionId, state),
              "connection states fit the connection table they mirror")
          }
          if automaticSessions { adoptMultipath(connectionId: connectionId) }
          let joined = table.withConnection(connectionId) {
            $0.multipathIsPassive && $0.multipathJoinSessionKeys != nil
          } ?? false
          if automaticSessions && joined && connectionTables.subflows[connectionId] == nil {
            _ = table.withConnection(connectionId) { $0.rejectUnattachedJoin() }
          }
          rearm(connectionId)
          if !automaticSessions || !joined { accept(connectionId, id) }
          // The completing ACK can carry data or a join proof. Its
          // response is immediate work, not a timer deadline.
          _ = pump(connectionId, at: now, publish: publish)
        }
        return true
      }
    }
    return false
  }

  /// RFC 1122 §4.2.3.9/4.2.4 and RFC 1191/4443: what an ICMP error did to
  /// the connection it quoted.
  public enum IcmpErrorDisposition: Equatable {
    /// Fragmentation-needed tightened the PMTUD ceiling; the value is the
    /// new effective MSS.
    case mtuReduced(Int)
    /// An unreachable arrived against a connection still in SYN-SENT — the
    /// RFC's hard-error case; the connection is reset.
    case aborted
    /// The error matched a connection but required no action: unreachables
    /// and time-exceededs against established connections are soft errors.
    case soft
    /// The quoted datagram was not TCP.
    case notTcp
    /// The embedded header carries no ports (non-first fragment or
    /// truncated embed) — no demux is possible.
    case noTuple
    /// The quoted TCP sequence is not still outstanding on the connection
    /// whose tuple it names, so the error is stale or forged evidence rather
    /// than an ICMP report about one of the connection's packets.
    case unauthenticated
    /// No connection owns the quoted tuple.
    case noConnection
    /// The error matched a UDP mailbox; the endpoint consumes it at its
    /// next operation (take semantics on the mailbox).
    case udpNotified
    /// The error matched a UDP mailbox but was an extended transient
    /// error while ReceiveErrorQueue was disabled.
    case udpFiltered
    /// The error quoted UDP no mailbox owns.
    case noMailbox
  }


  /// Whether every byte of an array-spelled endpoint binding equals the
  /// same-width inline wire address. The comparison is explicit so ICMP
  /// error demux does not render the wire evidence back into hosted arrays.
  private func udpWireBytesMatch(_ bound: [UInt8], wire: NetAddress) -> Bool {
    guard bound.count == wire.count else { return false }
    var index = 0
    while index < bound.count {
      if bound[index] != wire[index] { return false }
      index += 1
    }
    return true
  }

  /// The IPv4-mapped form of a 16-byte endpoint binding, compared inline.
  private func udpMappedBindingMatchesV4(_ bound: [UInt8], wire: NetAddress) -> Bool {
    guard bound.count == 16, !wire.isV6 else { return false }
    var index = 0
    while index < 10 {
      if bound[index] != 0 { return false }
      index += 1
    }
    guard bound[10] == 0xff, bound[11] == 0xff else { return false }
    while index < 14 {
      if bound[index + 2] != wire[index - 10] { return false }
      index += 1
    }
    return true
  }

  private func udpWireMatch(_ bound: [UInt8], wire: NetAddress, dualStack: Bool) -> Bool {
    if bound.isEmpty || bound.allSatisfy({ $0 == 0 }) { return true }
    if udpWireBytesMatch(bound, wire: wire) { return true }
    return dualStack && udpMappedBindingMatchesV4(bound, wire: wire)
  }

  private func udpWireMatch(_ bound: [UInt8], wire: [UInt8], dualStack: Bool) -> Bool {
    guard let wire = NetAddress(wire) else { return false }
    return udpWireMatch(bound, wire: wire, dualStack: dualStack)
  }

  /// ICMP error demux: the quoted datagram is one this stack sent, so its
  /// source/destination ARE the connection's local/remote — no reversal.
  /// TCP evidence is accepted only when the quoted sequence is still
  /// outstanding; tuple equality alone is spoofable and a stale sequence is
  /// not one of the connection's live packets. This fixed form consumes the
  /// parser's inline addresses directly; the array-shaped compatibility
  /// overload below remains the hosted surface.
  @discardableResult
  public func inputIcmpError(_ error: IcmpWireError, at now: UInt64) -> IcmpErrorDisposition {
    if error.originalProtocol == 17 {
      guard let sourcePort = error.sourcePort, let destinationPort = error.destinationPort
      else { return .noTuple }
      var matched = false, filtered = false
      datagramChains.forEach(family: error.family, port: sourcePort) { koid in
        guard let mailbox = mailboxObjects.object(for: koid), !mailbox.closed else { return true }
        let binding = mailbox.binding
        // The quoted packet is one this endpoint sent: its source is the
        // mailbox's local, its destination the peer. A fixed peer must
        // match exactly; an unbound local matches any source address.
        guard udpWireMatch(binding.local, wire: error.originalSource, dualStack: binding.dualStack)
        else { return true }
        if !binding.peer.isEmpty || binding.peerPort != 0 {
          guard binding.peerPort == destinationPort,
            udpWireMatch(binding.peer, wire: error.originalDestination, dualStack: binding.dualStack)
          else { return true }
        }
        signalObjects.insert(.datagram(koid))
        switch udpIcmpErrorClass(family: error.family, kind: error.kind) {
        case .extended:
          // Linux UDP reports transient errors only when IP_RECVERR opted
          // into the extended error queue. Fatal errors remain visible
          // without the option, as RFC 1122 requires.
          if mailbox.receiveErrorQueue {
            mailbox.recordIcmpError(error.kind, at: now, extended: true)
            matched = true
          } else {
            filtered = true
          }
        case .fatal:
          mailbox.recordIcmpError(error.kind, at: now, extended: false)
          matched = true
        case .pathMtu:
          // PMTU diagnostics have no representation in the endpoint error
          // surface and do not fail datagram operations here.
          break
        }
        return true
      }
      return matched ? .udpNotified : filtered ? .udpFiltered : .noMailbox
    }
    guard error.originalProtocol == 6 else { return .notTcp }
    guard let sourcePort = error.sourcePort, let destinationPort = error.destinationPort
    else { return .noTuple }
    let flow = TcpFlow(
      local: error.originalSource, remote: error.originalDestination,
      localPort: sourcePort, remotePort: destinationPort)
    guard let id = table.find(flow) else { return .noConnection }
    guard let tcpSequence = error.tcpSequence,
      table.withConnection(id, { $0.authenticatesIcmpSequence(tcpSequence) }) == true
    else { return .unauthenticated }
    signalObjects.insert(.connection(id))
    if let binding = connectionTables.subflows[id] { signalObjects.insert(.session(binding.session)) }
    let disposition: IcmpErrorDisposition = table.withConnection(id) { conn in
      switch error.kind {
      case .fragmentationNeeded(let mtu):
        if let effective = conn.reduceMtu(Int(mtu)) {
          return .mtuReduced(effective)
        }
        return .soft
      case .networkUnreachable, .hostUnreachable, .protocolUnreachable, .portUnreachable,
        .administrativelyProhibited:
        if conn.state == .synSent {
          conn.abort(unreachable: true)
          return .aborted
        }
        return .soft
      case .timeExceeded, .other:
        return .soft
      }
    } ?? .noConnection
    rearm(id)
    return disposition
  }

  /// Hosted array-shaped form of ICMP error demux. It converts the old
  /// public evidence spelling once at the compatibility boundary and then
  /// shares exactly the fixed demux path above.
  @discardableResult
  public func inputIcmpError(_ error: IcmpError, at now: UInt64) -> IcmpErrorDisposition {
    guard let source = NetAddress(error.originalSource),
      let destination = NetAddress(error.originalDestination)
    else { return .noTuple }
    return inputIcmpError(
      IcmpWireError(
        family: error.family, kind: error.kind, originalProtocol: error.originalProtocol,
        originalSource: source, originalDestination: destination,
        sourcePort: error.sourcePort, destinationPort: error.destinationPort,
        tcpSequence: error.tcpSequence, embedded: 0),
      at: now)
  }
  // MARK: - UDP integration

  /// Consume a mailbox's pending ICMP error (take semantics) for the
  /// endpoint operation surface.
  public func mailboxError(_ koid: UInt64) -> IcmpErrorKind? {
    mailboxObjects.object(for: koid)?.takeIcmpError()
  }

  /// Fixed chains carry registration-order candidates of one exact family
  /// and port. Input walks them in place, so candidate discovery itself
  /// allocates nothing and never scans unrelated bindings.
  ///
  /// This is the family membership of one binding in those chains.
  /// Equal port numbers in IPv4 and IPv6 remain unrelated namespaces; only
  /// a dual-stack IPv6 binding joins both chains.
  private func udpDemuxMask(_ binding: UdpEndpoint) -> UInt64 {
    if binding.family == .v6 && binding.dualStack {
      return PumpDatagramChains.v4Mask | PumpDatagramChains.v6Mask
    }
    return binding.family == .v4 ? PumpDatagramChains.v4Mask : PumpDatagramChains.v6Mask
  }

  private func insertMailboxIntoDemux(_ mailbox: UdpMailbox) -> Bool {
    datagramChains.append(
      mailbox.koid, port: mailbox.binding.port, families: udpDemuxMask(mailbox.binding))
  }

  /// Register a mailbox for input demux. Keyed by koid; registration order
  /// inside one family+port candidate set is demux order. Replacement of a
  /// koid retires the old binding's chain position before installing the new
  /// one, exactly as the array index did. False means the koid is new and
  /// fixed demultiplexing memory is full; replacement reuses the node slot
  /// it just vacated, so capacity cannot refuse it.
  @discardableResult
  public func addMailbox(_ mailbox: UdpMailbox) -> Bool {
    let mask = udpDemuxMask(mailbox.binding)
    if let existing = mailboxObjects.object(for: mailbox.koid) {
      if udpDemuxMask(existing.binding) == mask && existing.binding.port == mailbox.binding.port {
        // Same koid and same demux keys: replacing the object does not disturb
        // its existing registration-order position.
        guard mailboxObjects.replace(mailbox.koid, mailbox) else { preconditionFailure() }
        return true
      }
      _ = datagramChains.remove(existing.koid)
      guard insertMailboxIntoDemux(mailbox) else { preconditionFailure() }
      guard mailboxObjects.replace(mailbox.koid, mailbox) else { preconditionFailure() }
      return true
    }
    guard insertMailboxIntoDemux(mailbox) else { return false }
    guard mailboxObjects.insert(mailbox.koid, mailbox) else {
      _ = datagramChains.remove(mailbox.koid)
      return false
    }
    return true
  }

  /// Live lookup for composition seams resolving endpoint objects to
  /// their mailboxes.
  public func mailbox(_ koid: UInt64) -> UdpMailbox? { mailboxObjects.object(for: koid) }

  public func removeMailbox(_ koid: UInt64) {
    if mailboxObjects.contains(koid) { _ = datagramChains.remove(koid) }
    _ = mailboxObjects.remove(koid)
    signalObjects.remove(.datagram(koid))
  }

  /// Inbound UDP demux: offer the validated wire packet to each mailbox in
  /// registration order. The first non-ignored admission ends the scan.
  /// Only the destination family+port candidate set is scanned; endpoints
  /// that decode would certainly ignore cannot make input cost grow.
  ///
  /// This array form is the hosted compatibility boundary. It shares the
  /// array it was given with array policy hooks and runs the same fixed
  /// demux as the packet-view form below.
  @discardableResult
  public func inputDatagram(
    _ ip: [UInt8], interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, [UInt8]) -> Bool, looped: Bool = false,
    checksumValidated: Bool = false,
    endpointFilter: ((EndpointDelivery, [UInt8]) -> Bool)? = nil
  ) -> DatagramAdmission {
    let fixedFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = endpointFilter.map { filter in
      { delivery, _ in filter(delivery, ip) }
    }
    return ip.withPacketBytes {
      inputDatagramBytes(
        $0, interface: interface, epoch: epoch, at: now,
        permit: { process, interface, _ in permit(process, interface, ip) }, looped: looped,
        checksumValidated: checksumValidated, endpointFilter: fixedFilter)
    }
  }

  /// Inbound UDP demux over memory the caller already owns (decision
  /// NET-185). The packet view is synchronous: decode, binding selection,
  /// permission, endpoint filtering and the mailbox payload copy all finish
  /// before the caller reuses its storage. Policy hooks receive the same
  /// view, so a matching endpoint does not materialize a hosted packet copy.
  @discardableResult
  public func inputDatagram(
    _ ip: PacketBytes, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, PacketBytes) -> Bool, looped: Bool = false,
    checksumValidated: Bool = false,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = nil
  ) -> DatagramAdmission {
    inputDatagramBytes(
      ip, interface: interface, epoch: epoch, at: now, permit: permit, looped: looped,
      checksumValidated: checksumValidated, endpointFilter: endpointFilter)
  }

  /// Fixed-memory inbound UDP demux implementation. Every hook and mailbox
  /// admission consumes the wire packet where it lies.
  private func inputDatagramBytes(
    _ ip: PacketBytes, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, PacketBytes) -> Bool, looped: Bool,
    checksumValidated: Bool,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)?
  ) -> DatagramAdmission {
    // Multicast/broadcast destinations replicate: every matching mailbox
    // gets its own copy (one receive queue per endpoint, never shared
    // storage). Unicast keeps first-match-wins — reuse-shared unicast
    // binds have no meaningful replication semantic.
    guard ip.count >= 20 else { return .ignored }
    let v4 = ip[0] >> 4 == 4
    guard v4 || ip[0] >> 4 == 6, ip.count >= (v4 ? 20 : 40) else { return .ignored }
    guard case .accepted(let datagram) = decodeUdp(ip, checksumValidated: checksumValidated)
    else { return .ignored }
    let replicating =
      v4 ? (ip[16] & 0xf0 == 224 || ip[16] == 255) : ip[24] == 0xff
    var best: DatagramAdmission = .ignored
    var immediate: DatagramAdmission?
    datagramChains.forEach(family: datagram.family, port: datagram.destinationPort) { koid in
      guard let mailbox = mailboxObjects.object(for: koid) else { return true }
      let result: DatagramAdmission
      if let endpointFilter {
        // The mailbox asks only for a datagram its binding matched; a
        // filtered datagram ends as `.denied`, so it is consumed without a
        // port-unreachable and without reaching another mailbox's queue.
        result = mailbox.inputAccepted(
          ip, datagram: datagram, interface: interface, epoch: epoch, at: now,
          permit: { process, interface, packet in
            permit(process, interface, packet) && endpointFilter(.datagram(koid), packet)
          }, looped: looped)
      } else {
        result = mailbox.inputAccepted(
          ip, datagram: datagram, interface: interface, epoch: epoch, at: now,
          permit: permit, looped: looped)
      }
      if result != .ignored {
        signalObjects.insert(.datagram(koid))
        if !replicating {
          immediate = result
          return false
        }
        if case .queued = result { best = .queued }
        if best == .ignored { best = result }
      }
      return true
    }
    return immediate ?? best
  }

  /// Paced UDP egress: encode one datagram in the pump's fixed packet
  /// scratch, copy it synchronously across the hosted publication boundary,
  /// and publish through the same departure-time machinery as TCP. The flow
  /// key carries pacing state across datagrams of the same 5-tuple even
  /// though no connection object exists. `NetEgress.connection` is zero: no
  /// owning connection. Scratch exhaustion is `.tooLarge` before anything
  /// publishes; it is a composition-memory refusal, not wire loss.
  ///
  /// `departure` is the sender's per-packet transmit time (§21.5, decision
  /// NET-047), on the clock `now` is read from; zero or a time already past
  /// asks for nothing. The datagram leaves no earlier than it, and no
  /// earlier than the flow's own pacing allows.
  @discardableResult
  public func sendDatagram(
    _ route: UdpRoute, _ payload: [UInt8], at now: UInt64, background: Bool = false,
    departure: UInt64 = 0, publish: (NetEgress) -> Bool
  ) -> OutputResult {
    let now = max(now, departure)
    let overhead = route.family == .v4 ? 28 : 48
    if payload.count + overhead > Int(route.mtu), !payload.isEmpty {
      // A UDP send is one datagram. UDP segmentation cannot carry it: its
      // wire result is several independent datagrams, so using it here would
      // change endpoint semantics. IPv4 headers emitted by this stack carry
      // Don't Fragment, leaving refusal as the only honest IPv4 answer.
      // IPv6 fragments at the source as RFC 8200 requires; every fragment
      // carries pieces of the same UDP datagram and reassembles to one
      // endpoint delivery.
      guard route.family == .v6 else { return .tooLarge }
      return publishFragmentedDatagrams(
        route, payload, at: now, background: background, publish: publish)
    }
    guard let source = NetAddress(route.source), let destination = NetAddress(route.destination),
      source.family == route.family, destination.family == route.family
    else { return .invalid }
    let path = IpPath(
      source: source, destination: destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp)
    var outcome = PacketWrite.invalid
    var encoded: [UInt8]?
    payload.withPacketBytes { payloadView in
      var writer = PacketWriter(udpSegmentationStore.packet)
      outcome = writeUdpPacket(
        path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
        payload: payloadView, checksumOffload: udpChecksumOffload, to: &writer)
      if outcome == .written { encoded = packetCopy(writer.written) }
    }
    guard let bytes = encoded else {
      switch outcome {
      case .invalid:
        return .invalid
      case .tooLarge, .noRoom:
        return .tooLarge
      case .written:
        preconditionFailure()
      }
    }
    publishDatagram(
      route, bytes, at: now, background: background, checksumPartial: udpChecksumOffload,
      publish: publish)
    return .packet(bytes)
  }

  /// Write the kernel-owned IP/UDP header of one datagram into the pump's
  /// fixed packet scratch and expose it synchronously to `use` (decision
  /// NET-183). The payload itself is elsewhere: referenced egress checksummed
  /// it in user memory and groups its pages separately. `use` must copy
  /// whatever it needs into memory whose lifetime it owns before returning;
  /// the scratch is overwritten by the next packet writer.
  /// No byte of the header is published or committed when the result is not
  /// `.written`.
  @discardableResult
  public func writeDatagramHeader(
    _ route: UdpRoute, payloadBytes: Int, payloadChecksum: UInt32?, checksumOffload: Bool,
    use: (PacketBytes) -> Void
  ) -> PacketWrite {
    guard let source = NetAddress(route.source), let destination = NetAddress(route.destination),
      source.family == route.family, destination.family == route.family
    else { return .invalid }
    let path = IpPath(
      source: source, destination: destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp)
    var writer = PacketWriter(udpSegmentationStore.packet)
    let outcome = writeUdpHeader(
      path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
      payloadBytes: payloadBytes, payloadChecksum: payloadChecksum,
      checksumOffload: checksumOffload, to: &writer)
    guard outcome == .written else { return outcome }
    use(writer.written)
    return .written
  }

  /// Encode one oversized IPv6 UDP datagram in fixed scratch, divide exactly
  /// that wire datagram with the RFC 8200/7112 fragmentation planner and
  /// publish the train one fragment at a time. The checksum is always
  /// completed in software before division: checksum offload cannot finish a
  /// datagram after its UDP header exists only in the first fragment. A
  /// refusal publishes no fragment; the returned packet is the final fragment
  /// only because the hosted output contract uses one as encoding evidence.
  private func publishFragmentedDatagrams(
    _ route: UdpRoute, _ payload: [UInt8], at now: UInt64, background: Bool,
    publish: (NetEgress) -> Bool
  ) -> OutputResult {
    guard let source = NetAddress(route.source), let destination = NetAddress(route.destination),
      source.family == .v6, destination.family == .v6
    else { return .tooLarge }
    let path = IpPath(
      source: source, destination: destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp)
    ipv6FragmentIdentification &+= 1
    let identification = ipv6FragmentIdentification
    var finalFragment: [UInt8]?
    let outcome = payload.withPacketBytes { payloadView in
      UdpFragmentation.write(
        path: path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
        payload: payloadView, identification: identification,
        datagramStorage: udpFragmentationStore.datagram,
        fragmentStorage: udpFragmentationStore.fragment
      ) { fragment in
        let bytes = packetCopy(fragment)
        publishDatagram(
          route, bytes, at: now, background: background, checksumPartial: false,
          publish: publish)
        finalFragment = bytes
      }
    }
    switch outcome {
    case .written:
      guard let finalFragment else { return .invalid }
      return .packet(finalFragment)
    case .tooLarge, .noRoom, .invalid:
      return .tooLarge
    case .unfragmented:
      return .invalid
    }
  }

  /// How far past the clock a sender's transmit time may lie (NET-047). A
  /// later time is refused: a held packet occupies the interface queue and,
  /// when referenced, keeps the sender's pages pinned.
  public static let transmitTimeHorizon: UInt64 = 10_000_000_000

  /// Departure-time state for one UDP frame whose bytes are referenced
  /// rather than materialized. This is the same per-5-tuple pacing decision
  /// as publishDatagram; only packet ownership differs.
  public func scheduleDatagram(
    _ route: UdpRoute, bytes: Int, at now: UInt64, departure: UInt64 = 0
  ) -> (flow: UInt64, notBefore: UInt64) {
    let now = max(now, departure)
    let flow = flowKey(
      family: route.family, source: route.source, destination: route.destination,
      sourcePort: route.sourcePort, destinationPort: route.destinationPort,
      transportProtocol: 17)
    let notBefore = scheduleFlowPacer(flow, bytes: UInt32(bytes), now: now)
    return (flow, notBefore)
  }

  private func publishDatagram(
    _ route: UdpRoute, _ bytes: [UInt8], at now: UInt64, background: Bool,
    checksumPartial: Bool = false, publish: (NetEgress) -> Bool
  ) {
    let flow = flowKey(
      family: route.family, source: route.source, destination: route.destination,
      sourcePort: route.sourcePort, destinationPort: route.destinationPort,
      transportProtocol: 17)
    let notBefore = scheduleFlowPacer(flow, bytes: UInt32(bytes.count), now: now)
    // A refused publication drops the datagram — legitimate UDP semantics:
    // datagrams are unreliable by contract and the caller cannot act on the
    // loss, so the encoded packet stands as the result either way.
    _ = publish(
      NetEgress(
        connection: 0, bytes: bytes, notBefore: notBefore, flow: flow, background: background,
        udpChecksumPartial: checksumPartial))
  }

  /// Segmented UDP egress for payloads beyond one MTU: the software
  /// fallback for interfaces without udpSegmentation offload (composition
  /// checks the capability bit and calls this only then — with the offload
  /// the driver takes one jumbo frame instead, which this layer does not
  /// encode). Each segment is an independently valid wire packet, re-headed
  /// in the pump's fixed segmentation scratch and published one at a time
  /// (decision NET-181), paced through the same flow state as singletons.
  /// The result carries the final segment as proof of encoding: the
  /// caller's contract uses the packet case only as a validity signal.
  @discardableResult
  public func sendDatagramTrain(
    _ route: UdpRoute, _ payload: [UInt8], segmentSize: Int, at now: UInt64,
    background: Bool = false, publish: (NetEgress) -> Bool
  ) -> OutputResult {
    guard let source = NetAddress(route.source), let destination = NetAddress(route.destination),
      source.family == route.family, destination.family == route.family
    else { return .invalid }
    let path = IpPath(
      source: source, destination: destination, hops: route.hops, mtu: route.mtu,
      dscp: route.dscp)
    let flow = flowKey(
      family: route.family, source: route.source, destination: route.destination,
      sourcePort: route.sourcePort, destinationPort: route.destinationPort,
      transportProtocol: 17)
    var finalSegment: [UInt8]?
    let outcome = payload.withPacketBytes { payloadView in
      UdpSegmentation.write(
        path: path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
        payload: payloadView, segmentSize: segmentSize,
        storage: udpSegmentationStore.packet
      ) { segment in
        let bytes = packetCopy(segment)
        let notBefore = scheduleFlowPacer(flow, bytes: UInt32(bytes.count), now: now)
        // Same drop semantics as singletons: publication refusal loses the
        // segment, the train is not atomic — UDP reliability is the
        // client's.
        _ = publish(
          NetEgress(
            connection: 0, bytes: bytes, notBefore: notBefore, flow: flow,
            background: background))
        finalSegment = bytes
      }
    }
    switch outcome {
    case .written:
      guard let finalSegment else { return .invalid }
      return .packet(finalSegment)
    case .noRoom:
      return .tooLarge
    case .invalid:
      return .invalid
    }
  }

  /// What a coalesced receive train became.
  public enum TrainInput: Equatable {
    /// Not a parseable train frame.
    case invalid
    /// The fixed re-heading scratch cannot hold one wire segment. Nothing
    /// from the train was offered to a mailbox.
    case tooLarge
    /// Split into per-endpoint datagrams; the count is datagrams offered to
    /// mailboxes. Individual admissions vary (queued, full, ignored) and
    /// loss is ordinary UDP semantics.
    case split(Int)
  }

  /// Ingress GRO split: a driver with receive offload delivers one frame
  /// whose UDP payload is a train of datagrams — interior slices exactly
  /// `segmentSize`, only the last short. Each slice is re-headed as an
  /// independent wire packet (fresh length and checksum, same tuple) in the
  /// fixed segmentation scratch and admitted synchronously through ordinary
  /// mailbox demux before that scratch is reused. Composition calls this
  /// only when the driver reported a coalesced frame; singleton traffic
  /// uses inputDatagram directly.
  ///
  /// This array form is the hosted compatibility boundary: every re-headed
  /// segment its policy hooks consult is rendered at that boundary. The
  /// packet-view form below performs decode, splitting, policy and mailbox
  /// admission without that rendering (decision NET-185).
  @discardableResult
  public func inputDatagramTrain(
    _ packet: [UInt8], segmentSize: Int, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, [UInt8]) -> Bool,
    endpointFilter: ((EndpointDelivery, [UInt8]) -> Bool)? = nil
  ) -> TrainInput {
    // Rendering remains lazy and shared exactly as the array contract was:
    // a filter runs only after policy admission of the same synchronous
    // segment, before the re-heading scratch advances to the next one.
    var rendered: [UInt8]?
    let fixedFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = endpointFilter.map { filter in
      { delivery, segment in
        if let rendered { return filter(delivery, rendered) }
        return filter(delivery, packetCopy(segment))
      }
    }
    return packet.withPacketBytes {
      inputDatagramTrain(
        $0, segmentSize: segmentSize, interface: interface, epoch: epoch, at: now,
        permit: { process, interface, segment in
          let bytes = packetCopy(segment)
          rendered = bytes
          return permit(process, interface, bytes)
        }, endpointFilter: fixedFilter)
    }
  }

  /// Ingress GRO split over memory the caller already owns. Train tuple
  /// decode reads the two inline addresses directly, each segment exists
  /// only in the fixed re-heading scratch, and fixed policy hooks receive
  /// that synchronous packet view. No source, destination or segment array
  /// is materialized on this path.
  @discardableResult
  public func inputDatagramTrain(
    _ packet: PacketBytes, segmentSize: Int, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, PacketBytes) -> Bool,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = nil
  ) -> TrainInput {
    guard segmentSize > 0, packet.count >= 28 else { return .invalid }
    let v4 = packet[0] == 0x45
    guard v4 || packet[0] >> 4 == 6 else { return .invalid }
    let ipHeader = v4 ? 20 : 40
    guard packet.count >= ipHeader + 8 else { return .invalid }
    let width = v4 ? 4 : 16
    let addrStart = v4 ? 12 : 8
    let family: IpFamily = v4 ? .v4 : .v6
    let sport = UInt16(word(packet, ipHeader))
    let dport = UInt16(word(packet, ipHeader + 2))
    let payloadStart = ipHeader + 8
    let total = packet.count - payloadStart
    guard total > 0, dport != 0 else { return .invalid }
    let hops = v4 ? packet[8] : packet[7]
    guard let sourceAddress = NetAddress(packet, at: addrStart, family: family),
      let destinationAddress = NetAddress(packet, at: addrStart + width, family: family)
    else { return .invalid }
    let path = IpPath(
      source: sourceAddress, destination: destinationAddress, hops: hops, mtu: 65535)
    guard let payload = packet.slice(payloadStart, total) else { return .invalid }
    var count = 0
    let outcome = UdpSegmentation.write(
      path: path, sourcePort: sport, destinationPort: dport, payload: payload,
      segmentSize: segmentSize, storage: udpSegmentationStore.packet
    ) { segment in
      _ = inputDatagramBytes(
        segment, interface: interface, epoch: epoch, at: now, permit: permit, looped: false,
        checksumValidated: false, endpointFilter: endpointFilter)
      count += 1
    }
    switch outcome {
    case .written:
      return .split(count)
    case .noRoom:
      return .tooLarge
    case .invalid:
      return .invalid
    }
  }

  /// Shape a UDP flow's departure spacing (bytes per second). Zero — the
  /// default — means unpaced and releases the flow's keyed state; rearming a
  /// rate later starts from the traffic then present rather than preserving
  /// a disabled departure cursor. Composition policy decides which flows earn
  /// shaping; the transport offers none on its own. False means the fixed
  /// paced-flow geometry is full and nothing changed (decision NET-158).
  @discardableResult
  public func setDatagramRate(
    source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16,
    bytesPerSecond: UInt64
  ) -> Bool {
    let flow = flowKey(
      family: source.count == 4 ? .v4 : .v6, source: source, destination: destination,
      sourcePort: sourcePort, destinationPort: destinationPort, transportProtocol: 17)
    if bytesPerSecond == 0 {
      flowPacers.remove(flow)
      return true
    }
    if !flowPacers.contains(flow) {
      guard flowPacers.insert(flow) else { return false }
    }
    guard flowPacers.setRate(flow, bytesPerSecond: bytesPerSecond)
    else { preconditionFailure() }
    return true
  }

  // MARK: - Wire-level input pipeline

  /// What one inbound wire packet became. Packets carrying IP options,
  /// fragments or IPv6 extension headers never reach here — reassembly and
  /// extension-header processing are earlier composition stages.
  public enum WireInput: Equatable {
    /// Matched an established connection.
    case connection
    /// Matched a listener — half-open admission or a completed handshake.
    case listener
    /// ICMP error demux outcome, including .noConnection.
    case icmpError(IcmpErrorDisposition)
    /// UDP mailbox admission outcome, including .ignored.
    case datagram(DatagramAdmission)
    /// Valid packet nothing consumed: no connection, listener or mailbox.
    case undeliverable
    /// Failed decode or checksum — dropped silently as the wire requires.
    case malformed
    /// Valid enough to classify, outside the implemented IPv6/IPv4 profile.
    case unsupported
    /// A fragment consumed into the reassembly cache; nothing to demux yet.
    case fragmentBuffered
    /// A valid fragment dropped because the bounded cache is full.
    case reassemblyFull
    /// A segment for a connection that the connection's endpoint filter
    /// dropped on delivery.
    case endpointFiltered
  }

  private func membershipSet(for family: IpFamily) -> GroupMembershipSet {
    family == .v4 ? membershipV4 : membershipV6
  }

  /// The fixed table of one interface and family, creating it from
  /// premeasured interface geometry when `create` is true. An existing
  /// table's report source follows the interface's current primary address.
  private func membershipTable(
    interface: UInt64, family: IpFamily, source: NetAddress, create: Bool
  ) -> GroupMembershipTable? {
    let set = membershipSet(for: family)
    if let table = set.table(for: interface) {
      _ = table.setSource(source)
      return table
    }
    guard create else { return nil }
    return set.ensure(interface: interface, source: source)
  }

  private func releaseMembershipIfIdle(interface: UInt64, family: IpFamily, at now: UInt64) {
    let set = membershipSet(for: family)
    guard let table = set.table(for: interface), table.isIdle(at: now) else { return }
    _ = set.release(interface: interface)
  }

  /// Join a multicast group on a mailbox: endpoint state first, then the
  /// interface's IGMP/MLD host state, whose report emits paced. The source
  /// is the interface's primary address for the group family. False when
  /// the endpoint rejects (non-multicast, capacity, wrong family) or the
  /// fixed wire-side interface/group geometry is full; a wire-side refusal
  /// rolls the endpoint membership back so the two never disagree. The
  /// interface reports a group once, when its first endpoint joins.
  @discardableResult
  public func joinGroup(
    _ koid: UInt64, _ group: [UInt8], source: [UInt8], interface: UInt64, at now: UInt64,
    random: (UInt64) -> UInt64, publish: (NetEgress) -> Bool
  ) -> Bool {
    guard let mailbox = mailboxObjects.object(for: koid) else { return false }
    let held = mailbox.binding.groups.contains(group)
    guard mailbox.joinGroup(group) else { return false }
    guard !held else { return true }
    // The endpoint mutation above has already happened, so a scan count of
    // one means this mailbox is the first holder on the interface. The scan
    // is bounded by fixed mailbox geometry times each endpoint's fixed group
    // list, and it replaces a peer-address-keyed dictionary whose storage
    // still grew dynamically behind composition.
    guard groupHolderCount(group, interface: interface) == 1 else { return true }
    let family: IpFamily = group.count == 4 ? .v4 : .v6
    guard let groupAddress = NetAddress(group), let sourceAddress = NetAddress(source),
      sourceAddress.family == family,
      let table = membershipTable(
        interface: interface, family: family, source: sourceAddress, create: true)
    else {
      _ = mailbox.leaveGroup(group)
      return false
    }
    var result: GroupJoin?
    result = table.join(groupAddress, at: now, scratch: membershipStore.scratch, random: random) {
      _, group, packet in
      emitGroupPacket(
        group, packet, interface: interface, family: family, at: now, publish: publish)
    }
    guard result == .joined || result == .held else {
      _ = mailbox.leaveGroup(group)
      releaseMembershipIfIdle(interface: interface, family: family, at: now)
      return false
    }
    return true
  }
  /// Leave a group on a mailbox. The interface leaves it on the wire when
  /// its last endpoint does. A nil `publish` drops the interface's
  /// membership without a leave message.
  @discardableResult
  public func leaveGroup(
    _ koid: UInt64, _ group: [UInt8], interface: UInt64, at now: UInt64,
    publish: ((NetEgress) -> Bool)?
  ) -> Bool {
    guard let mailbox = mailboxObjects.object(for: koid) else { return false }
    let held = mailbox.binding.groups.contains(group)
    guard mailbox.leaveGroup(group) else { return false }
    guard held else { return true }
    releaseGroup(group, interface: interface, at: now, publish: publish)
    return true
  }
  /// Give up every group a mailbox holds, as when its endpoint goes away.
  public func leaveAllGroups(
    _ koid: UInt64, interface: UInt64, at now: UInt64, publish: ((NetEgress) -> Bool)?
  ) {
    guard let mailbox = mailboxObjects.object(for: koid) else { return }
    for group in mailbox.binding.groups {
      _ = mailbox.leaveGroup(group)
      releaseGroup(group, interface: interface, at: now, publish: publish)
    }
  }
  private func releaseGroup(
    _ group: [UInt8], interface: UInt64, at now: UInt64, publish: ((NetEgress) -> Bool)?
  ) {
    // This endpoint has already left. Any remaining scan hit is another
    // live mailbox, so the interface membership must stay; zero means this
    // was the last holder. Invalid cross-interface use is harmless: the
    // wire-state leave below is idempotent.
    guard groupHolderCount(group, interface: interface) == 0,
      let groupAddress = NetAddress(group)
    else { return }
    let family: IpFamily = group.count == 4 ? .v4 : .v6
    let set = membershipSet(for: family)
    guard let table = set.table(for: interface) else { return }
    if let publish {
      _ = table.leave(groupAddress, at: now, scratch: membershipStore.scratch, random: {
        self.membershipDelay($0)
      }) { _, group, packet in
        emitGroupPacket(
          group, packet, interface: interface, family: family, at: now, publish: publish)
      }
    } else {
      table.forget(groupAddress)
    }
    releaseMembershipIfIdle(interface: interface, family: family, at: now)
  }
  /// How many endpoints hold `group` on `interface`. This reverse lookup is
  /// a bounded scan of the fixed mailbox population rather than a second
  /// growing index (decision NET-159); multicast membership mutation is
  /// never the datagram hot path.
  public func groupHolderCount(_ group: [UInt8], interface: UInt64) -> Int {
    var count = 0
    mailboxObjects.forEach { _, mailbox in
      if UInt64(mailbox.interface) == interface && mailbox.binding.holdsGroup(group) {
        count += 1
      }
    }
    return count
  }
  /// Source address later reports of one interface and family carry.
  public func setMembershipSource(_ source: [UInt8], interface: UInt64, family: IpFamily) {
    guard let address = NetAddress(source) else { return }
    _ = membershipSet(for: family).table(for: interface)?.setSource(address)
  }
  /// Feed one IGMP or MLD packet (full IP packet) to the interface's host
  /// state; any reports due in reply emit paced. If the fixed interface
  /// geometry is full, the packet is ignored exactly as control input whose
  /// state cannot be admitted.
  public func inputGroupProtocol(
    _ packet: [UInt8], interface: UInt64, at now: UInt64,
    random: (UInt64) -> UInt64, publish: (NetEgress) -> Bool
  ) {
    packet.withPacketBytes {
      inputGroupProtocol($0, interface: interface, at: now, random: random, publish: publish)
    }
  }

  /// IGMP/MLD input over packet memory where it lies (decision NET-190).
  /// Wire input uses this form so a control packet never pays a hosted
  /// rendering merely to update fixed membership state. The array entry
  /// point above remains composition's compatibility boundary.
  private func inputGroupProtocol(
    _ packet: PacketBytes, interface: UInt64, at now: UInt64,
    random: (UInt64) -> UInt64, publish: (NetEgress) -> Bool
  ) {
    guard !packet.isEmpty else { return }
    let family: IpFamily = packet[0] >> 4 == 4 ? .v4 : .v6
    // An interface that has joined nothing still has to remember which
    // version its querier speaks, for the reports of a later join.
    let unspecified = NetAddress.unspecified(family)
    guard
      let table = membershipTable(
        interface: interface, family: family, source: unspecified, create: true)
    else { return }
    table.input(packet, at: now, random: random)
    releaseMembershipIfIdle(interface: interface, family: family, at: now)
    // The table's input path only schedules query answers; it never emits
    // synchronously. `publish` remains part of the serialized contract for
    // implementations that make a zero-length delay due inside this pass.
    _ = publish
  }
  /// The earliest time a membership report is owed, if any.
  public func nextMembershipDeadline() -> UInt64? {
    let v4 = membershipV4.nextDeadline
    let v6 = membershipV6.nextDeadline
    if let v4, let v6 { return min(v4, v6) }
    return v4 ?? v6
  }
  /// Membership timer service: retransmissions and query-deferred reports.
  /// Returns emitted-packet count. There are at most two host states per
  /// interface (one per family) and each skips its groups until a report
  /// is due. Slots whose state becomes idle are released after the walk.
  @discardableResult
  public func serviceMemberships(
    at now: UInt64, publish: (NetEgress) -> Bool
  ) -> Int {
    serviceMembershipSet(.v4, at: now, publish: publish)
      + serviceMembershipSet(.v6, at: now, publish: publish)
  }

  /// Service one membership family's fixed interface set. Keeping the two
  /// calls explicit avoids a pass-local family array; the idle-interface
  /// snapshot is empty again before the other family uses it.
  private func serviceMembershipSet(
    _ family: IpFamily, at now: UInt64, publish: (NetEgress) -> Bool
  ) -> Int {
    var emitted = 0
    let set = membershipSet(for: family)
    precondition(membershipIdleInterfaces.isEmpty)
    set.forEach { interface, table in
      guard let due = table.nextDeadline, now >= due else { return }
      table.timer(at: now, scratch: membershipStore.scratch) { _, group, packet in
        if emitGroupPacket(
          group, packet, interface: interface, family: family, at: now, publish: publish)
        {
          emitted += 1
        }
      }
      if table.isIdle(at: now) {
        guard membershipIdleInterfaces.append(interface) else { preconditionFailure() }
      }
    }
    while let interface = membershipIdleInterfaces.popFirst() { _ = set.release(interface: interface) }
    return emitted
  }
  /// Copy one synchronously emitted control packet across the hosted egress
  /// boundary and publish it paced. The packet view names the fixed scratch
  /// frame and expires when the table operation returns, so the copy is the
  /// ownership boundary rather than a retained message backlog.
  @discardableResult
  private func emitGroupPacket(
    _ group: NetAddress, _ packet: PacketBytes, interface: UInt64, family: IpFamily, at now: UInt64,
    publish: (NetEgress) -> Bool
  ) -> Bool {
    let bytes = (0..<packet.count).map { packet[$0] }
    // Control traffic has no endpoint source tuple in this pacing namespace:
    // exactly the group address bytes followed by the zero ports, without
    // rendering the inline group back into an array merely to hash it.
    var mixer = FlowKeyMixer(family: family)
    for index in 0..<group.count { mixer.absorb(group[index]) }
    let flow = mixer.finish(
      sourcePort: 0, destinationPort: 0, transportProtocol: family == .v4 ? 2 : 58)
    let notBefore = scheduleFlowPacer(flow, bytes: UInt32(bytes.count), now: now)
    return publish(
      NetEgress(connection: 0, bytes: bytes, notBefore: notBefore, flow: flow, background: false))
  }

  /// Emit one ping echo request. Composition authorizes source and
  /// destination — the network service owns addressing, this layer never
  /// invents a source. The request is paced like all ICMP egress. Returns
  /// the sequence tracking the request, nil for invalid tuples.
  @discardableResult
  public func ping(
    source: [UInt8], destination: [UInt8], body: [UInt8] = [], at now: UInt64,
    publish: (NetEgress) -> Bool
  ) -> UInt16? {
    let v6 = source.count == 16
    guard v6 || source.count == 4, destination.count == source.count else { return nil }
    if v6 {
      guard destination[0] != 0xff, source[0] != 0xff else { return nil }
    } else {
      guard destination[0] & 0xf0 != 0xe0, destination != [255, 255, 255, 255],
        destination != [0, 0, 0, 0]
      else { return nil }
    }
    let ipHeader = v6 ? 40 : 20
    let icmp = 8 + body.count
    let total = ipHeader + icmp
    guard total <= 65535, total <= icmpGenerationStore.packet.count,
      let sourceAddress = NetAddress(source), let destinationAddress = NetAddress(destination)
    else { return nil }
    // Emit nothing when the fixed tracker cannot accept another outstanding
    // request. Sequence wrap is exact, not a capacity escape: reusing a
    // sequence already held replaces that request's tracking in place.
    let sequence = pings.nextSequence()
    guard pings.count < pings.capacity || pings.tracks(sequence) else { return nil }
    var encoded: [UInt8]?
    body.withPacketBytes { bodyBytes in
      var writer = PacketWriter(icmpGenerationStore.packet)
      if IcmpGeneration.writeEchoPacket(
        source: sourceAddress, destination: destinationAddress, hops: 64, request: true,
        identifier: NetPump.pingIdentifier, sequence: sequence, body: bodyBytes, to: &writer)
      {
        encoded = packetCopy(writer.written)
      }
    }
    // Scratch length and every wire bound were settled before consuming the
    // sequence, so the generation above cannot fail.
    guard let bytes = encoded else { preconditionFailure() }
    let flow = flowKey(
      family: v6 ? .v6 : .v4, source: source, destination: destination,
      sourcePort: 0, destinationPort: 0, transportProtocol: v6 ? 58 : 1)
    let notBefore = scheduleFlowPacer(flow, bytes: UInt32(bytes.count), now: now)
    guard publish(
      NetEgress(connection: 0, bytes: bytes, notBefore: notBefore, flow: flow, background: false))
    else { return nil }
    // The preflight above and the pump's serialization make room exact;
    // sixteen-bit sequence reuse replaces its own old tracking inside the
    // tracker rather than consuming another slot.
    guard pings.record(sequence: sequence, sentAt: now, deadline: now &+ NetPump.pingTimeout)
    else { preconditionFailure() }
    return sequence
  }

  /// Match an inbound echo reply against outstanding requests. Replies
  /// that match nothing — foreign pings, duplicates, late arrivals past
  /// timeout — are dropped silently, as ping semantics require.
  private func inputEchoReply(
    identifier: UInt16, sequence: UInt16, at now: UInt64
  ) -> Bool {
    guard identifier == NetPump.pingIdentifier else { return false }
    return pings.reply(sequence: sequence, at: now)
  }

  /// Expire outstanding requests past deadline. The pump's serialized pass
  /// calls this once per cycle; composition may also call it directly.
  public func sweepPings(at now: UInt64) {
    pings.sweep(at: now)
  }

  /// Completed pings in emission order; drained once, like all pump queues.
  public func drainPingResults() -> [PingResult] {
    var results: [PingResult] = []
    while let outcome = pings.firstOutcome {
      switch outcome {
      case .reply(let sequence, let roundTrip):
        results.append(.reply(sequence: sequence, roundTrip: roundTrip))
      case .timeout(let sequence):
        results.append(.timeout(sequence: sequence))
      }
      pings.removeFirstOutcome()
    }
    return results
  }

  /// Build the echo reply for a validated request: addresses swap, the
  /// identifier/sequence/body echo exactly. nil for multicast/broadcast
  /// destinations and malformed lengths — the smurf rule.
  private func echoReply(
    _ packet: PacketBytes,
    echo: IcmpEcho, body: PacketBytes,
    v6: Bool
  ) -> [UInt8]? {
    let width = v6 ? 16 : 4
    let a0 = v6 ? 8 : 12
    let family: IpFamily = v6 ? .v6 : .v4
    guard let source = NetAddress(packet, at: a0 + width, family: family),
      let destination = NetAddress(packet, at: a0, family: family)
    else { return nil }
    // No replies to multicast or the v4 limited broadcast.
    if v6 {
      guard source[0] != 0xff else { return nil }
    } else {
      guard source[0] & 0xf0 != 0xe0 else { return nil }
      var limitedBroadcast = true
      for index in 0..<4 where source[index] != 255 { limitedBroadcast = false }
      guard !limitedBroadcast else { return nil }
    }
    // The reply carries a fresh base IP header, never the request's
    // extension chain, even when the input transport began after one.
    let total = (v6 ? 40 : 20) + 8 + body.count
    guard total <= icmpGenerationStore.packet.count else { return nil }
    var encoded: [UInt8]?
    var writer = PacketWriter(icmpGenerationStore.packet)
    if IcmpGeneration.writeEchoPacket(
      source: source, destination: destination, hops: v6 && packet[7] == 255 ? 255 : 64,
      request: false, identifier: echo.identifier, sequence: echo.sequence, body: body,
      to: &writer)
    {
      encoded = packetCopy(writer.written)
    }
    return encoded
  }

  /// Spend one ICMP error-generation token. The bucket refills lazily so a
  /// quiet interface does no timer work merely to accumulate permission.
  private func spendIcmpToken(at now: UInt64) -> Bool {
    if icmpTokens == 0 {
      let elapsed = now &- icmpLastRefill
      let refill = icmpErrorRefill == 0 ? icmpErrorCapacity : Int(elapsed / icmpErrorRefill)
      if refill > 0 {
        icmpTokens = min(icmpErrorCapacity, refill)
        icmpLastRefill = now
      }
    }
    guard icmpTokens > 0 else { return false }
    icmpTokens -= 1
    icmpLastRefill = icmpLastRefill == 0 ? now : icmpLastRefill
    return true
  }

  /// Publish the RFC 8200 Parameter Problem required for an IPv6 extension
  /// header discard. The error shares ICMP rate limiting and ordinary paced
  /// egress; publish failure consumes the token exactly like other ICMP
  /// generation, because retrying control traffic would amplify input.
  private func emitIpv6ParameterProblemEvidence(
    _ packet: PacketBytes, code: UInt8, pointer: Int, at now: UInt64,
    icmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)?,
    publish: (NetEgress) -> Bool
  ) {
    guard packet.count >= 40,
      let replyDestination = NetAddress(packet, at: 8, family: .v6),
      let originalDestination = NetAddress(packet, at: 24, family: .v6)
    else { return }
    var substitute: NetAddress?
    if let icmp6ErrorSource {
      guard let selected = icmp6ErrorSource(replyDestination, originalDestination), selected.isV6
      else { return }
      substitute = selected
    }
    guard pointer >= 0, pointer <= Int(UInt32.max) else { return }
    var encoded: (bytes: [UInt8], flow: UInt64)?
    var writer = PacketWriter(icmpGenerationStore.packet)
    if writeIcmp6ParameterProblem(
      offending: packet, code: code, pointer: UInt32(pointer), hops: 64,
      source: substitute, to: &writer)
    {
      // A Parameter Problem reply necessarily carries the base IPv6 header
      // these offsets name. Keep the pacing identity in packet memory rather
      // than rendering the emitted copy back into arrays.
      guard let replySource = NetAddress(writer.written, at: 8, family: .v6),
        let replyTarget = NetAddress(writer.written, at: 24, family: .v6)
      else { preconditionFailure() }
      encoded = (
        packetCopy(writer.written),
        flowKey(
          source: replySource, destination: replyTarget,
          sourcePort: 0, destinationPort: 0, transportProtocol: 58)
      )
    }
    guard let reply = encoded, spendIcmpToken(at: now) else { return }
    let notBefore = scheduleFlowPacer(reply.flow, bytes: UInt32(reply.bytes.count), now: now)
    _ = publish(
      NetEgress(connection: 0, bytes: reply.bytes, notBefore: notBefore, flow: reply.flow, background: false))
  }

  /// Re-read extension evidence on a reassembler unsupported verdict. This
  /// exceptional path is deliberately outside the per-packet fast path; the
  /// extra parse happens only after delivery has already been rejected.
  private func emitIpv6ParameterProblemIfNeeded(
    _ packet: PacketBytes, at now: UInt64,
    icmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)?,
    publish: (NetEgress) -> Bool
  ) {
    guard !packet.isEmpty, packet[0] >> 4 == 6,
      case .parameterProblem(let code, let pointer) = parseIpv6Chain(packet)
    else { return }
    emitIpv6ParameterProblemEvidence(
      packet, code: code, pointer: pointer, at: now,
      icmp6ErrorSource: icmp6ErrorSource, publish: publish)
  }

  /// UDP port-unreachable generation for the wire path: validates the
  /// datagram header and checksum before spending a rate-limited token.
  /// Returns .undeliverable when a token published the error, nil when the
  /// input was malformed (silent drop) or the limiter declined (silent, as
  /// limiting requires). The error itself is paced like everything else.
  /// Input validation, ICMP generation, source selection and pacing identity
  /// all read packet memory where it lies (decisions NET-190 and NET-192).
  private func udpPortUnreachable(
    _ packet: PacketBytes, ipHeader: Int, v6: Bool, at now: UInt64,
    icmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)?,
    publish: (NetEgress) -> Bool
  ) -> WireInput? {
    guard packet.count >= ipHeader + 8 else { return nil }
    // RFC 1122 §3.2.2: no ICMP error ever answers a multicast or broadcast
    // destination — the error would storm every listener's sender.
    if v6 {
      guard packet.count >= 40 else { return nil }
      if packet[24] == 0xff { return nil }
    } else if packet[16] & 0xf0 == 224 || packet[16] == 255 {
      return nil
    }
    let udpLength = Int(packet[ipHeader + 4]) << 8 | Int(packet[ipHeader + 5])
    guard udpLength >= 8, ipHeader + udpLength <= packet.count else { return nil }
    let width = v6 ? 16 : 4
    let a0 = v6 ? 8 : 12
    let pseudo = sumBytes(packet, a0, width * 2, 0) + UInt32(udpLength) + 17
    var sum = sumBytes(packet, ipHeader, udpLength, 0)
    sum += (pseudo & 0xffff) + (pseudo >> 16)
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    // v6 mandates the checksum; v4 may omit it (field zero) — then there is
    // nothing to validate. A present checksum must fold to 0xffff.
    let field = Int(packet[ipHeader + 6]) << 8 | Int(packet[ipHeader + 7])
    if field != 0 {
      guard sum == 0xffff else { return nil }
    } else if v6 { return nil }
    var substitute: NetAddress?
    if v6, let icmp6ErrorSource {
      guard let originalSource = NetAddress(packet, at: a0, family: .v6),
        let originalDestination = NetAddress(packet, at: a0 + width, family: .v6),
        let selected = icmp6ErrorSource(originalSource, originalDestination), selected.isV6
      else { return nil }
      substitute = selected
    }
    var encoded: (bytes: [UInt8], flow: UInt64)?
    var writer = PacketWriter(icmpGenerationStore.packet)
    if writeIcmpErrorPacket(
      offending: packet, kind: .portUnreachable, hops: 64, source: substitute,
      to: &writer)
    {
      let family: IpFamily = v6 ? .v6 : .v4
      // The writer just emitted a base IP packet, so these addresses are
      // necessarily present. Reading them before the hosted copy keeps the
      // pacing key in packet memory rather than slicing the copy back apart.
      guard let source = NetAddress(writer.written, at: a0, family: family),
        let destination = NetAddress(writer.written, at: a0 + width, family: family)
      else { preconditionFailure() }
      encoded = (
        packetCopy(writer.written),
        flowKey(
          source: source, destination: destination,
          sourcePort: 0, destinationPort: 0, transportProtocol: v6 ? 58 : 1)
      )
    }
    guard let reply = encoded else { return nil }
    guard spendIcmpToken(at: now) else { return .undeliverable }
    let notBefore = scheduleFlowPacer(reply.flow, bytes: UInt32(reply.bytes.count), now: now)
    _ = publish(
      NetEgress(connection: 0, bytes: reply.bytes, notBefore: notBefore, flow: reply.flow, background: false))
    return .undeliverable
  }

  /// True when looped frames wait for reinjection — the loop-pass drain
  /// condition.
  public var loopbackPending: Bool { !loopbackQueue.isEmpty }

  /// Queue one frame for loopback reinjection. Composition calls this
  /// instead of ring publication whenever the egress interface is
  /// loopback-kind. False means the fixed reinjection memory is full; the
  /// publisher treats that exactly like a full driver ring and retries on a
  /// later serialized pass.
  public func publishLoopback(_ frame: [UInt8]) -> Bool {
    frame.withUnsafeBytes { loopbackQueue.append(PacketBytes($0)) }
  }

  /// Queue one frame already standing in owner memory. The transmit bridge
  /// uses this form so loopback reinjection copies bytes once, into the
  /// fixed ring, without a hosted array hop for every frame.
  public func publishLoopback(_ frame: PacketBytes) -> Bool {
    loopbackQueue.append(frame)
  }

  /// Drain looped frames back through the wire input chain without first
  /// rendering the fixed ring into hosted arrays (decision NET-186). Returns
  /// the count reinjected. A contiguous frame is parsed where the ring holds
  /// it. A frame wrapped
  /// across the end of the byte ring has no single contiguous address range,
  /// so only that frame is copied before the same packet-view input chain.
  /// The oldest frame leaves the ring only after input has finished reading
  /// it, so an answer published during input can never overwrite the frame
  /// being parsed.
  @discardableResult
  public func drainLoopbackPacketViews(
    interface: UInt32, epoch: UInt64, mtu: Int, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))? = nil, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)? = nil,
    accept: (UInt64, UInt64) -> Void, datagramPermit: (UInt64, UInt32, PacketBytes) -> Bool,
    publish: (NetEgress) -> Bool,
    icmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)? = nil,
    inputFilter: (PacketBytes) -> Bool = { _ in true },
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = nil
  ) -> Int {
    var count = 0
    func reinject(_ wire: PacketBytes) {
      if inputFilter(wire) {
        _ = inputWire(
          wire, interface: interface, epoch: epoch, mtu: mtu, at: now,
          permit: permit, initial: initial, initialForPath: initialForPath,
          canPromote: canPromote, canPromoteListener: canPromoteListener, accept: accept,
          datagramPermit: datagramPermit, publish: publish, looped: true,
          icmp6ErrorSource: icmp6ErrorSource, endpointFilter: endpointFilter)
        count += 1
      }
    }
    while let held = loopbackQueue.first() {
      if held.second.isEmpty {
        reinject(held.first)
      } else if held.length <= loopbackInputStore.packet.count {
        var writer = PacketWriter(loopbackInputStore.packet)
        // The length check above is exactly the writer's capacity check.
        guard held.write(to: &writer) else { preconditionFailure() }
        reinject(writer.written)
      }
      // A split frame larger than the composition's explicit scratch cannot
      // be a packet of the non-jumbogram profile this input chain implements
      // at the default geometry; a smaller bound consumes it as malformed.
      loopbackQueue.removeFirst()
    }
    return count
  }

  /// Drain looped frames back through the wire input chain. Returns the
  /// count reinjected. Looped egress produced BY the reinjection (a
  /// loopback-hosted service answering) re-queues and is delivered on
  /// the next drain call — composition drives drains until empty within
  /// one task turn, so no frame starves. The oldest frame leaves the fixed
  /// ring only after input has finished reading it, so an answer published
  /// during input can never overwrite the frame being parsed.
  @discardableResult
  public func drainLoopback(
    interface: UInt32, epoch: UInt64, mtu: Int, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))? = nil, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)? = nil,
    accept: (UInt64, UInt64) -> Void, datagramPermit: (UInt64, UInt32, [UInt8]) -> Bool,
    publish: (NetEgress) -> Bool,
    icmp6ErrorSource: (([UInt8], [UInt8]) -> [UInt8]?)? = nil,
    inputFilter: ([UInt8]) -> Bool = { _ in true },
    endpointFilter: ((EndpointDelivery, [UInt8]) -> Bool)? = nil
  ) -> Int {
    var count = 0
    while let held = loopbackQueue.first() {
      // One frame per inputWire call; egress produced mid-drain requeues
      // at the tail and is picked up by this same loop when composition
      // routes it here — recursion bounded by the wire's own logic. The
      // array rendering is the hosted adapter; the fixed ring is the frame
      // ownership mechanism.
      let frame = held.bytes
      // Interface packet-filter hooks sit outside transport demux. A false
      // verdict consumes the looped interface unit without feeding the wire
      // chain; redirect side effects belong to the composition closure.
      if inputFilter(frame) {
        _ = inputWire(
          frame, interface: interface, epoch: epoch, mtu: mtu, at: now,
          permit: permit, initial: initial, initialForPath: initialForPath,
          canPromote: canPromote, canPromoteListener: canPromoteListener, accept: accept,
          datagramPermit: datagramPermit, publish: publish, looped: true,
          icmp6ErrorSource: icmp6ErrorSource, endpointFilter: endpointFilter)
        count += 1
      }
      loopbackQueue.removeFirst()
    }
    return count
  }

  /// The effective demultiplexing protocol of one tap: a raw endpoint's
  /// own selector, where zero is the wildcard bucket by endpoint contract,
  /// or the family-fixed ICMP protocol an ICMP endpoint taps.
  private func rawDemuxProtocol(for mailbox: RawMailbox) -> UInt8 {
    switch mailbox.kind {
    case .raw: return mailbox.protocolNumber
    case .icmp: return mailbox.family == .v4 ? 1 : 58
    }
  }

  private func rawLocal(for mailbox: RawMailbox) -> NetAddress? {
    NetAddress(mailbox.local)
  }

  /// Register/remove raw endpoint taps in worker binding order. Replacement
  /// retains the original registration ordinal exactly as the former order
  /// array did, even if the replacement object selects another protocol key.
  /// False, changing nothing, means fixed tap memory is full: worker
  /// endpoint geometry makes that impossible, so a refusal is a direct
  /// composition's own undersizing.
  @discardableResult
  public func addRawMailbox(_ mailbox: RawMailbox) -> Bool {
    guard let local = rawLocal(for: mailbox) else { return false }
    let order: UInt64
    let replacing: Bool
    if let existing = rawChains.order(of: mailbox.koid) {
      order = existing
      replacing = true
      _ = rawChains.remove(mailbox.koid)
    } else {
      nextRawMailboxOrdinal &+= 1
      order = nextRawMailboxOrdinal
      replacing = false
    }
    guard
      rawChains.insert(
        mailbox.koid, v6: mailbox.family == .v6,
        protocolNumber: rawDemuxProtocol(for: mailbox), interface: mailbox.interface,
        epoch: mailbox.epoch, local: local, order: order)
    else { return false }
    if replacing {
      // Chain and object registrations are maintained as one pair, so the
      // existing id's object slot must still be live here.
      guard rawMailboxObjects.replace(mailbox.koid, mailbox) else { preconditionFailure() }
    } else {
      guard rawMailboxObjects.insert(mailbox.koid, mailbox) else {
        _ = rawChains.remove(mailbox.koid)
        return false
      }
    }
    return true
  }

  public func removeRawMailbox(_ koid: UInt64) {
    guard let mailbox = rawMailboxObjects.object(for: koid) else { return }
    _ = rawChains.remove(koid)
    mailbox.close()
    _ = rawMailboxObjects.remove(koid)
    signalObjects.remove(.raw(koid))
  }

  /// Visit the exact/wildcard protocol and exact/wildcard local-address
  /// candidates in original registration order. Interface, epoch, family,
  /// protocol and local binding facts are all immutable, so endpoints
  /// outside this input tuple are never even cursor inputs. The four-way
  /// merge is constant-width inside the chains mechanism; its cost is
  /// linear only in endpoints that can actually receive this packet.
  private func forEachRawCandidate(
    family: IpFamily, protocolNumber: UInt8, interface: UInt32, epoch: UInt64,
    destination: NetAddress, body: (UInt64) -> Void
  ) {
    guard destination.family == family else { return }
    rawChains.forEachCandidate(
      v6: family == .v6, protocolNumber: protocolNumber, interface: interface, epoch: epoch,
      destination: destination, body)
  }

  public func rawMailbox(_ koid: UInt64) -> RawMailbox? {
    rawMailboxObjects.object(for: koid)
  }

  /// Pace one non-UDP packet with the same per-flow token state datagram
  /// egress uses. The protocol number is part of flow identity, not a
  /// transport-port pair.
  public func scheduleRawPacket(
    family: IpFamily, source: [UInt8], destination: [UInt8], transportProtocol: UInt8,
    bytes: Int, at now: UInt64
  ) -> (flow: UInt64, notBefore: UInt64) {
    let flow = flowKey(
      family: family, source: source, destination: destination,
      sourcePort: 0, destinationPort: 0, transportProtocol: transportProtocol)
    let notBefore = scheduleFlowPacer(flow, bytes: UInt32(bytes), now: now)
    return (flow, notBefore)
  }

  static func wildcard(_ address: [UInt8]) -> Bool {
    address.allSatisfy { $0 == 0 }
  }

  /// Deliver copies to matching raw/ICMP endpoint taps. False from the
  /// composition policy probe suppresses only that endpoint's copy. The
  /// result is deliberately unused: tap fullness is ordinary datagram loss
  /// and never changes the packet's protocol-demux disposition.
  private func inputRawEndpoints(
    _ packet: PacketBytes, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, PacketBytes) -> Bool,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = nil
  ) {
    guard rawChains.count != 0 else { return }
    guard let view = rawPacketView(packet), let payloadView = view.payload(in: packet) else { return }
    forEachRawCandidate(
      family: view.family, protocolNumber: view.transportProtocol,
      interface: interface, epoch: epoch, destination: view.destination
    ) { koid in
      guard let mailbox = rawMailboxObjects.object(for: koid), !mailbox.closed,
        mailbox.interface == interface, mailbox.epoch == epoch, mailbox.family == view.family
      else { return }
      let protocolMatches: Bool
      switch mailbox.kind {
      case .raw:
        protocolMatches = mailbox.protocolNumber == 0 || mailbox.protocolNumber == view.transportProtocol
      case .icmp:
        protocolMatches = view.transportProtocol == (view.family == .v4 ? 1 : 58)
      }
      guard protocolMatches else { return }
      guard Self.wildcard(mailbox.local) || NetAddress(mailbox.local) == view.destination else { return }
      guard permit(mailbox.process, interface, packet) else { return }
      if let endpointFilter, !endpointFilter(.raw(koid), packet) { return }
      if mailbox.kind == .icmp {
        guard icmpChecksumValid(
          payloadView, source: view.source, destination: view.destination)
        else { return }
      }
      if mailbox.enqueue(
        payloadView, source: view.source,
        sourcePort: mailbox.kind == .raw ? UInt16(view.transportProtocol) : 0, at: now)
      {
        signalObjects.insert(.raw(koid))
      }
    }
  }

  /// One raw IP packet (no Ethernet) into the demux chain: TCP connections
  /// first, listeners on tuple miss, UDP mailboxes, ICMP errors. TCP input
  /// admission is `permit`; listener promotion needs the same entropy and
  /// accept plumbing as inputListening. Non-error ICMP (echo) and unknown
  /// protocols are undeliverable here — a ping service is separate policy.
  ///
  /// This array form is the hosted compatibility boundary. Its datagram and
  /// endpoint-filter hooks keep receiving the array that reassembly produced
  /// (or the array the caller supplied), while demux itself runs on views.
  @discardableResult
  public func inputWire(
    _ packet: [UInt8], interface: UInt32, epoch: UInt64, mtu: Int, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))? = nil, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)? = nil,
    accept: (UInt64, UInt64) -> Void, datagramPermit: (UInt64, UInt32, [UInt8]) -> Bool,
    publish: (NetEgress) -> Bool, looped: Bool = false, checksumValidated: Bool = false,
    icmp6ErrorSource: (([UInt8], [UInt8]) -> [UInt8]?)? = nil,
    endpointFilter: ((EndpointDelivery, [UInt8]) -> Bool)? = nil,
    coalescedSegmentSize: Int = 0
  ) -> WireInput {
    // Neither IPv4 nor IPv6 is no packet of ours at all: a failed decode,
    // not a packet outside the implemented profile.
    guard let version = packet.first.map({ $0 >> 4 }), version == 4 || version == 6
    else { return .malformed }
    // The hosted source-selection spelling crosses this boundary once. The
    // wire chain itself asks the fixed-address question (decision NET-192).
    let fixedIcmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)?
    if let select = icmp6ErrorSource {
      fixedIcmp6ErrorSource = { replyDestination, originalDestination in
        guard let selected = select(replyDestination.bytes, originalDestination.bytes)
        else { return nil }
        return NetAddress(selected)
      }
    } else {
      fixedIcmp6ErrorSource = nil
    }
    func inputComplete(_ complete: [UInt8]) -> WireInput {
      complete.withPacketBytes { wire in
        inputWireBytes(
          wire, interface: interface, epoch: epoch, mtu: mtu, at: now,
          permit: permit, initial: initial, initialForPath: initialForPath,
          canPromote: canPromote, canPromoteListener: canPromoteListener,
          accept: accept,
          datagramPermit: { process, interface, _ in
            datagramPermit(process, interface, complete)
          },
          publish: publish, looped: looped, checksumValidated: checksumValidated,
          icmp6ErrorSource: fixedIcmp6ErrorSource,
          endpointFilter: endpointFilter.map { filter in
            { delivery, _ in filter(delivery, complete) }
          },
          coalescedSegmentSize: coalescedSegmentSize,
          renderPacket: { complete })
      }
    }
    switch reassembler.input(packet, at: now) {
    case .notFragment:
      return inputComplete(packet)
    case .complete(let datagram):
      return inputComplete(datagram)
    case .fragment:
      return .fragmentBuffered
    case .full:
      return .reassemblyFull
    case .invalid:
      return .malformed
    case .unsupported:
      packet.withPacketBytes {
        emitIpv6ParameterProblemIfNeeded(
          $0, at: now, icmp6ErrorSource: fixedIcmp6ErrorSource, publish: publish)
      }
      return .unsupported
    }
  }

  /// One raw IP packet view into the demux chain (decision NET-186).
  /// Reassembly, transport decode, UDP/raw admission and endpoint filtering
  /// all consume the wire packet or the reassembler's fixed output where it
  /// lies. The optional TCP admission policy remains array-shaped; nil is
  /// unconditional admission and never renders that compatibility segment,
  /// while an installed policy is rendered lazily at the exact connection or
  /// listener admission question (decision NET-191).
  @discardableResult
  public func inputWire(
    _ packet: PacketBytes, interface: UInt32, epoch: UInt64, mtu: Int, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))? = nil, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)? = nil,
    accept: (UInt64, UInt64) -> Void, datagramPermit: (UInt64, UInt32, PacketBytes) -> Bool,
    publish: (NetEgress) -> Bool, looped: Bool = false, checksumValidated: Bool = false,
    icmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)? = nil,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = nil,
    coalescedSegmentSize: Int = 0
  ) -> WireInput {
    guard !packet.isEmpty, packet[0] >> 4 == 4 || packet[0] >> 4 == 6
    else { return .malformed }
    func inputComplete(_ complete: PacketBytes) -> WireInput {
      inputWireBytes(
        complete, interface: interface, epoch: epoch, mtu: mtu, at: now,
        permit: permit, initial: initial, initialForPath: initialForPath,
        canPromote: canPromote, canPromoteListener: canPromoteListener,
        accept: accept, datagramPermit: datagramPermit,
        publish: publish, looped: looped, checksumValidated: checksumValidated,
        icmp6ErrorSource: icmp6ErrorSource, endpointFilter: endpointFilter,
        coalescedSegmentSize: coalescedSegmentSize,
        renderPacket: { packetCopy(complete) })
    }
    switch reassembler.input(packet, at: now) {
    case .notFragment:
      return inputComplete(packet)
    case .complete(let datagram):
      return inputComplete(datagram)
    case .fragment:
      return .fragmentBuffered
    case .full:
      return .reassemblyFull
    case .invalid:
      return .malformed
    case .unsupported:
      emitIpv6ParameterProblemIfNeeded(
        packet, at: now, icmp6ErrorSource: icmp6ErrorSource, publish: publish)
      return .unsupported
    }
  }

  /// Transport demux of one complete, unfragmented packet view. Hooks that
  /// take packet memory consume the synchronous view; `renderPacket` is the
  /// compatibility escape for the older array-shaped pieces and runs at
  /// most once, only when one of those pieces is reached.
  private func inputWireBytes(
    _ packet: PacketBytes, interface: UInt32, epoch: UInt64, mtu: Int, at now: UInt64,
    permit: ((TcpSegment) -> Bool)?, initial: () -> (UInt32, UInt32?),
    initialForPath: ((TcpPath) -> (UInt32, UInt32?))?, canPromote: () -> Bool,
    canPromoteListener: ((UInt64) -> Bool)?,
    accept: (UInt64, UInt64) -> Void, datagramPermit: (UInt64, UInt32, PacketBytes) -> Bool,
    publish: (NetEgress) -> Bool, looped: Bool, checksumValidated: Bool,
    icmp6ErrorSource: ((NetAddress, NetAddress) -> NetAddress?)?,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)?,
    coalescedSegmentSize: Int,
    renderPacket: () -> [UInt8]
  ) -> WireInput {
    var renderedPacket: [UInt8]?
    func packetArray() -> [UInt8] {
      if let renderedPacket { return renderedPacket }
      let copy = renderPacket()
      renderedPacket = copy
      return copy
    }
    guard packet.count >= 20 else { return .malformed }
    let v4 = packet[0] >> 4 == 4
    guard v4 || packet[0] >> 4 == 6 else { return .malformed }
    var ipHeader = 20
    var proto = packet[9]
    if v4 {
      // Reassembly has already classified fragments. Transport demux must
      // use the real header length: IPv4 options change where UDP/TCP and
      // ICMP's quoted transport header begin.
      guard case .unfragmented(let headerLength, _) = parseIpv4Packet(packet)
      else { return .malformed }
      ipHeader = headerLength
    } else {
      switch parseIpv6Chain(packet) {
      case .transport(let upper, let offset, _):
        proto = upper
        ipHeader = offset
      case .noNextHeader:
        return .undeliverable
      case .parameterProblem(let code, let pointer):
        emitIpv6ParameterProblemEvidence(
          packet, code: code, pointer: pointer, at: now,
          icmp6ErrorSource: icmp6ErrorSource, publish: publish)
        return .unsupported
      case .fragment, .invalid:
        return .malformed
      case .unsupported:
        return .unsupported
      }
    }
    inputRawEndpoints(
      packet, interface: interface, epoch: epoch, at: now, permit: datagramPermit,
      endpointFilter: endpointFilter)
    switch proto {
    case 6:
      // Decode the segment in place (decision NET-184). The old form copied
      // addresses, option bodies and the cookie of every segment into a
      // hosted array structure before demux, whether or not anything
      // claimed the packet; the fixed parser validates one view of the
      // wire bytes and the arrival carries payload and option bodies where
      // they lie. The array segment the composition's admission policy
      // consumes is rendered once, lazily, only when a connection or a
      // listener actually consults that policy. Every use stays inside the
      // packet view's synchronous lifetime.
      let wire = packet
      guard let parsed = parseTcpSegment(wire, checksumValidated: checksumValidated)
      else { return .malformed }
      let trainSegments =
        coalescedSegmentSize > 0
        ? tcpTrainSegments(
          payloadBytes: parsed.payload.count, segmentSize: coalescedSegmentSize)
        : 1
      // Invariant: `parsed` was decoded from `wire`, so its ranges lie
      // inside the packet and the arrival cannot refuse them.
      guard let arrival = TcpArrival(parsed, of: wire, coalescedSegments: trainSegments)
      else { return .malformed }
      // Demux keys on the parser's inline addresses directly: wire input
      // always satisfies the tuple form, so no rendering or validation
      // failure path belongs here.
      let segmentFlow = TcpFlow(
        local: parsed.destination, remote: parsed.source,
        localPort: parsed.destinationPort, remotePort: parsed.sourcePort)
      var rendered: TcpSegment?
      func policySegment() -> TcpSegment {
        if let rendered { return rendered }
        var copy = TcpSegment(parsed, of: packetArray())
        // The rendered form is exactly the segment the old decode handed
        // the policy, coalesced train cardinality included.
        copy.coalescedSegments = trainSegments
        rendered = copy
        return copy
      }
      if let endpointFilter,
        let id = table.find(segmentFlow),
        !endpointFilter(.connection(id, session: connectionTables.subflows[id]?.session), packet)
      {
        // Dropped on delivery: the connection never sees the segment, so
        // the peer's retransmission is what recovers it.
        return .endpointFiltered
      }
      if inputArrival(
        arrival, flow: segmentFlow, at: now, admit: { (_: TcpArrival) in
          // Without installed policy the wire packet is admitted exactly
          // where it lies; rendering the compatibility TcpSegment is the
          // cost of asking that policy, never of ordinary demux (NET-191).
          if let permit { return permit(policySegment()) }
          return true
        })
      {
        // Owed ACKs — the handshake-completing one above all — are offered
        // in this same pass. Immediate obligations have no timer of their
        // own, while a delayed obligation either emits now (second segment)
        // or this pump's rearm publishes its exact deadline. pump() is a
        // cheap no-op when nothing is presently owed.
        if let id = table.find(segmentFlow) {
          pump(id, at: now, publish: publish)
        }
        return .connection
      }
      guard
        let path = TcpPath(
          local: parsed.destination, remote: parsed.source,
          localPort: parsed.destinationPort, remotePort: parsed.sourcePort, mtu: mtu)
      else { return .undeliverable }
      let listening = inputListeningArrival(
        arrival, policySegment: policySegment, path: path, interface: UInt64(interface),
        epoch: epoch, at: now,
        permit: permit, initial: initial, initialForPath: initialForPath,
        canPromote: canPromote, canPromoteListener: canPromoteListener, accept: accept,
        publish: publish,
        listenerFilter: endpointFilter.map { filter in { filter(.listener($0), packet) } })
      if listening { return .listener }
      // No connection, no listener: RFC 793 §3.4 reset, paced like all
      // egress. writeTcpReset itself declines resets in response to
      // resets. The reply is encoded in the pump's fixed protocol-sized
      // scratch and copied once at the hosted publication boundary; the
      // reset never consults the admission policy, so this path renders
      // nothing else (decision NET-189).
      var writer = PacketWriter(tcpResetStore.packet)
      let owed = writeTcpReset(
        TcpResetCause(parsed), hops: 64, checksumOffload: tcpChecksumOffload, to: &writer)
      if owed {
        let reply = packetCopy(writer.written)
        let flow = flowKey(
          source: parsed.destination, destination: parsed.source,
          sourcePort: parsed.destinationPort, destinationPort: parsed.sourcePort,
          transportProtocol: 6)
        let notBefore = scheduleFlowPacer(flow, bytes: UInt32(reply.count), now: now)
        _ = publish(
          NetEgress(connection: 0, bytes: reply, notBefore: notBefore, flow: flow, background: false))
      }
      return .undeliverable
    case 17:
      // The wire codec validates the UDP checksum in software unless the
      // driver’s receive offload already proved it — checksumValidated
      // reaches the decoder rather than bypassing any structural check.
      let admission = inputDatagram(
        packet, interface: interface, epoch: epoch, at: now, permit: datagramPermit, looped: looped,
        checksumValidated: checksumValidated, endpointFilter: endpointFilter)
      // A valid datagram nothing claimed gets a port-unreachable, rate
      // limited, when the UDP header itself decodes. Anything malformed
      // drops silently as the wire requires.
      if admission == .ignored, let error = udpPortUnreachable(
        packet, ipHeader: ipHeader, v6: !v4, at: now,
        icmp6ErrorSource: icmp6ErrorSource, publish: publish)
      {
        return error
      }
      return .datagram(admission)
    case 2:
      inputGroupProtocol(packet, interface: UInt64(interface), at: now, random: { self.membershipDelay($0) }, publish: publish)
      return .undeliverable
    case 1, 58:
      guard packet.count > ipHeader else { return .malformed }
      let v6 = proto == 58
      if v6, packet.count > ipHeader, [130, 131, 132].contains(packet[ipHeader]) {
        inputGroupProtocol(packet, interface: UInt64(interface), at: now, random: { self.membershipDelay($0) }, publish: publish)
        return .undeliverable
      }
      let width = v6 ? 16 : 4
      let a0 = v6 ? 8 : 12
      let family: IpFamily = v6 ? .v6 : .v4
      if v6 { guard packet.count >= 40 else { return .malformed } }
      // Decode the ICMP message in place. The old array forms copied the
      // message once for echo recognition and again for error recognition;
      // the fixed parser validates both interpretations over the same view.
      // Every use stays inside the packet view's synchronous lifetime.
      let wire = packet
      guard let sourceAddress = NetAddress(wire, at: a0, family: family),
        let destinationAddress = NetAddress(wire, at: a0 + width, family: family),
        let message = wire.suffix(from: ipHeader)
      else { return .malformed }
      let echo = parseIcmpEcho(message, source: sourceAddress, destination: destinationAddress)
      // Echo requests are answered one-for-one, paced — never to a
      // multicast or broadcast destination (RFC 1122 §3.2.2.6 smurf rule),
      // which here means: only when the enclosing packet was not a reply
      // and the reply can be built. Everything else falls to error demux.
      if let echo, !echo.request {
        // Echo replies terminate at the ping client registry — they carry
        // no error semantics and must not fall through to the error parser.
        _ = inputEchoReply(identifier: echo.identifier, sequence: echo.sequence, at: now)
        return .undeliverable
      }
      if let echo, echo.request, echoAnswers,
        let echoBody = message.slice(echo.body.offset, echo.body.count),
        let reply = echoReply(
          wire, echo: echo, body: echoBody, v6: v6)
      {
        let flow = flowKey(
          source: destinationAddress, destination: sourceAddress,
          sourcePort: 0, destinationPort: 0, transportProtocol: proto)
        let notBefore = scheduleFlowPacer(flow, bytes: UInt32(reply.count), now: now)
        _ = publish(
          NetEgress(connection: 0, bytes: reply, notBefore: notBefore, flow: flow, background: false))
        return .undeliverable
      }
      guard let error = parseIcmpError(
        message, source: sourceAddress, destination: destinationAddress)
      else { return .malformed }
      return .icmpError(inputIcmpError(error, at: now))
    default:
      return .undeliverable
    }
  }

}
