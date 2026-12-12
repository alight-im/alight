import TarwinNetIPv6
/// The session scheduler (RFC 8684 §3.3): binds the connection-level send
/// plane to actual subflow connections. This is a pure decision layer —
/// subflow TcpConnections are value types owned by the endpoint/pump
/// composition, so the scheduler never holds them. Instead composition
/// consults it at exactly three points:
///
/// 1. before writing to a subflow: `assignment(subflow:limit:)` yields the
///    mapping and payload slice; composition calls the connection's
///    assignMapping(dsn:payloadBytes:fin:) and then write() with exactly
///    the slice. The limit must respect the connection's effective MSS —
///    a partial write would corrupt the mapping, so composition sizes the
///    assignment, never the other way round.
/// 2. on inbound subflow acknowledgment: `chunkAcknowledged` and `dataAck`
///    keep the both-levels rule of RFC 8684 §3.3.2.
/// 3. on subflow failure: `subflowFailed` returns unacknowledged chunks
///    to the schedulable set ahead of never-sent data.
///
/// The default policy is lowest-position-first onto whichever subflow
/// composition asks about; `windowAssignment` picks the subflow by coupled
/// window room instead.
///
/// Allocation-free (decision NET-055): the send ring, the chunk words, the
/// coupled paths and the per-subflow flight words belong to the owner, who
/// passes them to every operation as one `MpScheduleStorage`. `MpScheduler`
/// is the growing form.

/// The storage of one `MpSendSchedule`. `ring` and `words` are the send
/// stream's (`MpSendStream`); `paths` and `flights` hold one subflow per
/// element and per two words, and the smaller of the two bounds the
/// subflows. The owner may replace `paths` or `flights` by larger storage
/// that starts with the same elements.
public struct MpScheduleStorage {
  public let ring: UnsafeMutableRawBufferPointer
  public let words: UnsafeMutableBufferPointer<UInt64>
  public let paths: UnsafeMutableBufferPointer<LiaPath>
  public let flights: UnsafeMutableBufferPointer<UInt64>

  public init(
    ring: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>,
    paths: UnsafeMutableBufferPointer<LiaPath>, flights: UnsafeMutableBufferPointer<UInt64>
  ) {
    self.ring = ring
    self.words = words
    self.paths = paths
    self.flights = flights
  }

  /// Flight words for this many subflows.
  public static func flightWords(subflows: Int) -> Int { 2 * subflows }
}

public struct MpSendSchedule {
  /// The connection-level send plane.
  public private(set) var stream: MpSendStream
  /// Coupled congestion state across subflows (RFC 6356). The coupling is
  /// real: window-aware assignment only considers what LIA permits.
  private var lia: LiaCoupling
  /// Registered subflows. Subflow `n` is flight words `2n` (its id) and
  /// `2n + 1`: payload bytes scheduled on it and not yet acknowledged by
  /// its TCP in bits 0..62, and bit 63 when it is a backup (RFC 8684
  /// §3.3.8: backup subflows carry data only when no other subflow has
  /// coupled room; the peer signals its own priority with MP_PRIO, the
  /// local marking comes from the join exchange or policy).
  public private(set) var subflowCount = 0

  private static var backupBit: UInt64 { 1 << 63 }

  /// Nil for sizes `MpSendStream` refuses.
  public init?(idsn: UInt64, capacity: Int, maxChunks: Int, initialCwndSegments: UInt64 = 2) {
    guard let stream = MpSendStream(idsn: idsn, capacity: capacity, maxChunks: maxChunks) else {
      return nil
    }
    self.stream = stream
    lia = LiaCoupling(initialCwndSegments: initialCwndSegments)
  }

  /// A connection has a handful of subflows, so one is found by walking
  /// them.
  private func index(_ id: UInt64, _ flights: UnsafeMutableBufferPointer<UInt64>) -> Int? {
    precondition(2 * subflowCount <= flights.count)
    var index = 0
    while index < subflowCount {
      if flights[2 * index] == id { return index }
      index += 1
    }
    return nil
  }

