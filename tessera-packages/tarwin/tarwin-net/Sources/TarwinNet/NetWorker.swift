import TarwinNetIPv6
import TarwinNetWire

/// Serialized network worker (WORKER.md): the object a tarwind network task
/// instantiates per interface generation. Owns the pump, the transmit
/// bridge, the endpoint object table and the outstanding-operation queues;
/// `runPass` is the loop pass — ingress, timers, operations, egress,
/// loopback — in the order WORKER.md §4 fixes.
///
/// Serialization: the owning task is the only caller. Nothing here locks;
/// syscall handlers submit into queues, the loop completes operations
/// through port rings. Type-erased operations are closures because the
/// Endpoint* operation types are generic over the caller's port kind —
/// the submission seam erases that parameter, never the completion
/// semantics.
public final class NetWorker {
  /// Endpoint object binding states (WORKER.md §2.1). Keyed by object koid.
  /// The fixed-memory representation is `EndpointBindingTable`; this alias
  /// keeps the established worker-facing type name while the mechanism type
  /// remains usable independently of the unconverted worker class.
  public typealias Binding = EndpointBinding

  /// One outstanding asynchronous operation. The operation record lives in
  /// the fixed table implementation; this alias keeps the established
  /// worker-facing name at the submission seam.
  public typealias Operation = WorkerOperation

  public let pump: NetPump
  /// nil until composition attaches one — loopback-only workers need none.
  public var bridge: NetTxBridge?
  /// Interface index, epoch and composition-assigned UTF-8 name this
  /// generation serves. The name is the exact BindToInterface identity,
  /// held inline in the fixed thirty-two-byte wire representation rather
  /// than owned as hosted bytes (decision NET-176); nil means composition
  /// has not named the interface.
  public let interface: UInt32
  public let epoch: UInt64
  public let interfaceName: InterfaceName?
  /// True when this generation serves the driverless loopback interface:
  /// transmit is input reinjection after the interface's own fair/paced
  /// transmit queue admits it, never driver-ring publication.
  public let loopback: Bool
  /// Wire MTU of the interface generation in bytes. Composition copies this
  /// from the NetInterface's selected path MTU; it is never hard-coded here.
  /// Every route, passive-open path and hardware-segmentation decision uses
  /// this same link fact until the epoch ends.
  public let linkMtu: UInt32
  /// Endpoint object koid → binding, in fixed owner memory (decision
  /// NET-135). The hosted store below only retains the measured words.
  private let endpointBindingStore: EndpointBindingStore
  let endpoints: EndpointBindingTable
  /// Maximum simultaneous endpoint objects this worker generation admits.
  /// This is explicit memory geometry, not transport policy.
  public let endpointLimit: Int
  /// Owner of the fixed words behind the three reverse indexes below.
  private let endpointReverseStore: EndpointReverseStore
  /// Reverse index for stream endpoints. Pump adoption notifications name
  /// connection ids; resolving them directly keeps a pass independent of how
  /// many unrelated endpoints exist.
  private let streamEndpointByConnection: EndpointReverseTable
  /// Reverse index for multipath session endpoints. Joined subflows are
  /// internal transport objects, so their input invalidates the session's
  /// owning endpoint through this index rather than an endpoint-table scan.
  private let streamEndpointBySession: EndpointReverseTable
  /// Reverse index for listener endpoints. Listener input events name pump
  /// listener ids; resolving the owning endpoint directly keeps readiness
  /// rendering independent of unrelated endpoint count.
  private let listenerEndpointById: EndpointReverseTable
  /// Dual-stack listener composition in fixed owner memory (decision
  /// NET-138): primary v6 listener id → shadow v4 listener id, and shadow
  /// id → primary id. Both pump objects are one endpoint; accept promotions
  /// canonicalize to the primary.
  private let listenerAlternates: EndpointReverseTable
  private let canonicalListeners: EndpointReverseTable
  /// Owner of fixed wire-family port claims made only for dual-stack
  /// shadows. Primary surface tuple claims remain in boundTuples.
  private let shadowPortClaimStore: EndpointShadowPortClaimStore
  private let shadowPortClaims: EndpointShadowPortClaimTable
  /// Outstanding operations in submission order, in fixed owner memory
  /// (decision NET-174). FIFO polling is fair across connections because
  /// every operation polls once per pass. The hosted store may replace its
  /// backing memory at a submission boundary; passes and cancellation walks
  /// never allocate.
  private let operationStore: OperationTableStore
  /// §21.3 rule 2 state in fixed owner memory (decision NET-168): which
  /// applications the network service barred from this interface, and which
  /// endpoint objects each application owns. Endpoint geometry is exactly
  /// endpoint admission; application geometry is explicit because denied
  /// applications can remain recorded while holding no endpoint. The hosted
  /// store only retains the measured words.
  private let applicationPolicyStore: ApplicationPolicyStore
  let applicationPolicy: ApplicationPolicyTable
  /// Fixed simultaneous denied-or-endpoint-owning application geometry.
  public let applicationPolicyCapacity: Int
  /// §27.3 endpoint-filter attachments in fixed owner memory (decision
  /// NET-170). Exact hook-token lookup never scans unrelated attachments;
  /// per-endpoint chains remain in attachment order inside the measured
  /// slots. The hosted store only retains that memory.
  private let endpointFilterAttachmentStore: EndpointFilterAttachmentStore
  let endpointFilterAttachments: EndpointFilterAttachmentTable
  /// Fixed simultaneous endpoint-filter attachment geometry.
  public let endpointFilterCapacity: Int
  /// Packets endpoint filters have dropped on this worker.
  var endpointFilterDropCount: UInt64 = 0
  /// Endpoint-independent closing streams in fixed owner memory (decision
  /// NET-149): each orphan's Linger deadline, the application it is
  /// attributed to and the multipath session shape it had when orphaned, so
  /// a denial also silences drains that outlived their endpoint object and
  /// the last closed subflow can retire the ownerless session. The deadline
  /// value 0 means no abort deadline:
  /// ordinary TCP retransmission/user-timeout machinery owns the rest. A
  /// nonzero value is the Linger deadline in monotonic nanoseconds. The
  /// table's capacity is exactly the connection-table capacity because one
  /// connection owns at most one orphan record (decision NET-156).
  private let closingStreamStore: ClosingStreamTableStore
  private let closingStreams: ClosingStreamTable
  /// Fixed pass memory for a session's attached subflows while endpoint
  /// lifecycle operations remove or rearm those subflows (decision
  /// NET-175). One session can hold only the pipe's fixed subflow
  /// population, so lifecycle memory is exact rather than a per-close
  /// array allocation.
  private let sessionConnectionSnapshotStore: PumpObjectListStore
  private let sessionConnectionSnapshot: PumpObjectList
  /// Whole-record pass memory for closing-stream service (decision
  /// NET-175). Service may forget or rewrite the record it handles, so the
  /// fixed circular snapshot preserves every pass-start record outside the
  /// table being mutated.
  private let closingSnapshotStore: ClosingStreamSnapshotStore
  private let closingSnapshot: ClosingStreamSnapshot
  /// Pass-start memory for the unaccepted streams of one listener being
  /// destroyed or revoked (decision NET-175). The accept queue itself is
  /// connection-table sized, so this lifecycle snapshot has the same exact
  /// geometry rather than materializing a variable-length array.
  private let acceptSnapshotStore: PumpObjectListStore
  private let acceptSnapshot: PumpObjectList
  /// RSS-staged wire frames ingress hooks hand the loop. One queue count
  /// is the existing single-stream behavior; multi-queue compositions pass
  /// the interface's RssIngress at construction.
  private var ingress: RssIngress
  /// Whether this interface generation's driver contract includes transport
  /// checksum validation and UDP receive re-segmentation. Without registration
  /// evidence there is no negotiated capability: checksum reports are ignored
  /// (the packet still receives software validation) and coalesced reports
  /// drop rather than being reinterpreted as wire bytes.
  private let checksumReceiveOffload: Bool
  private let udpReceiveOffload: Bool
  /// Whether the driver contract includes merging a stream's in-order
  /// segments into one receive frame (§21.4 receive coalescing).
  private let tcpReceiveCoalescing: Bool
  /// Independent, unpredictable 32-bit draws for the ISS secret, MPTCP
  /// keys and join nonce seeds. Test compositions may inject fixed draws.
  private let entropy: () -> (UInt32, UInt32?)
  /// Worker-local one-shot direct datagram registration tokens. Wrapped
  /// zero is skipped; per-mailbox duplicate validation remains authoritative.
  private var nextDirectDatagramToken: UInt64 = 1
  private var initialSequenceSecret = InitialSequenceSecret()
  /// Composition-owned Fast Open server key rotation. The authority reads
  /// this closure on every issue/validation so rotation never requires
  /// listener reconstruction. nil disables passive Fast Open even when an
  /// endpoint enables the option.
  private let fastOpenKeys: (() -> TcpFastOpenCookieAuthority.Keys)?
  private let fastOpenCookieLifetime: UInt64
  /// Active tunnel endpoint objects and every ring byte behind them in
  /// fixed owner memory (decisions NET-167 and NET-179), and the
  /// longest-prefix table selecting traffic into them in
  /// fixed owner memory beside them (decision NET-169). Routes are
  /// worker-generation state: a driver epoch change discards them with
  /// every other binding of the old interface. The hosted stores only
  /// retain the measured words.
  private let tunnelObjectStore: TunnelObjectStore
  private let tunnelObjects: TunnelObjectTable
  private let tunnelRouteStore: TunnelRouteStore
  let tunnelRoutes: TunnelRouteTable
  /// Fixed simultaneous tunnel-route and per-tunnel route geometry.
  public let tunnelRouteCapacity: Int
  public let tunnelRouteLimitPerTunnel: Int
  /// Explicit simultaneous tunnel-object and per-slot ring geometry. This
  /// memory is independent of endpoint-object admission: a worker can host
  /// many ordinary endpoints while reserving exactly the VPN memory its
  /// composition chooses (decision NET-179).
  public let tunnelCapacity: Int
  public let tunnelSlotPacketLimit: Int
  public let tunnelSlotByteLimit: Int
  /// Fixed current-segment scratch of software TCP expansion into tunnel
  /// endpoints (decision NET-188). A smaller explicit composition bound is
  /// honest capture backpressure for a superframe whose segment does not fit.
  public let tunnelSegmentScratchBytes: Int
  private let tunnelSegmentationStore: TcpTunnelSegmentationScratchStore
  /// Valid addresses composition has assigned to this interface generation.
  /// They are the only source inventory a wildcard or unbound endpoint may
  /// use; the network service updates them whenever address policy changes.
  /// The inventory itself is fixed owner memory (decision NET-134); the
  /// hosted store only retains that memory while this worker lives.
  private let interfaceAddressStore: InterfaceAddressStore
  private let interfaceAddresses: InterfaceAddressList

  /// §27.3 packet-filter attachments in fixed owner memory (decision
  /// NET-171). Exact hook-token lookup never scans unrelated attachments;
  /// evaluation remains in attachment order inside the measured slots. The
  /// hosted store only retains that memory.
  private let packetFilterAttachmentStore: PacketFilterAttachmentStore
  let packetFilterAttachments: PacketFilterAttachmentTable
  /// Owner-fixed bound on simultaneous attachments per worker generation.
  /// The bound keeps hook-chain memory and worst-case chain iteration fixed
  /// kernel facts; the signed probe's own instruction budget is enforced by
  /// tarwin-probe before the handler ever runs here.
  public static let packetFilterLimit = 64
  private var ingressPacketFilterCount = 0
  var egressPacketFilterCount = 0
  /// Composition consumer for mark metadata. The worker invokes it once for
  /// the mark verdict that terminates a chain; the mark also travels in
  /// NetEgress for egress/tunnel consumers. It is intentionally opaque —
  /// the network service owns what a mark means.
  public var packetMarkSink: ((PacketFilterContext, UInt64) -> Void)?

  enum PacketFilterOutcome {
    case pass(mark: UInt64)
    case drop
    case redirect(UInt64)
  }

  private enum TunnelCaptureResult {
    case captured
    case backpressure
    case unavailable
  }

  public init(
    capacity: Int, interface: UInt32, epoch: UInt64, bridge: NetTxBridge? = nil,
    entropy: @escaping () -> (UInt32, UInt32?), fixedInterfaceName: InterfaceName? = nil,
    fastOpenKeys: (() -> TcpFastOpenCookieAuthority.Keys)? = nil,
    fastOpenCookieLifetime: UInt64 = 900_000_000_000,
    rssIngress: RssIngress? = nil, loopback: Bool = false, linkMtu: UInt32 = 1500,
    interfaceOffloads: InterfaceOffloads? = nil,
    interfaceAddressLimit: Int = InterfaceAddressList.limitBound,
    endpointLimit requestedEndpointLimit: Int? = nil,
    pingCapacity: Int = 64, pacingFlowCapacity: Int = 1024,
    membershipGroupCapacity: Int = 1024, membershipSourceCapacity: Int = 1024,
    applicationPolicyCapacity requestedApplicationPolicyCapacity: Int? = nil,
    endpointFilterCapacity requestedEndpointFilterCapacity: Int? = nil,
    driverQueueCapacity requestedDriverQueueCapacity: Int? = nil,
    driverQueueByteCapacity requestedDriverQueueByteCapacity: Int? = nil,
    streamSourceCapacity requestedStreamSourceCapacity: Int? = nil,
    referencedTransmitCapacity requestedReferencedTransmitCapacity: Int? = nil,
    referencedTransmitVectorCapacity requestedReferencedTransmitVectorCapacity: Int? = nil,
    tunnelRouteCapacity requestedTunnelRouteCapacity: Int? = nil,
    tunnelRouteLimitPerTunnel requestedTunnelRouteLimitPerTunnel: Int? = nil,
    tunnelRouteMemoSlots: Int = 1024,
    tunnelCapacity requestedTunnelCapacity: Int? = nil,
    tunnelSlotPacketLimit: Int = 256,
    tunnelSlotByteLimit: Int = 1 << 20,
    tunnelSegmentScratchBytes requestedTunnelSegmentScratchBytes: Int? = nil
  ) {
    // Invariant: the fixed composition capacities below are positive and far
    // under their tables' arithmetic bounds, so their measured storage formats.
    fastOpenCookieStore = TcpFastOpenCookieStore(capacity: Self.fastOpenCookieLimit)!
    guard let closingStreamStore = ClosingStreamTableStore(capacity: capacity)
    else { preconditionFailure("closing-stream memory does not format") }
    self.closingStreamStore = closingStreamStore
    closingStreams = closingStreamStore.table
    guard let sessionConnectionSnapshotStore = PumpObjectListStore(capacity: MpSubflowBindings.capacity)
    else { preconditionFailure("session lifecycle memory does not format") }
    self.sessionConnectionSnapshotStore = sessionConnectionSnapshotStore
    sessionConnectionSnapshot = sessionConnectionSnapshotStore.list
    guard let closingSnapshotStore = ClosingStreamSnapshotStore(capacity: capacity)
    else { preconditionFailure("closing-stream service memory does not format") }
    self.closingSnapshotStore = closingSnapshotStore
    closingSnapshot = closingSnapshotStore.snapshot
    guard let acceptSnapshotStore = PumpObjectListStore(capacity: capacity)
    else { preconditionFailure("accept lifecycle memory does not format") }
    self.acceptSnapshotStore = acceptSnapshotStore
    acceptSnapshot = acceptSnapshotStore.list
    let endpointLimit = requestedEndpointLimit ?? max(1024, capacity * 4)
    precondition(endpointLimit > 0 && endpointLimit <= Int.max / 2)
    let applicationPolicyCapacity = requestedApplicationPolicyCapacity ?? endpointLimit
    self.applicationPolicyCapacity = applicationPolicyCapacity
    guard let applicationPolicyStore = ApplicationPolicyStore(
      endpoints: endpointLimit, applications: applicationPolicyCapacity)
    else { preconditionFailure("application-policy memory does not format") }
    self.applicationPolicyStore = applicationPolicyStore
    applicationPolicy = applicationPolicyStore.table
    // Hosted omission reserves eight default-sized tunnel rings. That is a
    // concrete composition bound rather than hidden activation-time growth;
    // a service with a different VPN policy states its memory explicitly.
    let tunnelCapacity = requestedTunnelCapacity ?? min(endpointLimit, 8)
    precondition(tunnelCapacity > 0)
    precondition(tunnelSlotPacketLimit > 0 && tunnelSlotPacketLimit <= TunnelRing.packetBound)
    precondition(tunnelSlotByteLimit > 0 && tunnelSlotByteLimit <= TunnelRing.byteBound)
    self.tunnelCapacity = tunnelCapacity
    self.tunnelSlotPacketLimit = tunnelSlotPacketLimit
    self.tunnelSlotByteLimit = tunnelSlotByteLimit
    // One emitted segment is a header plus the path's payload segment. The
    // link MTU bounds that payload in the compositions this worker creates;
    // 120 covers the largest IPv4/IPv6 plus TCP header expansion shape.
    let tunnelSegmentScratchBytes =
      requestedTunnelSegmentScratchBytes ?? min(65_535, max(2048, Int(linkMtu)) + 120)
    precondition(tunnelSegmentScratchBytes > 0 && tunnelSegmentScratchBytes <= 65_535)
    self.tunnelSegmentScratchBytes = tunnelSegmentScratchBytes
    let tunnelRouteCapacity = requestedTunnelRouteCapacity ?? endpointLimit
    self.tunnelRouteCapacity = tunnelRouteCapacity
    // Omission chooses the ordinary 64-route policy where global memory can
    // hold it and otherwise the largest policy that memory can represent.
    // An explicit limit outside global memory is a composition error rather
    // than a geometry the table can never satisfy.
    let tunnelRouteLimitPerTunnel =
      requestedTunnelRouteLimitPerTunnel ?? min(64, tunnelRouteCapacity)
    precondition(
      tunnelRouteLimitPerTunnel >= 1 && tunnelRouteLimitPerTunnel <= tunnelRouteCapacity,
      "per-tunnel route limit does not fit route memory")
    self.tunnelRouteLimitPerTunnel = tunnelRouteLimitPerTunnel
    // The empty selection has no keyed work. Its first tunnel activation
    // draws the live key exactly where the growing form constructed its
    // first table, preserving entropy ordering for every other consumer.
    guard let tunnelRouteStore = TunnelRouteStore(
      routes: tunnelRouteCapacity, tunnels: tunnelCapacity,
      routeLimitPerTunnel: tunnelRouteLimitPerTunnel, memoSlots: tunnelRouteMemoSlots,
      key: (0, 0))
    else { preconditionFailure("tunnel-route memory does not format") }
    self.tunnelRouteStore = tunnelRouteStore
    tunnelRoutes = tunnelRouteStore.table
    // One dual-stack listening endpoint owns both its primary listener and
    // its IPv4 shadow, so pump listener geometry is twice endpoint admission.
    let listenerCapacity = endpointLimit * 2
    let (sessionCapacity, sessionCapacityOverflow) = endpointLimit.addingReportingOverflow(capacity)
    precondition(!sessionCapacityOverflow)
    guard let endpointBindingStore = EndpointBindingStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint binding memory does not format") }
    self.endpointBindingStore = endpointBindingStore
    endpoints = endpointBindingStore.table
    self.endpointLimit = endpointLimit
    // The hosted operation owner starts at the same small generation the
    // other growing array-form tables use. It doubles at a submission
    // boundary when peer pressure exceeds that generation; the operation
    // mechanism itself remains fixed-memory for kernel composition.
    guard let operationStore = OperationTableStore(capacity: 16)
    else { preconditionFailure("operation memory does not format") }
    self.operationStore = operationStore
    let endpointFilterCapacity = requestedEndpointFilterCapacity ?? endpointLimit
    precondition(endpointFilterCapacity > 0)
    self.endpointFilterCapacity = endpointFilterCapacity
    guard let endpointFilterAttachmentStore = EndpointFilterAttachmentStore(
      attachments: endpointFilterCapacity, endpoints: endpointLimit)
    else { preconditionFailure("endpoint-filter memory does not format") }
    self.endpointFilterAttachmentStore = endpointFilterAttachmentStore
    endpointFilterAttachments = endpointFilterAttachmentStore.table
    let defaultDriverQueueDepth = capacity.multipliedReportingOverflow(by: 4)
    precondition(!defaultDriverQueueDepth.overflow)
    let driverQueueCapacity =
      requestedDriverQueueCapacity ?? max(1024, defaultDriverQueueDepth.partialValue)
    precondition(driverQueueCapacity > 0)
    self.driverQueueCapacity = driverQueueCapacity
    let driverQueueFrameBytes = max(1_024, min(Int(linkMtu), 2_048))
    let defaultDriverQueueBytes = driverQueueCapacity.multipliedReportingOverflow(
      by: driverQueueFrameBytes)
    let driverQueueByteCapacity =
      requestedDriverQueueByteCapacity
      ?? (defaultDriverQueueBytes.overflow
        ? 262_144 : min(262_144, max(16_384, defaultDriverQueueBytes.partialValue)))
    precondition(driverQueueByteCapacity > 0)
    self.driverQueueByteCapacity = driverQueueByteCapacity
    guard let driverQueueStore = NetEgressQueueStore(
      capacity: driverQueueCapacity, byteCapacity: driverQueueByteCapacity)
    else { preconditionFailure("driver-queue memory does not format") }
    self.driverQueueStore = driverQueueStore
    driverQueue = driverQueueStore.queue
    let defaultStreamSourceCapacity = capacity.multipliedReportingOverflow(by: 4)
    precondition(!defaultStreamSourceCapacity.overflow)
    let streamSourceCapacity =
      requestedStreamSourceCapacity ?? max(1024, defaultStreamSourceCapacity.partialValue)
    precondition(streamSourceCapacity > 0)
    self.streamSourceCapacity = streamSourceCapacity
    guard let streamSourceStore = StreamSourceStore(capacity: streamSourceCapacity)
    else { preconditionFailure("stream-source memory does not format") }
    self.streamSourceStore = streamSourceStore
    streamSources = streamSourceStore.table
    let defaultReferencedTransmitCapacity = capacity.multipliedReportingOverflow(by: 4)
    precondition(!defaultReferencedTransmitCapacity.overflow)
    let referencedTransmitCapacity =
      requestedReferencedTransmitCapacity ?? max(1024, defaultReferencedTransmitCapacity.partialValue)
    precondition(referencedTransmitCapacity > 0)
    self.referencedTransmitCapacity = referencedTransmitCapacity
    let referencedTransmitVectorCapacity =
      requestedReferencedTransmitVectorCapacity
      ?? ReferencedTransmitTable.defaultVectorCapacity(capacity: referencedTransmitCapacity)
      ?? 0
    precondition(referencedTransmitVectorCapacity > 0)
    self.referencedTransmitVectorCapacity = referencedTransmitVectorCapacity
    guard let referencedTransmitStore = ReferencedTransmitStore(
      capacity: referencedTransmitCapacity, vectorCapacity: referencedTransmitVectorCapacity)
    else { preconditionFailure("referenced-transmit memory does not format") }
    self.referencedTransmitStore = referencedTransmitStore
    referencedTransmitTable = referencedTransmitStore.table
    guard let packetFilterAttachmentStore = PacketFilterAttachmentStore(
      attachments: Self.packetFilterLimit)
    else { preconditionFailure("packet-filter memory does not format") }
    self.packetFilterAttachmentStore = packetFilterAttachmentStore
    packetFilterAttachments = packetFilterAttachmentStore.table
    guard let endpointReverseStore = EndpointReverseStore(endpointLimit: endpointLimit)
    else { preconditionFailure("endpoint reverse memory does not format") }
    self.endpointReverseStore = endpointReverseStore
    streamEndpointByConnection = endpointReverseStore.connections
    streamEndpointBySession = endpointReverseStore.sessions
    listenerEndpointById = endpointReverseStore.listeners
    listenerAlternates = endpointReverseStore.listenerAlternates
    canonicalListeners = endpointReverseStore.canonicalListeners
    guard let shadowPortClaimStore = EndpointShadowPortClaimStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint shadow-claim memory does not format") }
    self.shadowPortClaimStore = shadowPortClaimStore
    shadowPortClaims = shadowPortClaimStore.table
    guard let endpointTupleClaimStore = EndpointTupleClaimStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint tuple-claim memory does not format") }
    self.endpointTupleClaimStore = endpointTupleClaimStore
    boundTuples = endpointTupleClaimStore.table
    guard let endpointPortOwnershipStore = EndpointPortOwnershipStore(endpointLimit: endpointLimit)
    else { preconditionFailure("endpoint port-ownership memory does not format") }
    self.endpointPortOwnershipStore = endpointPortOwnershipStore
    portOwnership = endpointPortOwnershipStore.ownership
    guard let endpointMetadataStore = EndpointMetadataStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint metadata memory does not format") }
    self.endpointMetadataStore = endpointMetadataStore
    endpointMetadata = endpointMetadataStore.table
    guard let endpointOptionStateStore = EndpointOptionStateStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint option memory does not format") }
    self.endpointOptionStateStore = endpointOptionStateStore
    endpointOptionStates = endpointOptionStateStore.table
    guard let endpointLocalStateStore = EndpointLocalStateStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint local-state memory does not format") }
    self.endpointLocalStateStore = endpointLocalStateStore
    endpointLocalStates = endpointLocalStateStore.table
    guard
      let tunnelObjectStore = TunnelObjectStore(
        capacity: tunnelCapacity, packetLimit: tunnelSlotPacketLimit,
        byteLimit: tunnelSlotByteLimit)
    else { preconditionFailure("tunnel object memory does not format") }
    self.tunnelObjectStore = tunnelObjectStore
    tunnelObjects = tunnelObjectStore.table
    guard
      let tunnelSegmentationStore = TcpTunnelSegmentationScratchStore(
        bytes: tunnelSegmentScratchBytes)
    else { preconditionFailure("tunnel segmentation memory does not format") }
    self.tunnelSegmentationStore = tunnelSegmentationStore
    guard let endpointSignalDirtyStore = EndpointSignalDirtyStore(capacity: endpointLimit)
    else { preconditionFailure("endpoint readiness-invalidation memory does not format") }
    self.endpointSignalDirtyStore = endpointSignalDirtyStore
    endpointSignalDirty = endpointSignalDirtyStore.table
    guard let interfaceAddressStore = InterfaceAddressStore(limit: interfaceAddressLimit)
    else { preconditionFailure("interface-address memory does not format") }
    self.interfaceAddressStore = interfaceAddressStore
    interfaceAddresses = interfaceAddressStore.list
    func word() -> UInt64 { UInt64(entropy().0) << 32 | UInt64(entropy().0) }
    // Loopback reinjection memory exactly covers the worker-created fair
    // queue below: sixty-four frames of the largest packet this IP stack can
    // emit on the link. A larger caller-supplied bridge simply experiences
    // honest reinjection backpressure and remains queued for a later pass.
    let loopbackFrameBytes = min(65_535, max(2048, Int(linkMtu)))
    pump = NetPump(
      capacity: capacity, demuxKey: (word(), word()),
      loopbackPackets: 64, loopbackBytes: 64 * loopbackFrameBytes,
      listenerCapacity: listenerCapacity, datagramCapacity: endpointLimit,
      rawCapacity: endpointLimit, pingCapacity: pingCapacity,
      pacingFlowCapacity: pacingFlowCapacity, sessionCapacity: sessionCapacity,
      membershipInterfaceCapacity: 1, membershipGroupCapacity: membershipGroupCapacity,
      membershipSourceCapacity: membershipSourceCapacity)
    // Every promoted stream occupies one connection-table slot until it is
    // accepted or reset, so the table capacity is the exact worst-case accept
    // queue size. Sizing it once makes the worker's promotion memory fixed
    // rather than growing lazily with peer pressure.
    acceptQueue = AcceptQueue(capacity: capacity, grows: false)
    // RFC 1122 requires delayed acknowledgments below a 500 ms ceiling and
    // at least every second full-sized segment. Twenty microseconds batches
    // same-pass peer traffic without sacrificing Tarwin's microsecond-scale
    // loopback/interactive targets; data replies still piggyback sooner.
    pump.delayedAcknowledgementDelay = 20_000
    self.interface = interface
    self.epoch = epoch
    self.bridge = bridge
    self.entropy = entropy
    self.interfaceName = fixedInterfaceName
    self.fastOpenKeys = fastOpenKeys
    self.fastOpenCookieLifetime = fastOpenCookieLifetime
    self.loopback = loopback
    self.linkMtu = linkMtu
    checksumReceiveOffload = !loopback && (interfaceOffloads?.contains(.checksum) ?? false)
    udpReceiveOffload = !loopback && (interfaceOffloads?.contains(.udpSegmentation) ?? false)
    tcpReceiveCoalescing = !loopback && (interfaceOffloads?.contains(.receiveCoalescing) ?? false)
    ingress = rssIngress ?? RssIngress(queueCount: 1)!
    if loopback, bridge == nil {
      // Loopback is still an interface under §21.5: even without driver
      // rings its transmit path must carry departure-time pacing and
      // per-flow fair queuing. The bridge supplies both in bounded copy
      // memory; publication failure is ordinary transport backpressure.
      // Sixteen maximum-link frames bound the staging cost of one worker
      // generation while leaving enough room for a handshake plus data
      // burst inside one serialized pass.
      let frameBytes = max(2048, Int(linkMtu))
      self.bridge = NetTxBridge(
        slots: 16, slotBytes: frameBytes, queuePackets: 64, queueFlows: 64,
        attribute: { connection in connection == 0 ? 1 : connection })
    }
    if let interfaceOffloads, !loopback {
      // DeviceKit's checksum capability covers the transport checksums the
      // interface can complete; absent bits remain software-always fallback.
      // Loopback has no device even when a legacy direct constructor hands
      // contradictory bits, so software validation remains authoritative.
      pump.tcpChecksumOffload = interfaceOffloads.contains(.checksum)
      pump.udpChecksumOffload = interfaceOffloads.contains(.checksum)
      pump.udpSegmentationOffload = interfaceOffloads.contains(.udpSegmentation)
      pump.tcpSegmentationFrameBytes =
        interfaceOffloads.contains(.tcpSegmentation)
        ? min(65_535, self.bridge?.maximumCopyFrameBytes ?? 65_535) : 0
    }
    pump.automaticSessions = true
    pump.sessionEntropy = {
      (UInt64(entropy().0) << 32) | UInt64(entropy().0)
    }
    pump.membershipRandom = { bound in
      ((UInt64(entropy().0) << 32) | UInt64(entropy().0)) % max(bound, 1)
    }
  }

