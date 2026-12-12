import TarwinNetIPv6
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
///
/// Allocation-free (decisions NET-036, NET-054). The state is this inline
/// value; the unfreed bytes live in a ring of `capacity` bytes and the
/// issued chunks and schedulable ranges in `storageWords(maxChunks:)`
/// words, both supplied by the owner on every call. The same two buffers
/// must be passed for the life of the value, or of its last `move`.
///
/// Words: `maxChunks` chunks of three words (data sequence number,
/// subflow, and payload bytes in bits 0...31 with the fin in bit 32 and
/// the subflow acknowledgment in bit 33), then `2 * maxChunks + 2` ranges
/// of two words (first data sequence number, length). Both are circular
/// lists in data sequence order. Chunks never overlap each other, ranges
/// never overlap or touch each other, and a chunk never covers a range, so
/// at least one chunk lies between two ranges.
public struct MpSendStream {
  /// Connection position of the first unfreed byte.
  public private(set) var base: UInt64
  /// Highest data-acknowledged position seen so far.
  private var dataAcked: UInt64
  /// Highest position assigned to a subflow, including DATA_FIN.
  private var assignedEnd: UInt64
  /// Ring index of `base`, and the unfreed bytes after it.
  private var head = 0, buffered = 0
  private var chunkHead = 0, chunkCount = 0
  private var rangeHead = 0, rangeCount = 0
  /// Connection position of the DATA_FIN once written, and whether it
  /// has been assigned to a chunk.
  private var finAt: UInt64 = 0
  private var finWritten = false, finScheduled = false
  /// RFC 8684 §3.7 infinite-mapping fallback: once the surviving subflow's
  /// infinite mapping is TCP-acknowledged, data-level acknowledgments no
  /// longer arrive for the outbound direction, so the both-levels freeing
  /// rule of §3.3.2 degenerates to its subflow half — a chunk the subflow
  /// TCP acknowledged frees its bytes without waiting for a data ACK that
  /// can never come. Data ACKs that do arrive keep their settling effect.
  private var infiniteFallback = false
  public private(set) var capacity: Int
  public private(set) var maxChunks: Int

  /// The largest ring one connection can be given.
  public static var capacityLimit: Int { 1 << 30 }
  /// The most issued chunks one connection can be asked to hold.
  public static var chunkLimit: Int { 1 << 16 }
  private static var chunkWords: Int { 3 }
  private static var finBit: UInt64 { 1 << 32 }
  private static var ackedBit: UInt64 { 1 << 33 }

  /// Words of storage for `maxChunks` issued chunks; nil outside
  /// 1...chunkLimit.
  public static func storageWords(maxChunks: Int) -> Int? {
    guard maxChunks >= 1, maxChunks <= chunkLimit else { return nil }
    return maxChunks * chunkWords + (2 * maxChunks + 2) * 2
  }

  /// An empty plane whose first byte takes position `idsn`. Nil when a
  /// size is out of range. The storage needs no formatting.
  public init?(idsn: UInt64, capacity: Int, maxChunks: Int) {
    guard capacity >= 1, capacity <= Self.capacityLimit, maxChunks >= 1,
      maxChunks <= Self.chunkLimit
    else { return nil }
    base = idsn
    dataAcked = idsn
    assignedEnd = idsn
    self.capacity = capacity
    self.maxChunks = maxChunks
  }

  private var rangeSlots: Int { 2 * maxChunks + 2 }

  private func check(_ ring: Int, _ words: Int) {
    precondition(
      ring >= capacity && words >= maxChunks * Self.chunkWords + rangeSlots * 2)
  }

  private struct Chunk {
    var dsn: UInt64, subflow: UInt64, payload: Int, fin: Bool, acked: Bool
    var end: UInt64 { dsn &+ UInt64(payload + (fin ? 1 : 0)) }
  }

  // Invariant for the accessors below: a list index is below its list's
  // capacity (`maxChunks`, `rangeSlots`), so the word index is below the
  // count `check` verified.
  private func chunkWord(_ index: Int) -> Int { (chunkHead + index) % maxChunks * Self.chunkWords }
  private func chunk(_ index: Int, _ words: UnsafeMutableBufferPointer<UInt64>) -> Chunk {
    let at = chunkWord(index)
    let flags = words[at + 2]
    return Chunk(
      dsn: words[at], subflow: words[at + 1], payload: Int(flags & 0xffff_ffff),
      fin: flags & Self.finBit != 0, acked: flags & Self.ackedBit != 0)
  }
  private func setChunk(_ index: Int, _ chunk: Chunk, _ words: UnsafeMutableBufferPointer<UInt64>) {
    let at = chunkWord(index)
    words[at] = chunk.dsn
    words[at + 1] = chunk.subflow
    words[at + 2] =
      UInt64(chunk.payload) | (chunk.fin ? Self.finBit : 0) | (chunk.acked ? Self.ackedBit : 0)
  }
  private func rangeWord(_ index: Int) -> Int {
    maxChunks * Self.chunkWords + (rangeHead + index) % rangeSlots * 2
  }
  private func range(_ index: Int, _ words: UnsafeMutableBufferPointer<UInt64>)
    -> (start: UInt64, length: Int)
  {
    let at = rangeWord(index)
    return (words[at], Int(words[at + 1]))
  }
  private func setRange(
    _ index: Int, _ range: (start: UInt64, length: Int), _ words: UnsafeMutableBufferPointer<UInt64>
  ) {
    let at = rangeWord(index)
    words[at] = range.start
    words[at + 1] = UInt64(range.length)
  }