  private func release(_ index: Int, _ bytes: Int, _ flights: UnsafeMutableBufferPointer<UInt64>) {
    let word = flights[2 * index + 1]
    let pending = word & ~Self.backupBit
    let left = pending > UInt64(bytes) ? pending - UInt64(bytes) : 0
    flights[2 * index + 1] = (word & Self.backupBit) | left
  }

  /// Register a subflow for coupled control. Composition does this when
  /// the subflow establishes — first subflow included. A known subflow is
  /// registered anew and keeps its backup marking. False, changing
  /// nothing, when the subflow is new and the storage is full.
  public mutating func addSubflow(_ id: UInt64, mss: UInt64, _ storage: MpScheduleStorage) -> Bool {
    if let known = index(id, storage.flights) {
      guard lia.addSubflow(id, mss: mss, in: storage.paths) else { return false }
      storage.flights[2 * known + 1] &= Self.backupBit
      return true
    }
    guard 2 * (subflowCount + 1) <= storage.flights.count,
      lia.addSubflow(id, mss: mss, in: storage.paths)
    else { return false }
    storage.flights[2 * subflowCount] = id
    storage.flights[2 * subflowCount + 1] = 0
    subflowCount += 1
    return true
  }

  /// Forget a subflow: it is granted nothing further. Its chunks stay
  /// bound to it until `subflowFailed`.
  public mutating func removeSubflow(_ id: UInt64, _ storage: MpScheduleStorage) {
    lia.removeSubflow(id, in: storage.paths)
    guard let known = index(id, storage.flights) else { return }
    subflowCount -= 1
    storage.flights[2 * known] = storage.flights[2 * subflowCount]
    storage.flights[2 * known + 1] = storage.flights[2 * subflowCount + 1]
  }

  /// Mark a subflow backup or primary — MP_PRIO input or join flags.
  /// False for a subflow that is not registered.
  @discardableResult
  public func setBackup(_ id: UInt64, _ isBackup: Bool, _ storage: MpScheduleStorage) -> Bool {
    guard let known = index(id, storage.flights) else { return false }
    let word = storage.flights[2 * known + 1] & ~Self.backupBit
    storage.flights[2 * known + 1] = word | (isBackup ? Self.backupBit : 0)
    return true
  }

  public func isBackup(_ id: UInt64, _ storage: MpScheduleStorage) -> Bool {
    guard let known = index(id, storage.flights) else { return false }
    return storage.flights[2 * known + 1] & Self.backupBit != 0
  }

  /// Payload bytes scheduled on a subflow and not yet acknowledged by its
  /// TCP; nil when it is not registered.
  public func inflight(_ id: UInt64, _ storage: MpScheduleStorage) -> UInt64? {
    guard let known = index(id, storage.flights) else { return nil }
    return storage.flights[2 * known + 1] & ~Self.backupBit
  }

  /// Subflow congestion events: composition forwards the subflow TCP's
  /// own loss/timeout/recovery signals. Slow start, fast recovery and
  /// decrease stay standard per RFC 6356 — only the increase couples.
  public mutating func subflowCongestion(_ id: UInt64, _ storage: MpScheduleStorage) {
    lia.congestion(id, in: storage.paths)
  }
  public mutating func subflowRecoveryEnd(_ id: UInt64, _ storage: MpScheduleStorage) {
    lia.recoveryEnd(id, in: storage.paths)
  }
  public mutating func subflowTimeout(_ id: UInt64, _ storage: MpScheduleStorage) {
    lia.timeout(id, in: storage.paths)
  }
  public func subflowRtt(_ id: UInt64, nanoseconds: UInt64, _ storage: MpScheduleStorage) {
    lia.updateRtt(id, nanoseconds: nanoseconds, in: storage.paths)
  }
  /// Bytes acknowledged on a subflow: grows the coupled window.
  public mutating func subflowAcknowledged(_ id: UInt64, bytes: UInt64, _ storage: MpScheduleStorage) {
    _ = lia.acknowledge(id, bytesAcked: bytes, in: storage.paths)
    lia.recomputeAlpha(in: storage.paths)
  }