  /// Legacy hosted construction with the interface name spelled as bytes.
  /// The bytes are validated once at this boundary into the same inline
  /// identity the fixed constructor takes; invalid or overlong bytes mean
  /// no composition name, the same effective BindToInterface refusal they
  /// already produced. Construction without a hosted name resolves directly
  /// to the fixed designated form; only this explicitly spelled legacy input
  /// crosses the byte-array seam.
  public convenience init(
    capacity: Int, interface: UInt32, epoch: UInt64, bridge: NetTxBridge? = nil,
    entropy: @escaping () -> (UInt32, UInt32?), interfaceName: [UInt8]?,
    fastOpenKeys: (() -> TcpFastOpenCookieAuthority.Keys)? = nil,
    fastOpenCookieLifetime: UInt64 = 900_000_000_000,
    rssIngress: RssIngress? = nil, loopback: Bool = false, linkMtu: UInt32 = 1500,
    interfaceOffloads: InterfaceOffloads? = nil,
    interfaceAddressLimit: Int = InterfaceAddressList.limitBound,
    endpointLimit requestedEndpointLimit: Int? = nil,
    pingCapacity: Int = 64, pacingFlowCapacity: Int = 1024,
    membershipGroupCapacity: Int = 1024, membershipSourceCapacity: Int = 1024,
    applicationPolicyCapacity requestedApplicationPolicyCapacity: Int? = nil,
    endpointFilterCapacity requestedEndpointFilterCapacity: Int? = nil,
    driverQueueCapacity requestedDriverQueueCapacity: Int? = nil,
    driverQueueByteCapacity requestedDriverQueueByteCapacity: Int? = nil,
    streamSourceCapacity requestedStreamSourceCapacity: Int? = nil,
    referencedTransmitCapacity requestedReferencedTransmitCapacity: Int? = nil,
    referencedTransmitVectorCapacity requestedReferencedTransmitVectorCapacity: Int? = nil,
    tunnelRouteCapacity requestedTunnelRouteCapacity: Int? = nil,
    tunnelRouteLimitPerTunnel requestedTunnelRouteLimitPerTunnel: Int? = nil,
    tunnelRouteMemoSlots: Int = 1024,
    tunnelCapacity requestedTunnelCapacity: Int? = nil,
    tunnelSlotPacketLimit: Int = 256,
    tunnelSlotByteLimit: Int = 1 << 20,
    tunnelSegmentScratchBytes requestedTunnelSegmentScratchBytes: Int? = nil
  ) {
    self.init(
      capacity: capacity, interface: interface, epoch: epoch, bridge: bridge,
      entropy: entropy, fixedInterfaceName: interfaceName.flatMap { InterfaceName($0) },
      fastOpenKeys: fastOpenKeys, fastOpenCookieLifetime: fastOpenCookieLifetime,
      rssIngress: rssIngress, loopback: loopback, linkMtu: linkMtu,
      interfaceOffloads: interfaceOffloads, interfaceAddressLimit: interfaceAddressLimit,
      endpointLimit: requestedEndpointLimit,
      pingCapacity: pingCapacity, pacingFlowCapacity: pacingFlowCapacity,
      membershipGroupCapacity: membershipGroupCapacity,
      membershipSourceCapacity: membershipSourceCapacity,
      applicationPolicyCapacity: requestedApplicationPolicyCapacity,
      endpointFilterCapacity: requestedEndpointFilterCapacity,
      driverQueueCapacity: requestedDriverQueueCapacity,
      driverQueueByteCapacity: requestedDriverQueueByteCapacity,
      streamSourceCapacity: requestedStreamSourceCapacity,
      referencedTransmitCapacity: requestedReferencedTransmitCapacity,
      referencedTransmitVectorCapacity: requestedReferencedTransmitVectorCapacity,
      tunnelRouteCapacity: requestedTunnelRouteCapacity,
      tunnelRouteLimitPerTunnel: requestedTunnelRouteLimitPerTunnel,
      tunnelRouteMemoSlots: tunnelRouteMemoSlots,
      tunnelCapacity: requestedTunnelCapacity,
      tunnelSlotPacketLimit: tunnelSlotPacketLimit,
      tunnelSlotByteLimit: tunnelSlotByteLimit,
      tunnelSegmentScratchBytes: requestedTunnelSegmentScratchBytes)
  }

  /// Compose a worker directly from its interface registration. This is the
  /// preferred construction: RSS shape, loopback kind, offload consumption,
  /// identity and epoch cannot drift apart, and the composition-selected
  /// link MTU is proven inside the driver's advertised range before use.
  public convenience init?(
    capacity: Int, registration: NetInterface, linkMtu: UInt32,
    bridge: NetTxBridge? = nil, entropy: @escaping () -> (UInt32, UInt32?),
    fastOpenKeys: (() -> TcpFastOpenCookieAuthority.Keys)? = nil,
    fastOpenCookieLifetime: UInt64 = 900_000_000_000,
    endpointLimit: Int? = nil, applicationPolicyCapacity: Int? = nil,
    endpointFilterCapacity: Int? = nil, driverQueueCapacity: Int? = nil,
    driverQueueByteCapacity: Int? = nil,
    streamSourceCapacity: Int? = nil, referencedTransmitCapacity: Int? = nil,
    referencedTransmitVectorCapacity: Int? = nil,
    tunnelRouteCapacity: Int? = nil, tunnelRouteLimitPerTunnel: Int? = nil,
    tunnelRouteMemoSlots: Int = 1024,
    tunnelCapacity: Int? = nil,
    tunnelSlotPacketLimit: Int = 256,
    tunnelSlotByteLimit: Int = 1 << 20,
    tunnelSegmentScratchBytes: Int? = nil
  ) {
    // IPv4 total length and the non-jumbogram IPv6 wire format used by this
    // stack both cap packets at 65535 bytes; a larger link MTU is not a
    // representable route fact even when the driver range admits it.
    guard registration.mtuRange.contains(linkMtu), linkMtu <= 65_535 else { return nil }
    let steering = registration.rssIngress()
    // A hardware registration whose queue shape cannot reproduce its own RSS
    // steering must not silently degenerate to one input lane. Loopback is
    // queueless and legitimately has no steering object.
    guard registration.kind == .loopback || steering != nil else { return nil }
    self.init(
      capacity: capacity, interface: registration.index, epoch: registration.epoch,
      bridge: bridge, entropy: entropy, fixedInterfaceName: registration.registration.name,
      fastOpenKeys: fastOpenKeys, fastOpenCookieLifetime: fastOpenCookieLifetime,
      rssIngress: steering, loopback: registration.kind == .loopback,
      linkMtu: linkMtu, interfaceOffloads: registration.offloads,
      interfaceAddressLimit: registration.addressLimit, endpointLimit: endpointLimit,
      applicationPolicyCapacity: applicationPolicyCapacity,
      endpointFilterCapacity: endpointFilterCapacity,
      driverQueueCapacity: driverQueueCapacity,
      driverQueueByteCapacity: driverQueueByteCapacity,
      streamSourceCapacity: streamSourceCapacity,
      referencedTransmitCapacity: referencedTransmitCapacity,
      referencedTransmitVectorCapacity: referencedTransmitVectorCapacity,
      tunnelRouteCapacity: tunnelRouteCapacity,
      tunnelRouteLimitPerTunnel: tunnelRouteLimitPerTunnel,
      tunnelRouteMemoSlots: tunnelRouteMemoSlots,
      tunnelCapacity: tunnelCapacity,
      tunnelSlotPacketLimit: tunnelSlotPacketLimit,
      tunnelSlotByteLimit: tunnelSlotByteLimit,
      tunnelSegmentScratchBytes: tunnelSegmentScratchBytes)
    // A NetInterface's own fixed list enforces the same limit as it is
    // mutated, so this initial replacement cannot fail. The handoff copies
    // fixed record to fixed record rather than materializing the interface
    // inventory as hosted array elements (decision NET-176).
    _ = registration.withFixedAddressSnapshot { updateInterfaceAddresses($0) }
  }

  /// Replace the source-address inventory from fixed interface storage.
  /// Address assignment is serialized network-service policy; the worker
  /// stores only the current facts and never derives them from traffic.
  /// False, changing nothing, means the replacement names more records than
  /// the generation's fixed interface inventory holds.
  @discardableResult
  public func updateInterfaceAddresses(_ source: InterfaceAddressList) -> Bool {
    guard source.count <= interfaceAddresses.limit else { return false }
    interfaceAddresses.removeAll()
    var position = 0
    while position < source.count {
      // Capacity was proven above and reassignment of a duplicate only
      // refreshes that record, so admission cannot fail after validation.
      _ = interfaceAddresses.assign(source[position], at: clock)
      position += 1
    }
    interfaceInventoryDidReplace()
    return true
  }

  /// Legacy hosted form of fixed interface-inventory replacement. Array
  /// input is validated one record at a time into the same fixed inventory;
  /// registration composition uses the fixed form directly.
  @discardableResult
  public func updateInterfaceAddresses(_ addresses: [InterfaceAddress]) -> Bool {
    guard addresses.count <= interfaceAddresses.limit else { return false }
    interfaceAddresses.removeAll()
    for address in addresses {
      // Capacity was proven above and reassignment of a duplicate only
      // refreshes that record, so admission cannot fail after validation.
      _ = interfaceAddresses.assign(address, at: clock)
    }
    interfaceInventoryDidReplace()
    return true
  }

  /// Propagate one completed interface-inventory replacement to dependent
  /// fixed membership policy. Both replacement forms share exactly this
  /// publication step so fixed and hosted composition cannot drift.
  private func interfaceInventoryDidReplace() {
    pump.setMembershipSource(membershipSource(.v4), interface: UInt64(interface), family: .v4)
    pump.setMembershipSource(membershipSource(.v6), interface: UInt64(interface), family: .v6)
  }

  // MARK: - packet-filter hooks (§21.3, §27.3)

  /// Attach one packet filter to this worker generation. `hookToken` is the
  /// exact nonzero hook-point identity the probe attachment machinery signs
  /// and resolves; tokens are unique across both directions so a detached
  /// hook cannot be confused with another attachment. Attachment order is
  /// evaluation order. False refuses a zero/duplicate token or the fixed
  /// attachment bound without changing the chain.
  @discardableResult
  public func attachPacketFilter(
    hookToken: UInt64, direction: PacketFilterDirection,
    handler: @escaping (PacketFilterContext) -> PacketFilterVerdict
  ) -> Bool {
    guard packetFilterAttachments.insert(
      token: hookToken, direction: direction, handler: handler)
    else { return false }
    switch direction {
    case .ingress: ingressPacketFilterCount += 1
    case .egress: egressPacketFilterCount += 1
    }
    return true
  }

  /// Detach one live filter exactly once. Packets already serialized before
  /// this call in the owning network task are unaffected; because the task
  /// itself performs detach, no handler can be executing concurrently here.
  @discardableResult
  public func detachPacketFilter(hookToken: UInt64) -> Bool {
    guard let attachment = packetFilterAttachments.remove(token: hookToken)
    else { return false }
    switch attachment.direction {
    case .ingress: ingressPacketFilterCount -= 1
    case .egress: egressPacketFilterCount -= 1
    }
    return true
  }

  /// Resolution rule a probe dispatcher must use before accepting redirect:
  /// the identifier names a live tunnel endpoint of this interface
  /// generation. Tunnel endpoints are the endpoint kind whose transport unit
  /// is already an IP packet; a stream or datagram endpoint cannot honestly
  /// consume an arbitrary redirected interface packet as transport state.
  public func packetFilterRedirectEndpointValid(_ endpoint: UInt64) -> Bool {
    guard endpoint != 0, case .tunnel? = endpoints[endpoint], tunnelObjects.contains(endpoint)
    else { return false }
    return true
  }

  /// Number of live hooks in one direction. Exposed for composition tests
  /// and for zero-copy publication decisions without scanning the chain.
  public func packetFilterCount(_ direction: PacketFilterDirection) -> Int {
    switch direction {
    case .ingress: return ingressPacketFilterCount
    case .egress: return egressPacketFilterCount
    }
  }

  func evaluatePacketFilters(
    bytes: [UInt8], direction: PacketFilterDirection, flow: UInt64?
  ) -> PacketFilterOutcome {
    bytes.withPacketBytes {
      evaluatePacketFilters(bytes: $0, direction: direction, flow: flow)
    }
  }

  /// Evaluate one direction's chain over packet memory where it lies. The
  /// context remains synchronous with that memory; no packet copy is made
  /// merely to run pass/drop/mark probes (decision NET-186).
  func evaluatePacketFilters(
    bytes: PacketBytes, direction: PacketFilterDirection, flow: UInt64?
  ) -> PacketFilterOutcome {
    guard packetFilterCount(direction) != 0 else { return .pass(mark: 0) }
    // Egress transports already paid for their exact 5-tuple queue identity;
    // do not hash the packet again merely to expose the same scalar context.
    // Ingress has no upstream identity, so its first hook hit derives it here.
    let facts = packetFilterFacts(bytes, includeFlow: flow == nil)
    let context = PacketFilterContext(
      interface: interface, direction: direction, bytes: bytes,
      transportProtocol: facts.transportProtocol, flow: flow ?? facts.flow)
    var outcome = PacketFilterOutcome.pass(mark: 0)
    packetFilterAttachments.forEach { attachment in
      guard attachment.direction == direction else { return true }
      switch attachment.handler(context) {
      case .pass:
        return true
      case .drop:
        outcome = .drop
        return false
      case .redirect(let endpoint):
        outcome = .redirect(endpoint)
        return false
      case .mark(let mark):
        packetMarkSink?(context, mark)
        outcome = .pass(mark: mark)
        return false
      }
    }
    return outcome
  }

  private func withPacketMark(_ egress: NetEgress, _ mark: UInt64) -> NetEgress {
    guard mark != egress.packetMark else { return egress }
    return NetEgress(
      connection: egress.connection, bytes: egress.bytes, notBefore: egress.notBefore,
      flow: egress.flow, background: egress.background,
      tcpSegmentSize: egress.tcpSegmentSize, packetMark: mark,
      payloadReference: egress.payloadReference,
      referenceChecksumPartial: egress.referenceChecksumPartial,
      udpChecksumPartial: egress.udpChecksumPartial)
  }

  /// Capture one packet into a live tunnel endpoint, where it lies. This is
  /// the shared mechanism for destination-prefix VPN selection and
  /// packet-filter redirect verdicts: bounded atomic handoff, checksum-seed
  /// completion, TSO expansion and pacing/QoS metadata preservation are
  /// inseparable. Ordinary packets enter the fixed tunnel ring directly. A
  /// TCP segmentation superframe is expanded one
  /// segment at a time through the worker's fixed scratch (decision NET-188):
  /// segment count, wire-byte cost and scratch fit are all proved before the
  /// first enqueue, preserving the expansion's all-or-none admission without
  /// materializing an array of packets.
  private func capturePacketInTunnel(
    _ packet: PacketBytes, facts: TunnelPacketFacts, udpChecksumPartial: Bool,
    koid: UInt64, checksumSeed: Bool
  ) -> TunnelCaptureResult {
    guard tunnelObjects.contains(koid) else { return .unavailable }
    let filtered = endpointFilterAttachments.count(for: koid) != 0

    if facts.tcpSegmentSize == 0 {
      guard tunnelObjects.withTunnel(koid, { $0.admits(packets: 1, bytes: packet.count) }) == true
      else { return .backpressure }
      if !filtered || endpointFilterAdmits(koid, packet, flow: facts.flow) {
        guard
          tunnelObjects.withTunnel(koid, {
            $0.enqueue(
              packet, facts: facts,
              finishTcpChecksum: checksumSeed && pump.tcpChecksumOffload,
              finishUdpChecksum: checksumSeed && pump.udpChecksumOffload && udpChecksumPartial)
          }) == true
        else { return .backpressure }
      }
      markSignalDirty(koid)
      return .captured
    }

    // Tunnel endpoints consume real inner IP packets, not a link-layer
    // pre-segmentation representation. Expand the superframe here and accept
    // the expansion atomically; if the endpoint queue cannot hold every
    // segment, the connection remains retryable exactly as though the
    // physical interface had declined the original frame.
    let segmentSize = Int(facts.tcpSegmentSize)
    guard let segments = tcpSoftwareSegmentCount(packet, segmentSize: segmentSize),
      let wireBytes = tcpSegmentationWireBytes(packet, segmentSize: segmentSize),
      let scratchBytes = tcpSoftwareSegmentationScratchBytes(packet, segmentSize: segmentSize),
      scratchBytes <= tunnelSegmentationStore.packet.count,
      tunnelObjects.withTunnel(koid, { $0.admits(packets: segments, bytes: wireBytes) }) == true
    else { return .backpressure }

    var segmentFacts = facts
    segmentFacts.tcpSegmentSize = 0
    var index = 0
    while index < segments {
      var writer = PacketWriter(tunnelSegmentationStore.packet)
      // Scratch and packet shape were proved before admission, and no other
      // work runs inside this serialized capture, so the same writer cannot
      // fail here. Keeping the proof upfront is what makes the expansion
      // atomic rather than committing a prefix of its segments.
      guard writeTcpSoftwareSegment(packet, segmentSize: segmentSize, index: index, to: &writer)
      else { preconditionFailure() }
      let expanded = writer.written
      if !filtered || endpointFilterAdmits(koid, expanded, flow: facts.flow) {
        // `admits(packets:bytes:)` proved the entire expansion before the
        // first segment was committed, and capture is serialized with every
        // other tunnel-ring mutation. An enqueue failure here would mean
        // that proof and the ring no longer agree; returning after a prefix
        // would silently violate atomic capture.
        precondition(
          tunnelObjects.withTunnel(koid, {
            $0.enqueue(
              expanded, facts: segmentFacts,
              finishUdpChecksum: checksumSeed && pump.udpChecksumOffload && udpChecksumPartial)
          }) == true)
      }
      index += 1
    }
    markSignalDirty(koid)
    return .captured
  }

  private func captureInTunnel(
    _ egress: NetEgress, koid: UInt64, checksumSeed: Bool
  ) -> TunnelCaptureResult {
    // A tunnel takes whole contiguous inner packets. Referenced payload is
    // materialized before capture; if a caller reaches here with one anyway,
    // treating it as backpressure preserves the former ring refusal exactly.
    guard egress.payloadReference == nil else { return .backpressure }
    let facts = TunnelPacketFacts(
      connection: egress.connection, notBefore: egress.notBefore, flow: egress.flow,
      background: egress.background, tcpSegmentSize: egress.tcpSegmentSize,
      packetMark: egress.packetMark)
    return egress.bytes.withPacketBytes {
      capturePacketInTunnel(
        $0, facts: facts, udpChecksumPartial: egress.udpChecksumPartial,
        koid: koid, checksumSeed: checksumSeed)
    }
  }

  /// Ingress hook application. True means ordinary input continues. False
  /// means the hook consumed the interface unit — either intentional filter
  /// loss or a redirect into a tunnel endpoint. Redirect handoff fullness is
  /// loss on ingress because there is no transport publication to retry.
  private func ingressPacketFilterAdmits(_ frame: [UInt8], at now: UInt64) -> Bool {
    frame.withPacketBytes { ingressPacketFilterAdmits($0, at: now) }
  }