  /// The first chunk at or after `dsn`, in data sequence order.
  private func lowerBound(_ dsn: UInt64, _ words: UnsafeMutableBufferPointer<UInt64>) -> Int {
    let key = dsnDelta(dsn, base)
    var low = 0, high = chunkCount
    while low < high {
      let middle = (low + high) / 2
      if dsnDelta(words[chunkWord(middle)], base) < key { low = middle + 1 } else { high = middle }
    }
    return low
  }
  private func find(_ dsn: UInt64, _ words: UnsafeMutableBufferPointer<UInt64>) -> Int? {
    let index = lowerBound(dsn, words)
    return index < chunkCount && words[chunkWord(index)] == dsn ? index : nil
  }
  /// Put a chunk in data sequence order, moving the shorter side of the
  /// list. The caller has checked that a slot is free.
  private mutating func insert(_ new: Chunk, _ words: UnsafeMutableBufferPointer<UInt64>) {
    let index = lowerBound(new.dsn, words)
    if index < chunkCount - index {
      chunkHead = (chunkHead + maxChunks - 1) % maxChunks
      var i = 0
      while i < index {
        setChunk(i, chunk(i + 1, words), words)
        i += 1
      }
    } else {
      var i = chunkCount
      while i > index {
        setChunk(i, chunk(i - 1, words), words)
        i -= 1
      }
    }
    chunkCount += 1
    setChunk(index, new, words)
  }
  /// Join ranges that overlap or touch.
  private mutating func coalesce(_ words: UnsafeMutableBufferPointer<UInt64>) {
    guard rangeCount > 1 else { return }
    var kept = 0
    var next = 1
    while next < rangeCount {
      let last = range(kept, words), current = range(next, words)
      let lastEnd = last.start &+ UInt64(last.length)
      if dsnDelta(lastEnd, current.start) >= 0 {
        let currentEnd = current.start &+ UInt64(current.length)
        if dsnDelta(currentEnd, lastEnd) > 0 {
          setRange(kept, (last.start, Int(dsnDelta(currentEnd, last.start))), words)
        }
      } else {
        kept += 1
        setRange(kept, current, words)
      }
      next += 1
    }
    rangeCount = kept + 1
  }

  /// Unfreed connection-level payload bytes.
  public var bufferedBytes: Int { buffered }
  /// Chunks issued and not yet freed.
  public var issuedChunks: Int { chunkCount }
  /// Bytes a write can add before the ring's end: a write within it keeps
  /// the unscheduled bytes in one piece.
  var linearRoom: Int { head + buffered < capacity ? capacity - head - buffered : 0 }

  /// Copy one piece into the ring at `offset` beyond the currently
  /// buffered bytes. The caller has already proven the whole logical write
  /// fits; empty pieces carry no base-address requirement.
  private func storePiece(
    _ piece: PacketBytes, at offset: Int, ring: UnsafeMutableRawBufferPointer
  ) {
    guard piece.count > 0 else { return }
    let at = (head + buffered + offset) % capacity
    let first = min(piece.count, capacity - at)
    // Invariant: `at < capacity <= ring.count`, `first` bytes fit before
    // the ring's end and the rest, fewer than `at`, fit at its start;
    // `piece` is alive for the call and is not the ring.
    ring.baseAddress!.advanced(by: at).copyMemory(from: piece.base.baseAddress!, byteCount: first)
    if first < piece.count {
      ring.baseAddress!.copyMemory(
        from: piece.base.baseAddress!.advanced(by: first), byteCount: piece.count - first)
    }
  }

