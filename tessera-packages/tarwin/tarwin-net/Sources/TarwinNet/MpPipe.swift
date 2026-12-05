/// The session pipe: one MPTCP session's data path, binding scheduler,
/// receive plane and subflow connections into a single ordered stream.
/// Subflow TcpConnections stay owned by the pump/endpoint composition —
/// the pipe coordinates them through `inout` service points, in the same
/// serialized style as NetPump. One pipe per session, keyed by tuple at
/// composition level.
///
/// Usage protocol per subflow, all inside the composition's serialization:
/// - after `connection.input(segment)`: `input(subflow:connection:)`
///   drains mapping/control events into the session receive plane and
///   pushes the plane's acknowledgment position back down.
/// - when the subflow is writable: `service(subflow:connection:now:write:)`
///   moves scheduler assignments into the connection. The write closure
///   is the connection's own emit — the pipe never touches the wire.
/// - endpoint writes go to `write`, reads come from `read`.
public struct MpPipe {
  public private(set) var session: MpPipeSession
  private var scheduler: MpPipeScheduler
  private var plane: MpPipeReceivePlane
  /// Endpoint SendBuffer budget for this session's connection-level send
  /// plane. Shrinking never discards already accepted data; it only stops
  /// further admission until subflow/data acknowledgments drain the excess.
  public private(set) var sendBufferLimit = MpPipeScheduler.byteCapacity
  /// Assignments consumed from the plane but not yet fully written into
  /// their subflow. TcpConnection.write has cork semantics — it refuses
  /// while output is pending — so a service cycle can meet a full pipe.
  /// The mapping stays installed at `next`. Before publication it may be
  /// shortened if the current window or MSS no longer fits the slice.
  /// Entries are fixed memory sized to the pipe's subflow capacity
  /// (decision NET-126); they store mappings rather than payload pointers,
  /// with the send stream lending its ring view back at each service pass.
  private var pending: MpPendingTable
  /// Hosted owner of the pending-assignment storage, intermediate exactly
  /// like the readable and integrity stores until the whole pipe layout
  /// becomes owner-supplied.
  private let pendingStore: MpPendingStore
  /// Endpoint ReceiveBuffer capacity for the session's reassembly surface.
  /// Ordered bytes waiting for the application plus bytes held out of order
  /// never exceed it. The first attached subflow replaces the standalone
  /// default with the receive capacity negotiated for that subflow; a peer
  /// cannot make the session grow merely by adding paths.
  public private(set) var receiveBufferLimit: Int
  /// Ordered reassembly output waiting for the endpoint, over memory fixed
  /// at pipe creation (decision NET-122). The receive budget can never
  /// exceed this storage, so admission remains exactly what the memory
  /// holds rather than what a growing array could lazily become.
  private var readable: MpReadableRing
  /// Hosted owner of the ring's storage. The pipe conversion is partial:
  /// when the rest of the object graph converts, this memory becomes the
  /// composition owner's supply exactly as the mailbox conversions did.
  private let readableStore: MpReadableStore
  private var finDelivered = false
  /// Session fast-close: once either direction fires, the pipe carries
  /// no more data. Required subflow resets are emitted during service.
  public private(set) var fastClosed = false
  /// Middlebox fallback detection per subflow (RFC 8684 §3.7): acknowledg-
  /// ment facts feed the machines on every input; decisions surface as
  /// control events and act where the action is protocol mechanics. The
  /// machines live in owner memory fixed at pipe creation (decision
  /// NET-123): a session's subflow registry is memory geometry like the
  /// connection table's slots, so a registration the table cannot hold is
  /// refused rather than lazily grown into.
  private var integrity: MpIntegrityTable
  /// Hosted owner of the table's storage, exactly as `readableStore`
  /// owns the ring's: when the rest of the pipe converts, this memory
  /// becomes the composition owner's supply.
  private let integrityStore: MpIntegrityStore
  /// Initial-subflow option stripping is only safely recoverable before
  /// any joined subflow has ever been added.
  private var joinedSubflowAdded = false
  private var initialSubflow: UInt64?
  /// The first DSN must stay on the initial path while its key proof is owed.
  private var initialMappingRequired: Bool
  /// At least one valid DSS was received on the initial path.
  private(set) var dssPathValidated = false
  /// Every per-subflow fact the pipe carries: the retryable reset
  /// obligations, the MP_FAIL fallback exchanges, the removal-probe
  /// machines and the address-id associations, in owner memory fixed at
  /// pipe creation (decision NET-127). One entry exists exactly while its
  /// subflow is registered, so the facts of a session are memory geometry
  /// like the integrity registry itself rather than lazily grown
  /// dictionaries. The wire-order event FIFOs below are fixed memory too
  /// (decision NET-128): control events and address echoes are typed data
  /// for the composition, not per-subflow mechanism state, and their full
  /// rings are composition backpressure rather than growth.
  private var facts: MpSubflowFacts
  /// Hosted owner of the facts table's storage, exactly as
  /// `integrityStore` owns the registry's.
  private let factsStore: MpFactsStore
  /// The sole subflow carrying infinite-mapping fallback. The session-wide
  /// decision is separate and irreversible: even if that subflow later dies,
  /// RFC 8684 §3.7 forbids returning to MPTCP or joining replacement paths.
  private var infiniteFallbackSubflow: UInt64?
  private var infiniteFallbackSession = false
  public var fellBackToTcp: Bool { infiniteFallbackSession }
  /// The reset obligations a subflow can carry — middlebox interference,
  /// DSS-format violation, peer and local fast-close, fallback and
  /// withdrawal — the removal-probe machines and the address-id
  /// associations all live in the facts table (NET-127). Removal probes
  /// keep their RFC 8684 courtesy semantics there: an unanswered exchange
  /// closes with its activity generation attached so a valid response
  /// arriving before publication still cancels closure.
  ///
  /// Valid peer advertisements awaiting their ADD_ADDR echo, deduplicated
  /// in a fixed owner-memory FIFO. Publication removes an echo only after
  /// the subflow accepts it, so egress refusal is retry rather than loss.
  private var addressEchoes: MpAddressEchoQueue
  private let addressEchoStore: MpAddressEchoStore
  /// Typed control events drained from subflows, in wire order.
  public enum ControlEvent: Equatable {
    /// Peer advertises an address with a validated HMAC, or echoes one
    /// of our advertisements without a proof.
    case addressAdded(id: UInt8, address: [UInt8], port: UInt16?, echo: Bool)
    case addressRemoved(ids: [UInt8])
    /// Peer re-marked the subflow backup/primary.
    case priority(backup: Bool)
    /// Peer closed the session fast; subflow resets remain service-owned.
    case fastClose
    /// Infinite-mapping fallback signal (RFC 8684 §3.7).
    case fail
    /// Peer reset one subflow at multipath level (RFC 8684 §3.6). The
    /// pipe drops non-transient resets from scheduling immediately;
    /// transient ones surface for composition policy.
    case subflowReset(id: UInt64, transient: Bool, reason: UInt8)
  }
  /// Render one fixed-memory event in the hosted endpoint surface's array
  /// form. The queue remains the ordering authority; rendering happens only
  /// when composition drains it.
  private func hostedControlEvent(_ event: MpControlEvent) -> ControlEvent {
    switch event.kind {
    case .addressAdded:
      var address: [UInt8] = []
      var index = 0
      while index < event.address.count {
        address.append(event.address[index])
        index += 1
      }
      return .addressAdded(id: event.addressId, address: address, port: event.port, echo: event.echo)
    case .addressRemoved:
      var ids: [UInt8] = []
      var index = 0
      while index < event.removed.count {
        ids.append(event.removed[index])
        index += 1
      }
      return .addressRemoved(ids: ids)
    case .priority:
      return .priority(backup: event.backup)
    case .fastClose:
      return .fastClose
    case .fail:
      return .fail
    case .subflowReset:
      return .subflowReset(id: event.subflow, transient: event.transient, reason: event.reason)
    }
  }