  /// Ingress hook application over packet memory where it lies. Pass, drop,
  /// mark and redirect verdicts never render a hosted packet; redirect hands
  /// the synchronous frame straight to the fixed tunnel ring (decision
  /// NET-188).
  private func ingressPacketFilterAdmits(_ frame: PacketBytes, at now: UInt64) -> Bool {
    guard ingressPacketFilterCount != 0 else { return true }
    switch evaluatePacketFilters(bytes: frame, direction: .ingress, flow: nil) {
    case .pass:
      return true
    case .drop:
      return false
    case .redirect(let endpoint):
      guard packetFilterRedirectEndpointValid(endpoint) else { return false }
      let facts = packetFilterFacts(frame)
      let redirected = TunnelPacketFacts(
        connection: 0, notBefore: now, flow: facts.flow == 0 ? 1 : facts.flow,
        background: false)
      _ = capturePacketInTunnel(
        frame, facts: redirected, udpChecksumPartial: false,
        koid: endpoint, checksumSeed: false)
      return false
    }
  }

  /// The unspecified address of either IP family is a wildcard binding,
  /// never a wire source. Keep this width-agnostic: family validation is
  /// the caller's tuple validation.
  static func isUnspecifiedAddress(_ address: [UInt8]) -> Bool {
    !address.isEmpty && address.allSatisfy { $0 == 0 }
  }

  private static func isLoopback(_ address: NetAddress) -> Bool {
    address.isV6 ? address.isLoopbackV6 : address.high >> 56 == 127
  }

  private static func isLinkLocal(_ address: NetAddress) -> Bool {
    address.isV6 ? address.isLinkLocalV6 : address.high >> 48 == 0xa9fe
  }

  /// Choose the interface source for a fixed remote identity. This is
  /// deliberately the small correct portion of source selection that
  /// belongs in the per-interface worker: exact loopback first, link-local
  /// for link-local traffic, then a preferred non-link-local unicast, with
  /// valid lifetime and preferred lifetime enforced. IPv6 temporary
  /// addresses keep RFC 8981 preference, while stable ordinary candidates
  /// use RFC 6724 rule 8's longest matching prefix capped by the
  /// candidate's own prefix. Multi-interface policy and RFC 6724
  /// destination ordering remain network-service composition. The scan is
  /// fixed inventory in, fixed identity out (decision NET-176); hosted
  /// callers materialize bytes only at their own seam.
  public func sourceAddress(forRemote remote: NetAddress, at now: UInt64) -> NetAddress? {
    let family = remote.family
    var first: InterfaceAddress?
    var firstLoopback: InterfaceAddress?
    var firstLinkLocal: InterfaceAddress?
    var bestOrdinary: InterfaceAddress?
    var bestOrdinaryMatch = -1
    var firstTemporary: InterfaceAddress?
    var position = 0
    while position < interfaceAddresses.count {
      let candidate = interfaceAddresses[position]
      position += 1
      guard candidate.family == family, candidate.valid(at: now), candidate.preferred(at: now),
        !candidate.address.isUnspecified
      else { continue }
      if first == nil { first = candidate }
      let loopback = Self.isLoopback(candidate.address)
      let linkLocal = Self.isLinkLocal(candidate.address)
      if loopback, firstLoopback == nil { firstLoopback = candidate }
      if linkLocal, firstLinkLocal == nil { firstLinkLocal = candidate }
      guard !loopback, !linkLocal else { continue }
      let match =
        family == .v6
        ? min(
          candidate.address.commonV6PrefixLength(with: remote),
          Int(candidate.prefixLength))
        : 0
      if bestOrdinary == nil || match > bestOrdinaryMatch {
        bestOrdinary = candidate
        bestOrdinaryMatch = match
      }
      if family == .v6, candidate.temporary, firstTemporary == nil {
        firstTemporary = candidate
      }
    }
    guard first != nil else { return nil }
    if Self.isLoopback(remote), let loopback = firstLoopback { return loopback.address }
    if Self.isLinkLocal(remote), let linkLocal = firstLinkLocal { return linkLocal.address }
    // RFC 8981: a valid preferred temporary address is the ordinary
    // outgoing source before the stable address of the same scope. It does
    // not override exact loopback or link-local selection above.
    if let temporary = firstTemporary { return temporary.address }
    return bestOrdinary?.address ?? first?.address
  }

  /// Legacy hosted form of fixed interface source selection. Bytes that do
  /// not spell exactly one IP address have no source; valid input materializes
  /// only the selected identity back into hosted bytes.
  public func sourceAddress(forRemote remote: [UInt8], at now: UInt64) -> [UInt8]? {
    guard let fixedRemote = remote.withPacketBytes({ NetAddress($0) }) else { return nil }
    return sourceAddress(forRemote: fixedRemote, at: now)?.bytes
  }

  /// RFC 4443 §2.2 source selection for ICMPv6 errors originated by this
  /// interface, over fixed addresses (decision NET-192). A unicast
  /// destination that is still valid interface inventory is reused exactly;
  /// multicast, anycast-like or foreign destinations use the same
  /// composition-owned unicast selection as originated traffic.
  private func icmp6ErrorSource(
    replyDestination: NetAddress, originalDestination: NetAddress, at now: UInt64
  ) -> NetAddress? {
    guard replyDestination.isV6, originalDestination.isV6 else { return nil }
    var assigned = false
    var position = 0
    while position < interfaceAddresses.count {
      let address = interfaceAddresses[position]
      position += 1
      if address.family == .v6 && address.address == originalDestination && address.valid(at: now) {
        assigned = true
        break
      }
    }
    if assigned { return originalDestination }
    return sourceAddress(forRemote: replyDestination, at: now)
  }

  /// Legacy hosted form of fixed ICMPv6 error source selection. Bytes that
  /// do not spell exactly one IPv6 address have no source; valid input
  /// materializes only the selected identity back into hosted bytes.
  private func icmp6ErrorSource(
    replyDestination: [UInt8], originalDestination: [UInt8], at now: UInt64
  ) -> [UInt8]? {
    guard
      let replyFixed = replyDestination.withPacketBytes({ NetAddress($0) }),
      let originalFixed = originalDestination.withPacketBytes({ NetAddress($0) }),
      let selected = icmp6ErrorSource(
        replyDestination: replyFixed, originalDestination: originalFixed, at: now)
    else { return nil }
    return selected.bytes
  }

  /// Resolve the wire source for an endpoint whose binding may be wildcard.
  /// An explicit non-wildcard binding wins. Every wildcard or unbound output
  /// uses assigned interface inventory and fails closed when no usable source
  /// exists; a peer address is never wire source evidence. Directly constructed
  /// workers follow the same rule — composition installs inventory through
  /// updateInterfaceAddresses before making endpoints.
  private func wireSource(bound: [UInt8]?, remote: [UInt8], at now: UInt64) -> [UInt8]? {
    // A socket binding fixes the family even when its address is the
    // wildcard: a 0.0.0.0 bind must not admit an IPv6 connect.
    if let bound, bound.count != remote.count { return nil }
    if let bound, !Self.isUnspecifiedAddress(bound) { return bound }
    guard let fixedRemote = remote.withPacketBytes({ NetAddress($0) }) else { return nil }
    return sourceAddress(forRemote: fixedRemote, at: now)?.bytes
  }

  /// Normalize an endpoint-surface destination into its wire address. On a
  /// dual-stack IPv6 endpoint, and only there, ::ffff/96 means an IPv4 wire
  /// destination. Every other tuple remains family-exact.
  private func wireRemote(for koid: UInt64, surface remote: [UInt8]) -> [UInt8]? {
    guard let width = endpointAddressWidth(koid), remote.count == width else { return nil }
    if width == 16, endpointDualStack(koid), let mapped = ipv4MappedBytes(remote) { return mapped }
    return remote
  }

  /// Normalize a local binding for an already normalized wire remote. A
  /// dual-stack wildcard binding admits either family; a mapped binding is
  /// the corresponding IPv4 binding. Native IPv6 and IPv4 bindings never
  /// cross families.
  private func wireLocal(for koid: UInt64, surface bound: [UInt8]?, wireRemote remote: [UInt8])
    -> [UInt8]?
  {
    guard let bound else { return [UInt8](repeating: 0, count: remote.count) }
    // An exact IPv4-mapped binding is an IPv4-only tuple despite its IPv6
    // surface width. It must never become the source of a native IPv6 flow.
    if endpointDualStack(koid), bound.count == 16, ipv4MappedBytes(bound) != nil,
      remote.count == 16
    {
      return nil
    }
    if bound.count == remote.count { return bound }
    guard endpointDualStack(koid), bound.count == 16, remote.count == 4 else { return nil }
    if Self.isUnspecifiedAddress(bound) { return [UInt8](repeating: 0, count: 4) }
    return ipv4MappedBytes(bound)
  }

  /// Resolve the wire source for an endpoint, applying the dual-stack
  /// normalization above before the ordinary inventory rule.
  private func endpointWireSource(
    _ koid: UInt64, bound: [UInt8]?, wireRemote remote: [UInt8], at now: UInt64
  ) -> [UInt8]? {
    guard let local = wireLocal(for: koid, surface: bound, wireRemote: remote) else { return nil }
    return wireSource(bound: local, remote: remote, at: now)
  }

  /// IPv4 wire tuple shadowed by an IPv6 dual-stack local binding. Only a
  /// wildcard or explicitly mapped binding captures IPv4; native IPv6 never
  /// aliases into IPv4 ownership.
  private func dualStackShadowLocal(_ koid: UInt64, local: [UInt8]) -> [UInt8]? {
    guard endpointDualStack(koid), local.count == 16 else { return nil }
    if Self.isUnspecifiedAddress(local) { return [UInt8](repeating: 0, count: 4) }
    return ipv4MappedBytes(local)
  }

  /// Scalar fixed-memory form of one IPv4 shadow claim. `local` comes only
  /// from `dualStackShadowLocal`, whose result is exactly the wire width.
  private static func shadowPortClaim(local: [UInt8], port: UInt16) -> EndpointShadowPortClaim {
    precondition(local.count == 4)
    let address = UInt32(local[0]) << 24 | UInt32(local[1]) << 16
      | UInt32(local[2]) << 8 | UInt32(local[3])
    return EndpointShadowPortClaim(address: address, port: port)
  }

  /// Wire bytes of a scalar shadow claim, rendered only where a hosted
  /// boundary still consumes arrays.
  private static func shadowClaimBytes(_ address: UInt32) -> [UInt8] {
    [
      UInt8(truncatingIfNeeded: address >> 24), UInt8(truncatingIfNeeded: address >> 16),
      UInt8(truncatingIfNeeded: address >> 8), UInt8(truncatingIfNeeded: address),
    ]
  }

  /// Scalar fixed-memory form of one IPv4 or IPv6 local tuple. Bytes are
  /// network order packed most-significant byte first, with IPv4 occupying
  /// the first four byte lanes exactly as `EndpointTupleClaim` requires.
  private static func tupleClaim(local: [UInt8], port: UInt16) -> EndpointTupleClaim? {
    guard local.count == 4 || local.count == 16 else { return nil }
    var high: UInt64 = 0
    var low: UInt64 = 0
    for (index, byte) in local.enumerated() {
      let shift = UInt64(56 - (index % 8) * 8)
      if index < 8 {
        high |= UInt64(byte) << shift
      } else {
        low |= UInt64(byte) << shift
      }
    }
    return EndpointTupleClaim(
      high: high, low: low, width: UInt8(local.count), port: port)
  }

  /// Network-order bytes of a scalar tuple claim. This rendering is for the
  /// hosted endpoint and packet surfaces; ownership comparisons inside the
  /// worker use the scalar claim itself.
  private static func tupleClaimBytes(_ claim: EndpointTupleClaim) -> [UInt8] {
    var bytes: [UInt8] = []
    for index in 0..<Int(claim.width) {
      let word = index < 8 ? claim.high : claim.low
      let shift = UInt64(56 - (index % 8) * 8)
      bytes.append(UInt8(truncatingIfNeeded: word >> shift))
    }
    return bytes
  }

  /// The hosted byte-array rendering of an endpoint's scalar primary tuple.
  private func boundTupleFacts(_ koid: UInt64) -> (local: [UInt8], port: UInt16)? {
    guard let claim = boundTuples.claim(of: koid) else { return nil }
    return (Self.tupleClaimBytes(claim), claim.port)
  }

  /// Endpoint-surface spelling of a wire tuple. IPv4 tuples owned by a
  /// dual-stack IPv6 endpoint are ::ffff/96 addresses; every other tuple is
  /// already in the endpoint family's spelling.
  private func surfaceAddress(_ wire: [UInt8], for koid: UInt64) -> [UInt8] {
    wire.count == 4 && endpointDualStack(koid) ? ipv4MappedAddress(wire) : wire
  }

  /// Public endpoint-boundary mapping used by syscall serialization. Wire
  /// packets remain family-exact inside the stack; only user-visible
  /// NetAddress structures gain the IPv4-mapped spelling.
  public func surfaceNetAddress(_ wire: [UInt8], for koid: UInt64) -> [UInt8] {
    surfaceAddress(wire, for: koid)
  }

  // MARK: - submission seam (syscall-handler side)

  /// Bind a freshly created endpoint object. False when the koid is
  /// already bound — object identity is unique by construction, so a
  /// collision means a kernel object-table bug, not user error.
  /// §15.2 family/protocol declared at endpointCreate. Defaults keep the
  /// pre-topic surface source-compatible; the provider always passes them.
  /// dualStack is meaningful only for IPv6 TCP/UDP endpoints: IPv4-mapped
  /// surface addresses are normalized to IPv4 wire tuples inside the stack.
  /// Owner of fixed endpoint metadata memory. The table stores creation
  /// family/protocol/dual-stack identity and the pre-bind IpV6Only override.
  private let endpointMetadataStore: EndpointMetadataStore
  private let endpointMetadata: EndpointMetadataTable
  /// Owner of fixed small-option memory (decisions NET-143 and NET-146).
  /// One exact-key record carries every bounded option fact of an endpoint;
  /// hosted composition retains only the measured words.
  private let endpointOptionStateStore: EndpointOptionStateStore
  private let endpointOptionStates: EndpointOptionStateTable
  /// Owner of fixed endpoint-local memory (decision NET-148). One exact-key
  /// record carries Background attribution, read shutdown and readiness
  /// render state without a dictionary or set per fact.
  private let endpointLocalStateStore: EndpointLocalStateStore
  private let endpointLocalStates: EndpointLocalStateTable
  /// Owner of the ordered readiness-invalidation queue. A dirty endpoint is
  /// present exactly once however often input, timers or operations invalidate
  /// it before the serialized rendering pass drains the queue.
  private let endpointSignalDirtyStore: EndpointSignalDirtyStore
  private let endpointSignalDirty: EndpointSignalDirtyTable

  /// Whether the endpoint's traffic carries the `Background` mark.
  public func endpointIsBackground(_ koid: UInt64) -> Bool {
    endpointLocalState(koid).background
  }

  /// `background` is whether the creating thread's QoS class is
  /// `Background` (§21.5); the endpoint keeps it for its lifetime.
  @discardableResult
  public func createEndpoint(
    koid: UInt64, family: UInt32 = 0, proto: UInt32 = 0, dualStack: Bool = false,
    application: UInt64 = 0, background: Bool = false
  ) -> Bool {
    guard endpoints[koid] == nil, endpoints.canInsert(koid),
      endpoints.set(.unbound, for: koid)
    else { return false }
    guard applicationPolicy.attribute(koid, to: application) else {
      endpoints[koid] = nil
      return false
    }
    if background { mutateEndpointLocalState(koid) { $0.background = true } }
    endpointMetadata[koid] = EndpointMetadata(
      family: family, proto: proto, dualStack: family == 1 && proto <= 1 && dualStack)
    markSignalDirty(koid)
    return true
  }

  /// Whether this endpoint accepts IPv4-mapped IPv6 tuples. The creation
  /// flag or an explicit pre-bind IpV6Only(false) enables it; an explicit
  /// IpV6Only(true) disables it. IPv4 endpoints never widen.
  public func endpointDualStack(_ koid: UInt64) -> Bool {
    guard let meta = endpointMetadata[koid], meta.family == 1, meta.proto <= 1 else { return false }
    if let only = meta.ipV6OnlyOverride { return !only }
    return meta.dualStack
  }

  /// §15.2 IpV6Only is pre-bind listener/connect state. Mutating it after a
  /// tuple exists would silently change ownership of already-admitted traffic.
  @discardableResult
  public func setIpV6Only(_ koid: UInt64, _ only: Bool) -> EndpointError? {
    guard let meta = endpointMetadata[koid] else { return .unknownEndpoint }
    guard meta.family == 1, meta.proto <= 1 else { return .invalidTuple }
    guard case .unbound? = endpoints[koid] else { return .wrongState }
    guard endpointMetadata.setIpV6OnlyOverride(only, for: koid) else { return .unknownEndpoint }
    return nil
  }

  /// Readback follows the effective dual-stack state, inverted into the
  /// option's positive-only spelling.
  public func ipV6Only(_ koid: UInt64) -> Bool? {
    guard endpointMetadata[koid]?.family == 1 else { return nil }
    return !endpointDualStack(koid)
  }

  /// §15.2 family the endpoint was created with. Accepted children inherit
  /// their listener's family even when their wire peer is merely evidence of
  /// that family's address shape; family is object identity, not inference.
  public func endpointFamily(_ koid: UInt64) -> UInt32? {
    endpointMetadata[koid]?.family
  }

  /// §15.2 protocol the endpoint was created with — bind branches on it.
  public func endpointProtocol(_ koid: UInt64) -> UInt32? {
    endpointMetadata[koid]?.proto
  }

  /// Complete small-option state of one endpoint, with absence spelled as
  /// the all-default value. Fixed-memory records are canonical: a mutation
  /// back to every default removes the record instead of retaining evidence
  /// that can never affect behavior.
  private func endpointOptions(_ koid: UInt64) -> EndpointOptionState {
    endpointOptionStates[koid] ?? EndpointOptionState()
  }

  private func replaceEndpointOptions(_ state: EndpointOptionState, for koid: UInt64) {
    endpointOptionStates[koid] = state.isEmpty ? nil : state
  }

  private func mutateEndpointOptions(_ koid: UInt64, _ body: (inout EndpointOptionState) -> Void) {
    var state = endpointOptions(koid)
    body(&state)
    replaceEndpointOptions(state, for: koid)
  }

  /// Complete worker-local state of one endpoint, with absence spelled as
  /// the all-default value. As with options, the fixed record is canonical:
  /// returning every fact to its default releases the record.
  private func endpointLocalState(_ koid: UInt64) -> EndpointLocalState {
    endpointLocalStates[koid] ?? EndpointLocalState()
  }

  private func replaceEndpointLocalState(_ state: EndpointLocalState, for koid: UInt64) {
    endpointLocalStates[koid] = state.isEmpty ? nil : state
  }

  private func mutateEndpointLocalState(_ koid: UInt64, _ body: (inout EndpointLocalState) -> Void) {
    var state = endpointLocalState(koid)
    body(&state)
    replaceEndpointLocalState(state, for: koid)
  }

  // MARK: - VPN tunnel endpoints (Tarwin §21.3.3)

  /// Turn a freshly created endpoint object into a tunnel endpoint. The
  /// object remains identity-only here: the network service's ring wiring
  /// drains with drainTunnel and injects with injectTunnel. VPN authority is
  /// checked at activation and configuration because object rights alone do
  /// not imply permission to capture network traffic.
  @discardableResult
  public func activateTunnelEndpoint(
    koid: UInt64, entitlements: UInt64, packetLimit: Int = 256, byteLimit: Int = 1 << 20
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard entitlements & Self.networkVpn != 0 else { return .denied }
    guard case .unbound? = endpoints[koid] else { return .wrongState }
    guard packetLimit > 0, packetLimit <= TunnelRing.packetBound,
      byteLimit > 0, byteLimit <= TunnelRing.byteBound
    else { return .invalidTuple }
    // Ring memory is the worker generation's explicit fixed geometry. A
    // request beyond that geometry is honest memory exhaustion even when
    // the mechanism's hard bounds would admit it.
    guard packetLimit <= tunnelSlotPacketLimit, byteLimit <= tunnelSlotByteLimit
    else { return .tableFull }
    if tunnelObjects.isEmpty {
      // No tunnel, so no route: key the selection index afresh without
      // replacing its fixed memory.
      func word() -> UInt64 { UInt64(entropy().0) << 32 | UInt64(entropy().0) }
      precondition(tunnelRoutes.rekey(key: (word(), word())))
    }
    endpoints[koid] = .tunnel
    guard tunnelObjects.insert(koid, packetLimit: packetLimit, byteLimit: byteLimit) else {
      endpoints[koid] = .unbound
      return .tableFull
    }
    markSignalDirty(koid)
    return nil
  }

  /// Atomically replace the destination-prefix set this tunnel captures.
  /// No route mutation is partial: either the complete policy generation
  /// installed or the old one stayed. invalidTuple is malformed policy
  /// (including more routes than one tunnel may hold or a conflicting
  /// prefix); tableFull is fixed worker route-memory exhaustion.
  @discardableResult
  public func configureTunnel(
    koid: UInt64, routes: [NetworkTunnelRoute], entitlements: UInt64
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard entitlements & Self.networkVpn != 0 else { return .denied }
    guard case .tunnel? = endpoints[koid], tunnelObjects.contains(koid) else { return .wrongState }
    let plain = routes.map(\.route)
    switch plain.withUnsafeBufferPointer({ tunnelRoutes.replace(tunnel: koid, routes: $0) }) {
    case .replaced: return nil
    case .refused: return .invalidTuple
    case .full: return .tableFull
    }
  }

  /// Withdraw all of a tunnel's routes without destroying its queued
  /// packets. This is the network service's explicit policy-update operation;
  /// teardown of the endpoint itself removes both routes and queue.
  @discardableResult
  public func clearTunnelRoutes(koid: UInt64, entitlements: UInt64) -> EndpointError? {
    guard entitlements & Self.networkVpn != 0 else { return .denied }
    guard case .tunnel? = endpoints[koid] else { return .wrongState }
    tunnelRoutes.remove(tunnel: koid)
    return nil
  }

  /// Oldest selected inner packets for the application's tunnel ring. Nil
  /// means the koid is not a live tunnel endpoint. The returned NetEgress
  /// values preserve departure time, flow identity and background marking —
  /// ring serialization must not discard that scheduling metadata.
  public func drainTunnel(koid: UInt64, maxPackets: Int) -> [NetEgress]? {
    guard case .tunnel? = endpoints[koid],
      let out = tunnelObjects.withTunnel(koid, { $0.drain(maxPackets: maxPackets) })
    else { return nil }
    markSignalDirty(koid)
    return out
  }

  /// Accept one decapsulated inner packet from the VPN application into the
  /// same ingress pipeline as driver input. False means this is not a tunnel
  /// endpoint or the frame cannot enter the interface's RSS shape; malformed
  /// IP bytes still receive the ordinary input chain's validation and drop
  /// rules rather than a second, divergent validator here.
  @discardableResult
  public func injectTunnel(koid: UInt64, frame: [UInt8]) -> Bool {
    guard case .tunnel? = endpoints[koid],
      tunnelObjects.withTunnel(koid, { $0.reserveInjection(bytes: frame.count) }) == true
    else { return false }
    // Queue zero is always inside the registered shape: tunnel injection is
    // software input, and RSS reclassification chooses the logical lane.
    guard deliver(frame, queue: 0, tunnelSource: koid) else {
      _ = tunnelObjects.withTunnel(koid) { $0.cancelInjection(bytes: frame.count) }
      return false
    }
    markSignalDirty(koid)
    return true
  }

  public func tunnelSnapshot(_ koid: UInt64)
    -> (queuedPackets: Int, queuedBytes: Int, routes: Int, sentBytes: UInt64, receivedBytes: UInt64)?
  {
    guard case .tunnel? = endpoints[koid] else { return nil }
    return tunnelObjects.withTunnel(koid) { tunnel in
      (tunnel.queuedPackets, tunnel.queuedBytes, tunnelRoutes.routeCount(for: koid),
        tunnel.sentBytes, tunnel.receivedBytes)
    }
  }

  /// Whether the endpoint's read side is shut. Read shutdown is purely
  /// local — TCP carries no read-shutdown wire signal.
  public func endpointReadShut(_ koid: UInt64) -> Bool {
    endpointLocalState(koid).readShut
  }

  /// Mark the endpoint's read side shut (endpointShutdown how=Read).
  /// Pending and future receives observe end-of-stream.
  public func shutRead(_ koid: UInt64) {
    mutateEndpointLocalState(koid) { $0.readShut = true }
    markSignalDirty(koid)
  }

  /// Exact fixed worker storage assigned to one bound endpoint object: the
  /// binding-table entry key and payload plus the creation-metadata entry.
  /// Stream bindings also occupy one connection→endpoint reverse-index entry.
  /// Read-shut and linger memberships are edge-state additions present only
  /// in those states, so they enter the exact bytes only when occupied.
  /// Pump-side protocol state (connections, listeners, mailboxes and their
  /// traffic-driven buffers) is dynamic memory outside this fixed-record
  /// audit.
  public static func endpointRecordBytes(readShut: Bool, linger: Bool, stream: Bool = false) -> UInt64 {
    var bytes = UInt64(
      MemoryLayout<UInt64>.stride + MemoryLayout<Binding>.stride
        + MemoryLayout<UInt64>.stride + MemoryLayout<(family: UInt32, proto: UInt32)>.stride)
    if stream { bytes += UInt64(MemoryLayout<UInt64>.stride * 2) }
    if readShut { bytes += UInt64(MemoryLayout<UInt64>.stride) }
    if linger { bytes += UInt64(MemoryLayout<UInt64>.stride) }
    return bytes
  }