  /// Append connection-level data, all of it or none. False after the fin,
  /// for no data, and when the ring lacks room for it.
  public mutating func write(
    _ data: PacketBytes, ring: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    write(
      data, PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)),
      ring: ring, words: words)
  }

  /// Append connection-level data lying in two adjacent pieces, all of it
  /// or none. This is the fixed-memory form of a payload whose source ring
  /// wrapped: admission, sequence-range accounting and failure atomicity
  /// treat it as one write while the copy never materializes a temporary
  /// contiguous array.
  public mutating func write(
    _ firstPiece: PacketBytes, _ secondPiece: PacketBytes,
    ring: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    check(ring.count, words.count)
    let count = firstPiece.count + secondPiece.count
    guard !finWritten, count > 0, count <= capacity - buffered else { return false }
    let position = base &+ UInt64(buffered)
    if rangeCount > 0, case let last = range(rangeCount - 1, words),
      last.start &+ UInt64(last.length) == position
    {
      setRange(rangeCount - 1, (last.start, last.length + count), words)
    } else {
      guard rangeCount < rangeSlots else { return false }
      setRange(rangeCount, (position, count), words)
      rangeCount += 1
    }
    storePiece(firstPiece, at: 0, ring: ring)
    storePiece(secondPiece, at: firstPiece.count, ring: ring)
    buffered += count
    return true
  }

  /// Write the DATA_FIN. It occupies the connection position after the
  /// last payload byte and schedules once everything before it has been
  /// assigned — either riding the final payload chunk or standing alone
  /// per RFC 8684 §3.3.3.
  public mutating func writeFin() -> Bool {
    guard !finWritten else { return false }
    finAt = base &+ UInt64(buffered)
    finWritten = true
    return true
  }

  /// Discard never-assigned bytes at the stream's tail, rewinding the
  /// positions they held so a replacement write uses them again. This is
  /// rollback for a transfer into the plane, not endpoint send semantics:
  /// composition may use it only before the bytes have become observable.
  /// False when a fin follows them or the suffix is not entirely
  /// unassigned.
  @discardableResult
  public mutating func discardUnassignedTail(_ length: Int, words: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  {
    check(capacity, words.count)
    guard length > 0, length <= buffered, !finWritten, rangeCount > 0 else { return false }
    let end = base &+ UInt64(buffered)
    var last = range(rangeCount - 1, words)
    guard last.start &+ UInt64(last.length) == end, length <= last.length else { return false }
    if length == last.length {
      rangeCount -= 1
    } else {
      last.length -= length
      setRange(rangeCount - 1, last, words)
    }
    buffered -= length
    assignedEnd = dataAcked
    if chunkCount > 0, case let lastChunk = chunk(chunkCount - 1, words),
      dsnDelta(lastChunk.end, assignedEnd) > 0
    {
      assignedEnd = lastChunk.end
    }
    return true
  }

  /// Assign the lowest schedulable connection space to a subflow,
  /// bounded to `limit` payload bytes and to the ring's end. The fin
  /// attaches to the chunk that reaches its position unless
  /// `allowFinOnPayload` is false; when nothing but the fin remains it maps
  /// standalone with zero payload. The payload is a view of the ring,
  /// good until the next call. Nil when nothing is owed or `maxChunks`
  /// chunks are already issued.
  public mutating func schedule(
    subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true,
    ring: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>
  ) -> (MpMapping, PacketBytes)? {
    check(ring.count, words.count)
    guard chunkCount < maxChunks else { return nil }
    if rangeCount > 0, limit > 0 {
      let first = range(0, words)
      // Invariant: a range lies inside the unfreed bytes, so its offset
      // from `base` is below `buffered <= capacity`.
      let at = (head + Int(first.start &- base)) % capacity
      let payload = min(min(first.length, limit), capacity - at)
      if payload >= first.length {
        rangeHead = (rangeHead + 1) % rangeSlots
        rangeCount -= 1
      } else {
        setRange(0, (first.start &+ UInt64(payload), first.length - payload), words)
      }
      let end = first.start &+ UInt64(payload)
      let fin = allowFinOnPayload && finWritten && finAt == end && !finScheduled
      if fin { finScheduled = true }
      let mapping = MpMapping(
        dsn: first.start, subflow: subflow, payloadBytes: payload, dataFin: fin)
      insert(Chunk(dsn: first.start, subflow: subflow, payload: payload, fin: fin, acked: false), words)
      if dsnDelta(mapping.end, assignedEnd) > 0 { assignedEnd = mapping.end }
      return (mapping, PacketBytes(UnsafeRawBufferPointer(rebasing: ring[at..<at + payload])))
    }
    // Standalone fin: everything written is scheduled and the fin is not.
    if finWritten, !finScheduled, rangeCount == 0 {
      finScheduled = true
      let mapping = MpMapping(dsn: finAt, subflow: subflow, payloadBytes: 0, dataFin: true)
      insert(Chunk(dsn: finAt, subflow: subflow, payload: 0, fin: true, acked: false), words)
      if dsnDelta(mapping.end, assignedEnd) > 0 { assignedEnd = mapping.end }
      return (mapping, PacketBytes(UnsafeRawBufferPointer(rebasing: ring[0..<0])))
    }
    return nil
  }

  /// The payload view of an assignment still issued in this stream. This
  /// reconstructs what `schedule` returned without copying or storing the
  /// pointer: the mapping is checked against the chunk words, and its
  /// positions are checked against the unfreed ring prefix. Nil when the
  /// chunk is absent, no longer matches, or its bytes have been freed —
  /// all impossible for a correctly held first-transmission assignment,
  /// whose subflow acknowledgment cannot have completed before service.
  public func payloadView(
    for mapping: MpMapping, ring: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>
  ) -> PacketBytes? {
    check(ring.count, words.count)
    guard mapping.payloadBytes >= 0, mapping.payloadBytes <= capacity,
      let index = find(mapping.dsn, words)
    else { return nil }
    let held = chunk(index, words)
    guard held.subflow == mapping.subflow, held.payload == mapping.payloadBytes,
      held.fin == mapping.dataFin
    else { return nil }
    if mapping.payloadBytes == 0 {
      // Invariant: zero is a valid empty rebasing of any raw buffer.
      return PacketBytes(UnsafeRawBufferPointer(rebasing: ring[0..<0]))
    }
    let distance = dsnDelta(mapping.dsn, base)
    guard distance >= 0, distance < Int64(buffered) else { return nil }
    let offset = Int(distance)
    guard mapping.payloadBytes <= buffered - offset else { return nil }
    let at = (head + offset) % capacity
    // Assignments are cut at the ring's end, so a live one never wraps.
    guard mapping.payloadBytes <= capacity - at else { return nil }
    // Invariant: `at` through `at + payloadBytes` lies inside the checked
    // unfreed ring positions, and `capacity <= ring.count`.
    return PacketBytes(UnsafeRawBufferPointer(rebasing: ring[at..<at + mapping.payloadBytes]))
  }

  private func shortenable(
    _ mapping: MpMapping, to limit: Int, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    guard limit > 0, limit < mapping.payloadBytes, dsnDelta(dataAcked, mapping.dsn) <= 0,
      let index = find(mapping.dsn, words)
    else { return nil }
    let held = chunk(index, words)
    return held.subflow == mapping.subflow && held.payload == mapping.payloadBytes
      && held.fin == mapping.dataFin && !held.acked ? index : nil
  }

  /// An unpublished assignment can be shortened without changing any
  /// mapping the peer has seen. Its tail returns to the scheduling queue.
  public func canShortenUnsent(
    _ mapping: MpMapping, to limit: Int, words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    check(capacity, words.count)
    return shortenable(mapping, to: limit, words) != nil
  }

  public mutating func shortenUnsent(
    _ mapping: MpMapping, to limit: Int, words: UnsafeMutableBufferPointer<UInt64>
  ) -> MpMapping? {
    check(capacity, words.count)
    // A chunk lies between two ranges, so there are at most
    // `maxChunks + 1` of them and a slot is free.
    guard let index = shortenable(mapping, to: limit, words), rangeCount < rangeSlots
    else { return nil }
    var held = chunk(index, words)
    held.payload = limit
    held.fin = false
    setChunk(index, held, words)
    if mapping.dataFin { finScheduled = false }
    let returned = (start: mapping.dsn &+ UInt64(limit), length: mapping.payloadBytes - limit)
    var at = rangeCount
    while at > 0, dsnDelta(range(at - 1, words).start, returned.start) > 0 {
      setRange(at, range(at - 1, words), words)
      at -= 1
    }
    setRange(at, returned, words)
    rangeCount += 1
    coalesce(words)
    assignedEnd = dataAcked
    if chunkCount > 0, case let last = chunk(chunkCount - 1, words),
      dsnDelta(last.end, assignedEnd) > 0
    {
      assignedEnd = last.end
    }
    return MpMapping(dsn: mapping.dsn, subflow: mapping.subflow, payloadBytes: limit, dataFin: false)
  }

  /// Record subflow-level acknowledgment of one issued chunk. Returns its
  /// payload bytes the first time, nil when `subflow` holds no chunk at
  /// `dsn` or it was already acknowledged.
  @discardableResult
  public mutating func chunkSubflowAcknowledged(
    dsn: UInt64, subflow: UInt64, words: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    check(capacity, words.count)
    guard let index = find(dsn, words) else { return nil }
    var held = chunk(index, words)
    guard held.subflow == subflow, !held.acked else { return nil }
    held.acked = true
    setChunk(index, held, words)
    trim(words)
    return held.payload
  }

  /// Advance the connection-level cumulative acknowledgment. Returns
  /// false when it acknowledges space never assigned to a subflow.
  @discardableResult
  public mutating func dataAck(_ value: UInt64, words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    check(capacity, words.count)
    guard dsnDelta(value, dataAcked) >= 0, dsnDelta(value, assignedEnd) <= 0 else { return false }
    dataAcked = value
    trim(words)
    return true
  }

  /// Free the settled prefix: positions below the data ACK that no
  /// unacknowledged chunk covers. Infinite fallback lifts the data-ACK
  /// ceiling to the assigned end — the degenerated rule settles a chunk
  /// purely on its subflow acknowledgment, exactly as plain TCP would.
  /// Unsent data is never freed: positions a failed subflow returned to
  /// the schedulable set sit below the assigned end, so the fallback
  /// ceiling alone would free bytes that still owe transmission.
  ///
  /// The chunks looked at are the ones freed and at most two more, so the
  /// cost of a pass does not grow with the chunks outstanding.
  private mutating func trim(_ words: UnsafeMutableBufferPointer<UInt64>) {
    var freeable = dataAcked
    if infiniteFallback, dsnDelta(assignedEnd, freeable) > 0 { freeable = assignedEnd }
    if rangeCount > 0, case let lowest = range(0, words).start, dsnDelta(lowest, freeable) < 0 {
      freeable = lowest
    }
    var index = 0
    while index < chunkCount {
      let held = chunk(index, words)
      guard dsnDelta(held.dsn, freeable) < 0 else { break }
      if !held.acked {
        freeable = held.dsn
        break
      }
      index += 1
    }
    let shift = dsnDelta(freeable, base)
    guard shift > 0 else { return }
    let freed = shift < Int64(buffered) ? Int(shift) : buffered
    head = (head + freed) % capacity
    buffered -= freed
    base = freeable
    while chunkCount > 0, dsnDelta(chunk(0, words).end, base) <= 0 {
      chunkHead = (chunkHead + 1) % maxChunks
      chunkCount -= 1
    }
  }

  /// The part of a failed subflow's chunk that owes transmission again:
  /// its payload not yet data-acknowledged.
  private func returning(_ held: Chunk) -> (start: UInt64, length: Int)? {
    let payloadEnd = held.dsn &+ UInt64(held.payload)
    guard held.payload > 0, dsnDelta(payloadEnd, dataAcked) > 0 else { return nil }
    let start = dsnDelta(dataAcked, held.dsn) > 0 ? dataAcked : held.dsn
    return (start, Int(dsnDelta(payloadEnd, start)))
  }

  /// A failed subflow cannot retransmit: its data not yet data-acknowledged
  /// returns to the schedulable set ahead of never-sent data, even when
  /// the old subflow TCP-acknowledged it. RFC 8684 §3.3.6 binds a mapping
  /// for the subflow's lifetime, so only failure unbinds it. The fin, when
  /// returned, re-arms for attachment to its replacement chunk. One pass
  /// over the chunks and the ranges.
  public mutating func subflowFailed(_ subflow: UInt64, words: UnsafeMutableBufferPointer<UInt64>) {
    check(capacity, words.count)
    var returned = 0
    var index = 0
    while index < chunkCount {
      let held = chunk(index, words)
      if held.subflow == subflow, returning(held) != nil { returned += 1 }
      index += 1
    }
    // Chunks and ranges are both in data sequence order: merge from the
    // highest down into the slots after the last range. There are at most
    // `maxChunks + 1` ranges and `maxChunks` chunks, which fit the slots.
    var out = rangeCount + returned - 1
    var existing = rangeCount - 1
    index = chunkCount - 1
    while index >= 0 {
      let held = chunk(index, words)
      index -= 1
      guard held.subflow == subflow else { continue }
      // Positions the peer has already data-acknowledged need no
      // retransmission anywhere — the both-levels rule guarded them only
      // for the now-dead subflow's consistency.
      if held.fin, dsnDelta(held.end, dataAcked) > 0 { finScheduled = false }
      guard let back = returning(held) else { continue }
      while existing >= 0, dsnDelta(range(existing, words).start, back.start) > 0 {
        setRange(out, range(existing, words), words)
        out -= 1
        existing -= 1
      }
      setRange(out, back, words)
      out -= 1
    }
    rangeCount += returned
    coalesce(words)
    var kept = 0
    index = 0
    while index < chunkCount {
      let held = chunk(index, words)
      if held.subflow != subflow {
        if kept != index { setChunk(kept, held, words) }
        kept += 1
      }
      index += 1
    }
    chunkCount = kept
    trim(words)
  }

  /// The end of everything written: one past the fin once it is written.
  /// The fin's own position, not the freed base, so a settled fin leaves
  /// nothing unacknowledged.
  private var writtenEnd: UInt64 { finWritten ? finAt &+ 1 : base &+ UInt64(buffered) }

  /// The head-of-line position for the retransmission policy of RFC 8684
  /// §3.3.6: the lowest connection position written but not yet
  /// data-acknowledged, nil when the stream is fully settled.
  public var unacknowledgedTip: UInt64? {
    dsnDelta(writtenEnd, dataAcked) > 0 ? dataAcked : nil
  }
  /// The position from which infinite-mapping fallback re-streaming speaks
  /// (RFC 8684 §3.7): the current data-acknowledged position while anything
  /// written remains unsettled — everything at and beyond it may need
  /// retransmission as plain stream — and the stream end once fully
  /// settled, where the plain stream simply continues.
  public var nextDataSequence: UInt64 {
    dsnDelta(writtenEnd, dataAcked) > 0 ? dataAcked : writtenEnd
  }
  /// Enter infinite-fallback settling: data-level acknowledgment has ended
  /// outbound, so chunks settle on subflow acknowledgment alone.
  public mutating func beginInfiniteFallback(words: UnsafeMutableBufferPointer<UInt64>) {
    check(capacity, words.count)
    infiniteFallback = true
    trim(words)
  }

  /// Move to a ring of `capacity` bytes and words for `maxChunks` chunks,
  /// which must not be the old ones. The unfreed bytes start the new ring.
  /// False, changing nothing, when the new storage cannot hold what is
  /// buffered and issued or is shorter than its sizes say.
  public mutating func move(
    from ring: UnsafeMutableRawBufferPointer, _ words: UnsafeMutableBufferPointer<UInt64>,
    into newRing: UnsafeMutableRawBufferPointer, _ newWords: UnsafeMutableBufferPointer<UInt64>,
    capacity newCapacity: Int, maxChunks newChunks: Int
  ) -> Bool {
    check(ring.count, words.count)
    guard newCapacity >= buffered, newCapacity >= 1, newCapacity <= Self.capacityLimit,
      newChunks >= maxChunks, let needed = Self.storageWords(maxChunks: newChunks),
      newRing.count >= newCapacity, newWords.count >= needed
    else { return false }
    let first = min(buffered, capacity - head)
    if first > 0 {
      // Invariant: `head + first <= capacity <= ring.count` and
      // `buffered <= newCapacity <= newRing.count`; the rings are distinct.
      newRing.baseAddress!.copyMemory(from: ring.baseAddress!.advanced(by: head), byteCount: first)
    }
    if first < buffered {
      newRing.baseAddress!.advanced(by: first).copyMemory(
        from: ring.baseAddress!, byteCount: buffered - first)
    }
    var moved = self
    moved.head = 0
    moved.chunkHead = 0
    moved.rangeHead = 0
    moved.capacity = newCapacity
    moved.maxChunks = newChunks
    var index = 0
    while index < chunkCount {
      moved.setChunk(index, chunk(index, words), newWords)
      index += 1
    }
    index = 0
    while index < rangeCount {
      moved.setRange(index, range(index, words), newWords)
      index += 1
    }
    self = moved
    return true
  }
}