  /// Surface one control fact after the input admission proof has reserved
  /// its slot. A refusal here is therefore owner-memory corruption, not a
  /// wire-pressure condition the pipe may silently drop.
  private func publishControl(_ event: MpControlEvent) {
    precondition(controlEvents.append(event))
  }

  /// The same events in fixed owner memory before the hosted drain API
  /// renders them into arrays. A full ring is memory geometry: input stops
  /// taking further control evidence from subflow rings until composition
  /// drains the surface, so peer ordering is never silently rewritten.
  private var controlEvents: MpControlQueue
  private let controlEventStore: MpControlEventStore

  public init(session: MpSession, receiveBufferLimit: Int = 1 << 20) {
    precondition((1...1_048_576).contains(receiveBufferLimit))
    // Validated by the precondition: creation memory is exactly the initial
    // budget, so a valid limit always formats.
    let store = MpReadableStore(capacity: receiveBufferLimit)!
    readableStore = store
    readable = MpReadableRing(store.bytes)!
    // The fixed subflow capacity is small and always valid, so its table
    // always formats.
    let machines = MpIntegrityStore()
    integrityStore = machines
    integrity = MpIntegrityTable(formatting: machines.words, capacity: MpIntegrityStore.subflows)!
    let assignments = MpPendingStore()
    pendingStore = assignments
    // The store uses the integrity capacity, a small valid constant, so
    // formatting cannot fail.
    pending = MpPendingTable(formatting: assignments.words, capacity: MpPendingStore.subflows)!
    let factStore = MpFactsStore()
    factsStore = factStore
    facts = MpSubflowFacts(formatting: factStore.words, capacity: MpFactsStore.subflows)!
    let events = MpControlEventStore()
    controlEventStore = events
    controlEvents = MpControlQueue(
      formatting: events.words, capacity: MpControlEventStore.events)!
    let echoes = MpAddressEchoStore()
    addressEchoStore = echoes
    addressEchoes = MpAddressEchoQueue(
      formatting: echoes.words, capacity: MpAddressEchoStore.echoes)!
    self.session = MpPipeSession(freezing: session)
    self.receiveBufferLimit = receiveBufferLimit
    scheduler = MpPipeScheduler(idsn: session.localIdsn &+ 1)
    plane = MpPipeReceivePlane(idsn: session.peerIdsn &+ 1, byteCapacity: receiveBufferLimit)
    switch session.role {
    case .initiator: initialMappingRequired = true
    case .responder: initialMappingRequired = false
    }
  }

  /// Adopt the endpoint receive capacity carried by the first subflow.
  /// Composition calls this once at attachment; after negotiation a stream
  /// receive buffer cannot honestly resize.
  /// False, keeping the current budget, when the memory fixed at creation
  /// cannot hold the adopted capacity: a budget the storage cannot honor
  /// would misreport admission. Composition sizes creation memory to the
  /// largest receive capacity it negotiates, so a refusal is owner geometry
  /// damage rather than peer pressure, and the smaller current budget stays
  /// safe because unadmitted bytes simply remain in the subflow window.
  /// Adoption after input is refused as well: the fixed reassembly plane
  /// cannot rewrite positions underneath data the wire already carried.
  @discardableResult
  mutating func adoptReceiveBufferLimit(_ bytes: Int) -> Bool {
    precondition((1...1_048_576).contains(bytes))
    guard bytes <= readable.capacity, plane.adoptCapacity(bytes) else { return false }
    receiveBufferLimit = bytes
    return true
  }

  private var receiveOccupancy: Int { readable.count + plane.heldBytes }
  private var receiveBufferRemaining: Int { max(0, receiveBufferLimit - receiveOccupancy) }

  mutating func setInitialLocalAddress(_ address: [UInt8]) -> Bool {
    session.setInitialLocalAddress(address)
  }
  mutating func restrictPeerSourceJoins(address: [UInt8], port: UInt16) {
    session.restrictPeerSourceJoins(address: address, port: port)
  }
  mutating func reserveLocalAddress(_ address: [UInt8], id: UInt8) -> Bool {
    session.reserveLocalAddress(address, id: id)
  }
  mutating func joinParameters(localAddress: [UInt8]) -> (nonce: UInt32, addressId: UInt8)? {
    session.joinParameters(localAddress: localAddress)
  }
  mutating func attachSessionSubflow(_ subflow: MpSession.Subflow, id: UInt64) -> Bool {
    guard session.attach(subflow) else { return false }
    // Registration precedes attachment (the pump adds the subflow before
    // the session adopts it), so the facts entry exists here.
    _ = facts.setAddressIds(id, peer: subflow.remoteAddressId, local: subflow.localAddressId)
    return true
  }
  /// Begin local withdrawal of every subflow using one of the removed
  /// address IDs. Scheduler membership ends immediately so no new mapping
  /// uses the dying path; failure semantics stay deferred until TCP itself
  /// proves the close cannot complete.
  mutating func withdrawLocalAddresses(_ ids: Set<UInt8>) -> Set<UInt64> {
    var affected: Set<UInt64> = []
    // Collect before mutating: the scan reads the facts table while the
    // marks write it, so the two never overlap in one access.
    var matched: [UInt64] = []
    facts.forEach { subflow in
      if let localId = facts.localId(of: subflow), ids.contains(localId), hasSubflow(subflow) {
        matched.append(subflow)
      }
    }
    for subflow in matched {
      affected.insert(subflow)
      _ = facts.mark(subflow, .withdrawalClosure)
      scheduler.removeSubflow(subflow)
    }
    return affected
  }
  mutating func detachSessionSubflow(path: TcpPath) {
    _ = session.detach(
      local: path.local, remote: path.remote, localPort: path.localPort, remotePort: path.remotePort)
  }
  /// Mint a join using the pipe-owned session's address and nonce state.
  public mutating func mintJoin(localAddress: [UInt8], backup: Bool = false) -> MpJoinHandshake? {
    session.joinInitiator(localAddress: localAddress, backup: backup)?.handshake
  }

