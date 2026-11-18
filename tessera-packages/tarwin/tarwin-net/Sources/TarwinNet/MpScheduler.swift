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
  public init(idsn: UInt64) {
    plane = MpSendPlane(idsn: idsn)
  }
  /// Append connection-level data. False after the fin.
  @discardableResult
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    plane.write(data)
  }
  @discardableResult
  public mutating func writeFin() -> Bool { plane.writeFin() }
  /// The next chunk for one subflow: lowest schedulable connection space,
  /// fin attached when the chunk reaches it. nil when nothing is owed.
  public mutating func assignment(subflow: UInt64, limit: Int)
    -> (mapping: MpMapping, payload: ArraySlice<UInt8>)?
  {
    plane.schedule(subflow: subflow, limit: limit).map { ($0.0, $0.1) }
  }
  public mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64) {
    plane.chunkSubflowAcknowledged(dsn: dsn, subflow: subflow)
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
  /// Lowest written-not-yet-data-acknowledged position, nil when settled.
  public var unacknowledgedTip: UInt64? { plane.unacknowledgedTip }
}