/// The connection-level receive plane. First-copy-wins per RFC 8684
/// §3.3.1: where mappings overlap, bytes already held or delivered are
/// authoritative and later copies discard.
///
/// Allocation-free (decisions NET-036, NET-054). The state is this inline
/// value. In-order payload goes straight from the caller's bytes to
/// `emit`; payload ahead of the next expected position is held in a ring
/// of `capacity` bytes, which stands for the `capacity` positions after
/// it, and described by at most `maxRuns` run words. Both are supplied by
/// the owner on every call, the same two for the life of the value or of
/// its last `move`. A plane of capacity zero holds nothing.
///
/// A run word is its first offset << 32 | the offset after its last, both
/// relative to the next expected position. Runs are in ascending order and
/// never overlap or touch each other or that position.
public struct MpReceiveStream {
  /// Next expected connection position: the data ACK value. The fin,
  /// once contiguous, consumes one position like any byte.
  public private(set) var tip: UInt64
  public private(set) var finReceived = false
  /// Ring index of `tip`.
  private var head = 0
  private var runCount = 0
  /// Offset of the peer's DATA_FIN from `tip`; -1 before it is known.
  private var fin = -1
  public private(set) var capacity: Int
  public let maxRuns: Int

  /// The largest ring one connection can be given.
  public static var capacityLimit: Int { 1 << 30 }
  /// The most out-of-order runs one connection can be asked to hold.
  public static var runLimit: Int { 64 }