  /// Register one established subflow. Composition installs scheduler mode
  /// before registering it; the first subflow is marked explicitly. False,
  /// changing nothing, when the fixed table cannot hold a further subflow:
  /// the join is then refused exactly as a connection beyond the table's
  /// slots is, and composition never wires the subflow into the session.
  @discardableResult
  public mutating func addSubflow(_ id: UInt64, mss: UInt64, first: Bool = false) -> Bool {
    guard integrity.insert(id, role: first ? .initial : .joined) else { return false }
    // The facts capacity matches the integrity registry's and entries die
    // with their registration, so a live subflow always finds a free
    // entry; failure here is owner-memory corruption, not wire pressure.
    precondition(facts.insert(id))
    guard scheduler.addSubflow(id, mss: mss) else {
      _ = facts.remove(id)
      integrity.remove(id)
      return false
    }
    if first { initialSubflow = id }
    else { joinedSubflowAdded = true }
    return true
  }
  public mutating func removeSubflow(_ id: UInt64) {
    // If another subflow survived, its authenticated join already proved
    // the peer knows the keys even though the initial path is gone.
    if initialSubflow == id { initialMappingRequired = false }
    _ = pending.remove(id)
    // Every per-subflow fact dies with the registration, before the
    // subflow id can be reused.
    _ = facts.remove(id)
    if infiniteFallbackSubflow == id { infiniteFallbackSubflow = nil }
    scheduler.removeSubflow(id)
    scheduler.subflowFailed(id)
    integrity.remove(id)
  }
  public mutating func setBackup(_ id: UInt64, _ isBackup: Bool) {
    scheduler.setBackup(id, isBackup)
  }
  /// Test/introspection surface: the scheduler's current backup marking.
  public func isBackup(_ id: UInt64) -> Bool { scheduler.isBackup(id) }
  func hasPendingControl(_ id: UInt64) -> Bool {
    facts.failResetDsn(of: id) != nil || isFailAckOwed(id) || facts.marked(id, .reverseFailAck)
      || facts.marked(id, .interferenceReset)
      || facts.marked(id, .protocolReset)
      || facts.marked(id, .fastCloseReset)
      || facts.marked(id, .outboundFastCloseReset)
      || facts.marked(id, .fallbackReset)
      || facts.marked(id, .withdrawalClosure)
      || isRemovalProbeOwed(id)
      || isRemovalResetOwed(id)
      || !addressEchoes.isEmpty
  }
  private func isFailAckOwed(_ id: UInt64) -> Bool {
    if case .owed = facts.failAck(of: id) { return true }
    return false
  }
  func failAckDeadline(_ id: UInt64) -> UInt64? {
    if case .awaiting(_, let deadline, _) = facts.failAck(of: id) { return deadline }
    return nil
  }
  private func isRemovalProbeOwed(_ id: UInt64) -> Bool {
    if case .owed = facts.probe(of: id) { return true }
    return false
  }
  private func isRemovalResetOwed(_ id: UInt64) -> Bool {
    if case .closing = facts.probe(of: id) { return true }
    return false
  }
  private func removalProbeActivity(_ id: UInt64) -> UInt64? {
    switch facts.probe(of: id) {
    case .awaiting(_, _, _, let activity), .closing(let activity):
      return activity
    default:
      return nil
    }
  }
  func removalProbeDeadline(_ id: UInt64) -> UInt64? {
    if case .awaiting(let deadline, _, _, _) = facts.probe(of: id) { return deadline }
    return nil
  }
  /// One held assignment with its payload lent back out of the scheduler's
  /// fixed ring. A table entry without such a view is an owner-memory
  /// invariant violation, never peer input: the both-levels rule keeps the
  /// bytes lent until after service either publishes or drops the entry.
  private func pendingChunk(_ id: UInt64)
    -> (mapping: MpMapping, payload: PacketBytes, installed: Bool)?
  {
    guard let mapping = pending.mapping(of: id) else { return nil }
    guard let payload = scheduler.payloadView(for: mapping) else { preconditionFailure() }
    return (mapping, payload, pending.installed(id))
  }
  func hasPendingService(_ id: UInt64, writableBytes: Int, canPersist: Bool) -> Bool {
    if hasPendingControl(id) { return true }
    guard let chunk = pendingChunk(id) else { return false }
    let room = max(writableBytes, canPersist ? 1 : 0)
    return room > 0 && (chunk.payload.count <= room
      || scheduler.canShortenUnsent(chunk.mapping, to: room))
  }
  func hasSubflow(_ id: UInt64) -> Bool { integrity.contains(id) }

  /// Enter connection-wide infinite fallback on the sole live subflow.
  /// The outbound infinite mapping itself is connection mechanics armed at
  /// the next service point; the pipe records the irreversible session
  /// decision here so input, scheduling and join policy share one truth.
  private mutating func beginInfiniteFallback(_ id: UInt64, reverseFail: Bool) {
    guard infiniteFallbackSubflow == nil, integrity.contains(id) else { return }
    infiniteFallbackSubflow = id
    infiniteFallbackSession = true
    initialMappingRequired = false
    // ADD_ADDR echo is multipath address signaling; the infinite mapping
    // has ended that operation. Clearing it here keeps one now-unpublishable
    // obligation from head-of-line blocking every later service obligation.
    addressEchoes.removeAll()
    // Once the infinite mapping speaks, only one subflow may carry data.
    // Remove every other path from scheduling immediately, return its
    // unacknowledged connection data to the survivor's schedulable set, and
    // owe a retryable plain TCP reset at that subflow's service point.
    var others: [UInt64] = []
    integrity.forEach { if $0 != id { others.append($0) } }
    for other in others {
      _ = pending.remove(other)
      scheduler.removeSubflow(other)
      scheduler.subflowFailed(other)
      _ = facts.mark(other, .fallbackReset)
    }
    if reverseFail { _ = facts.mark(id, .reverseFailAck) }
  }

  private mutating func scheduleInterferenceReset(_ id: UInt64) {
    publishControl(.subflowReset(id: id, transient: false, reason: 6))
    _ = pending.remove(id)
    scheduler.removeSubflow(id)
    scheduler.subflowFailed(id)
    _ = facts.mark(id, .interferenceReset)
  }

  // MARK: endpoint surface

  /// Resize the session payload budget. Zero is exact: no fresh payload
  /// enters the plane, while previously accepted bytes drain normally.
  @discardableResult
  public mutating func setSendBufferLimit(_ bytes: Int) -> Bool {
    guard bytes >= 0, bytes <= MpPipeScheduler.byteCapacity else { return false }
    sendBufferLimit = bytes
    return true
  }
  public var sendBufferRemaining: Int {
    max(0, sendBufferLimit - scheduler.bufferedBytes)
  }