  /// The subflow of one priority class with the most coupled room.
  private func roomiest(backup: Bool, _ storage: MpScheduleStorage) -> (id: UInt64, room: UInt64)? {
    var best: (id: UInt64, room: UInt64)?
    var index = 0
    while index < subflowCount {
      let id = storage.flights[2 * index]
      let word = storage.flights[2 * index + 1]
      index += 1
      guard (word & Self.backupBit != 0) == backup, let cwnd = lia.cwnd(id, in: storage.paths)
      else { continue }
      let pending = word & ~Self.backupBit
      guard cwnd > pending else { continue }
      if let held = best, held.room >= cwnd - pending { continue }
      best = (id, cwnd - pending)
    }
    return best
  }

  /// The window-aware assignment: the subflow with the largest coupled
  /// window availability (cwnd minus scheduled-unacknowledged bytes)
  /// receives the next chunk, bounded by that availability and `limit`.
  /// Primaries first: backup subflows carry data only when no primary has
  /// coupled room (RFC 8684 §3.3.8). Nil when no subflow has coupled room
  /// — the RFC 6356 do-no-harm property at the scheduling layer — and when
  /// the stream has nothing to schedule. The payload is a view of the
  /// ring, good until the next call.
  public mutating func windowAssignment(limit: Int, _ storage: MpScheduleStorage)
    -> (subflow: UInt64, mapping: MpMapping, payload: PacketBytes)?
  {
    guard let best = roomiest(backup: false, storage) ?? roomiest(backup: true, storage) else {
      return nil
    }
    let room = best.room < UInt64(Int32.max) ? Int(best.room) : Int(Int32.max)
    guard let (mapping, payload) = assignment(subflow: best.id, limit: min(limit, room), storage)
    else { return nil }
    return (best.id, mapping, payload)
  }

  /// Append connection-level data, all of it or none. False after the fin
  /// and when the ring lacks room.
  @discardableResult
  public mutating func write(_ data: PacketBytes, _ storage: MpScheduleStorage) -> Bool {
    stream.write(data, ring: storage.ring, words: storage.words)
  }

  /// Append connection-level data already lying in two adjacent pieces.
  /// This is the atomic fixed-memory write used when the source flight or
  /// receive ring wraps; no contiguous temporary is needed to preserve the
  /// stream's all-or-none admission contract.
  @discardableResult
  public mutating func write(_ first: PacketBytes, _ second: PacketBytes, _ storage: MpScheduleStorage)
    -> Bool
  {
    stream.write(first, second, ring: storage.ring, words: storage.words)
  }

  @discardableResult
  public mutating func writeFin() -> Bool { stream.writeFin() }

  /// The next chunk for one subflow: lowest schedulable connection space,
  /// fin attached when the chunk reaches it, unless `allowFinOnPayload`
  /// defers it to a standalone mapping. Nil when nothing is owed, when
  /// the chunk list is full, and for a subflow that is not registered:
  /// the stream grants positions to whatever id it is handed, and a dead
  /// subflow holding mappings is exactly the corruption MP_TCPRST
  /// teardown exists to prevent.
  public mutating func assignment(
    subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true, _ storage: MpScheduleStorage
  ) -> (mapping: MpMapping, payload: PacketBytes)? {
    guard let known = index(subflow, storage.flights),
      let (mapping, payload) = stream.schedule(
        subflow: subflow, limit: limit, allowFinOnPayload: allowFinOnPayload, ring: storage.ring,
        words: storage.words)
    else { return nil }
    // Invariant: a chunk is at most the ring, far below bit 63.
    storage.flights[2 * known + 1] &+= UInt64(mapping.payloadBytes)
    return (mapping, payload)
  }

  /// Reconstruct the payload view of an assignment this scheduler issued,
  /// without copying it into pending-service storage. Nil when the chunk
  /// or its unfreed bytes no longer exist exactly as the mapping says.
  public func payloadView(for mapping: MpMapping, _ storage: MpScheduleStorage) -> PacketBytes? {
    stream.payloadView(for: mapping, ring: storage.ring, words: storage.words)
  }