  public init?(idsn: UInt64, capacity: Int, maxRuns: Int = 16) {
    guard capacity >= 0, capacity <= Self.capacityLimit, maxRuns >= 1, maxRuns <= Self.runLimit
    else { return nil }
    tip = idsn
    self.capacity = capacity
    self.maxRuns = maxRuns
  }

  /// The cumulative data acknowledgment for the next outgoing DSS option.
  public var dataAck: UInt64 { tip }

  /// Payload bytes currently held out of order. The owner passes the same
  /// run storage every other operation uses; this never scans the ring.
  public func heldBytes(runs: UnsafeMutableBufferPointer<UInt64>) -> Int {
    check(capacity, runs.count)
    var total = 0
    var index = 0
    while index < runCount {
      total += Self.upper(runs[index]) - Self.lower(runs[index])
      index += 1
    }
    return total
  }

  /// True when this mapping carries the byte at the next expected position.
  /// Such a mapping is the only forward-progress imperative; data held past
  /// it is discretionary reassembly memory and may be discarded unacked under
  /// pressure for the peer to retransmit at data level.
  public func coversTip(dsn: UInt64, length: Int) -> Bool {
    guard length > 0 else { return false }
    let start = dsnDelta(dsn, tip)
    return start <= 0 && start + Int64(length) > 0
  }

