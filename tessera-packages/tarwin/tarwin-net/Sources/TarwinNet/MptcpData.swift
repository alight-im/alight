/// MPTCP v1 (RFC 8684 §3.3) connection-level data planes: the sequence-
/// space state machines above the subflows. The send plane assigns data
/// sequence numbers, schedules chunks onto subflows in connection order,
/// enforces the both-levels acknowledgment rule before freeing the send
/// buffer, and recovers mappings from failed subflows. The receive plane
/// reassembles the stream first-copy-wins. Wire encoding rides the DSS
/// codec; subflow TCP mechanics stay in TcpConnection.

private func dsnDelta(_ a: UInt64, _ b: UInt64) -> Int64 {
  Int64(bitPattern: a &- b)
}

/// One mapping of connection sequence space onto a subflow, per RFC 8684
/// §3.3.1. The DATA_FIN occupies one connection sequence position and is
/// counted in the data-level length but carries no subflow payload: a
/// mapping of DSN 80, payload 10, fin covers bytes 80–89 with the fin at
/// 90, and is acknowledged at data level by 91.
public struct MpMapping: Equatable {
  public let dsn: UInt64
  public let subflow: UInt64
  public let payloadBytes: Int
  public let dataFin: Bool
  public init(dsn: UInt64, subflow: UInt64, payloadBytes:Int, dataFin: Bool) {
    self.dsn = dsn
    self.subflow = subflow
    self.payloadBytes = payloadBytes
    self.dataFin = dataFin
  }
  /// The data-level length of the mapping: payload plus the fin octet.
  public var dataLength: Int { payloadBytes + (dataFin ? 1 : 0) }
  /// The first connection position after the mapping.
  public var end: UInt64 { dsn &+ UInt64(dataLength) }
}