  /// Append connection-level data. False after the fin or fast-close, and
  /// false when the endpoint SendBuffer budget cannot own every byte — the
  /// caller writes only a prefix it already sized through
  /// `sendBufferRemaining`, so accepting part of `data` here would hide the
  /// exact backpressure boundary.
  @discardableResult
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    guard !fastClosed, data.count <= sendBufferRemaining else { return false }
    return scheduler.write(data)
  }
  @discardableResult
  public mutating func writeFin() -> Bool { !fastClosed && scheduler.writeFin() }

  /// Adopt TFO data outside DSS space and reserve any unacknowledged SYN
  /// suffix as the first mapping before session writes can be scheduled.
  mutating func adoptFastOpen(subflow id: UInt64, connection: inout TcpConnection) -> Bool {
    if let unacknowledged = connection.fastOpenMappingPayload {
      // The scheduler's memory is shared by every value copy, so the old
      // transaction shape cannot copy the value and discard it on failure.
      // Adoption is valid only on a pristine plane; every failure before
      // publication rewinds the exact tail it wrote.
      guard scheduler.bufferedBytes == 0,
        scheduler.nextDataSequence == session.localIdsn &+ 1,
        scheduler.write(unacknowledged)
      else { return false }
      guard let (mapping, payload) = scheduler.assignment(
        subflow: id, limit: unacknowledged.count)
      else {
        _ = scheduler.discardUnassignedTail(unacknowledged.count)
        return false
      }
      guard payload.count == unacknowledged.count,
        connection.bindFastOpenMapping(dsn: mapping.dsn)
      else {
        scheduler.subflowFailed(id)
        _ = scheduler.discardUnassignedTail(unacknowledged.count)
        return false
      }
    }
    // The prefix is taken destructively, so prove the ring room first:
    // the bytes were admitted under the connection's own receive capacity,
    // which the adopted budget matches when memory geometry is correct, so
    // a refusal here is owner geometry damage rather than wire pressure.
    guard connection.fastOpenPrefixBytes <= readable.remaining else { return false }
    let prefix = connection.takeFastOpenPrefix()
    if !prefix.isEmpty {
      precondition(prefix.withUnsafeBytes { readable.append($0) })
    }
    return true
  }

  /// Start option R once, closing the session surface immediately and
  /// retaining one MP_FASTCLOSE RST obligation per active subflow.
  mutating func beginFastClose() -> Bool {
    guard !fastClosed, !integrity.isEmpty else { return false }
    fastClosed = true
    readable.removeAll()
    // Collect before mutating: the scan reads the table while the insert
    // writes pipe state, so the two never overlap in one access.
    var live: [UInt64] = []
    integrity.forEach { live.append($0) }
    for subflow in live { _ = facts.mark(subflow, .outboundFastCloseReset) }
    return true
  }

  /// Start option R if needed and attempt its reset on this subflow.
  /// Failure leaves the reset pending for the next service cycle.
  @discardableResult
  @_disfavoredOverload
  public mutating func fastclose(
    subflow id: UInt64, connection: inout TcpConnection, emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard hasSubflow(id) else { return false }
    if !fastClosed { _ = beginFastClose() }
    guard facts.marked(id, .outboundFastCloseReset),
      connection.resetWithMultipathFastClose(receiverKey: session.peerKey, emit: emit)
    else { return false }
    removeSubflow(id)
    return true
  }
  /// Ordered connection-level bytes for the endpoint, first-copy-wins.
  public mutating func read(upTo limit: Int) -> [UInt8] {
    let n = min(limit, readable.count)
    guard n > 0 else { return [] }
    var out = [UInt8](repeating: 0, count: n)
    // The ring copies exactly n bytes into n bytes of destination.
    let copied = out.withUnsafeMutableBytes { readable.copyPrefix(upTo: n, into: $0) }
    readable.consume(copied)
    return out
  }
  /// The same ordered prefix without consuming it. Endpoint Peek must be
  /// exact for multipath streams too: retransmitted or cross-subflow bytes
  /// are already reassembled once here, so copying the prefix cannot affect
  /// the data acknowledgment or a later ordinary read.
  public func peek(upTo limit: Int) -> [UInt8] {
    let n = min(limit, readable.count)
    guard n > 0 else { return [] }
    var out = [UInt8](repeating: 0, count: n)
    _ = out.withUnsafeMutableBytes { readable.copyPrefix(upTo: n, into: $0) }
    return out
  }
  public var readableBytes: Int { readable.count }
  public var finished: Bool { finDelivered }

  // MARK: subflow service points

  /// Move scheduler assignments into one subflow connection. The write
  /// closure must be the connection's write emit; the pipe assigns the
  /// mapping first, then writes exactly the assigned slice — the contract
  /// the connection's external mode depends on. Returns bytes moved.
  @discardableResult
  @_disfavoredOverload
  public mutating func service(
    subflow id: UInt64, connection: inout TcpConnection, at now: UInt64,
    limit: Int, emit: (TcpEmission) -> Bool
  ) -> Int {
    if facts.marked(id, .outboundFastCloseReset) {
      _ = fastclose(subflow: id, connection: &connection, emit: emit)
      return 0
    }
    if facts.marked(id, .fastCloseReset) {
      guard connection.resetForSubflow(at: now, emit: emit) else { return 0 }
      removeSubflow(id)
      return 0
    }
    if facts.marked(id, .protocolReset) {
      guard connection.resetForMultipathError(reason: 1, at: now, emit: emit) else { return 0 }
      removeSubflow(id)
      return 0
    }
    if let failure = facts.failResetDsn(of: id) {
      guard connection.resetWithMultipathFail(dataSequence: failure, at: now, emit: emit)
      else { return 0 }
      _ = facts.clearFailReset(id)
      _ = pending.remove(id)
      removeSubflow(id)
      return 0
    }
    if facts.marked(id, .interferenceReset) {
      guard connection.resetForMultipathError(reason: 6, at: now, emit: emit) else { return 0 }
      removeSubflow(id)
      return 0
    }
    if facts.marked(id, .fallbackReset) {
      guard connection.resetForSubflow(at: now, emit: emit) else { return 0 }
      removeSubflow(id)
      return 0
    }
    guard !fastClosed else { return 0 }
    if infiniteFallbackSubflow == id, !connection.beginMultipathInfiniteFallback() { return 0 }
    if facts.marked(id, .reverseFailAck) {
      // The reverse option names this direction's current fallback boundary.
      // There was no reverse checksum failure, so the first unsent data
      // position is the exact point from which the infinite mapping speaks.
      guard connection.sendMultipathFail(
        dataSequence: scheduler.nextDataSequence, at: now, emit: emit)
      else { return 0 }
      _ = facts.unmark(id, .reverseFailAck)
      return 0
    }
    var failAckDue = false
    var failAckDsn: UInt64 = 0
    var failAckNextInterval = connection.removalProbeInterval
    var failAckWasAwaiting = false
    switch facts.failAck(of: id) {
    case .none:
      break
    case .owed(let failingDsn):
      failAckDue = true
      failAckDsn = failingDsn
    case .awaiting(let failingDsn, let deadline, let interval):
      failAckWasAwaiting = true
      if now >= deadline {
        failAckDue = true
        failAckDsn = failingDsn
        failAckNextInterval = min(60_000_000_000, interval * 2)
      }
    }
    if failAckDue {
      guard connection.sendMultipathFail(dataSequence: failAckDsn, at: now, emit: emit) else {
        // Wire backpressure is not network loss: return to the immediate
        // publication state rather than consuming a retransmission slot.
        if failAckWasAwaiting { _ = facts.setFailAck(id, .owed(dsn: failAckDsn)) }
        return 0
      }
      _ = facts.setFailAck(id, .awaiting(
        dsn: failAckDsn, deadline: tcpLater(now, failAckNextInterval),
        interval: failAckNextInterval))
      return 0
    }
    let probeState = facts.probe(of: id)
    if case .none = probeState {
      // No probe machine carries service work for this subflow.
    } else if !connection.canProbeRemovalPath {
      _ = facts.setProbe(id, .none)
    } else {
      var nextProbe: (interval: UInt64, attempts: UInt8)?
      var closeDeadPath = false
      switch probeState {
      case .none:
        break
      case .owed:
        nextProbe = (connection.removalProbeInterval, 0)
      case .awaiting(let deadline, let previous, let count, let activity):
        if now >= deadline {
          if count >= 3 {
            _ = facts.setProbe(id, .closing(activity: activity))
            closeDeadPath = true
          } else {
            nextProbe = (min(60_000_000_000, previous * 2), count)
          }
        }
      case .closing:
        closeDeadPath = true
      }
      if closeDeadPath {
        guard connection.resetForSubflow(at: now, emit: emit) else { return 0 }
        removeSubflow(id)
        return 0
      }
      if let nextProbe {
        guard connection.sendRemovalProbe(at: now, emit: emit) else { return 0 }
        _ = facts.setProbe(id, .awaiting(
          deadline: tcpLater(now, nextProbe.interval), interval: nextProbe.interval,
          attempts: nextProbe.attempts + 1,
          activity: connection.peerActivityGeneration))
        return 0
      }
    }
    if !addressEchoes.isEmpty {
      var echo = [UInt8](repeating: 0, count: MpAddressEchoQueue.bodyLimit)
      let sent = echo.withUnsafeMutableBytes { room in
        var writer = PacketWriter(room)
        guard addressEchoes.peek(into: &writer) else { return false }
        return connection.sendMultipathControl(body: writer.written, at: now, emit: emit)
      }
      guard sent else { return 0 }
      addressEchoes.dropFirst()
      return 0
    }
    if facts.marked(id, .withdrawalClosure), !pending.contains(id) {
      guard connection.finish(at: now, emit: emit) else { return 0 }
      _ = facts.unmark(id, .withdrawalClosure)
      return 0
    }
    if initialSubflow == id, !connection.needsInitialCapableData {
      initialMappingRequired = false
    }
    if let initialSubflow, initialMappingRequired, id != initialSubflow { return 0 }
    let room = min(limit, max(connection.writableBytes, connection.canQueuePersistByte ? 1 : 0))
    if !pending.contains(id) {
      // Size by what the connection can fully take this cycle: partial
      // writes corrupt the mapping binding, so the grant never exceeds
      // the writable allowance.
      guard room > 0 else { return 0 }
      guard let (mapping, _) = scheduler.assignment(
        subflow: id, limit: room, allowFinOnPayload: !connection.needsInitialCapableData)
      else { return 0 }
      // One entry per live subflow always fits the table sized to the
      // subflow registry; failure here is owner-memory corruption.
      precondition(pending.insert(mapping))
    }
    guard var chunk = pendingChunk(id) else { return 0 }
    if chunk.payload.count > room, room > 0 {
      guard !chunk.installed || connection.hasUnsentMapping(chunk.mapping),
        let shortened = scheduler.shortenUnsent(chunk.mapping, to: room)
      else { return 0 }
      if chunk.installed { connection.shortenUnsentMapping(chunk.mapping, to: room) }
      chunk.mapping = shortened
      guard let shortenedPayload = scheduler.payloadView(for: shortened) else {
        preconditionFailure()
      }
      chunk.payload = shortenedPayload
      precondition(pending.store(shortened, installed: chunk.installed))
    }
    if !chunk.installed {
      guard connection.assignMapping(
        dsn: chunk.mapping.dsn, payloadBytes: chunk.payload.count, fin: chunk.mapping.dataFin)
      else {
        _ = pending.remove(id)
        return 0
      }
      chunk.installed = true
      precondition(pending.markInstalled(id, true))
    }
    // Standalone fin: no payload rides, so the DATA_FIN travels on the
    // subflow's TCP FIN instead — the mapping table entry the assignment
    // installed is exactly what the FIN segment's DSS emission looks up.
    if chunk.payload.isEmpty, chunk.mapping.dataFin {
      guard connection.finish(at: now, emit: emit) else { return 0 }
      _ = pending.remove(id)
      return 0
    }
    // A window or MSS change after assignment must not turn a retry into
    // a partial write with a mapping for the original, longer slice.
    guard connection.writableBytes >= chunk.payload.count
      || (chunk.payload.count == 1 && connection.canQueuePersistByte)
    else { return 0 }
    let written = connection.write(chunk.payload, at: now, emit: emit)
    if written == chunk.payload.count {
      _ = pending.remove(id)
      if initialSubflow == id, !connection.needsInitialCapableData {
        initialMappingRequired = false
      }
      return written
    }
    if written == 0 {
      // Corked: output pending or window closed. The exact slice retries
      // next service — the binding never corrupts.
      return 0
    }
    // A partial write corrupts the mapping binding irrecoverably: the
    // subflow cannot continue this session. Composition must size limits
    // by effective MSS and window so this never happens; when it does,
    // the honest answer is subflow failure, not silent skew.
    _ = pending.remove(id)
    scheduler.subflowFailed(id)
    return written
  }

  /// Post-input bookkeeping for one subflow: drain the connection's
  /// multipath events into the session plane together with the payload
  /// bytes they carried, then push the plane's acknowledgment position
  /// back down. Session-mode subflows are pipe-owned end to end — the
  /// endpoint never reads the connection directly, so the pipe draining
  /// the subflow receive window is correct ownership, not a shortcut.
  /// Call after every `connection.input` on a session subflow.
  public mutating func input(subflow id: UInt64, connection: inout TcpConnection) {
    if let activity = removalProbeActivity(id), activity != connection.peerActivityGeneration {
      _ = facts.setProbe(id, .none)
    }
    if fastClosed {
      connection.discardMultipathEvents()
      return
    }
    if connection.multipathProtocolResetPending {
      if !facts.marked(id, .protocolReset) {
        // This is generated wire evidence too: leave the subflow ring and
        // its protocol-reset latch undisturbed until the composition
        // surface has room, rather than dropping the truth destructively.
        guard !controlEvents.isFull else { return }
        _ = facts.mark(id, .protocolReset)
        publishControl(.subflowReset(id: id, transient: false, reason: 1))
        _ = pending.remove(id)
        _ = facts.setFailAck(id, .none)
        _ = facts.clearFailReset(id)
        _ = facts.unmark(id, .interferenceReset)
        scheduler.removeSubflow(id)
        scheduler.subflowFailed(id)
      }
      connection.discardMultipathEvents()
      return
    }
    if connection.drainMultipathInfiniteFallback() {
      beginInfiniteFallback(id, reverseFail: false)
    }
    while let pendingEvent = connection.peekMultipathInbound() {
      let payloadLength = max(0, Int(pendingEvent.length) - (pendingEvent.fin ? 1 : 0))
      // Receive memory admission is atomic at mapping granularity: either
      // the whole mapping enters the session plane or it stays inside the
      // subflow's TCP receive window, where ordinary flow control holds the
      // peer. The data ACK cannot pass a mapping left there, so a failed
      // subflow never makes its sender discard data the session still needs.
      var memoryDelta = plane.uncoveredPayloadBytes(dsn: pendingEvent.dsn, length: payloadLength)
      if memoryDelta > receiveBufferRemaining, plane.heldBytes > 0,
        plane.coversTip(dsn: pendingEvent.dsn, length: payloadLength)
      {
        // Reassembly storage is discretionary for data the data ACK has not
        // reached. Never let it deadlock the gap mapping: discard it unacked
        // and the sender's connection-level retransmission restores it.
        plane.discardHeld(from: plane.tip)
        memoryDelta = plane.uncoveredPayloadBytes(dsn: pendingEvent.dsn, length: payloadLength)
      }
      guard memoryDelta <= receiveBufferRemaining,
        let event = connection.takeMultipathInbound()
      else { break }
      var bytes: [UInt8] = []
      if payloadLength > 0 {
        _ = connection.read(upTo: payloadLength) { (piece: PacketBytes) in
          bytes.append(contentsOf: piece.base)
          return true
        }
      }
      // A short read means the events and the byte stream diverged —
      // a wire violation the plane tolerates by position, never by count.
      let length = min(bytes.count, payloadLength)
      var emitted: [UInt8] = []
      let completed = plane.receive(
        dsn: event.dsn, payload: bytes.prefix(length)[...], dataFin: event.fin
      ) { emitted.append(contentsOf: $0) }
      // Admission above charged exactly these bytes against the budget the
      // ring storage was formatted to hold, so a refusal is impossible in
      // correct geometry: it means owner memory smaller than the budget.
      if !emitted.isEmpty {
        precondition(emitted.withUnsafeBytes { readable.append($0) })
      }
      if completed { finDelivered = true }
    }
    // Fixed-memory admission is atomic before any destructive drain: every
    // queued control/reset/integrity fact can surface at most one control
    // event, and every queued control option conservatively reserves one
    // echo slot. When composition has not drained those surfaces, the wire
    // evidence remains in the subflow's own bounded rings. That is the
    // backpressure the fixed layout means; it is never silent reordering
    // or growth.
    let surfaceNeeded = connection.multipathSurfaceEventUpperBound + 1
    let echoReserve = connection.multipathControlEventCount
    guard controlEvents.freeCount >= surfaceNeeded,
      addressEchoes.freeCount >= echoReserve
    else {
      connection.overrideDataAck(plane.dataAck)
      return
    }
    while true {
      var controlBody = [UInt8](repeating: 0, count: MpSubflowEvents.controlBodyLimit)
      let taken: (subtype: UInt8, count: Int)? = controlBody.withUnsafeMutableBytes { room in
        var writer = PacketWriter(room)
        guard let subtype = connection.takeMultipathControl(into: &writer) else { return nil }
        return (subtype, writer.count)
      }
      guard let taken else { break }
      controlBody.removeLast(controlBody.count - taken.count)
      let event = (subtype: taken.subtype, body: controlBody)
      switch event.subtype {
      case 3:
        if let decoded = MpAddAddr.decode(event.body[...]) {
          // The HMAC proof is protocol mechanics, not policy: a forged
          // address never reaches composition. Echoes carry no proof by
          // wire definition — they surface unverified by design.
          if !decoded.echoing {
            let expect = mpAddAddrHmac(
              ownKey: session.peerKey, peerKey: session.localKey, addressId: decoded.addressId,
              address: decoded.address, port: decoded.port, sha256: sha256)
            guard decoded.truncatedHmac == expect else { break }
            let echo = MpAddAddr(
              echoing: true, addressId: decoded.addressId, address: decoded.netAddress,
              port: decoded.port, mac: MpTruncatedMac()).encode()
            precondition(echo.withUnsafeBytes { addressEchoes.append(PacketBytes($0)) })
            guard session.recordPeerAdvertisement(
              id: decoded.addressId, address: decoded.address, port: decoded.port,
              sourcePort: connection.path.remotePort)
            else { break }
          }
          publishControl(
            .addressAdded(
              id: decoded.addressId, address: decoded.netAddress, port: decoded.port,
              echo: decoded.echoing))
        }
      case 4:
        if let decoded = MpRemoveAddr.decode(event.body[...]) {
          var removedEvent = MpRemoveAddr()
          var removed: [UInt8] = []
          var removeIndex = 0
          while removeIndex < decoded.count {
            let addressId = decoded[removeIndex]
            if session.withdrawPeerAddress(id: addressId) {
              removed.append(addressId)
              precondition(removedEvent.append(addressId))
            }
            removeIndex += 1
          }
          if !removed.isEmpty {
            let ids = Set(removed)
            // Collect before mutating: the scan reads the facts table
            // while arming the probes writes it.
            var probeSubflows: [UInt64] = []
            facts.forEach { subflow in
              if let peerId = facts.peerId(of: subflow), ids.contains(peerId) {
                probeSubflows.append(subflow)
              }
            }
            for subflow in probeSubflows { _ = facts.setProbe(subflow, .owed) }
            publishControl(.addressRemoved(removedEvent))
          }
        }
      case 5:
        if let decoded = MpPrio.decode(event.body[...]) {
          // MP_PRIO is protocol mechanics, not policy: the peer's marking
          // of the subflow it arrived on binds this scheduler directly
          // (RFC 8684 §3.3.4 — absent an address id, the option speaks
          // for its own subflow). Surfacing stays for observability.
          scheduler.setBackup(id, decoded.backup)
          publishControl(.priority(backup: decoded.backup))
        }
      case 6:
        if MpFail.decode(event.body[...]) != nil {
          // RFC 8684 §3.7 makes reverse MP_FAIL the peer's proof when we
          // initiated the checksum-fallback exchange. Without such a pending
          // exchange the same option is unsolicited proof of failure in the
          // other direction, and this host MUST answer MP_FAIL in reverse.
          // Either way the whole session falls back behind infinite mappings.
          let expectingReverse: Bool
          if case .none = facts.failAck(of: id) {
            expectingReverse = false
          } else {
            expectingReverse = true
          }
          _ = facts.setFailAck(id, .none)
          // With multiple subflows an MP_FAIL is the affected subflow's
          // failure signal and its data reinjects elsewhere. The reverse-
          // MP_FAIL session fallback exchange exists for the contiguous
          // single-subflow case; multi-subflow termination is keyed by the
          // infinite mapping itself.
          if integrity.count == 1 {
            beginInfiniteFallback(id, reverseFail: !expectingReverse)
          }
          publishControl(.fail)
        }
      case 7:
        // The option carries the key WE declared — a forged key never
        // closes the session (RFC 8684 §3.5).
        if !fastClosed, let decoded = MpFastClose.decode(event.body[...]),
          decoded.receiverKey == session.localKey
        {
          fastClosed = true
          readable.removeAll()
          addressEchoes.removeAll()
          var live: [UInt64] = []
          integrity.forEach { live.append($0) }
          for subflow in live { _ = facts.mark(subflow, .fastCloseReset) }
          publishControl(.fastClose)
        }
      default: break
      }
    }
    if var machine = integrity.machine(of: id) {
      while let failure = connection.takeMultipathChecksumFailure() {
        plane.discardHeld(from: failure)
        // RFC 8684 §3.7: request fallback on the sole subflow; the sender
        // must decide whether its outstanding data is contiguous. With
        // multiple subflows, close the affected one with MP_FAIL on RST.
        switch machine.checksumFailure(at: failure, singleSubflowContiguous: integrity.count == 1) {
        case .none, .dssConfirmed:
          break
        case .infiniteMappingFallback:
          publishControl(.fail)
          _ = facts.setFailAck(id, .owed(dsn: failure))
        case .sendFail(let dataSequence):
          publishControl(.fail)
          _ = facts.setFailReset(id, dsn: dataSequence)
        case .resetMiddleboxInterference:
          scheduleInterferenceReset(id)
        }
      }
      while let fact = connection.takeMultipathAckFact() {
        switch machine.acknowledgment(hasDataAck: fact.hasDataAck, forData: fact.forData) {
        case .none, .dssConfirmed:
          break
        case .infiniteMappingFallback:
          if joinedSubflowAdded {
            scheduleInterferenceReset(id)
          } else {
            // Option stripping before any join permits regular-TCP fallback:
            // arm the sole subflow's infinite mapping rather than dying.
            beginInfiniteFallback(id, reverseFail: false)
            publishControl(.fail)
          }
        case .resetMiddleboxInterference:
          scheduleInterferenceReset(id)
        case .sendFail:
          publishControl(.fail)
        }
      }
      integrity.store(machine, for: id)
    } else {
      while connection.takeMultipathAckFact() != nil {}
    }
    while let rst = connection.takeTcpRst() {
      publishControl(.subflowReset(id: id, transient: rst.transient, reason: rst.reason))
      if !rst.transient {
        // Dead at multipath level: stop scheduling onto it. Any pending
        // assignment is invalid — the peer will never map it.
        _ = pending.remove(id)
        removeSubflow(id)
      }
    }
    if connection.state == .reset {
      // abort() advances SND.UNA to SND.NXT; do not mistake that local
      // cleanup for acknowledgments from the peer.
      _ = pending.remove(id)
      _ = facts.clearFailReset(id)
      removeSubflow(id)
      connection.removeMultipathSubflowAcked { _ in }
      while connection.takeMultipathDataAckCandidate() != nil {}
      return
    }
    // Send-plane acknowledgment: the subflow's DSS processing already
    // tracked the peer's data-ack position — the scheduler frees send
    // buffer and settles inflight from exactly that, and the subflow's
    // own TCP acknowledgments settle the per-chunk half of the
    // both-levels rule. Pipe-owned end to end, same ownership as the
    // receive-window drain above.
    connection.removeMultipathSubflowAcked { scheduler.chunkAcknowledged(dsn: $0, subflow: id) }
    while let ack = connection.takeMultipathDataAckCandidate() {
      if scheduler.dataAck(ack) { connection.acceptMultipathDataAck(ack) }
    }
    if initialSubflow == id {
      if connection.multipathDssValidated { dssPathValidated = true }
      if !connection.needsInitialCapableData { initialMappingRequired = false }
    }
    if infiniteFallbackSubflow == id {
      _ = connection.beginMultipathInfiniteFallback()
      if connection.multipathInfiniteFallbackActive { scheduler.beginInfiniteFallback() }
    }
    connection.overrideDataAck(plane.dataAck)
  }

  /// Drain typed control events. Composition decides policy — joining
  /// new addresses, acting on fast-close — the pipe only surfaces truth.
  public mutating func drainControl() -> [ControlEvent] {
    var out: [ControlEvent] = []
    while let event = controlEvents.take() { out.append(hostedControlEvent(event)) }
    return out
  }

  /// Acknowledgment progress reported by any subflow's inbound DSS.
  public mutating func dataAck(_ value: UInt64) {
    scheduler.dataAck(value)
  }
  public mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64) {
    scheduler.chunkAcknowledged(dsn: dsn, subflow: subflow)
  }
  /// The coupled-congestion event hooks, forwarded from subflow TCP.
  public mutating func congestion(_ id: UInt64) { scheduler.subflowCongestion(id) }
  public mutating func recoveryEnd(_ id: UInt64) { scheduler.subflowRecoveryEnd(id) }
  public mutating func timeout(_ id: UInt64) { scheduler.subflowTimeout(id) }
  public mutating func rtt(_ id: UInt64, nanoseconds: UInt64) {
    scheduler.subflowRtt(id, nanoseconds: nanoseconds)
  }
  public mutating func acknowledged(_ id: UInt64, bytes: UInt64) {
    scheduler.subflowAcknowledged(id, bytes: bytes)
  }
  public func coupledCwnd(_ id: UInt64) -> UInt64? { scheduler.coupledCwnd(id) }
  public var bufferedBytes: Int { scheduler.bufferedBytes }
  public var dataAckPosition: UInt64 { plane.dataAck }
}