  /// Visit every live endpoint binding exactly once for memory-ownership
  /// audit, yielding the object koid and its exact worker record bytes.
  /// Occupancy lasts from endpointCreate until object destruction removes
  /// the binding, regardless of bind, connect or shutdown state.
  public func forEachEndpointRecord(_ body: (UInt64, UInt64) -> Void) {
    endpoints.forEach { koid, binding in
      let stream: Bool
      if case .stream = binding { stream = true } else { stream = false }
      body(
        koid,
        Self.endpointRecordBytes(
          readShut: endpointLocalState(koid).readShut,
          linger: endpointOptions(koid).lingerSeconds != nil,
          stream: stream))
    }
  }

  /// Drop the binding when the endpoint object is destroyed. §2.4: its
  /// in-flight operations complete with Cancelled — the cancel hook posts
  /// exactly that completion, once per operation. Object destruction is the
  /// endpoint close: datagram mailboxes and listeners die with the object,
  /// while streams enter endpoint-independent close so accepted bytes can
  /// drain under TCP's normal timers.
  public func destroyEndpoint(koid: UInt64) {
    removeEndpointFilters(of: koid)
    adoptSession(for: koid)
    let binding = endpoints[koid]
    let linger = endpointOptions(koid).lingerSeconds ?? 0
    let application = applicationPolicy.application(of: koid) ?? 0
    switch binding {
    case .stream(let connection, let session)?:
      let deadline = linger == 0 ? 0 : clock &+ UInt64(linger) &* 1_000_000_000
      if let session {
        if pump.finishSession(session) {
          _ = pump.serviceSession(session, at: clock, publish: { self.publishEgress($0) })
        }
        withSessionConnectionSnapshot(session) { subflow in
          trackClosing(subflow, deadline: deadline, application: application, session: session)
        }
      } else {
        _ = pump.closeGracefully(connection, at: clock, publish: { self.publishEgress($0) })
        trackClosing(connection, deadline: deadline, application: application)
      }
    case .listener(let listener)?:
      abortUnaccepted(listener: listener)
      pump.removeListener(listener)
      if let alternate = listenerAlternates[listener] {
        listenerAlternates[listener] = nil
        pump.removeListener(alternate)
        canonicalListeners[alternate] = nil
        listenerEndpointById[alternate] = nil
      }
    case .datagram?:
      pump.leaveAllGroups(
        koid, interface: UInt64(interface), at: clock, publish: { self.publishEgress($0) })
      pumpMailbox(koid)?.close()
      pump.removeMailbox(koid)
    case .raw?:
      pump.rawMailbox(koid)?.close()
      pump.removeRawMailbox(koid)
    case .tunnel?:
      _ = tunnelObjects.remove(koid)
      tunnelRoutes.remove(tunnel: koid)
    case .unbound?, .none:
      break
    }
    if case .stream(let connection, let session)? = binding {
      streamEndpointByConnection[connection] = nil
      if let session { streamEndpointBySession[session] = nil }
    }
    if case .listener(let listener)? = binding {
      listenerEndpointById[listener] = nil
    }
    _ = endpointSignalDirty.remove(koid)
    endpoints[koid] = nil
    endpointMetadata[koid] = nil
    applicationPolicy.forget(koid)
    if let tuple = boundTuples.take(koid) {
      unclaimPort(koid, claim: tuple)
    }
    if let shadow = shadowPortClaims.take(koid) {
      unclaimPort(koid, local: Self.shadowClaimBytes(shadow.address), port: shadow.port)
    }
    endpointLocalStates[koid] = nil
    endpointOptionStates[koid] = nil
    _ = portOwnership.setReuse(koid, false)
    cancelOperations(endpoint: koid)
  }

  /// Complete every in-flight operation of one endpoint object Cancelled.
  private func cancelOperations(endpoint koid: UInt64) {
    operationStore.table.cancel { $0.endpoint == koid }
  }

  /// Complete the in-flight operations of every endpoint attributed to one
  /// application Cancelled in one pass over the operation list. Attribution
  /// lookup is exact, so denial cost does not grow with unrelated endpoints.
  func cancelOperations(application: UInt64) {
    operationStore.table.cancel { operation in
      guard let endpoint = operation.endpoint else { return false }
      return applicationPolicy.application(of: endpoint) == application
    }
  }

  /// Run `body` over a fixed snapshot of one session's subflow connections.
  /// Lifecycle bodies may remove the connections they receive, so they must
  /// not iterate the session binding list itself. The snapshot is drained
  /// completely before the helper returns, keeping the scratch empty for the
  /// next serialized operation.
  private func withSessionConnectionSnapshot(_ session: UInt64, _ body: (UInt64) -> Void) {
    precondition(sessionConnectionSnapshot.isEmpty)
    guard pump.copySessionConnections(session, into: sessionConnectionSnapshot) else { return }
    while let connection = sessionConnectionSnapshot.popFirst() { body(connection) }
  }

  private func trackClosing(_ connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64 = 0) {
    // Exact connection geometry makes refusal impossible: one live
    // connection owns at most one orphan record, and retracking replaces it.
    guard closingStreams.track(connection: connection, deadline: deadline, application: application, session: session)
    else { preconditionFailure() }
  }

  private func forgetClosing(_ connection: UInt64) {
    closingStreams.forget(connection)
  }

  /// Remove a stream's transport state without emitting anything.
  private func silence(connection: UInt64, session: UInt64?) {
    if let session {
      withSessionConnectionSnapshot(session) { subflow in pump.remove(subflow) }
      pump.removeSession(session)
    }
    pump.remove(connection)
  }

  /// §21.3 rule 2 denial applied to one endpoint object: its transport
  /// state leaves the pump without a FIN, RST or membership report, since
  /// the application may no longer put a packet on this interface. The
  /// object keeps its identity and port claims until it is destroyed.
  func revokeEndpoint(_ koid: UInt64) {
    adoptSession(for: koid)
    switch endpoints[koid] {
    case .stream(let connection, let session)?:
      silence(connection: connection, session: session)
    case .listener(let listener)?:
      // Streams promoted but not yet accepted belong to the same
      // application: they go with the listener.
      withListenerAcceptSnapshot(listener) { connection in
        // Automatic multipath adoption can precede accept. Silence the
        // whole session shape, not merely the primary subflow the promotion
        // names, or a denied application would leave joined transport state
        // in the pump.
        silence(connection: connection, session: pump.sessionFor(connection: connection))
      }
      pump.removeListener(listener)
      if let alternate = listenerAlternates[listener] {
        listenerAlternates[listener] = nil
        pump.removeListener(alternate)
        canonicalListeners[alternate] = nil
        listenerEndpointById[alternate] = nil
      }
    case .datagram?:
      pump.leaveAllGroups(koid, interface: UInt64(interface), at: clock, publish: nil)
      pumpMailbox(koid)?.close()
      pump.removeMailbox(koid)
    case .raw?:
      pump.rawMailbox(koid)?.close()
      pump.removeRawMailbox(koid)
    case .tunnel?:
      _ = tunnelObjects.remove(koid)
      tunnelRoutes.remove(tunnel: koid)
    case .unbound?:
      break
    case .none:
      return
    }
    rebind(koid, to: .unbound)
    applicationPolicy.revoke(koid)
    markSignalDirty(koid)
  }

  /// Silence the endpoint-independent closing streams of one application.
  /// The reverse lookup is a bounded scan of the fixed tracking table
  /// rather than a second growing index; denial is never the hot path.
  func revokeClosingStreams(application: UInt64) {
    precondition(closingSnapshot.isEmpty)
    closingStreams.forEach { connection, deadline, application, session in
      guard closingSnapshot.append(
        connection: connection, deadline: deadline, application: application, session: session)
      else { preconditionFailure() }
    }
    while let entry = closingSnapshot.popFirst() {
      guard entry.application == application else { continue }
      let recordedSession: UInt64? = entry.session == 0 ? nil : entry.session
      if let session = pump.sessionFor(connection: entry.connection) ?? recordedSession {
        // A closing multipath orphan still owns session state, and a JOIN
        // completed after its endpoint died can have added a subflow after
        // the closing snapshot was taken. Denial silences the whole shape;
        // records for subflows already in this pass are forgotten again
        // harmlessly when their turn arrives.
        withSessionConnectionSnapshot(session) { subflow in
          pump.remove(subflow)
          forgetClosing(subflow)
        }
        pump.removeSession(session)
      }
      // The session shape can already have been reclaimed when this orphan
      // was its last detached subflow. Removal is idempotent, so the denial
      // still retires the connection itself in that case.
      pump.remove(entry.connection)
      forgetClosing(entry.connection)
    }
  }

  /// §2.4 Port.cancel(port, key): every in-flight operation submitted
  /// against that port with that key cancels, completing Cancelled. The
  /// port-ring integration calls this when the cancel syscall arrives —
  /// matching is exact on both fields.
  @discardableResult
  public func cancelOperations(port: UInt64, key: UInt64) -> Int {
    operationStore.table.cancel { $0.port == port && $0.key == key }
  }

  /// Current binding of one endpoint object.
  public func binding(of koid: UInt64) -> Binding? { endpoints[koid] }

  /// Rebind — state transitions are worker-internal; the seam exposes this
  /// for the syscall surface slices that implement them.
  func rebind(_ koid: UInt64, to binding: Binding) {
    if case .stream(let old, let oldSession)? = endpoints[koid] {
      streamEndpointByConnection[old] = nil
      if let oldSession { streamEndpointBySession[oldSession] = nil }
    }
    if case .listener(let old)? = endpoints[koid] {
      listenerEndpointById[old] = nil
    }
    endpoints[koid] = binding
    let background = endpointLocalState(koid).background
    if case .stream(let connection, let session) = binding {
      streamEndpointByConnection[connection] = koid
      if let session { streamEndpointBySession[session] = koid }
      pump.setBackground(connection, background)
    }
    if case .listener(let listener) = binding {
      listenerEndpointById[listener] = koid
      pump.setBackground(listener, background)
      if let shadow = listenerAlternates[listener] { pump.setBackground(shadow, background) }
    }
    markSignalDirty(koid)
  }

  /// Bind a freshly minted accepted-stream object to its promoted
  /// connection — the accept completion path of WORKER.md §2.2. Listener
  /// buffer options are endpoint-template state: the accepted child inherits
  /// them once, while later mutation of either object stays independent.
  public func rebindStream(_ koid: UInt64, connection: UInt64, inheritingFrom listener: UInt64? = nil) {
    if let listener {
      // An accepted stream belongs to the application that listened.
      if let application = applicationPolicy.application(of: listener) {
        _ = applicationPolicy.attribute(koid, to: application)
      }
      // It was established, and has been sending, under the listener's
      // QoS (§21.5); the accepted object continues it (decision NET-044).
      let listenerBackground = endpointLocalState(listener).background
      mutateEndpointLocalState(koid) { $0.background = listenerBackground }
      let listenerOptions = endpointOptions(listener)
      mutateEndpointOptions(koid) { state in
        if let receive = listenerOptions.streamReceiveBuffer { state.streamReceiveBuffer = receive }
        if let send = listenerOptions.streamSendBuffer { state.streamSendBuffer = send }
      }
      if let send = listenerOptions.streamSendBuffer {
        _ = pump.withConnectionAccess(connection, { $0.setSendBufferLimit(Int(send)) })
      }
    }
    rebind(koid, to: .stream(connection: connection, session: nil))
    adoptSession(for: koid)
  }

  /// Submit one asynchronous operation. Polled once per pass in FIFO
  /// order until its closure reports completion.
  public func submit(_ operation: Operation) {
    operationStore.submit(operation)
  }

  /// Queue one ingress wire frame already held in memory — RX-ring delivery
  /// or tunnel injection both arrive here; the pass orders them. `queue` is
  /// the hardware ring that delivered the frame. False means the queue is
  /// not part of this interface's RSS shape, every fixed staging slot is
  /// occupied, or the frame exceeds the generation's staging extent, so the
  /// frame is not accepted into the input pipeline at all.
  ///
  /// `offloads`/`segmentSize` are the driver's receive-completion report,
  /// carried verbatim from the ring: a UDP segmentation bit means the frame
  /// is one coalesced train the pass must split before endpoint demux.
  @discardableResult
  public func deliver(
    _ frame: PacketBytes, queue: Int = 0, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnelSource: UInt64? = nil
  ) -> Bool {
    if case .staged = ingress.enqueue(
      frame, arrivalQueue: queue, offloads: offloads, segmentSize: segmentSize,
      tunnel: tunnelSource)
    { return true }
    return false
  }

  /// Hosted array form of fixed ingress admission. The array is only viewed;
  /// staging itself copies into the fixed slot it owns.
  @discardableResult
  public func deliver(
    _ frame: [UInt8], queue: Int = 0, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnelSource: UInt64? = nil
  ) -> Bool {
    frame.withPacketBytes {
      deliver(
        $0, queue: queue, offloads: offloads, segmentSize: segmentSize,
        tunnelSource: tunnelSource)
    }
  }

  /// Streams whose handshake completed and that no accept has taken — the
  /// accept queue of WORKER.md §3, filled by listener promotion inside
  /// inputWire/drainLoopback and keyed by canonical pump listener id.
  private var acceptQueue: AcceptQueue
  /// The accept queue oldest first. Diagnostic: linear in its length.
  var promotions: [(connection: UInt64, listener: UInt64)] { acceptQueue.ordered }

  /// Take the oldest promoted connection id for one pump listener — the
  /// accept-match of WORKER.md §3: an accept operation on an endpoint
  /// bound to that listener consumes only its own promotions.
  public func takePromotion(forListener listener: UInt64) -> UInt64? {
    guard let connection = acceptQueue.take(listener: listener) else { return nil }
    if let koid = listenerEndpointById[listener] { markSignalDirty(koid) }
    return connection
  }

  /// Oldest promoted connection regardless of listener.
  public func nextPromotion() -> UInt64? {
    guard let first = acceptQueue.take() else { return nil }
    if let koid = listenerEndpointById[first.listener] { markSignalDirty(koid) }
    return first.connection
  }

  /// Streams waiting for accept on one pump listener.
  public func pendingPromotions(forListener listener: UInt64) -> Int {
    acceptQueue.count(listener: canonicalListeners[listener] ?? listener)
  }

  /// True while the listener a completed handshake belongs to may queue
  /// one more stream for accept.
  private func acceptQueueHasRoom(_ listener: UInt64) -> Bool {
    let canonical = canonicalListeners[listener] ?? listener
    guard let backlog = pump.listenerBacklog(canonical) else { return true }
    return acceptQueue.count(listener: canonical) < backlog
  }

  func endpointExists(_ koid: UInt64) -> Bool { endpoints[koid] != nil }

  /// The endpoint object a delivery belongs to. A stream nobody accepted
  /// yet is still its listening endpoint's; a closing stream whose
  /// endpoint object is gone has none.
  func endpointOwning(_ delivery: EndpointDelivery) -> UInt64? {
    switch delivery {
    case .connection(let connection, let session):
      if let koid = streamEndpointByConnection[connection] { return koid }
      if let session, let koid = streamEndpointBySession[session] { return koid }
      return acceptQueue.listener(of: connection).flatMap { listenerEndpointById[$0] }
    case .listener(let listener):
      return listenerEndpointById[canonicalListeners[listener] ?? listener]
    case .datagram(let koid), .raw(let koid):
      return koid
    }
  }

  private func queuePromotion(connection: UInt64, listener: UInt64) {
    precondition(
      acceptQueue.append(
        connection: connection, listener: canonicalListeners[listener] ?? listener),
      "a promoted stream fits the connection-table-sized accept queue")
  }

  /// Move the listener's waiting promotions into fixed pass memory, then
  /// run `body` for each in accept order. Removing the whole pass-start set
  /// before transport teardown preserves the boundary exactly when reset
  /// publication or multipath cleanup mutates pump state.
  private func withListenerAcceptSnapshot(_ listener: UInt64, _ body: (UInt64) -> Void) {
    precondition(acceptSnapshot.isEmpty)
    while let connection = acceptQueue.take(listener: listener) {
      guard acceptSnapshot.append(connection) else { preconditionFailure() }
    }
    while let connection = acceptSnapshot.popFirst() { body(connection) }
  }

  /// A listener that goes away takes the streams nobody accepted with it:
  /// no accept can ever name them, so each is reset (one best-effort RST)
  /// and leaves the pump.
  private func abortUnaccepted(listener: UInt64) {
    withListenerAcceptSnapshot(listener) { connection in
      // A multipath-capable stream already has its session; the session
      // and any joined subflow end with it.
      let session = pump.sessionFor(connection: connection)
      if let session {
        withSessionConnectionSnapshot(session) { subflow in
          _ = pump.reset(subflow, at: clock, publish: { self.publishEgress($0) })
          pump.remove(subflow)
        }
      } else {
        _ = pump.reset(connection, at: clock, publish: { self.publishEgress($0) })
        pump.remove(connection)
      }
      if let session { pump.removeSession(session) }
      pump.remove(connection)
    }
  }

  /// Frames published for the driver in fixed owner memory (decision
  /// NET-173). Composition drains these onto TX rings after the pass;
  /// tests inspect them. NetEgress keeps pacing attribution so a real
  /// bridge drain honors departure times — when a bridge is attached,
  /// publish goes through it instead and this stays empty.
  private let driverQueueStore: NetEgressQueueStore
  private let driverQueue: NetEgressQueue
  /// Fixed simultaneous driver-publication geometry when no TX bridge is
  /// attached. Full packet or byte memory is transmit backpressure. The
  /// hosted default byte geometry is deliberately small; kernel composition
  /// chooses both dimensions explicitly.
  public let driverQueueCapacity: Int
  public let driverQueueByteCapacity: Int

  /// Publications currently waiting for the direct driver drain.
  public var driverQueueCount: Int { driverQueue.count }
  /// Copied prefix bytes those publications hold in fixed queue memory.
  public var driverQueueBytesQueued: Int { driverQueue.bytesQueued }

  /// Inspect the oldest driver-bound frame in fixed queue memory. The byte
  /// views borrow that memory for the synchronous call; composition copies,
  /// publishes or otherwise finishes with them inside `body`, then calls
  /// `removeFirstDriverFrame` when the publication is consumed. Nil means
  /// the queue is empty.
  public func withFirstDriverFrame<R>(_ body: (NetEgressFrame) -> R) -> R? {
    guard let frame = driverQueue.first() else { return nil }
    return body(frame)
  }

  /// Retire the oldest driver-bound frame after its synchronous consumer
  /// has finished with its byte views. False means the queue was empty.
  @discardableResult
  public func removeFirstDriverFrame() -> Bool {
    guard !driverQueue.isEmpty else { return false }
    driverQueue.removeFirst()
    return true
  }

  /// Take the driver-bound frames published since the last drain. This is
  /// the hosted array rendering; kernel composition uses the fixed frame
  /// inspection and removal pair above.
  public func drainDriver() -> [NetEgress] {
    var out: [NetEgress] = []
    while let egress = driverQueue.dequeue() { out.append(egress) }
    return out
  }

  /// Ping service surface for the network service layer: paced echo
  /// emission through the worker's egress path. Source and destination are
  /// caller-authorized — the worker never invents a source address.
  @discardableResult
  public func ping(
    source: [UInt8], destination: [UInt8], body: [UInt8] = [], at now: UInt64
  ) -> UInt16? {
    pump.ping(source: source, destination: destination, body: body, at: now) {
      self.publishEgress($0)
    }
  }

  /// Completed pings in emission order. Sweeps timeouts first so a drained
  /// result set is exact at the supplied time.
  public func drainPingResults(at now: UInt64) -> [NetPump.PingResult] {
    pump.sweepPings(at: now)
    return pump.drainPingResults()
  }

  // MARK: - endpoint lifecycle (WORKER.md §3, §3.1)

  /// Why an endpoint operation was refused. Status mapping to syscall
  /// numbers is the provider seam's business, not the worker's.
  public enum EndpointError: Error, Equatable {
    case unknownEndpoint
    case wrongState
    case denied
    case invalidTuple
    case tableFull
    case addressInUse
  }

  /// Result of attempting referenced UDP transmission. `dropped` is a
  /// successful UDP send whose publication was refused: unreliable transport
  /// makes loss invisible, and the pin has already been released.
  public enum ReferencedDatagramSubmission: Equatable {
    case inFlight(pin: UInt64)
    case dropped
    case failed(EndpointError)
    case unavailable
  }

  /// Logical scatter lists for referenced transmits outstanding in the
  /// bridge, keyed by grouped transmit pin tokens in fixed owner memory.
  /// The independent store is intentional: bridge completion closures may
  /// retain it without retaining the worker that owns the bridge.
  private let referencedTransmitStore: ReferencedTransmitStore
  private let referencedTransmitTable: ReferencedTransmitTable
  /// Fixed simultaneous referenced-transmit metadata geometry, and the
  /// shared DMA-vector slots held across those registrations.
  public let referencedTransmitCapacity: Int
  public let referencedTransmitVectorCapacity: Int

  /// Scoped fixed-memory views of one registration. Driver composition can
  /// copy exactly what its ring needs without materializing hosted arrays;
  /// the views borrow worker memory only for their calls. False/nil means
  /// the pin is absent.
  @discardableResult
  public func forEachReferencedTransmitVector(
    pin: UInt64, body: (NetDmaVector) -> Void
  ) -> Bool {
    referencedTransmitTable.forEachVector(pin, body)
  }

  public func withReferencedTransmitPacket<R>(
    pin: UInt64, body: (PacketBytes) -> R
  ) -> R? {
    referencedTransmitTable.withPacketBytes(pin, body: body)
  }

  public func referencedTransmitVectors(pin: UInt64) -> [NetDmaVector]? {
    referencedTransmitTable.record(pin)?.vectors
  }
  public func referencedTransmitPacket(pin: UInt64) -> [UInt8]? {
    referencedTransmitTable.record(pin)?.packet
  }
  /// Register one pin's metadata. False means fixed registry memory is full
  /// or the pin is invalid/duplicate; ownership of the pin stays with the
  /// caller exactly as a publication refusal does.
  func registerReferencedTransmit(pin: UInt64, vectors: [NetDmaVector], packet: [UInt8]) -> Bool {
    referencedTransmitTable.insert(
      pin: pin, record: ReferencedTransmit(vectors: vectors, packet: packet))
  }
  /// Register metadata while the contiguous header is still fixed packet
  /// memory. The table copies it synchronously; the caller then may reuse or
  /// overwrite the viewed scratch.
  func registerReferencedTransmit(pin: UInt64, vectors: [NetDmaVector], packet: PacketBytes) -> Bool {
    vectors.withUnsafeBufferPointer {
      referencedTransmitTable.insert(pin: pin, vectors: $0, packet: packet)
    }
  }
  /// Removes one registered list without retaining the worker.
  func referencedTransmitForgetter() -> (UInt64) -> Void {
    let store = referencedTransmitStore
    return { _ = store.table.remove($0) }
  }

  /// Pinned sources of stream sends in progress, by token (§21.2), in
  /// fixed owner memory. A full registry is one reason referenced sending
  /// is unavailable and the caller uses the copying path; it is never an
  /// error for the stream. The sink is where connections report finished
  /// sources.
  private let streamSourceStore: StreamSourceStore
  let streamSources: StreamSourceTable
  /// Fixed simultaneous pinned-source geometry.
  public let streamSourceCapacity: Int
  let streamReferenceSink = TcpReferenceSink()
  var nextStreamSource: UInt64 = 0
  /// Smallest span a stream send transmits by reference. Below it the copy
  /// costs less than pinning and a scatter list per segment.
  public var streamReferenceThreshold = 16 * 1024
  /// Stream segments published by reference, and segments of referenced
  /// sends that had to be copied into a contiguous packet.
  public internal(set) var referencedStreamSegments: UInt64 = 0
  public internal(set) var copiedStreamSegments: UInt64 = 0

  /// True for link-local or multicast destinations — the only tuples a
  /// `tessera.network.local`-only endpoint may use (§21.3.1).
  static func isLocalOnlyTuple(_ address: [UInt8]) -> Bool {
    if address.count == 4 {
      return address[0] == 169 && address[1] == 254  // 169.254/16 link-local
        || address[0] & 0xf0 == 224  // 224/4 multicast
    }
    guard address.count == 16 else { return false }
    return address[0] == 0xfe && address[1] & 0xc0 == 0x80  // fe80::/10
      || address[0] == 0xff  // ff00::/8 multicast
  }

  /// Byte width of addresses valid for one endpoint's creation family.
  /// Endpoint objects are family-bound by §15.1: an IPv4 object never
  /// becomes an IPv6 transport through a differently shaped bind or
  /// connect, and the reverse is equally true. Dual-stack is the one
  /// architected exception, and even it widens only explicit IPv4-mapped
  /// spellings rather than every IPv6 endpoint.
  private func endpointAddressWidth(_ koid: UInt64) -> Int? {
    guard let family = endpointMetadata[koid]?.family else { return nil }
    return family == 1 ? 16 : 4
  }