/// The connection-level send plane. Bytes are append-only until freed
/// under the both-levels rule of RFC 8684 §3.3.2: a byte leaves the
/// buffer only when the data ACK has passed it and every chunk covering
/// it has been acknowledged at the subflow level. Scheduling is strictly
/// in connection order; data unbound by a subflow failure returns ahead
/// of never-sent data, preserving that order.
public struct MpSendPlane {
  private var bytes: [UInt8] = []
  /// Connection position of bytes[0]; everything before it is freed.
  private(set) var base: UInt64
  /// Highest data-acknowledged position seen so far.
  private var dataAcked: UInt64
  /// Highest position ever assigned to a subflow, including DATA_FIN.
  private var assignedEnd: UInt64
  /// Payload-only schedulable ranges as offsets into bytes, ordered and
  /// disjoint, lowest first.
  private var schedulable: [(offset: Int, length: Int)] = []
  /// Connection position of the DATA_FIN once written, and whether it
  /// has been assigned to a chunk.
  private var finAt: UInt64?
  private var finScheduled = false
  /// RFC 8684 §3.7 infinite-mapping fallback: once the surviving subflow's
  /// infinite mapping is TCP-acknowledged, data-level acknowledgments no
  /// longer arrive for the outbound direction, so the both-levels freeing
  /// rule of §3.3.2 degenerates to its subflow half — a chunk the subflow
  /// TCP acknowledged frees its bytes without waiting for a data ACK that
  /// can never come. Data ACKs that do arrive keep their settling effect.
  private var infiniteFallback = false
  private struct Chunk {
    var dsn: UInt64, subflow: UInt64, payload: Int, fin: Bool, subflowAcked = false
    var end: UInt64 { dsn &+ UInt64(payload + (fin ? 1 : 0)) }
  }
  private var chunks: [Chunk] = []
  public init(idsn: UInt64) {
    base = idsn
    dataAcked = idsn
    assignedEnd = idsn
  }
  /// Unfreed connection-level payload bytes.
  public var bufferedBytes: Int { bytes.count }
  /// Append connection-level data. Nothing may be written after the fin.
  public mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    guard finAt == nil, !data.isEmpty else { return false }
    let offset = bytes.count
    bytes.append(contentsOf: data)
    if let last = schedulable.last, last.offset + last.length == offset {
      schedulable[schedulable.count - 1].length += data.count
    } else {
      schedulable.append((offset, data.count))
    }
    return true
  }
  /// Write the DATA_FIN. It occupies the connection position after the
  /// last payload byte and schedules once everything before it has been
  /// assigned — either riding the final payload chunk or standing alone
  /// per RFC 8684 §3.3.3.
  public mutating func writeFin() -> Bool {
    guard finAt == nil else { return false }
    finAt = base &+ UInt64(bytes.count)
    return true
  }
  /// Assign the lowest schedulable connection space to a subflow,
  /// bounded to `limit` payload bytes. The fin attaches to the chunk
  /// that reaches its position unless `allowFinOnPayload` is false; when
  /// nothing but the fin remains it maps standalone with zero payload.
  public mutating func schedule(subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true)
    -> (MpMapping, ArraySlice<UInt8>)?
  {
    if let first = schedulable.first, limit > 0 {
      let payload = min(first.length, limit)
      if payload >= first.length { schedulable.removeFirst() }
      else { schedulable[0] = (first.offset + payload, first.length - payload) }
      let end = base &+ UInt64(first.offset + payload)
      let fin = allowFinOnPayload && finAt == end && !finScheduled
      if fin { finScheduled = true }
      let mapping = MpMapping(
        dsn: base &+ UInt64(first.offset), subflow: subflow, payloadBytes: payload,
        dataFin: fin)
      chunks.append(Chunk(dsn: mapping.dsn, subflow: subflow, payload: payload, fin: fin))
      if dsnDelta(mapping.end, assignedEnd) > 0 { assignedEnd = mapping.end }
      return (mapping, bytes[first.offset..<first.offset + payload])
    }
    // Standalone fin: everything written is scheduled and the fin is not.
    if let finPosition = finAt, !finScheduled, schedulable.isEmpty {
      finScheduled = true
      let mapping = MpMapping(dsn: finPosition, subflow: subflow, payloadBytes: 0, dataFin: true)
      chunks.append(Chunk(dsn: finPosition, subflow: subflow, payload: 0, fin: true))
      if dsnDelta(mapping.end, assignedEnd) > 0 { assignedEnd = mapping.end }
      return (mapping, bytes[bytes.count..<bytes.count])
    }
    return nil
  }

  /// An unpublished assignment can be shortened without changing any
  /// mapping the peer has seen. Its tail returns to the scheduling queue.
  func canShortenUnsent(_ mapping: MpMapping, to limit: Int) -> Bool {
    guard limit > 0, limit < mapping.payloadBytes, dsnDelta(dataAcked, mapping.dsn) <= 0 else {
      return false
    }
    return chunks.contains {
      $0.dsn == mapping.dsn && $0.subflow == mapping.subflow
        && $0.payload == mapping.payloadBytes && $0.fin == mapping.dataFin && !$0.subflowAcked
    }
  }

  mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int) -> MpMapping? {
    guard canShortenUnsent(mapping, to: limit),
      let index = chunks.firstIndex(where: {
        $0.dsn == mapping.dsn && $0.subflow == mapping.subflow
          && $0.payload == mapping.payloadBytes && $0.fin == mapping.dataFin && !$0.subflowAcked
      })
    else { return nil }
    chunks[index].payload = limit
    chunks[index].fin = false
    if mapping.dataFin { finScheduled = false }
    let offset = Int(dsnDelta(mapping.dsn &+ UInt64(limit), base))
    let returned = (offset: offset, length: mapping.payloadBytes - limit)
    let insertion = schedulable.firstIndex(where: { $0.offset > offset }) ?? schedulable.count
    schedulable.insert(returned, at: insertion)
    var merged: [(offset: Int, length: Int)] = []
    for range in schedulable {
      if let last = merged.last, last.offset + last.length >= range.offset {
        merged[merged.count - 1].length = max(
          last.length, range.offset + range.length - last.offset)
      } else {
        merged.append(range)
      }
    }
    schedulable = merged
    assignedEnd = dataAcked
    for chunk in chunks where dsnDelta(chunk.end, assignedEnd) > 0 {
      assignedEnd = chunk.end
    }
    return MpMapping(dsn: mapping.dsn, subflow: mapping.subflow, payloadBytes: limit, dataFin: false)
  }
  /// Record subflow-level acknowledgment of one issued chunk.
  public mutating func chunkSubflowAcknowledged(dsn: UInt64, subflow: UInt64) {
    for i in chunks.indices where chunks[i].subflow == subflow && chunks[i].dsn == dsn {
      chunks[i].subflowAcked = true
    }
    trim()
  }
  /// Advance the connection-level cumulative acknowledgment. Returns
  /// false when it acknowledges space never assigned to a subflow.
  @discardableResult
  public mutating func dataAck(_ value: UInt64) -> Bool {
    guard dsnDelta(value, dataAcked) >= 0, dsnDelta(value, assignedEnd) <= 0 else { return false }
    dataAcked = value
    trim()
    return true
  }
  /// Free the settled prefix: positions below the data ACK that no
  /// unacknowledged chunk covers. In-order scheduling keeps chunks
  /// disjoint, so the lowest unacknowledged chunk start bounds the trim.
  /// Infinite fallback lifts the data-ACK ceiling to the assigned end —
  /// the degenerated rule settles a chunk purely on its subflow
  /// acknowledgment, exactly as plain TCP would.
  private mutating func trim() {
    var freeable = dataAcked
    if infiniteFallback, dsnDelta(assignedEnd, freeable) > 0 { freeable = assignedEnd }
    for c in chunks where !c.subflowAcked && dsnDelta(c.dsn, freeable) < 0 {
      freeable = c.dsn
    }
    // Never free unsent data: positions a failed subflow returned to the
    // schedulable set sit below the assigned end, so the fallback ceiling
    // alone would free bytes that still owe transmission. Schedulable
    // positions are never below the data ACK in any mode, so this clamp
    // is a no-op outside fallback.
    if let lowest = schedulable.first {
      let position = base &+ UInt64(lowest.offset)
      if dsnDelta(position, freeable) < 0 { freeable = position }
    }
    let shift = Int(dsnDelta(freeable, base))
    guard shift > 0 else { return }
    bytes.removeFirst(min(shift, bytes.count))
    base = freeable
    chunks.removeAll { dsnDelta($0.end, base) <= 0 }
    for i in schedulable.indices { schedulable[i].offset -= shift }
    // Leniency toward a peer acknowledging never-sent space: clip whatever
    // the trim pushed ahead of the buffer rather than corrupting order.
    for i in schedulable.indices where schedulable[i].offset < 0 {
      schedulable[i].length += schedulable[i].offset
      schedulable[i].offset = 0
    }
    schedulable.removeAll { $0.length <= 0 }
  }
  /// A failed subflow cannot retransmit: its data not yet data-acknowledged
  /// returns to the schedulable set ahead of never-sent data, even when
  /// the old subflow TCP-acknowledged it. RFC 8684 §3.3.6 binds a mapping
  /// for the subflow's lifetime, so only failure unbinds it. The fin, when
  /// returned, re-arms for attachment to its replacement chunk.
  public mutating func subflowFailed(_ subflow: UInt64) {
    var returned: [(offset: Int, length: Int)] = []
    chunks = chunks.filter { c in
      guard c.subflow == subflow else { return true }
      if c.fin, dsnDelta(c.end, dataAcked) > 0 { finScheduled = false }
      // Positions the peer has already data-acknowledged need no
      // retransmission anywhere — the both-levels rule guarded them only
      // for the now-dead subflow's consistency.
      if c.payload > 0, dsnDelta(c.end, dataAcked) > 0 {
        let start = dsnDelta(dataAcked, c.dsn) > 0 ? dataAcked : c.dsn
        let length = Int(dsnDelta(c.dsn &+ UInt64(c.payload), start))
        if length > 0 { returned.append((Int(dsnDelta(start, base)), length)) }
      }
      return false
    }
    for r in returned {
      var at = schedulable.count
      for i in schedulable.indices where schedulable[i].offset > r.offset {
        at = i
        break
      }
      schedulable.insert(r, at: at)
    }
    var merged: [(offset: Int, length: Int)] = []
    for r in schedulable {
      if let last = merged.last, last.offset + last.length >= r.offset {
        merged[merged.count - 1].length = max(
          merged[merged.count - 1].length, r.offset + r.length - last.offset)
      } else {
        merged.append(r)
      }
    }
    schedulable = merged
    trim()
  }
  /// The head-of-line position for the retransmission policy of RFC 8684
  /// §3.3.6: the lowest connection position written but not yet
  /// data-acknowledged, nil when the stream is fully settled.
  public var unacknowledgedTip: UInt64? {
    var end = base &+ UInt64(bytes.count)
    if finAt != nil { end = end &+ 1 }
    return dsnDelta(end, dataAcked) > 0 ? dataAcked : nil
  }
  /// The position from which infinite-mapping fallback re-streaming speaks
  /// (RFC 8684 §3.7): the current data-acknowledged position while anything
  /// written remains unsettled — everything at and beyond it may need
  /// retransmission as plain stream — and the stream end once fully
  /// settled, where the plain stream simply continues.
  public var nextDataSequence: UInt64 {
    var end = base &+ UInt64(bytes.count)
    if finAt != nil { end = end &+ 1 }
    return dsnDelta(end, dataAcked) > 0 ? dataAcked : end
  }
  /// Enter infinite-fallback settling: data-level acknowledgment has ended
  /// outbound, so chunks settle on subflow acknowledgment alone.
  public mutating func beginInfiniteFallback() {
    infiniteFallback = true
    trim()
  }
}