/// Hosted owner of one pipe's wire-order control-event storage (decision
/// NET-128). 128 events cover several undrained input passes across the
/// fixed per-subflow event rings; when composition does not drain even
/// that surface, pipe input leaves further evidence in those subflow rings
/// instead of growing memory.
final class MpControlEventStore {
  static var events: Int { 128 }
  let words: UnsafeMutableBufferPointer<UInt64>

  init() {
    let count = MpControlQueue.storageWords(capacity: Self.events)!
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0)
  }

  deinit {
    words.deinitialize()
    words.deallocate()
  }
}

/// Hosted owner of one pipe's ADD_ADDR echo obligations. Thirty-two echo
/// slots match the pipe's fixed subflow/address scale; publication service
/// drains them, and a full queue backpressures further control input.
final class MpAddressEchoStore {
  static var echoes: Int { 32 }
  let words: UnsafeMutableBufferPointer<UInt64>

  init() {
    let count = MpAddressEchoQueue.storageWords(capacity: Self.echoes)!
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0)
  }

  deinit {
    words.deinitialize()
    words.deallocate()
  }
}

/// Hosted owner of one pipe's pending-assignment table storage (decision
/// NET-126). Creation fixes the memory geometry at the same subflow count
/// as the integrity registry: because removal drops an entry before the
/// subflow id can be reused and service holds at most one assignment per
/// subflow, correct pipe operation never reaches the table's full state.
/// The bound is still explicit memory rather than a growing dictionary.
final class MpPendingStore {
  static var subflows: Int { MpIntegrityStore.subflows }
  let words: UnsafeMutableBufferPointer<UInt64>