  /// Payload bytes in one mapping not already settled or held. Receive
  /// admission uses this exact memory delta, so retransmitted overlap can
  /// pass even when the endpoint surface is otherwise full. No storage is
  /// mutated and the bounded run table is the only state inspected.
  public func uncoveredPayloadBytes(
    dsn: UInt64, length: Int, runs: UnsafeMutableBufferPointer<UInt64>
  ) -> Int {
    check(capacity, runs.count)
    guard length > 0, !finReceived else { return 0 }
    var start = dsnDelta(dsn, tip)
    var remaining = length
    if start < 0 {
      let settled = start < -Int64(remaining) ? remaining : Int(-start)
      remaining -= settled
      start += Int64(settled)
    }
    guard remaining > 0 else { return 0 }
    if fin >= 0, start > Int64(fin) - Int64(remaining) { return 0 }
    let lower = max(start, 0)
    let upper = start + Int64(remaining)
    var uncovered = remaining
    var index = 0
    while index < runCount {
      let run = runs[index]
      let overlap = min(upper, Int64(Self.upper(run))) - max(lower, Int64(Self.lower(run)))
      if overlap > 0 { uncovered -= Int(overlap) }
      index += 1
    }
    return uncovered
  }

  private func check(_ ring: Int, _ runs: Int) {
    precondition(ring >= capacity && runs >= maxRuns)
  }
  private static func run(_ lower: Int, _ upper: Int) -> UInt64 {
    UInt64(lower) << 32 | UInt64(upper)
  }
  private static func lower(_ run: UInt64) -> Int { Int(run >> 32) }
  private static func upper(_ run: UInt64) -> Int { Int(run & 0xffff_ffff) }