  public func canShortenUnsent(_ mapping: MpMapping, to limit: Int, _ storage: MpScheduleStorage) -> Bool {
    stream.canShortenUnsent(mapping, to: limit, words: storage.words)
  }

  /// Shorten an assignment nothing of which was published; its tail owes
  /// scheduling again.
  public mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int, _ storage: MpScheduleStorage)
    -> MpMapping?
  {
    guard let shorter = stream.shortenUnsent(mapping, to: limit, words: storage.words) else {
      return nil
    }
    if let known = index(mapping.subflow, storage.flights) {
      release(known, mapping.payloadBytes - shorter.payloadBytes, storage.flights)
    }
    return shorter
  }

  /// Discard never-assigned tail bytes during initial transfer rollback.
  /// Composition must already have returned every assignment covering them.
  @discardableResult
  public mutating func discardUnassignedTail(_ length: Int, _ storage: MpScheduleStorage) -> Bool {
    stream.discardUnassignedTail(length, words: storage.words)
  }

  /// The subflow's TCP acknowledged one of its chunks.
  public mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64, _ storage: MpScheduleStorage) {
    guard
      let bytes = stream.chunkSubflowAcknowledged(dsn: dsn, subflow: subflow, words: storage.words),
      let known = index(subflow, storage.flights)
    else { return }
    release(known, bytes, storage.flights)
  }

  @discardableResult
  public mutating func dataAck(_ value: UInt64, _ storage: MpScheduleStorage) -> Bool {
    stream.dataAck(value, words: storage.words)
  }

  /// A subflow cannot retransmit: what it carried and the peer has not
  /// data-acknowledged owes scheduling again, ahead of never-sent data.
  public mutating func subflowFailed(_ subflow: UInt64, _ storage: MpScheduleStorage) {
    stream.subflowFailed(subflow, words: storage.words)
    if let known = index(subflow, storage.flights) {
      storage.flights[2 * known + 1] &= Self.backupBit
    }
  }

  /// Unfreed connection-level payload bytes — the session's send-buffer
  /// occupancy for endpoint backpressure.
  public var bufferedBytes: Int { stream.bufferedBytes }
  /// The first connection position infinite-fallback re-streaming speaks
  /// from: the data-acknowledged position while anything is unsettled,
  /// the stream end once settled (RFC 8684 §3.7). Composition puts exactly
  /// this in the reverse MP_FAIL and the infinite mapping it anchors.
  public var nextDataSequence: UInt64 { stream.nextDataSequence }
  /// The surviving subflow's infinite mapping is TCP-acknowledged: MPTCP
  /// signaling has ended outbound and the both-levels freeing rule
  /// degenerates to its subflow half. Irreversible, exactly like the
  /// session decision it follows.
  public mutating func beginInfiniteFallback(_ storage: MpScheduleStorage) {
    stream.beginInfiniteFallback(words: storage.words)
  }
  /// Lowest written-not-yet-data-acknowledged position, nil when settled.
  public var unacknowledgedTip: UInt64? { stream.unacknowledgedTip }
  /// Coupled congestion window of one subflow, nil when unregistered.
  public func coupledCwnd(_ id: UInt64, _ storage: MpScheduleStorage) -> UInt64? {
    lia.cwnd(id, in: storage.paths)
  }
  /// The scaled coupling alpha — exposes RFC 6356 equation (4) state.
  public var scaledAlpha: UInt64 { lia.scaledAlpha }

  /// Move the send stream to a ring of `capacity` bytes and words for
  /// `maxChunks` chunks, which must not be the old ones. False, changing
  /// nothing, when they cannot hold what is buffered and issued.
  public mutating func moveStream(
    from storage: MpScheduleStorage, into ring: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>, capacity: Int, maxChunks: Int
  ) -> Bool {
    stream.move(
      from: storage.ring, storage.words, into: ring, words, capacity: capacity,
      maxChunks: maxChunks)
  }
}