  init() {
    // The capacity is a small compile-time constant, so the geometry is
    // always valid.
    let count = MpPendingTable.storageWords(capacity: Self.subflows)!
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0)
  }

  deinit {
    words.deinitialize()
    words.deallocate()
  }
}

/// Hosted owner of one pipe's facts-table storage (decision NET-127).
/// Creation fixes the memory geometry at the same subflow count as the
/// integrity registry: facts entries exist exactly for registered
/// subflows, so correct pipe operation never reaches the full state.
/// When the rest of the pipe converts, this memory becomes the
/// composition owner's supply exactly as the integrity store's does.
final class MpFactsStore {
  static var subflows: Int { MpIntegrityStore.subflows }
  let words: UnsafeMutableBufferPointer<UInt64>

  init() {
    // The capacity is a small compile-time constant, so the geometry is
    // always valid.
    let count = MpSubflowFacts.storageWords(capacity: Self.subflows)!
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0)
  }

  deinit {
    words.deinitialize()
    words.deallocate()
  }
}

/// Hosted owner of one pipe's integrity-table storage (decision NET-123).
/// Creation fixes the memory geometry: the table inside never grows, so a
/// session's subflow registry is exact memory accounting — a registration
/// beyond the capacity is refused rather than lazily grown into, exactly
/// the backpressure the owner-supplied layout means. When the rest of the
/// pipe converts, this allocation moves to the composition owner exactly
/// as the mailbox conversions did.
final class MpIntegrityStore {
  /// Subflows one pipe's table holds. Sessions carry single-digit subflow
  /// counts in practice; the capacity is memory geometry, not a protocol
  /// constant, and a join beyond it is refused like any table-full state.
  static var subflows: Int { 32 }
  let words: UnsafeMutableBufferPointer<UInt64>