  /// Discard unacknowledged held data at and beyond a failed mapping.
  /// Already delivered bytes cannot be recalled; the cumulative ACK never
  /// moves backwards. Comparisons use the data sequence's wrapping space.
  public mutating func discardHeld(from position: UInt64, runs: UnsafeMutableBufferPointer<UInt64>) {
    check(capacity, runs.count)
    let cut = dsnDelta(position, tip)
    if fin >= 0, Int64(fin) >= cut { fin = -1 }
    guard cut > 0 else {
      runCount = 0
      return
    }
    var kept = 0
    // Invariant: `kept < runCount <= maxRuns <= runs.count`.
    while kept < runCount, Int64(Self.lower(runs[kept])) < cut {
      if Int64(Self.upper(runs[kept])) > cut {
        runs[kept] = Self.run(Self.lower(runs[kept]), Int(cut))
      }
      kept += 1
    }
    runCount = kept
  }

  /// The next expected position moves `count` forward, which no run
  /// covers and which is not past the fin.
  private mutating func advance(_ count: Int, _ runs: UnsafeMutableBufferPointer<UInt64>) {
    tip = tip &+ UInt64(count)
    if capacity > 0 { head = (head + count) % capacity }
    if fin >= 0 { fin -= count }
    var index = 0
    while index < runCount {
      runs[index] = Self.run(Self.lower(runs[index]) - count, Self.upper(runs[index]) - count)
      index += 1
    }
  }

  /// Copy `count` payload bytes from `source` to the ring positions
  /// starting `offset` after the next expected one.
  private func store(
    _ payload: PacketBytes, from source: Int, at offset: Int, count: Int,
    _ ring: UnsafeMutableRawBufferPointer
  ) {
    let at = (head + offset) % capacity
    let first = min(count, capacity - at)
    // Invariant: the caller checked `offset + count <= capacity` and that
    // `source + count` is within the payload; `at < capacity <= ring.count`.
    // The payload is alive for the call and is not the ring.
    ring.baseAddress!.advanced(by: at).copyMemory(
      from: payload.base.baseAddress!.advanced(by: source), byteCount: first)
    if first < count {
      ring.baseAddress!.copyMemory(
        from: payload.base.baseAddress!.advanced(by: source + first), byteCount: count - first)
    }
  }

  /// Hold payload for offsets `lower..<upper`, keeping every byte already
  /// held. False, holding nothing, when it would need a run more than
  /// `maxRuns`.
  private mutating func hold(
    _ lower: Int, _ upper: Int, _ payload: PacketBytes, from source: Int,
    _ ring: UnsafeMutableRawBufferPointer, _ runs: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    // The runs the new bytes overlap or touch: `first..<last`.
    var first = 0
    while first < runCount, Self.upper(runs[first]) < lower { first += 1 }
    var last = first
    while last < runCount, Self.lower(runs[last]) <= upper { last += 1 }
    if first == last { guard runCount < maxRuns else { return false } }
    var cursor = lower
    var index = first
    while index < last {
      let held = runs[index]
      if cursor < Self.lower(held) {
        store(payload, from: source + cursor - lower, at: cursor, count: Self.lower(held) - cursor, ring)
      }
      if Self.upper(held) > cursor { cursor = Self.upper(held) }
      index += 1
    }
    if cursor < upper {
      store(payload, from: source + cursor - lower, at: cursor, count: upper - cursor, ring)
    }
    var joined = Self.run(lower, upper)
    if first < last {
      joined = Self.run(
        min(lower, Self.lower(runs[first])), max(upper, Self.upper(runs[last - 1])))
      let removed = last - first - 1
      if removed > 0 {
        index = last
        while index < runCount {
          runs[index - removed] = runs[index]
          index += 1
        }
        runCount -= removed
      }
    } else {
      index = runCount
      while index > first {
        runs[index] = runs[index - 1]
        index -= 1
      }
      runCount += 1
    }
    runs[first] = joined
    return true
  }