  /// Locality evidence for a surface binding. A mapped address is the IPv4
  /// address it names; otherwise the surface tuple itself is authoritative.
  private func localOnlyEvidence(_ koid: UInt64, local: [UInt8]) -> [UInt8] {
    if endpointDualStack(koid), let mapped = ipv4MappedBytes(local) { return mapped }
    return local
  }

  /// endpointBind: fix the local tuple on an unbound endpoint. Rechecks
  /// entitlement locality because locality is a property of the tuple,
  /// not the object (WORKER.md §3.1). Entitlement bits are the caller's
  /// effective set (TarwinEntitlement.effective) — the worker reads the
  /// bits but never computes them.
  @discardableResult
  public func bindEndpoint(
    _ koid: UInt64, local: [UInt8], port: UInt16, entitlements: UInt64
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard case .unbound? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let width = endpointAddressWidth(koid), local.count == width else { return .invalidTuple }
    // network.client/server holders bind anything; network.local-only
    // endpoints bind only link-local or multicast tuples.
    let unrestricted = entitlements & Self.networkClient != 0
      || entitlements & Self.networkServer != 0
    guard unrestricted || Self.isLocalOnlyTuple(localOnlyEvidence(koid, local: local)) else { return .denied }
    guard !portConflict(koid, local: local, port: port) else { return .addressInUse }
    let shadow = dualStackShadowLocal(koid, local: local)
    if let shadow, portConflict(koid, local: shadow, port: port) {
      return .addressInUse
    }
    setBoundTuple(koid, local: local, port: port)
    claimPort(koid, local: local, port: port)
    if let shadow {
      replaceShadowPortClaim(koid, local: shadow, port: port)
    }
    return nil
  }

  /// networkClient/networkServer bit positions matching TarwinEntitlement —
  /// duplicated as literals so tarwin-net keeps no dependency on
  /// tarwin-object (the package layering stays mechanism-clean).
  public static var networkClient: UInt64 { 1 << 1 }
  public static var networkServer: UInt64 { 1 << 2 }
  public static var networkLocal: UInt64 { 1 << 3 }
  public static var networkVpn: UInt64 { 1 << 4 }
  public static var networkRaw: UInt64 { 1 << 9 }

  /// Bound local tuple per endpoint koid, fixed by bindEndpoint, in scalar
  /// exact-key memory bounded by endpoint admission (decision NET-139).
  private let endpointTupleClaimStore: EndpointTupleClaimStore
  private let boundTuples: EndpointTupleClaimTable

  /// Port ownership for conflict detection in fixed owner memory (decision
  /// NET-140): exact tuple chains, same-width port holder chains and
  /// ReuseAddress membership. Wildcard overlap remains socket semantics —
  /// a wildcard tuple overlaps every same-family tuple while two distinct
  /// specific addresses do not conflict; strict sharing is listener-only.
  private let endpointPortOwnershipStore: EndpointPortOwnershipStore
  private let portOwnership: EndpointPortOwnership

  public func setReuseAddress(_ koid: UInt64, _ reuse: Bool) {
    guard endpoints[koid] != nil else { return }
    _ = portOwnership.setReuse(koid, reuse)
  }

  /// Sharing requires the option on BOTH endpoints. Strict sharing is for
  /// listeners, whose backlog semantics cannot be merged by ReuseAddress.
  func portConflict(
    _ koid: UInt64, local: [UInt8], port: UInt16, strict: Bool = false
  ) -> Bool {
    guard let claim = Self.tupleClaim(local: local, port: port) else { return true }
    return portOwnership.conflict(endpoint: koid, claim: claim, strict: strict)
  }

  func claimPort(_ koid: UInt64, local: [UInt8], port: UInt16) {
    guard let claim = Self.tupleClaim(local: local, port: port)
    else { preconditionFailure("validated endpoint tuple does not encode") }
    claimPort(koid, claim: claim)
  }

  func claimPort(_ koid: UInt64, claim: EndpointTupleClaim) {
    // Repeating the same claim is idempotent exactly as the hosted holder
    // set was. One endpoint otherwise carries at most one primary and one
    // dual-stack shadow claim, the geometry sized from endpoint admission.
    guard !portOwnership.owns(koid, claim: claim) else { return }
    precondition(portOwnership.insert(endpoint: koid, claim: claim))
  }

  func unclaimPort(_ koid: UInt64, local: [UInt8], port: UInt16) {
    guard let claim = Self.tupleClaim(local: local, port: port) else { return }
    unclaimPort(koid, claim: claim)
  }

  func unclaimPort(_ koid: UInt64, claim: EndpointTupleClaim) {
    _ = portOwnership.remove(endpoint: koid, claim: claim)
  }

  /// Replace the shadow claim of one endpoint, releasing exactly the old
  /// wire tuple before admitting the new one. The fixed scalar record is
  /// the ownership evidence; byte arrays exist only at this hosted seam.
  private func replaceShadowPortClaim(_ koid: UInt64, local: [UInt8], port: UInt16) {
    if let prior = shadowPortClaims.take(koid) {
      unclaimPort(koid, local: Self.shadowClaimBytes(prior.address), port: prior.port)
    }
    claimPort(koid, local: local, port: port)
    shadowPortClaims[koid] = Self.shadowPortClaim(local: local, port: port)
  }

  /// Write the primary tuple admission fact. Fixed memory is endpoint
  /// geometry: every live endpoint may have one such record, so failure is
  /// an owner invariant violation rather than transport backpressure.
  private func setBoundTuple(_ koid: UInt64, local: [UInt8], port: UInt16) {
    guard let claim = Self.tupleClaim(local: local, port: port)
    else { preconditionFailure("validated endpoint tuple does not encode") }
    if let prior = boundTuples.claim(of: koid), prior != claim {
      unclaimPort(koid, claim: prior)
    }
    boundTuples[koid] = claim
  }

  /// The bound tuple of one endpoint, for the listen composition.
  public func boundTuple(of koid: UInt64) -> (local: [UInt8], port: UInt16)? {
    boundTupleFacts(koid)
  }

  /// endpointListen: register the endpoint as a pump listener. Requires
  /// networkServer; the endpoint must be unbound or bound — a bound tuple
  /// fixes local/port, an unbound one needs them here.
  /// Ordinary TCP listeners negotiate MPTCP when offered; nil selects a
  /// fresh key from the worker's entropy source, not TCP-only operation.
  @discardableResult
  public func listenEndpoint(
    _ koid: UInt64, local: [UInt8], port: UInt16, backlog: Int, receiveBytes: Int,
    entitlements: UInt64, control: TcpControlLaw = .bbr,
    multipathKeys: (() -> UInt64)? = nil,
    multipathJoin: (
      lookup: (UInt32) -> (localKey: UInt64, peerKey: UInt64)?, nonce: () -> UInt32, addressId: UInt8
    )? = nil
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard entitlements & Self.networkServer != 0 else { return .denied }
    guard case .unbound? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let width = endpointAddressWidth(koid), local.count == width else { return .invalidTuple }
    if let bound = boundTupleFacts(koid), bound.local != local || bound.port != port {
      return .invalidTuple
    }
    // two listeners on one tuple is a conflict even when neither bind
    // claimed it — bindless listen is valid in this composition.
    guard !portConflict(koid, local: local, port: port, strict: true) else { return .addressInUse }
    let shadowLocal = dualStackShadowLocal(koid, local: local)
    if let shadowLocal, portConflict(koid, local: shadowLocal, port: port, strict: true) {
      return .addressInUse
    }
    if boundTuples[koid] == nil {
      setBoundTuple(koid, local: local, port: port)
      claimPort(koid, local: local, port: port)
      if let shadowLocal {
        replaceShadowPortClaim(koid, local: shadowLocal, port: port)
      }
    }
    let fastOpenAuthority: TcpFastOpenCookieAuthority?
    if pendingFastOpenEnabled(koid), let keys = fastOpenKeys {
      fastOpenAuthority = TcpFastOpenCookieAuthority(
        lifetime: fastOpenCookieLifetime, keys: keys)
    } else {
      fastOpenAuthority = nil
    }
    let sessionEntropy = pump.sessionEntropy
    let join = multipathJoin ?? (
      lookup: pump.makeMultipathJoinLookup(),
      nonce: { UInt32(truncatingIfNeeded: sessionEntropy()) },
      addressId: 0
    )
    let negotiatedReceiveBytes = configuredStreamReceiveBytes(koid, fallback: receiveBytes)
    func makeListener(_ listenerLocal: [UInt8]) -> TcpListener? {
      guard let fixedLocal = NetAddress(listenerLocal) else { return nil }
      return TcpListener(
        serverEntitled: true, local: fixedLocal, port: port, interface: UInt64(interface),
        epoch: epoch, backlog: backlog, receiveBytes: negotiatedReceiveBytes, control: control,
        fastOpen: fastOpenAuthority?.listenerAuthority,
        multipathKeys: multipathKeys ?? sessionEntropy, multipathJoin: join,
        multipathJoinParameters: multipathJoin == nil
          ? pump.makeMultipathJoinParameterResolver() : nil)
    }
    // Dual-stack capture exists for the wildcard binding and for an exact
    // mapped binding. A native IPv6 binding never captures IPv4 traffic.
    guard
      var listener = makeListener(local)
    else { return .invalidTuple }
    listener.checksumOffload = pump.tcpChecksumOffload
    listener.tcpSegmentationFrameBytes = pump.tcpSegmentationFrameBytes
    let id = pump.addListener(consume listener)
    if let shadowLocal, var shadow = makeListener(shadowLocal) {
      shadow.checksumOffload = pump.tcpChecksumOffload
      shadow.tcpSegmentationFrameBytes = pump.tcpSegmentationFrameBytes
      let shadowId = pump.addListener(consume shadow)
      listenerAlternates[id] = shadowId
      canonicalListeners[shadowId] = id
      listenerEndpointById[shadowId] = koid
      if shadowPortClaims[koid] == nil {
        replaceShadowPortClaim(koid, local: shadowLocal, port: port)
      }
    }
    endpoints[koid] = .listener(id)
    listenerEndpointById[id] = koid
    if endpointLocalState(koid).background {
      pump.setBackground(id, true)
      if let shadow = listenerAlternates[id] { pump.setBackground(shadow, true) }
    }
    markSignalDirty(koid)
    return nil
  }

  /// RFC 9293 section 3.4.1: a four-microsecond clock plus a keyed PRF
  /// of the connection tuple. The secret is private to this worker.
  private func initialSequence(for path: TcpPath, at now: UInt64) -> UInt32 {
    computeInitialSequence(secret: &initialSequenceSecret, for: path, at: now, entropy: entropy)
  }

  /// endpointConnect initiation: create the outbound connection and start
  /// the handshake. Requires networkClient (or networkServer — servers
  /// connect back). Completion is asynchronous — the operation slice polls
  /// handshake state; this is only the synchronous initiation surface.
  /// Returns the pump connection id on success. A nil multipath key draws
  /// a fresh one; a peer without MP_CAPABLE falls back to ordinary TCP.
  @discardableResult
  public func connectEndpoint(
    _ koid: UInt64, remote: [UInt8], remotePort: UInt16, localPort: UInt16,
    initialSequence: UInt32? = nil, receiveBytes: Int, retries: Int, entitlements: UInt64,
    multipathKey: UInt64? = nil, at now: UInt64
  ) -> Result<UInt64, EndpointError> {
    guard !applicationPolicy.refuses(koid) else { return .failure(.denied) }
    guard entitlements & Self.networkClient != 0 || entitlements & Self.networkServer != 0
    else { return .failure(.denied) }
    guard case .unbound? = endpoints[koid] else {
      return endpoints[koid] == nil ? .failure(.unknownEndpoint) : .failure(.wrongState)
    }
    guard let wireRemote = wireRemote(for: koid, surface: remote) else {
      return .failure(.invalidTuple)
    }
    let bound = boundTupleFacts(koid)
    guard let local = endpointWireSource(
      koid, bound: bound?.local, wireRemote: wireRemote, at: now)
    else { return .failure(.invalidTuple) }
    let remote = wireRemote
    if let bound, bound.port != 0, bound.port != localPort {
      return .failure(.invalidTuple)
    }
    // the ephemeral tuple is a real claim: without one, concurrent
    // connects can collide on (local, port) and the table drops one.
    guard !portConflict(koid, local: local, port: localPort) else { return .failure(.addressInUse) }
    guard
      let path = TcpPath(
        local: local, remote: remote, localPort: localPort, remotePort: remotePort,
        mtu: Int(linkMtu),
        hops: endpointOptions(koid).hopLimit ?? 64, dscp: endpointOptions(koid).dscp ?? 0)
    else { return .failure(.invalidTuple) }
    let key: UInt64?
    if let multipathKey {
      // An explicit composition key is entropy, not a uniqueness proof. If
      // its receiver token collides with live state the active opener needs
      // a replacement exactly as a passive responder does: using the key
      // would misdirect MP_JOIN correlation, while silently falling back to
      // plain TCP would make multipath availability depend on a retryable
      // local collision. Exhausted entropy remains the RFC 8684
      // no-alternative case and still falls back.
      key =
        pump.multipathTokenInUse(mptcpToken(multipathKey, sha256: sha256))
        ? pump.freshMultipathKey(draw: pump.sessionEntropy)
        : multipathKey
    } else {
      key = pump.freshMultipathKey(draw: pump.sessionEntropy)
    }
    var stampedPath = path
    stampedPath.checksumOffload = pump.tcpChecksumOffload
    stampedPath.tcpSegmentationFrameBytes = pump.tcpSegmentationFrameBytes
    let negotiatedReceiveBytes = configuredStreamReceiveBytes(koid, fallback: receiveBytes)
    guard
      var connection = pump.table.makeConnection(
        path: stampedPath, initialSequence: initialSequence ?? self.initialSequence(for: path, at: now),
        receiveBytes: negotiatedReceiveBytes,
        retries: retries, multipathKey: key)
    else {
      return .failure(pump.connectionCount >= pump.table.capacity ? .tableFull : .invalidTuple)
    }
    connection.delayedAcknowledgementDelay = pump.delayedAcknowledgementDelay
    if let bytes = configuredStreamSendBytes(koid) {
      guard connection.setSendBufferLimit(bytes) else { return .failure(.invalidTuple) }
    }
    guard let id = pump.add(consume connection) else { return .failure(.tableFull) }
    let fastOpen = fastOpenStart(
      remote: path.remoteAddress, remotePort: remotePort, enabled: pendingFastOpenEnabled(koid),
      at: now)
    pump.connect(id, at: now, fastOpen: fastOpen) { self.publishEgress($0) }
    rebind(koid, to: .stream(connection: id, session: nil))
    // TCP connect turns a wildcard or absent bind into the exact connected
    // local tuple. Migrate ownership rather than claiming the resolved
    // tuple in addition to the wildcard; otherwise destroying the endpoint
    // would leave the specific ephemeral port claimed forever.
    if let prior = boundTuples[koid],
      Self.isUnspecifiedAddress(Self.tupleClaimBytes(prior))
    {
      unclaimPort(koid, claim: prior)
      if let shadow = shadowPortClaims.take(koid) {
        unclaimPort(koid, local: Self.shadowClaimBytes(shadow.address), port: shadow.port)
      }
      setBoundTuple(koid, local: local, port: localPort)
      claimPort(koid, local: local, port: localPort)
    } else if boundTuples[koid] == nil {
      setBoundTuple(koid, local: local, port: localPort)
      claimPort(koid, local: local, port: localPort)
    }
    applyPendingOptions(koid, to: id)
    return .success(id)
  }

  // MARK: - stream data surface (WORKER.md step 4)

  /// Resolve a stream endpoint to its pump connection id. Session-
  /// carrying streams resolve identically — session traffic still moves
  /// through writeSession/readSession on the session id.
  public func streamConnection(of koid: UInt64) -> UInt64? {
    guard case .stream(let connection, _)? = endpoints[koid] else { return nil }
    return connection
  }

  /// Session id of a stream endpoint, when multipath adopted one.
  public func streamSession(of koid: UInt64) -> UInt64? {
    adoptSession(for: koid)
    guard case .stream(_, let session)? = endpoints[koid] else { return nil }
    return session ?? nil
  }

  /// Consume a pending ICMP hard error on a datagram endpoint, if any.
  /// Take semantics: the next operation after the error consumes it once.
  public func takeDatagramError(_ koid: UInt64) -> IcmpErrorKind? {
    guard case .datagram? = endpoints[koid] else { return nil }
    return pump.mailboxError(koid)
  }

  /// Rebind a stream endpoint to its adopted session. Called when the
  /// pump's automatic adoption attaches one — the worker learns adoption
  /// lazily through this surface rather than tracking pump internals.
  public func adoptSession(for koid: UInt64) {
    guard case .stream(let connection, let existing)? = endpoints[koid], existing == nil,
      let adopted = pump.sessionFor(connection: connection)
    else { return }
    if let bytes = configuredStreamSendBytes(koid) {
      _ = pump.setSessionSendBufferLimit(adopted, bytes: bytes)
    }
    rebind(koid, to: .stream(connection: connection, session: adopted))
  }

  /// Apply exactly the adoptions the pump completed since the last pass.
  /// This replaces endpoint-table scans: adoption is an event keyed by the
  /// connection, so unrelated listener/datagram/stream endpoints cost nothing.
  private func adoptPumpSessions() {
    pump.drainMultipathAdoptions { connection in
      guard let koid = streamEndpointByConnection[connection] else { return }
      adoptSession(for: koid)
    }
  }