/// The connection-level receive plane. First-copy-wins per RFC 8684
/// §3.3.1: where mappings overlap, bytes already held or delivered are
/// authoritative and later copies discard. Correct peers retransmit
/// identical mappings, so a fin whose payload is wholly duplicate drops
/// with it — the first copy carried the same flag.
public struct MpReceivePlane {
  /// Next expected connection position: the data ACK value. The fin,
  /// once contiguous, consumes one position like any byte.
  private(set) var tip: UInt64
  private var segments: [(dsn: UInt64, bytes: [UInt8], fin: Bool)] = []
  private(set) var finReceived = false
  public init(idsn: UInt64) {
    tip = idsn
  }
  /// The cumulative data acknowledgment for the next outgoing DSS option.
  public var dataAck: UInt64 { tip }
  /// Discard unacknowledged held data at and beyond a failed mapping.
  /// Already delivered bytes cannot be recalled; the cumulative ACK never
  /// moves backwards. Comparisons use the data sequence's wrapping space.
  mutating func discardHeld(from position: UInt64) {
    segments = segments.compactMap { segment in
      let keep = dsnDelta(position, segment.dsn)
      guard keep > 0 else { return nil }
      guard keep <= Int64(segment.bytes.count) else { return segment }
      return (segment.dsn, Array(segment.bytes.prefix(Int(keep))), false)
    }
  }
  /// Ingest one mapping. Payload contiguous with the tip delivers through
  /// `emit` in connection order; anything ahead of it is held within
  /// `capacity` bytes, and beyond that discarded — never data-acknow-
  /// ledged, so the peer retransmits. Returns true when this call
  /// completes the connection DATA_FIN.
  @discardableResult
  public mutating func receive(
    dsn: UInt64, payload: ArraySlice<UInt8>, dataFin: Bool, capacity: Int,
    emit: (ArraySlice<UInt8>) -> Void
  ) -> Bool {
    // Carve the input into pieces disjoint from everything held.
    var pieces: [(dsn: UInt64, bytes: [UInt8], fin: Bool)] = []
    var remainingDsn = dsn
    var remaining = Array(payload)
    var fin = dataFin
    // Trim settled space at or before the tip.
    let settled = max(0, Int(dsnDelta(tip, remainingDsn)))
    if settled > 0 {
      remainingDsn = remainingDsn &+ UInt64(min(settled, remaining.count))
      remaining = Array(remaining.dropFirst(min(settled, remaining.count)))
    }
    // A fin strictly behind the tip is a retransmitted duplicate and
    // drops; a fin exactly AT the tip is new — the fin position itself
    // is the next unconsumed connection position.
    if remaining.isEmpty, dsnDelta(remainingDsn, tip) < 0 { fin = false }
    if !remaining.isEmpty || fin {
      pieces.append((remainingDsn, remaining, fin))
    }
    // Subtract held ranges, first-copy-wins.
    for held in segments {
      let heldEnd = held.dsn &+ UInt64(held.bytes.count)
      var carved: [(dsn: UInt64, bytes: [UInt8], fin: Bool)] = []
      for piece in pieces {
        let end = piece.dsn &+ UInt64(piece.bytes.count)
        if piece.bytes.isEmpty || dsnDelta(end, held.dsn) <= 0 || dsnDelta(piece.dsn, heldEnd) >= 0 {
          carved.append(piece)
          continue
        }
        if dsnDelta(piece.dsn, held.dsn) < 0 {
          let n = Int(dsnDelta(held.dsn, piece.dsn))
          carved.append((piece.dsn, Array(piece.bytes.prefix(n)), false))
        }
        if dsnDelta(end, heldEnd) > 0 {
          let skip = Int(dsnDelta(heldEnd, piece.dsn))
          carved.append((heldEnd, Array(piece.bytes.dropFirst(skip)), piece.fin))
        }
        // A piece fully covered loses its fin with its payload.
      }
      pieces = carved
    }
    var completed = false
    for piece in pieces {
      if piece.dsn == tip {
        if !piece.bytes.isEmpty { emit(piece.bytes[...]) }
        tip = tip &+ UInt64(piece.bytes.count)
        if piece.fin { completed = consumeFin() }
      } else if dsnDelta(piece.dsn, tip) > 0 {
        insertHeld(piece, capacity: capacity)
      }
      // Drain whatever contiguity unlocked.
      while let first = segments.first, dsnDelta(first.dsn, tip) <= 0 {
        segments.removeFirst()
        let trim = max(0, Int(dsnDelta(tip, first.dsn)))
        let rest = Array(first.bytes.dropFirst(trim))
        if !rest.isEmpty { emit(rest[...]) }
        tip = tip &+ UInt64(rest.count)
        if first.fin { completed = consumeFin() }
      }
    }
    return completed
  }
  private mutating func consumeFin() -> Bool {
    guard !finReceived else { return false }
    tip = tip &+ 1
    finReceived = true
    return true
  }
  private mutating func insertHeld(
    _ piece: (dsn: UInt64, bytes: [UInt8], fin: Bool), capacity: Int
  ) {
    guard !piece.bytes.isEmpty || piece.fin else { return }
    var at = segments.count
    for i in segments.indices where dsnDelta(segments[i].dsn, piece.dsn) > 0 {
      at = i
      break
    }
    segments.insert(piece, at: at)
    // Bound memory: drop beyond capacity from the tail.
    var held = 0
    var keep = segments.count
    for (i, seg) in segments.enumerated() {
      held += seg.bytes.count
      if held > capacity { keep = i; break }
    }
    if keep < segments.count { segments.removeLast(segments.count - keep) }
  }
}
