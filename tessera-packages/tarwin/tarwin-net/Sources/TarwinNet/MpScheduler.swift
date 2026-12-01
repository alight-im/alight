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
/// composition asks about — correct per RFC, deliberately simple: coupled
/// congestion-aware balancing is the LIA layer's business once it lands.
public struct MpScheduler {
  private var plane: MpSendPlane
  /// Coupled congestion state across subflows (RFC 6356) and per-subflow
  /// scheduled-but-unacknowledged payload bytes. The coupling is real:
  /// window-aware assignment below only considers what LIA permits.
  private var lia = LiaControl()
  private var inflight: [UInt64: UInt64] = [:]
  private var chunkBytes: [UInt64: UInt64] = [:]  // dsn → payload, for inflight release
  /// Backup marking per RFC 8684 §3.3.8: backup subflows carry data only
  /// when every non-backup subflow is unavailable (no coupled room). The
  /// peer signals its own priority with MP_PRIO; the local marking comes
  /// from the join exchange or policy.
  private var backup: Set<UInt64> = []
  public init(idsn: UInt64) {
    plane = MpSendPlane(idsn: idsn)
  }
  /// Register a subflow for coupled control. Composition does this when
  /// the subflow establishes — first subflow included.
  public mutating func addSubflow(_ id: UInt64, mss: UInt64) {
    lia.addSubflow(id, mss: mss)
    inflight[id] = 0
  }
  public mutating func removeSubflow(_ id: UInt64) {
    lia.removeSubflow(id)
    inflight.removeValue(forKey: id)
    backup.remove(id)
  }
  /// Mark a subflow backup or primary — MP_PRIO input or join flags.
  public mutating func setBackup(_ id: UInt64, _ isBackup: Bool) {
    if isBackup { backup.insert(id) } else { backup.remove(id) }
  }
  public func isBackup(_ id: UInt64) -> Bool { backup.contains(id) }
  /// Subflow congestion events: composition forwards the subflow TCP's
  /// own loss/timeout/recovery signals. Slow start, fast recovery and
  /// decrease stay standard per RFC 6356 — only the increase couples.
  public mutating func subflowCongestion(_ id: UInt64) { lia.congestion(id) }
  public mutating func subflowRecoveryEnd(_ id: UInt64) { lia.recoveryEnd(id) }
  public mutating func subflowTimeout(_ id: UInt64) { lia.timeout(id) }
  public mutating func subflowRtt(_ id: UInt64, nanoseconds: UInt64) {
    lia.updateRtt(id, nanoseconds: nanoseconds)
  }
  /// Bytes acknowledged on a subflow: grows the coupled window.
  public mutating func subflowAcknowledged(_ id: UInt64, bytes: UInt64) {
    lia.acknowledge(id, bytesAcked: bytes)
    recomputeCoupling()
  }
  private mutating func recomputeCoupling() { lia.recomputeAlpha() }
  /// The window-aware assignment: the subflow with the largest coupled
  /// window availability (cwnd minus scheduled-unacknowledged bytes)
  /// receives the next chunk, bounded by that availability and `limit`.
  /// nil when no subflow has coupled room — correctness here is the
  /// RFC 6356 do-no-harm property at the scheduling layer.
  public mutating func windowAssignment(limit: Int)
    -> (subflow: UInt64, mapping: MpMapping, payload: ArraySlice<UInt8>)?
  {
    func candidates(backupOnly: Bool) -> (id: UInt64, room: UInt64)? {
      var best: (id: UInt64, room: UInt64)?
      for (id, pending) in inflight where backup.contains(id) == backupOnly {
        guard let cwnd = lia.cwnd(id) else { continue }
        let room = cwnd > pending ? cwnd - pending : 0
        if room > 0, best == nil || room > best!.room { best = (id, room) }
      }
      return best
    }
    // Primaries first: backup subflows carry data only when no primary
    // has coupled room (RFC 8684 §3.3.8).
    let best = candidates(backupOnly: false) ?? candidates(backupOnly: true)
    guard let best, best.room > 0 else { return nil }
    let grant = min(limit, Int(best.room))
    guard let (mapping, payload) = plane.schedule(subflow: best.id, limit: grant)
    else { return nil }
    inflight[best.id] = (inflight[best.id] ?? 0) + UInt64(payload.count)
    chunkBytes[mapping.dsn] = UInt64(payload.count)
    return (best.id, mapping, payload)
  }
  /// Append connection-level data. False after the fin.
  @discardableResult
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    plane.write(data)
  }
  @discardableResult
  public mutating func writeFin() -> Bool { plane.writeFin() }
  /// The next chunk for one subflow: lowest schedulable connection space,
  /// fin attached when the chunk reaches it, unless `allowFinOnPayload`
  /// defers it to a standalone mapping. nil when nothing is owed.
  public mutating func assignment(subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true)
    -> (mapping: MpMapping, payload: ArraySlice<UInt8>)?
  {
    // Membership is scheduler-level truth: the plane grants positions
    // for whatever id it is handed, so an unregistered or removed
    // subflow must never reach it — a dead subflow holding mappings is
    // exactly the corruption MP_TCPRST teardown exists to prevent.
    guard inflight[subflow] != nil else { return nil }
    return plane.schedule(subflow: subflow, limit: limit, allowFinOnPayload: allowFinOnPayload)
      .map { ($0.0, $0.1) }
  }
  func canShortenUnsent(_ mapping: MpMapping, to limit: Int) -> Bool {
    plane.canShortenUnsent(mapping, to: limit)
  }
  mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int) -> MpMapping? {
    plane.shortenUnsent(mapping, to: limit)
  }
  public mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64) {
    plane.chunkSubflowAcknowledged(dsn: dsn, subflow: subflow)
    if let bytes = chunkBytes.removeValue(forKey: dsn), let pending = inflight[subflow] {
      inflight[subflow] = pending > bytes ? pending - bytes : 0
    }
  }
  @discardableResult
  public mutating func dataAck(_ value: UInt64) -> Bool {
    plane.dataAck(value)
  }
  public mutating func subflowFailed(_ subflow: UInt64) {
    plane.subflowFailed(subflow)
  }
  /// Unfreed connection-level payload bytes — the session's send-buffer
  /// occupancy for endpoint backpressure.
  public var bufferedBytes: Int { plane.bufferedBytes }
  /// The first connection position infinite-fallback re-streaming speaks
  /// from: the data-acknowledged position while anything is unsettled,
  /// the stream end once settled (RFC 8684 §3.7). Composition puts exactly
  /// this in the reverse MP_FAIL and the infinite mapping it anchors.
  public var nextDataSequence: UInt64 { plane.nextDataSequence }
  /// The surviving subflow's infinite mapping is TCP-acknowledged: MPTCP
  /// signaling has ended outbound and the both-levels freeing rule
  /// degenerates to its subflow half. Irreversible, exactly like the
  /// session decision it follows.
  public mutating func beginInfiniteFallback() {
    plane.beginInfiniteFallback()
  }
  /// Lowest written-not-yet-data-acknowledged position, nil when settled.
  public var unacknowledgedTip: UInt64? { plane.unacknowledgedTip }
  /// Coupled congestion window of one subflow, nil when unregistered.
  public func coupledCwnd(_ id: UInt64) -> UInt64? { lia.cwnd(id) }
  /// The scaled coupling alpha — exposes RFC 6356 equation (4) state.
  public var scaledAlpha: UInt64 { lia.scaledAlpha }
}