  init() {
    // The capacity is a small compile-time constant, so the geometry is
    // always valid.
    let count = MpIntegrityTable.storageWords(capacity: Self.subflows)!
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0)
  }

  deinit {
    words.deinitialize()
    words.deallocate()
  }
}

/// Hosted owner of one pipe's reassembly ring storage (decision NET-122).
/// Creation fixes the memory geometry: the ring inside never grows, so
/// receive admission is exact memory accounting rather than lazy array
/// growth. When the rest of the pipe converts, this allocation moves to
/// the composition owner exactly as the mailbox conversions did.
final class MpReadableStore {
  let bytes: UnsafeMutableRawBufferPointer

  init?(capacity: Int) {
    guard capacity >= 1, capacity <= MpReadableRing.byteBound else { return nil }
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 8)
  }

  deinit { bytes.deallocate() }
}

/// Hosted owner of one pipe's session-table storage (decision NET-129).
/// Creation fixes the memory geometry: four records per subflow the
/// integrity registry can hold — one for the subflow itself, the rest for
/// the target, observed and advertised history its peer identifier
/// carries — covers every correct wire exchange, because a subflow's
/// attachment replaces the oldest same-identifier target or observation
/// before it ever needs memory beyond that bound. A local-address or
/// advertisement count beyond it is refused exactly like a full integrity
/// registration: exact memory accounting rather than lazy growth. When
/// the pipe layout exists this memory becomes composition owner supply
/// exactly as the other pipe stores' does.
final class MpPipeSessionStore {
  static var records: Int { 4 * MpIntegrityStore.subflows }
  let words: UnsafeMutableBufferPointer<UInt64>