  /// Write into an endpoint stream: session streams write data-level,
  /// plain streams write connection-level. Returns bytes accepted.
  @discardableResult
  public func writeStream(
    _ koid: UInt64, _ bytes: ArraySlice<UInt8>, at now: UInt64, drain: Bool = true
  ) -> Int {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return 0 }
    if let session {
      let room = pump.sessionSendBufferRemaining(session) ?? 0
      let count = min(bytes.count, room)
      guard count > 0, pump.writeSession(session, bytes.prefix(count)) else { return 0 }
      _ = pump.serviceSession(session, at: now, publish: { self.publishEgress($0) })
      markSignalDirty(koid)
      return count
    }
    let accepted = pump.write(connection, bytes, at: now, drain: drain) { self.publishEgress($0) }
    if accepted != 0 { markSignalDirty(koid) }
    return accepted
  }

  /// Service one stream after a batch of kernel-owned write acceptance.
  /// Vectored sends use this once per operation poll so segmentation and
  /// Nagle see the whole accepted batch rather than each Buffer boundary.
  @discardableResult
  public func serviceStream(_ koid: UInt64, at now: UInt64) -> Bool {
    guard case .stream(let connection, nil)? = endpoints[koid] else { return false }
    return pump.pump(connection, at: now) { self.publishEgress($0) }
  }

  /// Read from an endpoint stream. Returns empty for unknown or
  /// non-stream endpoints, never nil: absence of data is ordinary.
  public func readStream(_ koid: UInt64, upTo limit: Int, at now: UInt64) -> [UInt8] {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return [] }
    if let session {
      let out = pump.readSession(session, upTo: limit)
      if !out.isEmpty { markSignalDirty(koid) }
      return out
    }
    var out: [UInt8] = []
    _ = pump.withConnectionAccess(connection) { c in
      _ = c.read(upTo: limit) { (piece: PacketBytes) in
        out.append(contentsOf: piece.base)
        return true
      }
    }
    if !out.isEmpty {
      // Consumption can open the receive window and therefore owes wire
      // behavior, not just local completion state. Input-triggered ACKs may
      // lawfully be delayed, but a read-generated window update must reach
      // the peer promptly; service the connection in the same serialized
      // operation instead of waiting for an unrelated retransmission timer.
      _ = pump.pump(connection, at: now) { self.publishEgress($0) }
      markSignalDirty(koid)
    }
    return out
  }

  /// Copy the same ordered stream prefix without consuming it. This is the
  /// worker surface of §15.2 Peek for both plain TCP and multipath streams;
  /// receive-window acknowledgments and EndpointInfo delivery counters move
  /// only when a later non-peek read consumes the bytes.
  public func peekStream(_ koid: UInt64, upTo limit: Int) -> [UInt8] {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return [] }
    if let session { return pump.peekSession(session, upTo: limit) }
    var out: [UInt8] = []
    _ = pump.withConnectionAccess(connection) { c in
      _ = c.peek(upTo: limit) { (piece: PacketBytes) in out.append(contentsOf: piece.base) }
    }
    return out
  }

  /// TCP-shaped endpoint state for the provider. A multipath endpoint can
  /// outlive its initial subflow; its DATA_FIN, not a subflow FIN, marks
  /// the end of the connection-level receive stream.
  public func streamState(_ koid: UInt64) -> TcpState? {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return nil }
    let initial = pump.state(of: connection)
    guard let session else { return initial }
    if pump.sessionFastClosed(session) { return .reset }
    if pump.sessionFinished(session) { return .closeWait }
    if initial == .closeWait { return .established }
    switch initial {
    case .closed, .reset, .timedOut, .none:
      var anyLiveSubflow = false
      pump.forEachSessionConnection(session) { id in
        if !anyLiveSubflow,
          pump.state(of: id) == .established || pump.state(of: id) == .closeWait
        {
          anyLiveSubflow = true
        }
      }
      return anyLiveSubflow ? .established : initial ?? .reset
    default:
      return initial
    }
  }

  /// Bytes readable without consuming: the receive window's occupancy for
  /// a plain connection, the pipe's reassembled depth for a session.
  /// Readiness polling must never consume — waiters repeat this question
  /// until the answer or the state changes.
  public func streamReadable(_ koid: UInt64) -> Int {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return 0 }
    if let session { return pump.sessionReadable(session) }
    return pump.withConnectionAccess(connection) { $0.readable } ?? 0
  }

  /// §3.4 readiness signals for the endpoint object, computed from live
  /// state. The object-layer integration renders these onto the object
  /// header with updateSignals — the worker never touches headers itself.
  /// READABLE: bytes or a datagram or a promotion are waiting, or the
  /// stream is at end-of-stream (a read completes either way). WRITABLE:
  /// the stream accepts bytes right now; datagram endpoints always.
  /// peerClosed: reset/timeout/close observed on the endpoint.
  public func endpointSignals(_ koid: UInt64) -> UInt32 {
    adoptSession(for: koid)
    let readable: UInt32 = 1 << 0, writable: UInt32 = 1 << 1, peerClosed: UInt32 = 1 << 2
    guard let binding = endpoints[koid] else { return peerClosed }
    // A policy-revoked endpoint has no transport left: every wait ends.
    if applicationPolicy.isRevoked(koid) { return peerClosed }
    switch binding {
    case .unbound:
      return 0
    case .listener(let id):
      return acceptQueue.count(listener: id) > 0 ? readable : 0
    case .datagram:
      var bits: UInt32 = writable
      if let mailbox = pumpMailbox(koid), mailbox.count > 0 { bits |= readable }
      return bits
    case .raw:
      var bits: UInt32 = writable
      if let mailbox = pump.rawMailbox(koid), mailbox.count > 0 { bits |= readable }
      return bits
    case .tunnel:
      var bits: UInt32 = 0
      _ = tunnelObjects.withTunnel(koid) { tunnel in
        if tunnel.queuedPackets > 0 { bits |= readable }
        if tunnel.writable { bits |= writable }
      }
      return bits
    case .stream(let connection, let session):
      var bits: UInt32 = 0
      if streamReadable(koid) > 0 { bits |= readable }
      // Read shutdown is a local end-of-stream: a read never blocks again
      // even when the peer has neither sent bytes nor FIN (WORKER.md §8).
      if endpointLocalState(koid).readShut { bits |= readable }
      switch streamState(koid) {
      case .established, .closeWait:
        // closeWait still accepts writes — the peer closed ITS side only.
        // WRITABLE is write-acceptance, not emission capacity: buffered
        // output may remain behind Nagle while memory admission stays open.
        if session != nil
          || pump.withConnectionAccess(connection, { $0.bufferedWritableBytes > 0 }) == true
        {
          bits |= writable
        }
        // end-of-stream: a read completes zero — readability in the
        // waitAsync sense (a waiting reader never blocks again).
        if (session.map { pump.sessionFinished($0) } ?? false)
          || (session == nil && pump.withConnectionAccess(connection, { $0.endOfInput }) == true)
        {
          bits |= readable
        }
      case .finWait2, .closing, .lastAck, .timeWait, .closed, .reset, .timedOut:
        bits |= peerClosed | readable
      case .synSent, .synReceived, .finWait1, .idle, .none:
        break
      }
      return bits
    }
  }

  /// The §15.2 EndpointInfo topic, 96 bytes little-endian: family u32 @0,  /// The §15.2 EndpointInfo topic, 96 bytes little-endian: family u32 @0,
  /// protocol u32 @4, state u32 @8, reserved @12, local NetAddress @16,
  /// peer NetAddress @48, bytesSent u64 @80, bytesReceived u64 @88.
  /// State maps the composition's binding plus the connection's TCP state:
  /// synSent/synReceived are Connecting, every live established-phase
  /// state is Connected (half-closes included — the topic has no half-close
  /// granularity), terminal states are Closed. Session-bound streams report
  /// session-surface byte counters rather than any subflow's TCP counters.
  public func endpointInfo(_ koid: UInt64) -> [UInt8]? {
    adoptSession(for: koid)
    guard let binding = endpoints[koid] else { return nil }
    let meta = endpointMetadata[koid] ?? EndpointMetadata(family: 0, proto: 0, dualStack: false)
    var state: UInt32 = 0
    var local: (bytes: [UInt8], port: UInt16) = ([], 0)
    var peer: (bytes: [UInt8], port: UInt16) = ([], 0)
    var sent: UInt64 = 0, received: UInt64 = 0
    switch binding {
    case .unbound:
      if let tuple = boundTupleFacts(koid) {
        state = 1
        local = (tuple.local, tuple.port)
      }
    case .listener:
      state = 2
      if let tuple = boundTupleFacts(koid) { local = (tuple.local, tuple.port) }
    case .datagram:
      if let tuple = boundTupleFacts(koid) {
        state = 1
        local = (tuple.local, tuple.port)
      }
      // a UDP-connected endpoint exposes its fixed peer, and the socket
      // semantic of a fixed peer is the closest thing UDP has to
      // Connected — the info state reflects it.
      if let mailbox = pumpMailbox(koid) {
        sent = mailbox.bytesSent
        received = mailbox.bytesReceived
        if !mailbox.binding.peer.isEmpty || mailbox.binding.peerPort != 0 {
          peer = (surfaceAddress(mailbox.binding.peer, for: koid), mailbox.binding.peerPort)
          state = 4
        }
      }
    case .raw:
      state = 1
      if let tuple = boundTupleFacts(koid) { local = (tuple.local, tuple.port) }
      if let mailbox = pump.rawMailbox(koid) {
        sent = mailbox.bytesSent
        received = mailbox.bytesReceived
      }
    case .tunnel:
      state = 1
      _ = tunnelObjects.withTunnel(koid) { tunnel in
        sent = tunnel.sentBytes
        received = tunnel.receivedBytes
      }
    case .stream(let connection, let session):
      switch streamState(koid) {
      case .synSent, .synReceived: state = 3
      case .established, .closeWait, .finWait1, .finWait2, .closing, .lastAck, .timeWait: state = 4
      case .closed, .reset, .timedOut, .idle, .none: state = 5
      }
      _ = pump.withConnectionAccess(connection) { c in
        local = (surfaceAddress(c.path.local, for: koid), c.path.localPort)
        peer = (surfaceAddress(c.path.remote, for: koid), c.path.remotePort)
        sent = c.bytesSent
        received = c.bytesReceived
      }
      if let session, let info = pump.sessionInfo(session) {
        sent = info.bytesSent
        received = info.bytesReceived
      }
    }
    func netAddress(_ tuple: (bytes: [UInt8], port: UInt16)) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: 32)
      guard !tuple.bytes.isEmpty else { return out }
      out[0] = tuple.bytes.count == 4 ? 0 : 1
      out[4] = UInt8(tuple.port & 0xff)
      out[5] = UInt8(tuple.port >> 8)
      for (i, b) in tuple.bytes.enumerated() { out[8 + i] = b }
      return out
    }
    var info = [UInt8](repeating: 0, count: 96)
    func u32(_ at: Int, _ value: UInt32) {
      for j in 0..<4 { info[at + j] = UInt8((value >> UInt32(j * 8)) & 0xff) }
    }
    func u64(_ at: Int, _ value: UInt64) {
      for j in 0..<8 { info[at + j] = UInt8((value >> UInt64(j * 8)) & 0xff) }
    }
    u32(0, meta.family)
    u32(4, meta.proto)
    u32(8, state)
    info.replaceSubrange(16..<48, with: netAddress(local))
    info.replaceSubrange(48..<80, with: netAddress(peer))
    u64(80, sent)
    u64(88, received)
    return info
  }

  /// Finish the sending side of a stream endpoint.
  @discardableResult
  public func finishStream(_ koid: UInt64, at now: UInt64) -> Bool {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return false }
    if let session {
      guard pump.finishSession(session) else { return false }
      _ = pump.serviceSession(session, at: now, publish: { self.publishEgress($0) })
      markSignalDirty(koid)
      return true
    }
    let finished = pump.finish(connection, at: now) { self.publishEgress($0) }
    if finished { markSignalDirty(koid) }
    return finished
  }

  // MARK: - endpoint options (WORKER.md §3.2)

  /// The §15.2 option keys with mechanism backing. Values are validated
  /// at set time; unknown keys never reach here — the syscall seam maps
  /// them to Unsupported first.
  public enum EndpointOption: Equatable {
    /// NoDelay: true disables corking (corkSmallWrites = false).
    case noDelay(Bool)
    /// KeepAlive with idle/interval/count in nanoseconds and probe count.
    case keepAlive(idle: UInt64, interval: UInt64, count: Int)
    /// RFC 5482 user timeout ceiling in nanoseconds; 0 clears.
    case userTimeout(UInt64)
    /// RFC 7413 Fast Open enable. This is handshake setup state: it must be
    /// chosen before connect or listen, never mutated on a live stream.
    case tcpFastOpen(Bool)

    static let noDelayKey = "NoDelay"
    static let keepAliveKey = "KeepAlive"
    static let userTimeoutKey = "TcpUserTimeout"
    static let tcpFastOpenKey = "TcpFastOpen"

    var key: String {
      switch self {
      case .noDelay: return EndpointOption.noDelayKey
      case .keepAlive: return EndpointOption.keepAliveKey
      case .userTimeout: return EndpointOption.userTimeoutKey
      case .tcpFastOpen: return EndpointOption.tcpFastOpenKey
      }
    }
  }

  /// Record one pre-handshake stream option in fixed endpoint memory. The
  /// four pending choices are independent last-set-wins facts; insertion
  /// order between distinct options has no connection effect, so the
  /// structured record is exactly the behavior the append-only array had
  /// without growing with repeated mutation (decision NET-146).
  private func recordPendingOption(_ option: EndpointOption, for koid: UInt64) {
    mutateEndpointOptions(koid) { state in
      switch option {
      case .noDelay(let enabled):
        state.pendingTcp.noDelay = enabled
      case .keepAlive(let idle, let interval, let count):
        // The option surface's count is signed. Fixed storage preserves its
        // exact bit pattern rather than clamping a negative disable into a
        // different value that endpointGetOption could report.
        state.pendingTcp.keepAlive = EndpointPendingKeepAlive(
          idle: idle, interval: interval, count: UInt64(bitPattern: Int64(count)))
      case .userTimeout(let ceiling):
        state.pendingTcp.userTimeout = ceiling
      case .tcpFastOpen(let enabled):
        state.pendingTcp.tcpFastOpen = enabled
      }
    }
  }

  /// Decode the signed surface count preserved in fixed pending storage.
  private func pendingKeepAliveCount(_ count: UInt64) -> Int {
    Int(bitPattern: UInt(truncatingIfNeeded: count))
  }

  /// endpointSetOption composition. Unbound endpoints accumulate; stream
  /// endpoints apply live. Listener-bound endpoints reject — listener
  /// options are fixed at listen time in this composition.
  @discardableResult
  public func setEndpointOption(_ koid: UInt64, _ option: EndpointOption) -> EndpointError? {
    guard let binding = endpoints[koid] else { return .unknownEndpoint }
    switch binding {
    case .unbound:
      recordPendingOption(option, for: koid)
      return nil
    case .stream(let connection, _):
      if case .tcpFastOpen = option { return .wrongState }
      return applyOption(option, to: connection)
    case .listener, .datagram, .raw, .tunnel:
      return .wrongState
    }
  }

  /// §15.2 KeepAlive knob composition: 1 enable/disable, 2 idle seconds,
  /// 3 interval seconds, 4 probe count. Knob 1 applies the accumulated
  /// parameter template; knobs 2/3/4 mutate it. §15.3 keeps the socket
  /// convention — seconds, not nanoseconds.
  @discardableResult
  public func setKeepAliveKnob(_ koid: UInt64, knob: UInt32, value: UInt32) -> EndpointError? {
    guard endpoints[koid] != nil else { return .unknownEndpoint }
    var state = endpointOptions(koid)
    var params = state.keepAliveParameters ?? EndpointKeepAliveParameters(
      idle: 60, interval: 10, count: 3, enabled: false)
    switch knob {
    case 1: params.enabled = value != 0
    case 2:
      guard value >= 1 else { return .invalidTuple }
      params.idle = value
    case 3:
      guard value >= 1 else { return .invalidTuple }
      params.interval = value
    case 4:
      guard value >= 1 else { return .invalidTuple }
      params.count = value
    default:
      return .invalidTuple
    }
    state.keepAliveParameters = params
    replaceEndpointOptions(state, for: koid)
    return setEndpointOption(
      koid,
      .keepAlive(
        idle: UInt64(params.idle) * 1_000_000_000,
        interval: UInt64(params.interval) * 1_000_000_000,
        count: params.enabled ? Int(params.count) : 0))
  }

  /// Read one numbered KeepAlive knob in the §15.3 u32 units. The
  /// parameter state is independent of the enable bit: disabling probes
  /// must not erase the configured idle, interval or count.
  public func keepAliveKnob(_ koid: UInt64, knob: UInt32) -> UInt32? {
    guard let binding = endpoints[koid] else { return nil }
    switch binding {
    case .unbound, .stream:
      let params = endpointOptions(koid).keepAliveParameters ?? EndpointKeepAliveParameters(
        idle: 60, interval: 10, count: 3, enabled: false)
      switch knob {
      case 1: return params.enabled ? 1 : 0
      case 2: return params.idle
      case 3: return params.interval
      case 4: return params.count
      default: return nil
      }
    case .listener, .datagram, .raw, .tunnel:
      return nil
    }
  }

  /// endpointGetOption composition: reflects the live value for streams,
  /// the pending value for unbound endpoints (last-set wins).
  public func endpointOption(_ koid: UInt64, matching key: String) -> EndpointOption? {
    guard let binding = endpoints[koid] else { return nil }
    switch binding {
    case .unbound:
      let pending = endpointOptions(koid).pendingTcp
      switch key {
      case EndpointOption.noDelayKey:
        return pending.noDelay.map { .noDelay($0) }
      case EndpointOption.keepAliveKey:
        return pending.keepAlive.map {
          .keepAlive(
            idle: $0.idle, interval: $0.interval, count: pendingKeepAliveCount($0.count))
        }
      case EndpointOption.userTimeoutKey:
        return pending.userTimeout.map { .userTimeout($0) }
      case EndpointOption.tcpFastOpenKey:
        return pending.tcpFastOpen.map { .tcpFastOpen($0) }
      default:
        return nil
      }
    case .stream(let connection, _):
      return pump.withConnectionAccess(connection) { c in
        switch key {
        case EndpointOption.noDelayKey:
          return .noDelay(!c.corkSmallWrites)
        case EndpointOption.keepAliveKey:
          if let ka = c.keepalive { return .keepAlive(idle: ka.idle, interval: ka.interval, count: ka.count) }
          return nil
        case EndpointOption.userTimeoutKey:
          return c.userTimeout.map { .userTimeout($0) }
        default:
          return nil
        }
      } ?? nil
    case .listener, .datagram, .raw, .tunnel:
      return nil
    }
  }

  /// Last-set-wins read of the pre-handshake Fast Open enable.
  private func pendingFastOpenEnabled(_ koid: UInt64) -> Bool {
    endpointOptions(koid).pendingTcp.tcpFastOpen ?? false
  }

  /// Bounded FIFO client cookie cache. Keys are exact remote wire identity
  /// — address family, every address bit and port — so port-specific failure
  /// cannot poison another service. The fixed table is the kernel mechanism
  /// (decision NET-132); the hosted worker merely owns its measured words.
  private let fastOpenCookieStore: TcpFastOpenCookieStore
  private static let fastOpenCookieLimit = 128

  private func fastOpenCookieExpiry(_ cookie: PacketBytes, at now: UInt64) -> UInt64 {
    guard cookie.count == 16 else { return UInt64.max }
    var value: UInt64 = 0
    for index in 0..<8 { value = value << 8 | UInt64(cookie[index]) }
    // The expiry prefix is private to this implementation's server cookies.
    // Foreign sixteen-byte cookies are opaque: only a value inside the
    // configured lifetime window is usable as an expiry hint; anything else
    // remains cached under FIFO pressure rather than being misinterpreted.
    return value > now && value <= now &+ fastOpenCookieLifetime ? value : UInt64.max
  }

  private func fastOpenStart(
    remote: NetAddress, remotePort: UInt16, enabled: Bool, at now: UInt64
  ) -> TcpFastOpenStart {
    guard enabled else { return .disabled }
    if let cached = fastOpenCookieStore.table.cookie(remote: remote, port: remotePort, at: now) {
      return .cookie(cached)
    }
    return .requestCookie
  }

  /// Cache a cookie learned by one completed connection. Wire cookies are
  /// opaque, so every RFC-valid shape is retained. This implementation's
  /// sixteen-byte server cookie additionally carries a monotonic expiry
  /// prefix; when that prefix is plausible it is used as a hint, while FIFO
  /// eviction bounds all other cache memory.
  public func harvestFastOpenCookie(_ connection: UInt64, at now: UInt64) {
    guard
      let learned = pump.withConnectionAccess(connection, {
        (
          path: $0.path.remoteAddress, port: $0.path.remotePort,
          cookie: $0.fastOpenCookieReceived)
      }),
      let cookie = learned.cookie
    else { return }
    let expiry = cookie.with { fastOpenCookieExpiry($0, at: now) }
    _ = fastOpenCookieStore.table.insert(
      remote: learned.path, port: learned.port, cookie: cookie, expiry: expiry)
  }

  /// Apply one option to a live connection.
  private func applyOption(_ option: EndpointOption, to connection: UInt64) -> EndpointError? {
    guard pump.withConnectionAccess(connection, { _ in true }) != nil else {
      return .unknownEndpoint
    }
    _ = pump.withConnectionAccess(connection) { c in
      switch option {
      case .noDelay(let on):
        c.corkSmallWrites = !on
      case .keepAlive(let idle, let interval, let count):
        c.keepalive = count > 0 ? (idle: idle, interval: interval, count: count) : nil
      case .userTimeout(let ceiling):
        c.userTimeout = ceiling > 0 ? ceiling : nil
      case .tcpFastOpen:
        break
      }
    }
    pump.rearm(connection)
    return nil
  }

  /// Drain pending options into a newly initiated connection. Called by
  /// connectEndpoint after the pump insert. Fast Open is handshake evidence
  /// rather than a live-connection mutation; connect already consumed it
  /// through `pendingFastOpenEnabled`, exactly as the old application loop's
  /// no-op `.tcpFastOpen` case did.
  private func applyPendingOptions(_ koid: UInt64, to connection: UInt64) {
    let pending = endpointOptions(koid).pendingTcp
    if let noDelay = pending.noDelay { _ = applyOption(.noDelay(noDelay), to: connection) }
    if let keepAlive = pending.keepAlive {
      _ = applyOption(
        .keepAlive(
          idle: keepAlive.idle, interval: keepAlive.interval,
          count: pendingKeepAliveCount(keepAlive.count)),
        to: connection)
    }
    if let userTimeout = pending.userTimeout {
      _ = applyOption(.userTimeout(userTimeout), to: connection)
    }
    mutateEndpointOptions(koid) { $0.pendingTcp = EndpointPendingTcpOptions() }
  }

  // MARK: - datagram endpoints (WORKER.md step 6)

  /// endpointBind + datagram creation composition: a datagram endpoint is
  /// born bound — UDP has no unbound-then-connect lifecycle in this
  /// composition; endpointConnect on a datagram endpoint fixes the default
  /// peer instead (below). `process` is the owning process koid for
  /// receive registration attribution.
  @discardableResult
  public func bindDatagramEndpoint(
    _ koid: UInt64, process: UInt64, local: [UInt8], port: UInt16, packets: Int, bytes: Int,
    entitlements: UInt64
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard case .unbound? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let width = endpointAddressWidth(koid), local.count == width else { return .invalidTuple }
    let unrestricted = entitlements & Self.networkClient != 0
      || entitlements & Self.networkServer != 0
    guard unrestricted || Self.isLocalOnlyTuple(localOnlyEvidence(koid, local: local)) else { return .denied }
    guard !portConflict(koid, local: local, port: port) else { return .addressInUse }
    let shadow = dualStackShadowLocal(koid, local: local)
    if let shadow, portConflict(koid, local: shadow, port: port) {
      return .addressInUse
    }
    let family: IpFamily = width == 16 ? .v6 : .v4
    var binding = UdpEndpoint(process: process, family: family, port: port, limit: packets)
    binding.local = local
    binding.dualStack = endpointDualStack(koid)
    let options = endpointOptions(koid)
    let receiveBytes = options.datagramReceiveBuffer.map(Int.init) ?? bytes
    let sendBytes = options.datagramSendBuffer.map(Int.init) ?? bytes
    // The pre-bind option is the initial admission budget, not the fixed
    // memory size: otherwise a small pre-bind budget could never be raised
    // after bind even inside the composition memory the endpoint already has.
    let receiveMemory = max(bytes, receiveBytes)
    let sendMemory = max(bytes, sendBytes)
    guard
      let mailbox = UdpMailbox(
        koid: koid, binding: binding, interface: interface, epoch: epoch,
        packets: packets, bytes: bytes,
        receiveMemoryBytes: receiveMemory, sendMemoryBytes: sendMemory,
        receiveBudget: receiveBytes, sendBudget: sendBytes)
    else { return .invalidTuple }
    mailbox.checksumOffload = pump.udpChecksumOffload
    guard pump.addMailbox(mailbox) else { return .tableFull }
    mutateEndpointOptions(koid) { state in
      if state.datagramReceiveBuffer == nil { state.datagramReceiveBuffer = UInt32(bytes) }
      if state.datagramSendBuffer == nil { state.datagramSendBuffer = UInt32(bytes) }
    }
    mailbox.receiveErrorQueue = options.receiveErrorQueue
    setBoundTuple(koid, local: local, port: port)
    claimPort(koid, local: local, port: port)
    if let shadow {
      replaceShadowPortClaim(koid, local: shadow, port: port)
    }
    endpoints[koid] = .datagram
    markSignalDirty(koid)
    return nil
  }

  /// endpointSendTo composition: paced datagram egress through the pump.
  /// The route's source tuple comes from the endpoint binding — endpoints
  /// never spoof source addresses in this composition.
  @discardableResult
  public func sendDatagramTo(
    _ koid: UInt64, destination: [UInt8], destinationPort: UInt16, payload: [UInt8],
    hops: UInt8, at now: UInt64, countApplicationBytes: Bool = true, departure: UInt64 = 0
  ) -> EndpointError? {
    guard Self.transmitTimeAllowed(departure, at: now) else { return .invalidTuple }
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard case .datagram? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let mailbox = pumpMailbox(koid) else { return .unknownEndpoint }
    guard let destination = wireRemote(for: koid, surface: destination),
      let local = endpointWireSource(
        koid, bound: mailbox.binding.local, wireRemote: destination, at: now)
    else { return .invalidTuple }
    if destination == [255, 255, 255, 255], !endpointOptions(koid).broadcast {
      return .denied
    }
    // multicast destinations take the endpoint's multicastTtl, not the
    // unicast hop limit — the socket-standard split (IP_MULTICAST_TTL
    // defaults 1, confining multicast to the local link until widened).
    let multicast =
      destination.count == 4
      ? destination[0] & 0xf0 == 224
      : destination.count == 16 && destination[0] == 0xff
    let effectiveHops = multicast ? mailbox.binding.multicastTtl : hops
    let wireBytes = payload.count + (local.count == 4 ? 28 : 48)
    // Copy-mode UDP hands the encoded packet onward immediately, so the
    // endpoint send buffer has no post-handoff occupancy here; it still is
    // the endpoint's packet-memory budget, and a datagram which can never
    // fit that budget is invalid rather than silently lossy.
    guard wireBytes <= mailbox.egress.byteLimit - mailbox.egress.bytes else {
      return .invalidTuple
    }
    let route = UdpRoute(
      family: local.count == 4 ? .v4 : .v6, source: local, destination: destination,
      sourcePort: mailbox.binding.port, destinationPort: destinationPort, hops: effectiveHops,
      mtu: linkMtu, dscp: endpointOptions(koid).dscp ?? 0)
    guard case .packet = pump.sendDatagram(route, payload, at: now,
      background: endpointLocalState(koid).background, departure: departure,
      publish: { self.publishEgress($0) })
    else { return .invalidTuple }
    if countApplicationBytes { mailbox.noteSent(bytes: payload.count) }
    return nil
  }

  /// Referenced zero-copy UDP transmission for caller-owned payload spans.
  /// The caller supplies checksum and pin composition closures. The pin is
  /// acquired only after route and wire-shape validation, covers header plus
  /// grouped payload vectors, and is released exactly once: immediately when
  /// publication never takes ownership, or from the bridge completion when
  /// the referenced frame leaves the transmit domain. The header view handed
  /// to `pin` is synchronous fixed scratch; `pin` must copy it into memory
  /// covered by the pin before returning. UDP retransmission does not exist,
  /// so bridge completion ends the memory-validity need.
  @discardableResult
  public func sendDatagramReferenced(
    _ koid: UInt64, destination: [UInt8], destinationPort: UInt16, payloadBytes: Int,
    hops: UInt8, at now: UInt64, departure: UInt64 = 0,
    checksum: () -> UInt32?,
    pin: (PacketBytes) -> TransmitScatterPin?,
    releasePin: @escaping (UInt64) -> Void,
    completion: @escaping (TxDisposition) -> Void
  ) -> ReferencedDatagramSubmission {
    guard !applicationPolicy.refuses(koid) else { return .failed(.denied) }
    guard case .datagram? = endpoints[koid] else {
      return .failed(endpoints[koid] == nil ? .unknownEndpoint : .wrongState)
    }
    guard let mailbox = pumpMailbox(koid) else { return .failed(.unknownEndpoint) }
    guard Self.transmitTimeAllowed(departure, at: now) else { return .failed(.invalidTuple) }
    guard let bridge else { return .unavailable }
    // Packet-filter probes receive bounded access to the exact contiguous
    // interface unit. A scatter pin cannot provide that byte accessor without
    // another user-memory translation layer, so filtered egress uses the
    // ordinary contiguous publication path instead of bypassing policy.
    guard egressPacketFilterCount == 0 else { return .unavailable }
    guard payloadBytes > 0,
      let destination = wireRemote(for: koid, surface: destination),
      let local = endpointWireSource(
        koid, bound: mailbox.binding.local, wireRemote: destination, at: now)
    else { return .failed(.invalidTuple) }
    if destination == [255, 255, 255, 255], !endpointOptions(koid).broadcast {
      return .failed(.denied)
    }
    let multicast =
      destination.count == 4
      ? destination[0] & 0xf0 == 224
      : destination.count == 16 && destination[0] == 0xff
    let effectiveHops = multicast ? mailbox.binding.multicastTtl : hops
    let overhead = local.count == 4 ? 28 : 48
    let frameBytes = payloadBytes + overhead
    guard frameBytes <= mailbox.egress.byteLimit - mailbox.egress.bytes else {
      return .failed(.invalidTuple)
    }
    let route = UdpRoute(
      family: local.count == 4 ? .v4 : .v6, source: local, destination: destination,
      sourcePort: mailbox.binding.port, destinationPort: destinationPort, hops: effectiveHops,
      mtu: linkMtu, dscp: endpointOptions(koid).dscp ?? 0)
    // Oversize datagrams use the copy-mode IP-fragmentation/refusal path.
    // Make that decision before the payload checksum scan: fallback must
    // not pay one in-place pass and then one copy pass for the same bytes.
    guard frameBytes <= Int(route.mtu) else { return .unavailable }
    // VPN selection owns every egress path, not only copy-mode publishEgress.
    // A referenced scatter train cannot be handed to the tunnel ring as one
    // inner packet without copying, so the endpoint call must fall back to
    // the ordinary contiguous send path, which then captures it fail-closed.
    if let tunnelDestination = NetAddress(destination), tunnelDestination.family == route.family,
      tunnelRoutes.tunnel(for: tunnelDestination) != nil
    {
      return .unavailable
    }
    let payloadSum: UInt32?
    if pump.udpChecksumOffload {
      payloadSum = nil
    } else {
      guard let sum = checksum() else { return .unavailable }
      payloadSum = sum
    }
    // Encode the kernel-owned header in the pump's fixed packet memory. Pin
    // shape validation and fixed registration both finish inside the same
    // synchronous view: after it returns the scratch may encode another
    // packet, while the pin and the referenced-transmit table own their own
    // copies of the header.
    var scatter: TransmitScatterPin?
    let headerOutcome = pump.writeDatagramHeader(
      route, payloadBytes: payloadBytes, payloadChecksum: payloadSum,
      checksumOffload: pump.udpChecksumOffload
    ) { header in
      guard let pinned = pin(header) else { return }
      var vectorBytes: UInt64 = 0
      var shapeValid = pinned.token != 0 && pinned.memory != 0 && pinned.listOffset % 8 == 0
        && pinned.vectors.count >= 2 && pinned.vectors.count <= 65_536
        && pinned.vectors.first?.bytes == UInt32(header.count)
      for vector in pinned.vectors where shapeValid {
        shapeValid = vector.bytes != 0 && UInt64(vector.bytes) - 1 <= UInt64.max - vector.address
        vectorBytes += UInt64(vector.bytes)
        shapeValid = shapeValid && vectorBytes <= UInt64(frameBytes)
      }
      shapeValid = shapeValid && vectorBytes == UInt64(frameBytes)
      guard shapeValid else {
        releasePin(pinned.token)
        return
      }
      guard registerReferencedTransmit(pin: pinned.token, vectors: pinned.vectors, packet: header)
      else {
        releasePin(pinned.token)
        return
      }
      scatter = pinned
    }
    guard let scatter else {
      switch headerOutcome {
      case .invalid:
        return .failed(.invalidTuple)
      case .tooLarge, .noRoom, .written:
        // Oversize datagrams, header scratch exhaustion, pin refusal and
        // fixed registration backpressure all use the copy-mode fallback.
        return .unavailable
      }
    }
    // Pacing state advances only after the pin and its fixed registration
    // both exist. A pin or metadata refusal falls back without charging the
    // flow for a datagram this path never attempted to publish.
    let schedule = pump.scheduleDatagram(route, bytes: frameBytes, at: now, departure: departure)
    let packet = TxPacket(
      process: mailbox.binding.process, flow: schedule.flow, memory: scatter.memory,
      offset: scatter.listOffset, bytes: UInt32(frameBytes), notBefore: schedule.notBefore,
      background: endpointLocalState(koid).background, offloads: pump.udpChecksumOffload ? 1 : 0,
      segmentSize: 0, scatterVectors: UInt32(scatter.vectors.count))
    let forget = referencedTransmitForgetter()
    let published = bridge.publishReferenced(packet, pin: scatter.token) { token, disposition in
      forget(token)
      releasePin(token)
      completion(disposition)
    }
    mailbox.noteSent(bytes: payloadBytes)
    guard published else {
      forget(scatter.token)
      releasePin(scatter.token)
      return .dropped
    }
    return .inFlight(pin: scatter.token)
  }

  /// Whether a sender's transmit time (NET-047) may be queued at `now`:
  /// zero asks for none, and one further ahead than the horizon is refused.
  public static func transmitTimeAllowed(_ departure: UInt64, at now: UInt64) -> Bool {
    departure <= now || departure - now <= NetPump.transmitTimeHorizon
  }

  /// Datagram send honoring SendFlags.More: fragments accumulate per
  /// endpoint and destination until a fragment without More, which emits
  /// exactly one datagram. The accumulated bytes were accepted by earlier
  /// completions; a close drops them, as socket close drops corked data.
  @discardableResult
  public func sendDatagramMore(
    _ koid: UInt64, destination: [UInt8], destinationPort: UInt16, payload: [UInt8],
    hops: UInt8, more: Bool, at now: UInt64, departure: UInt64 = 0
  ) -> EndpointError? {
    payload.withUnsafeBytes { bytes in
      sendDatagramMore(
        koid, destination: destination, destinationPort: destinationPort,
        payloadBytes: payload.count, hops: hops, more: more, at: now, departure: departure
      ) { writer in
        writer.append(PacketBytes(bytes))
      }
    }
  }

  /// Datagram send honoring SendFlags.More whose payload is written
  /// synchronously into fixed cork memory. `write` runs only after endpoint,
  /// destination, transmit-time, egress-budget and cork-capacity admission
  /// has succeeded. If it reports a copy fault or writes a short fragment,
  /// the cork commits nothing and the operation is invalid exactly like the
  /// former copy failure path.
  @discardableResult
  public func sendDatagramMore(
    _ koid: UInt64, destination: [UInt8], destinationPort: UInt16, payloadBytes: Int,
    hops: UInt8, more: Bool, at now: UInt64, departure: UInt64 = 0,
    write: (inout PacketWriter) -> Bool
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    // A corked fragment is not a packet, so it has no transmit time; the
    // fragment that emits the datagram carries the datagram's.
    guard Self.transmitTimeAllowed(departure, at: now), !more || departure == 0 else {
      return .invalidTuple
    }
    guard case .datagram? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let mailbox = pumpMailbox(koid) else { return .unknownEndpoint }
    guard !mailbox.binding.local.isEmpty,
      wireRemote(for: koid, surface: destination) != nil
    else { return .invalidTuple }
    if destination == [255, 255, 255, 255], !endpointOptions(koid).broadcast {
      return .denied
    }
    let pending = mailbox.cork.length
    let headerBytes = mailbox.binding.family == .v4 ? 28 : 48
    guard payloadBytes >= 0,
      pending + payloadBytes + headerBytes <= mailbox.egress.byteLimit - mailbox.egress.bytes
    else { return .invalidTuple }
    let cork = mailbox.applyCorkIfWritten(
      destination: destination, port: destinationPort, payloadBytes: payloadBytes,
      write: write, more: more)
    guard cork.outcome == .held else { return .invalidTuple }
    guard let emit = cork.emit else {
      mailbox.noteSent(bytes: payloadBytes)
      return nil
    }
    let result = sendDatagramTo(
      koid, destination: destination, destinationPort: destinationPort, payload: emit,
      hops: hops, at: now, countApplicationBytes: false, departure: departure)
    if result == nil { mailbox.noteSent(bytes: payloadBytes) }
    return result
  }

  /// UDP connect: fixes the peer tuple on the endpoint's binding so plain
  /// endpointSend works without a per-call destination — §15.1 connect is
  /// not TCP-specific. No handshake, no wire traffic; the completion is
  /// immediate in the provider.
  @discardableResult
  public func connectDatagram(_ koid: UInt64, peer: [UInt8], peerPort: UInt16) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard case .datagram? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let mailbox = pumpMailbox(koid) else { return .unknownEndpoint }
    guard peerPort != 0,
      let wirePeer = wireRemote(for: koid, surface: peer),
      endpointWireSource(koid, bound: mailbox.binding.local, wireRemote: wirePeer, at: clock) != nil
    else {
      return .invalidTuple
    }
    mailbox.binding.peer = peer
    mailbox.binding.peerPort = peerPort
    return nil
  }

  /// The fixed peer of a connected datagram endpoint, nil when unconnected.
  public func datagramPeer(_ koid: UInt64) -> (peer: [UInt8], port: UInt16)? {
    guard let mailbox = pumpMailbox(koid),
      !mailbox.binding.peer.isEmpty, mailbox.binding.peerPort != 0
    else { return nil }
    return (mailbox.binding.peer, mailbox.binding.peerPort)
  }

  /// Bind a raw or ICMP endpoint. Raw NetAddress.port is the IP protocol
  /// selector (zero wildcard); ICMP has a family-fixed protocol and requires
  /// port zero. Raw endpoints are copy taps, so equal tuples do not conflict.
  @discardableResult
  public func bindRawEndpoint(
    _ koid: UInt64, process: UInt64, local: [UInt8], port: UInt16, packets: Int, bytes: Int,
    entitlements: UInt64
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard case .unbound? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard entitlements & Self.networkRaw != 0 else { return .denied }
    guard let proto = endpointProtocol(koid), proto == 2 || proto == 3,
      let endpointFamily = endpointMetadata[koid]?.family
    else { return .unknownEndpoint }
    let family: IpFamily = endpointFamily == 1 ? .v6 : .v4
    let width = family == .v4 ? 4 : 16
    guard local.count == width else { return .invalidTuple }
    let kind: RawEndpointKind = proto == 2 ? .raw : .icmp
    if kind == .raw {
      guard port <= 255 else { return .invalidTuple }
    } else {
      guard port == 0 else { return .invalidTuple }
    }
    // A pre-bind ReceiveBuffer option is part of the endpoint's creation
    // geometry: the fixed mailbox memory is sized to the budget that will
    // actually govern it, rather than allocated small and silently grown.
    let mailboxBytes = endpointOptions(koid).rawReceiveBuffer.map(Int.init) ?? bytes
    guard
      let mailbox = RawMailbox(
        koid: koid, process: process, kind: kind, family: family, local: local,
        protocolNumber: UInt8(port), interface: interface, epoch: epoch,
        packets: packets, bytes: mailboxBytes)
    else { return .invalidTuple }
    guard pump.addRawMailbox(mailbox) else { return .tableFull }
    setBoundTuple(koid, local: local, port: port)
    endpoints[koid] = .raw
    markSignalDirty(koid)
    return nil
  }

  /// Live raw mailbox accessor for endpoint receive operations.
  public func rawMailbox(_ koid: UInt64) -> RawMailbox? {
    pump.rawMailbox(koid)
  }

  /// Send one raw or ICMP endpoint unit. Raw output wraps caller transport
  /// bytes in a kernel-owned IP header. ICMP output additionally owns the
  /// ICMP checksum bytes. Publication loss is ordinary datagram loss.
  @discardableResult
  public func sendRawTo(
    _ koid: UInt64, destination: [UInt8], destinationPort: UInt16, payload: [UInt8],
    hops: UInt8, at now: UInt64
  ) -> EndpointError? {
    guard !applicationPolicy.refuses(koid) else { return .denied }
    guard case .raw? = endpoints[koid] else {
      return endpoints[koid] == nil ? .unknownEndpoint : .wrongState
    }
    guard let mailbox = rawMailbox(koid) else { return .unknownEndpoint }
    let width = mailbox.family == .v4 ? 4 : 16
    guard destination.count == width, !NetPump.wildcard(mailbox.local) else { return .invalidTuple }
    if destination == [255, 255, 255, 255], !endpointOptions(koid).broadcast {
      return .denied
    }
    let transportProtocol: UInt8
    let output: OutputResult
    let baseRoute = RawRoute(
      family: mailbox.family, source: mailbox.local, destination: destination,
      transportProtocol: 0, hops: hops, mtu: linkMtu, dscp: endpointOptions(koid).dscp ?? 0)
    switch mailbox.kind {
    case .raw:
      if mailbox.protocolNumber != 0 {
        guard destinationPort == UInt16(mailbox.protocolNumber) else { return .invalidTuple }
        transportProtocol = mailbox.protocolNumber
      } else {
        guard destinationPort >= 1, destinationPort <= 255 else { return .invalidTuple }
        transportProtocol = UInt8(destinationPort)
      }
      let route = RawRoute(
        family: mailbox.family, source: mailbox.local, destination: destination,
        transportProtocol: transportProtocol, hops: hops, mtu: linkMtu,
        dscp: endpointOptions(koid).dscp ?? 0)
      output = rawOutput(route, payload)
    case .icmp:
      guard destinationPort == 0 else { return .invalidTuple }
      transportProtocol = mailbox.family == .v4 ? 1 : 58
      output = icmpOutput(baseRoute, payload)
    }
    guard case .packet(let packet) = output else { return .invalidTuple }
    let schedule = pump.scheduleRawPacket(
      family: mailbox.family, source: mailbox.local, destination: destination,
      transportProtocol: transportProtocol, bytes: packet.count, at: now)
    _ = publishEgressWithProvenance(
      NetEgress(connection: 0, bytes: packet, notBefore: schedule.notBefore,
        flow: schedule.flow, background: endpointLocalState(koid).background), checksumSeed: false)
    mailbox.noteSent(bytes: payload.count)
    return nil
  }

  /// Copy and dequeue the oldest raw endpoint message atomically inside
  /// worker serialization.
  public func readRawMessage(_ koid: UInt64) -> RawEndpointMessage? {
    guard let mailbox = rawMailbox(koid), mailbox.count > 0 else { return nil }
    let message = mailbox.message(at: 0)
    mailbox.dequeue()
    markSignalDirty(koid)
    return message
  }

  /// Copy a queued raw endpoint message without dequeuing it. The offset is
  /// needed by batched Peek receives, whose later records must inspect later
  /// messages while leaving the entire queue intact.
  public func peekRawMessage(_ koid: UInt64, at offset: Int = 0) -> RawEndpointMessage? {
    guard let mailbox = rawMailbox(koid), offset >= 0, offset < mailbox.count else { return nil }
    return mailbox.message(at: offset)
  }

  /// Record payload bytes a raw receive operation successfully copied.
  public func noteRawReceived(_ koid: UInt64, bytes: Int) {
    rawMailbox(koid)?.noteReceived(bytes: bytes)
  }

  /// Endpoint multicast membership: the pump owns wire-side IGMP/MLD
  /// reporting; this composes the endpoint state the §15.2 MulticastJoin/
  /// MulticastLeave options mutate.
  @discardableResult
  public func joinGroup(_ koid: UInt64, _ group: [UInt8]) -> Bool {
    guard !applicationPolicy.refuses(koid) else { return false }
    let family: IpFamily = group.count == 4 ? .v4 : .v6
    return pump.joinGroup(
      koid, group, source: membershipSource(family), interface: UInt64(interface), at: clock,
      random: { _ in 0 }, publish: { self.publishEgress($0) })
  }

  @discardableResult
  public func leaveGroup(_ koid: UInt64, _ group: [UInt8]) -> Bool {
    pump.leaveGroup(
      koid, group, interface: UInt64(interface), at: clock,
      publish: { self.publishEgress($0) })
  }

  /// Source of this interface's membership reports: the primary IPv4
  /// address, or the IPv6 link-local address (RFC 2710 §3). Before the
  /// interface has one, the unspecified address (RFC 3376 §4.2.13,
  /// RFC 3590).
  private func membershipSource(_ family: IpFamily) -> [UInt8] {
    var position = 0
    while position < interfaceAddresses.count {
      let address = interfaceAddresses[position]
      position += 1
      guard address.family == family, address.valid(at: clock) else { continue }
      if address.address.isUnspecified || Self.isLoopback(address.address) { continue }
      if family == .v4 || Self.isLinkLocal(address.address) { return address.bytes }
    }
    return [UInt8](repeating: 0, count: family == .v4 ? 4 : 16)
  }

  /// Copy and dequeue the oldest queued datagram, atomically inside the
  /// worker's serialization — a peek-then-pop pair would admit a race if
  /// the seam ever split them across passes.
  public func readMailboxMessage(_ koid: UInt64) -> (
    bytes: [UInt8], source: [UInt8], sourcePort: UInt16, receivedAt: UInt64
  )? {
    guard let mailbox = pumpMailbox(koid), mailbox.count > 0 else { return nil }
    let message = mailbox.message(at: 0)
    let copy = (message.bytes, message.source, message.sourcePort, message.receivedAt)
    mailbox.dequeue()
    markSignalDirty(koid)
    return copy
  }

  /// Copy a queued datagram without dequeuing it. Batched Peek receives use
  /// the offset to inspect successive messages while preserving the entire
  /// queue for the consuming receive that follows.
  public func peekMailboxMessage(_ koid: UInt64, at offset: Int = 0) -> (
    bytes: [UInt8], source: [UInt8], sourcePort: UInt16, receivedAt: UInt64
  )? {
    guard let mailbox = pumpMailbox(koid), offset >= 0, offset < mailbox.count else { return nil }
    let message = mailbox.message(at: offset)
    return (message.bytes, message.source, message.sourcePort, message.receivedAt)
  }


  /// Record payload bytes a datagram receive operation successfully copied.
  /// Dequeue itself does not count: close purges and failed copies are not
  /// application delivery.
  public func noteDatagramReceived(_ koid: UInt64, bytes: Int) {
    pumpMailbox(koid)?.noteReceived(bytes: bytes)
  }

  /// §15.2 Broadcast per endpoint: limited-broadcast destinations
  /// (255.255.255.255) refuse egress unless enabled — the socket-standard
  /// SO_BROADCAST gate. Multicast is not broadcast and never gated.
  public func setBroadcastAllowed(_ koid: UInt64, _ allowed: Bool) {
    mutateEndpointOptions(koid) { $0.broadcast = allowed }
  }

  public func broadcastAllowed(_ koid: UInt64) -> Bool {
    endpointOptions(koid).broadcast
  }

  /// §15.2 TypeOfService per endpoint — DSCP marking for datagram egress.
  public func setDscp(_ koid: UInt64, _ dscp: UInt8) {
    mutateEndpointOptions(koid) { $0.dscp = dscp }
    applyPathEmission(koid)
  }

  public func dscp(_ koid: UInt64) -> UInt8 {
    endpointOptions(koid).dscp ?? 0
  }

  /// §15.2 Ttl/HopLimit per endpoint — the datagram send path reads it
  /// instead of baking a constant. 64 default matches socket convention.
  public func setHopLimit(_ koid: UInt64, _ hops: UInt8) {
    mutateEndpointOptions(koid) { $0.hopLimit = hops }
    applyPathEmission(koid)
  }

  /// Live stream mutation for Ttl/HopLimit and TypeOfService. Multipath
  /// sessions apply the endpoint's marking to every attached subflow; a
  /// single-path stream is exactly its one connection. Unbound endpoints
  /// use the stored values when connect constructs the path.
  private func applyPathEmission(_ koid: UInt64) {
    adoptSession(for: koid)
    guard case .stream(let connection, let session)? = endpoints[koid] else { return }
    let options = endpointOptions(koid)
    let hops = options.hopLimit ?? 64
    let dscp = options.dscp ?? 0
    if let session {
      // `withConnectionAccess` re-arms and can detach a terminal subflow;
      // copy the pass-start binding list before opening that mutation path.
      withSessionConnectionSnapshot(session) { id in
        _ = pump.withConnectionAccess(id) { connection in
          connection.setPathEmission(hops: hops, dscp: dscp)
        }
      }
    } else {
      _ = pump.withConnectionAccess(connection) { connection in
        connection.setPathEmission(hops: hops, dscp: dscp)
      }
    }
  }

  public func hopLimit(_ koid: UInt64) -> UInt8 {
    endpointOptions(koid).hopLimit ?? 64
  }

  /// §15.2 MulticastTtl/MulticastLoop mutation on the endpoint's binding.
  @discardableResult
  public func setMulticastTtl(_ koid: UInt64, _ ttl: UInt8) -> Bool {
    guard let mailbox = pumpMailbox(koid) else { return false }
    mailbox.binding.multicastTtl = ttl
    return true
  }

  @discardableResult
  public func setMulticastLoop(_ koid: UInt64, _ loop: Bool) -> Bool {
    guard let mailbox = pumpMailbox(koid) else { return false }
    mailbox.binding.multicastLoop = loop
    return true
  }

  /// §15.2 ReceiveTimestamps toggle per endpoint. When set, datagram
  /// receive completions carry the admission instant in result1.
  public func setReceiveTimestamps(_ koid: UInt64, _ enabled: Bool) {
    mutateEndpointOptions(koid) { $0.receiveTimestamps = enabled }
  }

  public func receiveTimestamps(_ koid: UInt64) -> Bool {
    endpointOptions(koid).receiveTimestamps
  }

  /// Retire one orphaned connection and, when it was the final attached
  /// subflow of an endpoint-destroyed multipath stream, retire that session
  /// shape as well. Endpoint-owned sessions intentionally survive the loss
  /// of every subflow so break-before-make can rejoin them; an orphan has no
  /// endpoint owner which can request that rejoin, so zero remaining
  /// subflows is its reclamation point.
  private func removeClosingConnection(_ connection: UInt64, session: UInt64) {
    pump.remove(connection)
    forgetClosing(connection)
    if session != 0, pump.sessionInfo(session)?.subflows == 0 {
      pump.removeSession(session)
    }
  }

  private func serviceClosingStreams(at now: UInt64) {
    // The fixed snapshot is the same pass copy the dictionary form iterated;
    // servicing one orphan may remove it from the table being walked.
    precondition(closingSnapshot.isEmpty)
    closingStreams.forEach { connection, deadline, application, session in
      guard closingSnapshot.append(
        connection: connection, deadline: deadline, application: application, session: session)
      else { preconditionFailure() }
    }
    while let (connection, deadline, _, session) = closingSnapshot.popFirst() {
      guard pump.state(of: connection) != nil else {
        forgetClosing(connection)
        continue
      }
      // Orphans no longer have write/shutdown owners. Immediate output
      // drain and the write-shut FIN are event-driven inside TCP, so close
      // servicing is the event source until the connection reaches a
      // terminal state or the Linger deadline aborts it. The tracked session
      // word survives terminal-service detachment, which is exactly why the
      // closing record owns it.
      _ = pump.serviceConnection(connection, at: now, publish: { self.publishEgress($0) })
      guard let state = pump.state(of: connection) else {
        forgetClosing(connection)
        continue
      }
      // FIN-WAIT-2 means our FIN — hence every earlier byte — was
      // acknowledged; TIME_WAIT is even later. Linger governs that drain,
      // never the peer's own close or the standardized quiet interval.
      // Keep tracking only so the orphan is reclaimed at closed.
      if state == .finWait2 || state == .timeWait, deadline != 0 {
        closingStreams.setDeadline(connection, to: 0)
      }
      if state != .finWait2, state != .timeWait, deadline != 0, now >= deadline {
        _ = pump.reset(connection, at: now, publish: { self.publishEgress($0) })
        removeClosingConnection(connection, session: session)
        continue
      }
      if state == .closed || state == .reset || state == .timedOut {
        removeClosingConnection(connection, session: session)
      }
    }
  }

  /// §15.2 Linger as a u32 close deadline in seconds. Zero is the socket
  /// default: close remains graceful in the background. A positive deadline
  /// preserves graceful draining until it expires, then aborts the orphan.
  @discardableResult
  public func setLinger(_ koid: UInt64, seconds: UInt32) -> Bool {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 0 else { return false }
    mutateEndpointOptions(koid) { $0.lingerSeconds = seconds }
    return true
  }

  public func linger(_ koid: UInt64) -> UInt32? {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 0 else { return nil }
    return endpointOptions(koid).lingerSeconds ?? 0
  }

  /// §15.2 BindToInterface endpoint state. The worker is the serialized
  /// generation of exactly one interface, so an exact name match is the
  /// route constraint itself: every bind, listener, connection and datagram
  /// egress of this worker is already confined to that interface. Unknown
  /// names are rejected rather than silently becoming unconstrained. The
  /// fixed form is the worker's canonical comparison; empty clears the
  /// binding.
  @discardableResult
  public func setBindToInterface(_ koid: UInt64, name: InterfaceName) -> EndpointError? {
    guard endpoints[koid] != nil else { return .unknownEndpoint }
    if name.isEmpty {
      mutateEndpointOptions(koid) { $0.bindToInterface = nil }
      return nil
    }
    guard interfaceName == name else { return .invalidTuple }
    mutateEndpointOptions(koid) { $0.bindToInterface = name }
    return nil
  }

  /// Hosted byte-array form of fixed BindToInterface mutation. The bytes
  /// must spell one valid UTF-8 interface identity; invalid or overlong
  /// input is an invalid tuple, never a lossy different identity.
  @discardableResult
  public func setBindToInterface(_ koid: UInt64, name: [UInt8]) -> EndpointError? {
    guard let fixedName = InterfaceName(name) else { return .invalidTuple }
    return setBindToInterface(koid, name: fixedName)
  }

  /// Empty means unbound. nil means the endpoint object is unknown.
  public func bindToInterface(_ koid: UInt64) -> [UInt8]? {
    guard endpoints[koid] != nil else { return nil }
    return endpointOptions(koid).bindToInterface?.bytes ?? []
  }

  /// Stream endpoint buffer state. ReceiveBuffer is pre-negotiation state:
  /// TCP window scaling fixes receive capacity at connect/listen, so a live
  /// stream cannot honestly resize it. SendBuffer is dynamic backpressure:
  /// a shrink never drops accepted payload, it only refuses fresh admission
  /// until acknowledgments drain the excess.
  @discardableResult
  public func setStreamBuffer(_ koid: UInt64, receive: Bool, bytes: UInt32) -> Bool {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 0 else { return false }
    if receive {
      guard bytes > 0, bytes <= 1_048_576, case .unbound? = endpoints[koid] else { return false }
      mutateEndpointOptions(koid) { $0.streamReceiveBuffer = bytes }
      return true
    }
    // A stream's output memory is fixed at connection creation (NET-107).
    // Refuse a budget that memory can never honestly hold instead of
    // storing it and failing connect, or worse reporting it while the
    // connection runs smaller.
    guard Int(bytes) <= TcpConnection.outputByteCapacity else { return false }
    mutateEndpointOptions(koid) { $0.streamSendBuffer = bytes }
    if case .stream(let connection, let session)? = endpoints[koid] {
      if let session {
        return pump.setSessionSendBufferLimit(session, bytes: Int(bytes))
      }
      return pump.withConnectionAccess(connection, { $0.setSendBufferLimit(Int(bytes)) }) == true
    }
    return true
  }

  public func streamBuffer(_ koid: UInt64, receive: Bool) -> UInt32? {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 0 else { return nil }
    let options = endpointOptions(koid)
    if receive {
      if let configured = options.streamReceiveBuffer { return configured }
      if case .stream(let connection, let session)? = endpoints[koid] {
        if let session, let bytes = pump.sessionReceiveBufferLimit(session) {
          return UInt32(bytes)
        }
        if session == nil, let bytes = pump.withConnectionAccess(connection, { $0.receiveBufferBytes }) {
          return UInt32(bytes)
        }
      }
      return 65_536
    }
    if let configured = options.streamSendBuffer { return configured }
    if case .stream(let connection, let session)? = endpoints[koid] {
      if let session, let bytes = pump.sessionSendBufferLimit(session) { return UInt32(bytes) }
      if session == nil,
        let bytes = pump.withConnectionAccess(connection, { $0.sendBufferLimit })
      {
        return UInt32(bytes)
      }
    }
    return 1 << 20
  }

  private func configuredStreamReceiveBytes(_ koid: UInt64, fallback: Int) -> Int {
    endpointOptions(koid).streamReceiveBuffer.map(Int.init) ?? fallback
  }
  private func configuredStreamSendBytes(_ koid: UInt64) -> Int? {
    endpointOptions(koid).streamSendBuffer.map(Int.init)
  }

  /// §15.2 datagram queue byte budgets. They are endpoint state from
  /// creation onward, so setting them before bind survives the bind; a live
  /// shrink never drops already queued traffic, it only refuses new admission
  /// or egress until the older traffic drains.
  @discardableResult
  public func setDatagramBuffer(_ koid: UInt64, receive: Bool, bytes: UInt32) -> Bool {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 1,
      bytes <= 16 * 1024 * 1024
    else { return false }
    if receive {
      if let mailbox = pumpMailbox(koid), !mailbox.setReceiveBufferBytes(Int(bytes)) {
        return false
      }
      mutateEndpointOptions(koid) { $0.datagramReceiveBuffer = bytes }
    } else {
      if let mailbox = pumpMailbox(koid), !mailbox.setSendBufferBytes(Int(bytes)) {
        return false
      }
      mutateEndpointOptions(koid) { $0.datagramSendBuffer = bytes }
    }
    return true
  }

  public func datagramBuffer(_ koid: UInt64, receive: Bool) -> UInt32? {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 1 else { return nil }
    // Absence means the endpoint-standard default; bind records a nonstandard
    // composition budget when no explicit pre-bind option replaced it.
    let options = endpointOptions(koid)
    return (receive ? options.datagramReceiveBuffer : options.datagramSendBuffer) ?? 1 << 20
  }

  /// Raw/ICMP endpoint receive-byte budgets have the same endpoint-from-
  /// creation lifecycle as datagram budgets. SendBuffer stays unsupported:
  /// raw output is built and published immediately and has no endpoint-owned
  /// egress accumulation whose budget could be exact.
  @discardableResult
  public func setRawReceiveBuffer(_ koid: UInt64, bytes: UInt32) -> Bool {
    guard endpoints[koid] != nil, let proto = endpointProtocol(koid), proto == 2 || proto == 3,
      bytes <= 16 * 1024 * 1024
    else { return false }
    if let mailbox = rawMailbox(koid), !mailbox.setReceiveBufferBytes(Int(bytes)) {
      return false
    }
    mutateEndpointOptions(koid) { $0.rawReceiveBuffer = bytes }
    return true
  }

  public func rawReceiveBuffer(_ koid: UInt64) -> UInt32? {
    guard endpoints[koid] != nil, let proto = endpointProtocol(koid), proto == 2 || proto == 3
    else { return nil }
    return endpointOptions(koid).rawReceiveBuffer ?? 1 << 20
  }

  /// §15.2 ReceiveErrorQueue toggle for datagram endpoints. Like the buffer
  /// budgets it is endpoint state from creation onward. Disabling purges a
  /// queued transient extended error; fatal errors are independent of the
  /// option and survive, matching Linux IP_RECVERR's split.
  @discardableResult
  public func setReceiveErrorQueue(_ koid: UInt64, _ enabled: Bool) -> Bool {
    guard endpoints[koid] != nil, endpointProtocol(koid) == 1 else { return false }
    mutateEndpointOptions(koid) { $0.receiveErrorQueue = enabled }
    if let mailbox = pumpMailbox(koid) {
      mailbox.receiveErrorQueue = enabled
      if !enabled, mailbox.icmpError?.extended == true {
        _ = mailbox.takeIcmpError()
      }
    }
    return true
  }

  public func receiveErrorQueue(_ koid: UInt64) -> Bool {
    endpointOptions(koid).receiveErrorQueue
  }

  /// Live mailbox accessor for the receive seam — EndpointReceive
  /// operations resolve the endpoint's mailbox through this and drive
  /// their own registered-receive delivery.
  public func pumpMailbox(_ koid: UInt64) -> UdpMailbox? {
    pump.mailbox(koid)
  }

  /// Register a posted receiveFrom destination for direct input fill when
  /// the endpoint has no already queued datagrams. Queued bytes keep the
  /// legacy copy path so older input is never bypassed by a later call.
  func registerDatagramReceive(
    _ koid: UInt64, capacity: Int, write: @escaping (PacketBytes) -> Bool
  ) -> UInt64? {
    guard let mailbox = pumpMailbox(koid), mailbox.count == 0 else { return nil }
    let token = nextDirectDatagramToken
    nextDirectDatagramToken = nextDirectDatagramToken &+ 1
    if nextDirectDatagramToken == 0 { nextDirectDatagramToken = 1 }
    return mailbox.postDirectReceivePacket(token: token, capacity: capacity, write: write)
      ? token : nil
  }

  @discardableResult
  func withdrawDatagramReceive(_ koid: UInt64, token: UInt64) -> Bool {
    pumpMailbox(koid)?.withdrawDirectReceive(token: token) == true
  }

  func takeDatagramDirectCompletion(_ koid: UInt64, token: UInt64) -> DirectDatagramCompletion? {
    pumpMailbox(koid)?.takeDirectCompletion(token: token)
  }

  // MARK: - endpoint info (WORKER.md §6)

  /// §15 endpoint state as the info topic reports it.
  public enum EndpointState: Equatable {
    case unbound
    case bound
    case listening
    case connecting
    case established
    case closing
    case closed
  }

  /// Info snapshot: state plus application-level byte counters and the
  /// multipath subflow count when a session adopted the stream.
  public struct EndpointInfoSnapshot: Equatable {
    public let state: EndpointState
    public let bytesSent: UInt64
    public let bytesReceived: UInt64
    public let subflows: Int
  }

  /// EndpointInfo composition. Plain-stream counters come from the
  /// connection mechanism; multipath counters come from the session
  /// endpoint surface. State uses the live session when the leading
  /// connection has failed.
  public func endpointInfo(of koid: UInt64) -> EndpointInfoSnapshot? {
    adoptSession(for: koid)
    guard let binding = endpoints[koid] else { return nil }
    switch binding {
    case .unbound:
      return EndpointInfoSnapshot(
        state: boundTuples[koid] != nil ? .bound : .unbound,
        bytesSent: 0, bytesReceived: 0, subflows: 0)
    case .listener:
      return EndpointInfoSnapshot(state: .listening, bytesSent: 0, bytesReceived: 0, subflows: 0)
    case .datagram:
      let mailbox = pumpMailbox(koid)
      return EndpointInfoSnapshot(
        state: .bound, bytesSent: mailbox?.bytesSent ?? 0,
        bytesReceived: mailbox?.bytesReceived ?? 0, subflows: 0)
    case .raw:
      let mailbox = pump.rawMailbox(koid)
      return EndpointInfoSnapshot(
        state: .bound, bytesSent: mailbox?.bytesSent ?? 0,
        bytesReceived: mailbox?.bytesReceived ?? 0, subflows: 0)
    case .tunnel:
      let counters = tunnelObjects.withTunnel(koid) { (sent: $0.sentBytes, received: $0.receivedBytes) }
      return EndpointInfoSnapshot(
        state: .bound, bytesSent: counters?.sent ?? 0,
        bytesReceived: counters?.received ?? 0, subflows: 0)
    case .stream(let connection, let session):
      let (sent, received) = pump.withConnectionAccess(connection, { c in
        (c.bytesSent, c.bytesReceived)
      }) ?? (0, 0)
      let state: EndpointState
      switch streamState(koid) {
      case .synSent, .synReceived:
        state = .connecting
      case .established:
        state = .established
      case .finWait1, .finWait2, .closeWait, .closing, .lastAck, .timeWait:
        state = .closing
      case .closed, .reset, .timedOut:
        state = .closed
      case .idle:
        state = .connecting
      case .none:
        state = .closed
      }
      if let session, let info = pump.sessionInfo(session) {
        return EndpointInfoSnapshot(
          state: state, bytesSent: info.bytesSent, bytesReceived: info.bytesReceived,
          subflows: info.subflows)
      }
      return EndpointInfoSnapshot(
        state: state, bytesSent: sent, bytesReceived: received,
        subflows: session != nil ? 1 : 0)
    }
  }

  // MARK: - the loop pass

  /// One serialized pass (WORKER.md §4): ingress demux, timer expiry,
  /// operation polling, then loopback reinjection inside the same pass —
  /// the ≤ 8 µs loopback target forbids a cross-pass hop.
  ///
  /// `permit`/`datagramPermit` are the packet-filter probes of §21.3.2;
  /// the worker itself is policy-free.
  /// Readiness rendering hook (§3.4/§15.3): the object-layer integration
  /// sets this once — after each pass, endpoints whose computed signals
  /// changed since the last rendering report (koid, bits) through it.
  /// Headers update under the object observer lock in the sink, never
  /// here: the worker stays object-layer-free.
  public var signalSink: ((UInt64, UInt32) -> Void)? {
    didSet {
      // Installing the renderer after endpoints already exist is legal:
      // their current bits have never been rendered, so every live endpoint
      // is dirty exactly once. This initialization scan is not part of the
      // per-pass hot loop.
      if oldValue == nil, signalSink != nil {
        endpoints.forEach { koid, _ in markSignalDirty(koid) }
      }
    }
  }
  func markSignalDirty(_ koid: UInt64) {
    guard signalSink != nil else { return }
    // Endpoint geometry bounds distinct live endpoints, and destruction
    // removes stale invalidations before its endpoint record can be reused.
    precondition(endpointSignalDirty.insert(koid))
  }

  /// Time of the latest pass — providers time their emissions from it.
  public private(set) var clock: UInt64 = 0

  /// The next time this task must run even if no syscall or ingress arrives:
  /// the earlier of a transport timer and a paced packet becoming due in the
  /// interface queue. Without the queue half, a successfully published but
  /// future-dated loopback packet could sleep forever behind its own pacing
  /// metadata — the connection has already done its part and may have no
  /// retransmission timer of its own.
  public func nextDeadline() -> UInt64? {
    // A stream finished with a pinned source after this pass polled its
    // send: the next pass is due now so the send completes.
    if !streamReferenceSink.isEmpty { return clock }
    let transport = pump.nextDeadline()
    guard let departure = bridge?.nextDeparture() else { return transport }
    guard let transport else { return departure }
    return min(transport, departure)
  }

  /// Run one serialized pass. `permit` is the optional hosted TCP-segment
  /// policy boundary; omitting it is unconditional admission and never
  /// renders the fixed wire packet into that compatibility form (decision
  /// NET-191). `datagramPermit` is the hosted array policy boundary;
  /// `datagramPacketPermit` reads the packet where it lies. When both
  /// datagram policies are present both must admit, with the packet-view
  /// policy first. Omitting both is the ordinary unconditional admission
  /// and renders no datagram copies in coalesced UDP or contiguous loopback
  /// input (decisions NET-185 and NET-186).
  public func runPass(
    at now: UInt64,
    permit: ((TcpSegment) -> Bool)? = nil,
    datagramPacketPermit: ((UInt64, UInt32, PacketBytes) -> Bool)? = nil,
    datagramPermit: ((UInt64, UInt32, [UInt8]) -> Bool)? = nil
  ) {
    clock = now
    let publish = publishEgress
    // Fixed-memory inputs render for an array-shaped policy only when that
    // policy is actually consulted: RSS-staged packets and train segments
    // live in their fixed input or re-heading memory, and loopback frames
    // live in the fixed ring.
    let datagramPacketPolicy: (UInt64, UInt32, PacketBytes) -> Bool
    if let datagramPacketPermit {
      datagramPacketPolicy = { process, interface, packet in
        datagramPacketPermit(process, interface, packet)
          && (datagramPermit?(process, interface, packetCopy(packet)) ?? true)
      }
    } else if let datagramPermit {
      datagramPacketPolicy = { process, interface, packet in
        datagramPermit(process, interface, packetCopy(packet))
      }
    } else {
      datagramPacketPolicy = { _, _, _ in true }
    }
    // Attachments change only between passes, on this task. RSS staging,
    // coalesced UDP trains and loopback reinjection use the packet-view
    // hooks directly because their bytes never need a hosted array inside
    // the input chain (decision NET-187).
    let endpointPacketFilter = endpointDeliveryFilterPacket()

    // 1. ingress: every staged frame through the wire chain where it lies.
    // `withFirstPacket` removes the slot only after the whole input chain
    // returns, so a tunnel injection or other reentrant delivery made by
    // that input cannot overwrite the packet still being parsed.
    while ingress.pending != 0 {
      ingress.withFirstPacket { input in
        let frame = input.bytes
        // Leaving RSS staging ends the kernel-memory reservation a tunnel
        // injection made at submission. The fixed slot itself is retired by
        // `withFirstPacket` after this serialized iteration.
        if let source = input.tunnel, tunnelObjects.contains(source) {
          _ = tunnelObjects.withTunnel(source) { $0.completeInjection(bytes: frame.count) }
          markSignalDirty(source)
        }
        // Packet-filter probes are the first network consumer of an ingress
        // interface unit. They run before GRO splitting, reassembly or
        // transport demux because those stages would change the packet shape
        // the interface delivered. A consuming verdict never falls through
        // to ordinary demux.
        guard ingressPacketFilterAdmits(frame, at: now) else { return }
        // A driver-reported coalesced train never enters the wire chain as
        // one frame: its merged payload is not a valid singleton datagram.
        // Splitting re-heads each slice into an independent wire packet and
        // admits it through the ordinary mailbox demux — endpoint-visible
        // semantics are exactly those of uncoalesced traffic.
        if input.offloads & 4 != 0, input.segmentSize > 0 {
          // A coalesced train is not a valid singleton datagram. If this
          // generation did not negotiate UDP segmentation receive offload the
          // report is outside the driver contract and the frame must drop,
          // never be reinterpreted byte-wise as ordinary input.
          if udpReceiveOffload {
            _ = pump.inputDatagramTrain(
              frame, segmentSize: Int(input.segmentSize), interface: interface, epoch: epoch,
              at: now,
              permit: datagramPacketPolicy, endpointFilter: endpointPacketFilter)
          }
          return
        }
        // A coalesced TCP train is one stream's in-order run under the first
        // segment's headers. It enters the wire chain once, as the single
        // segment it stands for, so demux, option parsing and the receive
        // queue are paid once for the run. The per-segment checksums are gone,
        // so the driver's checksum report is the only proof the bytes arrived
        // intact: without the negotiated capabilities or that report the
        // frame is outside the driver contract and drops.
        var coalescedSegmentSize = 0
        var validated = checksumReceiveOffload && input.offloads & 1 != 0
        // A coalescing report that does not say what was merged cannot be
        // read as one packet either.
        if input.offloads & 8 != 0, input.offloads & 6 == 0 { return }
        if input.offloads & 0xa == 0xa, input.segmentSize > 0 {
          guard tcpReceiveCoalescing, validated,
            restateTcpTrain(input.mutableBytes, segmentSize: Int(input.segmentSize))
          else { return }
          coalescedSegmentSize = Int(input.segmentSize)
          validated = true
        }
        _ = pump.inputWire(
          frame, interface: interface, epoch: epoch, mtu: Int(linkMtu), at: now,
          permit: permit, initial: entropy,
          initialForPath: { (self.initialSequence(for: $0, at: now), self.entropy().1) },
          canPromote: { true },
          canPromoteListener: { self.acceptQueueHasRoom($0) },
          accept: { connection, listener in
            self.queuePromotion(connection: connection, listener: listener)
          }, datagramPermit: datagramPacketPolicy,
          publish: publish,
          checksumValidated: validated,
          icmp6ErrorSource: { (replyDestination: NetAddress, originalDestination: NetAddress) in
            self.icmp6ErrorSource(
              replyDestination: replyDestination, originalDestination: originalDestination, at: now)
          }, endpointFilter: endpointPacketFilter, coalescedSegmentSize: coalescedSegmentSize)
      }
    }

    adoptPumpSessions()

    // 2. timers: retransmission, persist, TLP, keepalive, cork, sessions.
    pump.expire(at: now, publish: publish)
    pump.serviceMemberships(at: now, publish: publish)
    drainStreamReleases()
    serviceClosingStreams(at: now)

    // 3. operations: poll each once; drop the completed. Receives consume
    // readable bytes, accepts consume promotions and connect completion
    // observes a state transition. Even when a poll remains pending,
    // recomputing that one endpoint is cheaper than proving which operation
    // kind could not have changed readiness.
    operationStore.table.service(at: now) { markSignalDirty($0) }

    // 4. loopback: first retire every due frame from the interface's fair
    //    transmit queue into reinjection, then reinject inside the same
    //    pass until empty. Egress a looped frame produces re-enters the
    //    fair queue; the outer loop drains it again when its departure
    //    time is already due, so a conforming paced packet still cannot
    //    leapfrog the interface scheduler.
    let loopbackInputFilter: (PacketBytes) -> Bool = {
      self.ingressPacketFilterAdmits($0, at: now)
    }
    while true {
      if loopback, let bridge {
        _ = bridge.drain(at: now, congested: false) { bytes, _, _, _, _ in
          // The bridge-owned byte view ends with this synchronous transmit
          // callback. Reinjection copies it into the pump's fixed ring; a
          // full ring is transmit backpressure and leaves the bridge packet
          // queued for a later pass.
          self.pump.publishLoopback(PacketBytes(bytes))
        }
      }
      guard pump.loopbackPending else { break }
      _ = pump.drainLoopbackPacketViews(
        interface: interface, epoch: epoch, mtu: Int(linkMtu), at: now,
        permit: permit, initial: entropy,
        initialForPath: { (self.initialSequence(for: $0, at: now), self.entropy().1) },
        canPromote: { true },
        canPromoteListener: { self.acceptQueueHasRoom($0) },
        accept: { connection, listener in
          self.queuePromotion(connection: connection, listener: listener)
        },
        datagramPermit: datagramPacketPolicy, publish: publish,
        icmp6ErrorSource: { (replyDestination: NetAddress, originalDestination: NetAddress) in
          self.icmp6ErrorSource(
            replyDestination: replyDestination, originalDestination: originalDestination, at: now)
        },
        inputFilter: loopbackInputFilter,
        endpointFilter: endpointPacketFilter)
    }

    adoptPumpSessions()

    // Accepted TCP output is kernel-owned even when a transmit ring or tunnel
    // was full. Retry those refusals once at the serialized pass boundary;
    // ordinary congestion/Nagle inhibition stays timer- or ACK-driven instead.
    pump.serviceEgressRetry(at: now, publish: publish)

    // 5. readiness: translate pump object invalidations into endpoint koids,
    //    then recompute only those endpoints. Delivery after loopback so one
    //    pass settles input before anyone observes it. Draining happens even
    //    with no sink installed: transition and invalidation queues are pump
    //    input evidence, not a per-renderer backlog.
    pump.drainSignalObjects { object in
      switch object {
      case .connection(let id):
        if let koid = streamEndpointByConnection[id] { markSignalDirty(koid) }
      case .listener(let id):
        if let koid = listenerEndpointById[id] { markSignalDirty(koid) }
      case .session(let id):
        if let koid = streamEndpointBySession[id] { markSignalDirty(koid) }
      case .datagram(let koid), .raw(let koid):
        markSignalDirty(koid)
      }
    }
    pump.drainTransitions { connection, _, _ in
      if let koid = streamEndpointByConnection[connection] {
        markSignalDirty(koid)
      } else if let session = pump.sessionFor(connection: connection),
        let koid = streamEndpointBySession[session]
      {
        markSignalDirty(koid)
      }
    }
    if let signalSink {
      // Render the invalidations present when the pass started. A sink that
      // itself dirties an endpoint does not extend this drain indefinitely;
      // exactly as with the previous snapshot copy, that invalidation is
      // rendered by a later serialized pass.
      var pendingInvalidations = endpointSignalDirty.count
      while pendingInvalidations > 0, let koid = endpointSignalDirty.popFirst() {
        pendingInvalidations -= 1
        guard endpoints[koid] != nil else { continue }
        let bits = endpointSignals(koid)
        if endpointLocalState(koid).lastSignaled != bits {
          mutateEndpointLocalState(koid) { $0.lastSignaled = bits }
          signalSink(koid, bits)
        }
      }
    }
  }

  /// Egress publication seam: with a bridge attached, frames enter the
  /// fair queue; without one they accumulate for direct driver drain.
  func publishEgress(_ egress: NetEgress) -> Bool {
    publishEgressWithProvenance(egress, checksumSeed: true)
  }

  /// `checksumSeed` is egress-path provenance. Pump-generated TCP/UDP uses
  /// the interface seed contract when its checksum offload is enabled; raw
  /// endpoints pass false because their transport bytes are wire-exact user
  /// data rather than kernel checksum seeds.
  private func publishEgressWithProvenance(_ original: NetEgress, checksumSeed: Bool) -> Bool {
    var egress = original
    if let range = original.payloadReference {
      // A segment naming a source the stream already gave up has nowhere to
      // read from. It is consumed: the connection is past needing it.
      guard let source = streamSources.source(range.source) else { return true }
      if let outcome = publishReferencedStream(original, range, source) { return outcome }
      // Unreadable memory is refused like a full queue; the connection's
      // retransmission limit then ends it.
      guard let whole = materializeReferencedStream(original, range) else { return false }
      egress = whole
    }
    // §21.3 packet filters run before VPN selection or interface queueing.
    // A drop is intentional filter loss and therefore a consumed publication
    // (true), never transport backpressure that would retry the same packet
    // forever. Redirect reuses the tunnel capture path; a missing or wrong
    // endpoint kind fails closed as a drop, while a live full tunnel remains
    // ordinary egress backpressure for reliable transports.
    if egressPacketFilterCount != 0 {
      switch evaluatePacketFilters(bytes: egress.bytes, direction: .egress, flow: egress.flow) {
      case .pass(let mark):
        egress = withPacketMark(egress, mark)
      case .drop:
        return true
      case .redirect(let endpoint):
        guard packetFilterRedirectEndpointValid(endpoint) else { return true }
        return captureInTunnel(egress, koid: endpoint, checksumSeed: checksumSeed) == .captured
      }
    }
    // §21.3.3 traffic selection happens before every physical transmission
    // path, including loopback reinjection. A selected packet never leaks
    // onto the interface because the tunnel queue is full or the endpoint
    // is mid-teardown: publication failure is transport backpressure/loss.
    if let koid = egress.bytes.withPacketBytes({ tunnelRoutes.tunnel(forPacket: $0) }) {
      return captureInTunnel(egress, koid: koid, checksumSeed: checksumSeed) == .captured
    }
    // Checksum-offload marking uses the same egress-path provenance as
    // tunnel completion. Raw endpoints may intentionally emit complete or
    // even invalid wire checksums; only kernel-encoded seed packets may ask
    // hardware to finish them.
    var offloads: UInt32 = 0
    var segmentSize: UInt32 = 0
    if egress.bytes.count >= 20 {
      let v4 = egress.bytes[0] == 0x45
      let proto = v4 ? egress.bytes[9] : egress.bytes[6]
      if checksumSeed, proto == 6, pump.tcpChecksumOffload { offloads |= 1 }
      if proto == 6, egress.tcpSegmentSize > 0,
        pump.tcpSegmentationFrameBytes >= egress.bytes.count
      {
        offloads |= 2
        segmentSize = egress.tcpSegmentSize
      }
      if proto == 17 {
        if checksumSeed, pump.udpChecksumOffload, egress.udpChecksumPartial { offloads |= 1 }
        // UDP segmentation is explicit train composition, never the fate of
        // one oversized endpoint datagram. Copy-mode endpoint egress is at
        // most the MTU after IPv6 source fragmentation or is refused for
        // Don't-Fragment IPv4, so no automatic segmentation mark is needed
        // here. The branch remains the exact guard for a deliberately
        // merged train submitted through the segmentation API.
        let mtu = Int(linkMtu)
        let overhead = v4 ? 28 : 48
        if pump.udpSegmentationOffload, egress.bytes.count > mtu, mtu > overhead {
          offloads |= 4
          segmentSize = UInt32(mtu - overhead)
        }
      }
    }
    if loopback {
      // There is no conforming unqueued loopback fast path: §21.5 applies
      // to every interface. A missing bridge is composition damage, so
      // fail closed into transport backpressure rather than bypass pacing.
      guard let bridge else { return false }
      return bridge.publish(egress, offloads: offloads, segmentSize: segmentSize)
    }
    if let bridge { return bridge.publish(egress, offloads: offloads, segmentSize: segmentSize) }
    return driverQueue.enqueue(egress)
  }
}