  /// Ingest one mapping. Payload contiguous with the next expected
  /// position delivers through `emit` in connection order, followed by
  /// whatever held payload it reaches (a view of the ring, good for the
  /// call). Payload ahead is held when it lies within `capacity` positions
  /// and a run is free, and otherwise discarded whole — never
  /// data-acknowledged, so the peer retransmits. A DATA_FIN is taken with
  /// its mapping, once, at a position no held byte is past; nothing past it
  /// is taken afterwards. Returns true when this call completes the
  /// connection DATA_FIN.
  @discardableResult
  public mutating func receive(
    dsn: UInt64, payload: PacketBytes, dataFin: Bool, ring: UnsafeMutableRawBufferPointer,
    runs: UnsafeMutableBufferPointer<UInt64>, emit: (PacketBytes) -> Void
  ) -> Bool {
    check(ring.count, runs.count)
    guard !finReceived else { return false }
    var start = dsnDelta(dsn, tip)
    var source = 0
    var remaining = payload.count
    if start < 0 {
      // Settled space at or before the next expected position.
      let settled = start < -Int64(remaining) ? remaining : Int(-start)
      source = settled
      remaining -= settled
      start += Int64(settled)
    }
    if remaining > 0 {
      // Nothing lies past the fin.
      if fin >= 0, start > Int64(fin) - Int64(remaining) { return false }
      if start == 0 {
        while remaining > 0 {
          var count = remaining
          // Invariant: `runCount > 0` makes `runs[0]` a run.
          if runCount > 0, Self.lower(runs[0]) < count { count = Self.lower(runs[0]) }
          if count > 0 {
            // Invariant: `source + count` is within the payload.
            guard let piece = payload.slice(source, count) else { break }
            emit(piece)
            advance(count, runs)
            source += count
            remaining -= count
          }
          guard runCount > 0, Self.lower(runs[0]) == 0 else { break }
          // The held run the payload reached is the first copy of its
          // positions: it delivers, and the payload's copy is passed over.
          let length = Self.upper(runs[0])
          let linear = min(length, capacity - head)
          // Invariant: a run lies within `capacity` positions of `tip`,
          // whose ring index is `head < capacity <= ring.count`.
          emit(PacketBytes(UnsafeRawBufferPointer(rebasing: ring[head..<head + linear])))
          if linear < length {
            emit(PacketBytes(UnsafeRawBufferPointer(rebasing: ring[0..<length - linear])))
          }
          var index = 1
          while index < runCount {
            runs[index - 1] = runs[index]
            index += 1
          }
          runCount -= 1
          advance(length, runs)
          let passed = min(length, remaining)
          source += passed
          remaining -= passed
        }
      } else {
        guard start <= Int64(capacity) - Int64(remaining),
          hold(Int(start), Int(start) + remaining, payload, from: source, ring, runs)
        else { return false }
      }
    }
    if dataFin, fin < 0 {
      let position = dsnDelta(dsn &+ UInt64(payload.count), tip)
      // Invariant: `runCount > 0` makes `runs[runCount - 1]` the last run.
      if position >= 0, position <= Int64(capacity),
        runCount == 0 || Int64(Self.upper(runs[runCount - 1])) <= position
      {
        fin = Int(position)
      }
    }
    guard fin == 0 else { return false }
    tip = tip &+ 1
    fin = -1
    finReceived = true
    return true
  }

  /// Move to a ring of `capacity` bytes, which must not be the old one and
  /// not smaller. False, changing nothing, otherwise.
  public mutating func move(
    from ring: UnsafeMutableRawBufferPointer, into newRing: UnsafeMutableRawBufferPointer,
    capacity newCapacity: Int, runs: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    check(ring.count, runs.count)
    guard newCapacity >= capacity, newCapacity <= Self.capacityLimit, newRing.count >= newCapacity
    else { return false }
    var index = 0
    while index < runCount {
      var offset = Self.lower(runs[index])
      // Invariant: a run's offsets are at most `capacity`, so each index
      // is within the old ring and the offset within the new one.
      while offset < Self.upper(runs[index]) {
        newRing.storeBytes(
          of: ring.load(fromByteOffset: (head + offset) % capacity, as: UInt8.self),
          toByteOffset: offset, as: UInt8.self)
        offset += 1
      }
      index += 1
    }
    head = 0
    capacity = newCapacity
    return true
  }
}