  init() {
    // The capacity is a small compile-time constant, so the geometry is
    // always valid.
    let count = MpSessionTable.storageWords(records: Self.records)
    words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    words.initialize(repeating: 0)
  }

  deinit {
    words.deinitialize()
    words.deallocate()
  }
}

/// The pipe-owned session: the same wire state `MpSession` carries, over
/// memory fixed at pipe creation rather than lazily grown arrays
/// (decision NET-129). The growing form remains the composition and test
/// surface that creates a session; the pipe freezes it — keys, role,
/// checksum decision, nonce draws, withdrawal history and every live
/// record — into the fixed words at adoption, after which every operation
/// is exact memory accounting: what the table cannot hold is refused or
/// degenerates exactly as `MpSessionTable` specifies, never grown into.
/// The array-rendered queries are the hosted reading surface; the table
/// core compiled in the kernel profile remains the mechanism authority.
public struct MpPipeSession {
  public typealias Role = MpSessionTable.Role
  public typealias Subflow = MpSession.Subflow
  public typealias PeerAdvertisement = MpSession.PeerAdvertisement

  private var core: MpSessionTable
  private let store: MpPipeSessionStore

  /// Freeze a growing session's exact state into fixed memory. Pipe
  /// adoption happens at session birth, where live records are the
  /// initial local address at most; the fixed capacity holds four records
  /// per admissible subflow, so a session that cannot freeze never
  /// existed in correct composition.
  init(freezing source: MpSession) {
    let store = MpPipeSessionStore()
    guard let frozen = source.frozen(records: MpPipeSessionStore.records) else {
      preconditionFailure("session records exceed the pipe's fixed session memory")
    }
    frozen.words.withUnsafeBufferPointer { frozenWords in
      store.words.baseAddress!.update(from: frozenWords.baseAddress!, count: frozenWords.count)
    }
    self.store = store
    core = frozen.core
  }

  public var role: Role { core.role }
  public var localKey: UInt64 { core.localKey }
  public var peerKey: UInt64 { core.peerKey }
  public var checksumRequired: Bool { core.checksumRequired }
  public var receiverToken: UInt32 { core.receiverToken }
  public var localIdsn: UInt64 { core.localIdsn }
  public var peerIdsn: UInt64 { core.peerIdsn }
  public var peerToken: UInt32 { core.peerToken }
  public var subflowCount: Int { core.subflowCount }

  public mutating func drawNonce() -> UInt32? { core.drawNonce() }

  @discardableResult
  public mutating func setInitialLocalAddress(_ address: [UInt8]) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return core.setInitialLocalAddress(address, store.words)
  }
  mutating func restrictPeerSourceJoins(address: [UInt8], port: UInt16) {
    guard let address = NetAddress(address) else { return }
    core.restrictPeerSourceJoins(address: address, port: port)
  }
  func permitsPeerJoin(address: [UInt8], port: UInt16) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return core.permitsPeerJoin(address: address, port: port, store.words)
  }
  mutating func reserveLocalAddress(_ address: [UInt8], id: UInt8) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return core.reserveLocalAddress(address, id: id, store.words)
  }
  mutating func joinParameters(localAddress: [UInt8]) -> (nonce: UInt32, addressId: UInt8)? {
    guard let address = NetAddress(localAddress) else { return nil }
    return core.joinParameters(localAddress: address, store.words)
  }
  public mutating func joinInitiator(localAddress: [UInt8], backup: Bool = false)
    -> (handshake: MpJoinHandshake, addressId: UInt8)?
  {
    guard let address = NetAddress(localAddress) else { return nil }
    return core.joinInitiator(localAddress: address, backup: backup, store.words)
  }
  @discardableResult
  public mutating func attach(_ subflow: Subflow) -> Bool {
    guard let local = NetAddress(subflow.local), let remote = NetAddress(subflow.remote) else {
      return false
    }
    let tuple = MpSubflowTuple(
      local: local, remote: remote, localPort: subflow.localPort,
      remotePort: subflow.remotePort, localAddressId: subflow.localAddressId,
      remoteAddressId: subflow.remoteAddressId, active: subflow.active)
    return core.attach(tuple, store.words)
  }
  var subflows: [Subflow] {
    var all: [Subflow] = []
    core.forEachSubflow(store.words) {
      all.append(
        Subflow(
          local: $0.local.bytes, remote: $0.remote.bytes, localPort: $0.localPort,
          remotePort: $0.remotePort, localAddressId: $0.localAddressId,
          remoteAddressId: $0.remoteAddressId, active: $0.active))
    }
    return all
  }
  public func observedPeerAddresses(for id: UInt8) -> [[UInt8]] {
    var all: [[UInt8]] = []
    core.forEachObservedPeerAddress(for: id, store.words) { all.append($0.bytes) }
    return all
  }
  public func advertisedPeerAddresses(for id: UInt8) -> [PeerAdvertisement] {
    var all: [PeerAdvertisement] = []
    core.forEachAdvertisedPeerAddress(for: id, store.words) {
      all.append(PeerAdvertisement(address: $0.bytes, port: $1))
    }
    return all
  }
  mutating func recordPeerAdvertisement(
    id: UInt8, address: [UInt8], port: UInt16?, sourcePort: UInt16
  ) -> Bool {
    guard let address = NetAddress(address) else { return false }
    return core.recordPeerAdvertisement(
      id: id, address: address, port: port, sourcePort: sourcePort, store.words)
  }
  mutating func withdrawPeerAddress(id: UInt8) -> Bool {
    core.withdrawPeerAddress(id: id, store.words)
  }
  @discardableResult
  public mutating func detach(local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16)
    -> Bool
  {
    guard let local = NetAddress(local), let remote = NetAddress(remote) else { return false }
    return core.detach(
      local: local, remote: remote, localPort: localPort, remotePort: remotePort, store.words)
  }
}
