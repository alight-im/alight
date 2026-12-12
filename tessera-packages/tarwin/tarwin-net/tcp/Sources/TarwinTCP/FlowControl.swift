/// Result of placing payload in the receive reassembly window.
public struct TcpReassemblyInsert: Equatable, Sendable {
  public var newlyReceivedBytes = 0
  public var duplicateBytes = 0
  public var clippedBytes = 0
  public var conflictingOverlap = false
  public var acceptedRange: TcpSequenceRange?

  public init() {}
}

/// Application payload accepted from the peer and not yet acknowledged.
/// Bytes are retained in a power-of-two circular window keyed directly by
/// sequence number, so acknowledgment, retransmission and copies never move
/// retained bytes. The owner supplies the backing memory; the type itself
/// stores only scalar cursors.
public struct TcpSendBuffer {
  private let bytes: UnsafeMutableRawBufferPointer
  private let mask: UInt32
  public private(set) var firstSequence: TcpSequenceNumber
  public private(set) var count = 0

  public init?(bytes: UnsafeMutableRawBufferPointer, firstSequence: TcpSequenceNumber) {
    guard bytes.count > 0, bytes.count <= (1 << 30), bytes.count & (bytes.count - 1) == 0
    else { return nil }
    self.bytes = bytes
    self.mask = UInt32(bytes.count - 1)
    self.firstSequence = firstSequence
  }

  public var capacity: Int { bytes.count }
  public var endSequence: TcpSequenceNumber { firstSequence + count }
  public var remaining: Int { capacity - count }
  public var isEmpty: Bool { count == 0 }

  private func position(_ sequence: TcpSequenceNumber) -> Int {
    Int(sequence.rawValue & mask)
  }

  /// Append as many bytes as fit. Sequence numbers are assigned when bytes
  /// are accepted, so a partial application write is exact and durable.
  @discardableResult
  public mutating func append(_ source: UnsafeBufferPointer<UInt8>) -> Int {
    let amount = min(remaining, source.count)
    guard amount > 0, let src = source.baseAddress, bytes.baseAddress != nil else { return 0 }
    var at = position(endSequence)
    for i in 0..<amount {
      bytes[at] = src[i]
      at = (at + 1) & Int(mask)
    }
    count += amount
    return amount
  }

  /// Copy an exact sequence range that lies in retained unacknowledged
  /// space. Returns false when any byte has already been discarded or was
  /// never accepted.
  public func copy(range: TcpSequenceRange, into output: UnsafeMutableBufferPointer<UInt8>) -> Bool {
    guard output.count >= range.length, range.start.isAtOrAfter(firstSequence),
      range.end.isAtOrBefore(endSequence), let dst = output.baseAddress, bytes.baseAddress != nil
    else { return false }
    var at = position(range.start)
    for i in 0..<range.length {
      dst[i] = bytes[at]
      at = (at + 1) & Int(mask)
    }
    return true
  }

  /// Borrow an exact retained range as at most two contiguous pieces,
  /// without copying. This is the zero-copy retransmission and transmit
  /// form; the caller must not outlive the owner-supplied backing memory.
  public func pieces(
    range: TcpSequenceRange
  ) -> (first: UnsafeBufferPointer<UInt8>, second: UnsafeBufferPointer<UInt8>)? {
    guard range.length >= 0, range.start.isAtOrAfter(firstSequence),
      range.end.isAtOrBefore(endSequence), let base = bytes.baseAddress
    else { return nil }
    let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    guard range.length > 0 else { return (empty, empty) }
    let start = position(range.start)
    let contiguous = min(range.length, capacity - start)
    func piece(_ at: Int, _ count: Int) -> UnsafeBufferPointer<UInt8> {
      UnsafeBufferPointer<UInt8>(
        start: base.assumingMemoryBound(to: UInt8.self).advanced(by: at), count: count)
    }
    return (piece(start, contiguous), piece(0, range.length - contiguous))
  }

  /// Cumulative acknowledgment: discard everything before `acknowledgment`.
  /// Returns the bytes newly retired. Acknowledgments beyond the accepted
  /// end are protocol errors and retire nothing.
  @discardableResult
  public mutating func discardThrough(_ acknowledgment: TcpSequenceNumber) -> Int {
    guard acknowledgment.isAtOrAfter(firstSequence), acknowledgment.isAtOrBefore(endSequence)
    else { return 0 }
    let amount = firstSequence.bytesForward(to: acknowledgment)
    firstSequence = acknowledgment
    count -= amount
    return amount
  }
}

/// Receive-side reassembly and flow-control window. Payload is stored in a
/// power-of-two circular byte window indexed by sequence number, with one
/// presence bit per byte in owner-supplied words. Duplicate retransmissions
/// are compared byte for byte; inconsistent overlap is explicit evidence
/// rather than being silently preferred either way. The scalar occupancy
/// count drives consumption, while the advertised right edge is a separate
/// sequence edge so RFC 1122 receiver silly-window avoidance can withhold
/// small right-edge growth after partial application reads.
public struct TcpReassemblyWindow {
  private let bytes: UnsafeMutableRawBufferPointer
  private let bits: UnsafeMutableBufferPointer<UInt64>
  private let mask: UInt32
  /// RCV.NXT: the cumulative contiguous receive edge. This advances when
  /// bytes arrive, never when the application reads.
  public private(set) var receiveNext: TcpSequenceNumber
  /// The first sequence number the peer may not send. It normally advances
  /// only after a read frees at least the RFC 1122 SWS increment; arrival
  /// never advances it, so a compliant peer cannot consume memory the
  /// receiver has deliberately withheld.
  public private(set) var receiveRightEdge: TcpSequenceNumber
  /// The next byte the application has not consumed. Bytes between this
  /// and receiveNext are acknowledged but still occupy receive memory.
  public private(set) var readNext: TcpSequenceNumber
  public private(set) var occupancy = 0
  /// Byte increment at which the receive right edge may advance. Connection
  /// composition sets this to the connection's maximum segment size; the
  /// effective RFC 1122 threshold is the smaller of it and half the window.
  public var sillyWindowAvoidanceUnit: Int

  public init?(
    bytes: UnsafeMutableRawBufferPointer,
    bits: UnsafeMutableBufferPointer<UInt64>,
    receiveNext: TcpSequenceNumber,
    sillyWindowAvoidanceUnit: Int = 536
  ) {
    guard bytes.count > 0, bytes.count <= (1 << 30), bytes.count & (bytes.count - 1) == 0,
      bits.count >= (bytes.count + 63) / 64, sillyWindowAvoidanceUnit > 0
    else { return nil }
    self.bytes = bytes
    self.bits = bits
    self.mask = UInt32(bytes.count - 1)
    self.receiveNext = receiveNext
    self.receiveRightEdge = receiveNext + bytes.count
    self.readNext = receiveNext
    self.sillyWindowAvoidanceUnit = sillyWindowAvoidanceUnit
    for i in 0..<bits.count { bits[i] = 0 }
  }

  public var capacity: Int { bytes.count }
  /// RFC 9293 RCV.WND: bytes the peer may still put beyond RCV.NXT. FIN and
  /// SYN sequence units are connection state, not byte occupancy. This is
  /// the distance to the advertised right edge, not merely free memory:
  /// small application reads remain withheld until their accumulated growth
  /// reaches the RFC 1122 MSS-or-half-buffer increment.
  public var advertisedWindow: Int {
    guard receiveNext.isAtOrBefore(receiveRightEdge) else { return 0 }
    return receiveNext.bytesForward(to: receiveRightEdge)
  }

  /// Free byte memory, including memory currently withheld from the peer
  /// by receiver silly-window avoidance.
  public var freeBytes: Int { capacity - occupancy }

  /// Advance the advertised right edge when memory freed by application
  /// reads crosses the RFC 1122 increment. The edge never moves backward:
  /// occupancy already inside the window remains valid sequence space.
  private mutating func reopenWindowAfterRead() {
    let increase = freeBytes - advertisedWindow
    let threshold = max(1, min(sillyWindowAvoidanceUnit, max(1, capacity / 2)))
    guard increase >= threshold else { return }
    receiveRightEdge = receiveNext + freeBytes
  }

  private func position(_ sequence: TcpSequenceNumber) -> Int {
    Int(sequence.rawValue & mask)
  }
  private func bit(_ position: Int) -> Bool {
    bits[position / 64] & (UInt64(1) << UInt64(position % 64)) != 0
  }
  private func setBit(_ position: Int) {
    bits[position / 64] |= UInt64(1) << UInt64(position % 64)
  }
  private func clearBit(_ position: Int) {
    bits[position / 64] &= ~(UInt64(1) << UInt64(position % 64))
  }

  /// Insert payload, clipping bytes already behind RCV.NXT or beyond the
  /// receive window. Returns precise duplicate/new/conflict accounting.
  @discardableResult
  public mutating func insert(
    sequence: TcpSequenceNumber, payload: UnsafeBufferPointer<UInt8>
  ) -> TcpReassemblyInsert {
    var result = TcpReassemblyInsert()
    guard payload.count > 0, let src = payload.baseAddress, bytes.baseAddress != nil
    else { return result }

    var offset = Int(Int32(bitPattern: sequence.rawValue &- receiveNext.rawValue))
    var inputAt = 0
    if offset < 0 {
      let clip = min(payload.count, -offset)
      result.clippedBytes += clip
      inputAt += clip
      offset = 0
    }
    if offset >= capacity || inputAt >= payload.count {
      result.clippedBytes += payload.count - inputAt
      return result
    }

    // The advertised edge alone is the admission limit. Within that edge the
    // power-of-two ring has exactly one slot for every admissible sequence
    // number, and the presence bit forbids overwriting an occupied slot.
    // Free memory therefore must not further shorten the range: doing so
    // would make a large retransmission stop at leading duplicate bytes and
    // never reach a later hole.
    let amount = min(payload.count - inputAt, max(0, advertisedWindow - offset))
    result.clippedBytes += payload.count - inputAt - amount
    guard amount > 0 else { return result }
    let acceptedStart = sequence + inputAt
    result.acceptedRange = TcpSequenceRange(start: acceptedStart, length: amount)

    for i in 0..<amount {
      let sequenceAt = acceptedStart + i
      let at = position(sequenceAt)
      if bit(at) {
        result.duplicateBytes += 1
        if bytes[at] != src[inputAt + i] { result.conflictingOverlap = true }
      } else {
        bytes[at] = src[inputAt + i]
        setBit(at)
        result.newlyReceivedBytes += 1
      }
    }
    occupancy += result.newlyReceivedBytes

    // Arrival advances the cumulative protocol edge through every newly
    // contiguous byte. The bits stay set and the bytes remain charged until
    // the application consumes them; acknowledgment is not flow-control
    // memory release.
    var advanced = 0
    while advanced < capacity, bit(position(receiveNext + advanced)) {
      advanced += 1
    }
    receiveNext = receiveNext + advanced
    return result
  }

  /// Advance RCV.NXT across one non-payload sequence unit (a FIN in the
  /// synchronized states). Non-payload units occupy no receive memory, so
  /// only the protocol edge moves.
  public mutating func acceptSequenceUnit() {
    receiveNext = receiveNext + 1
  }

  /// Contiguous acknowledged bytes available to the application at its
  /// read edge, capped by `limit`. `receiveNext` is, by construction, the
  /// end of contiguous arrival; bytes before it remain present until read,
  /// so the answer is arithmetic rather than a bit scan.
  public func contiguousAvailable(limit: Int) -> Int {
    let acknowledged = max(0, readNext.bytesForward(to: receiveNext))
    return min(limit, min(occupancy, acknowledged))
  }

  /// Move contiguous payload to the caller and advance the application's
  /// read edge (never RCV.NXT, which arrival owns). Returns
  /// bytes copied. Gaps, including zero-length output, copy nothing.
  @discardableResult
  public mutating func takeContiguous(into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
    let amount = contiguousAvailable(limit: output.count)
    guard amount > 0, let dst = output.baseAddress, bytes.baseAddress != nil else { return 0 }
    for i in 0..<amount {
      let at = position(readNext + i)
      dst[i] = bytes[at]
      clearBit(at)
    }
    readNext = readNext + amount
    occupancy -= amount
    reopenWindowAfterRead()
    return amount
  }

  /// Build up to four SACK blocks for out-of-order payload beyond the
  /// contiguous edge. The scan ends at the advertised right edge rather
  /// than covering the whole ring: presence bits below RCV.NXT belong to
  /// contiguously received bytes the application has not read yet, and
  /// keyed modularly they would alias into the scan exactly one capacity
  /// later, fabricating blocks for sequence numbers the peer has not
  /// sent. Genuine out-of-order bytes always lie strictly inside the
  /// advertised edge — the edge never retreats, so admitted bytes stay
  /// within it as RCV.NXT advances — and aliased bits always begin at or
  /// beyond it, because their true sequence is behind RCV.NXT by less
  /// than the occupancy the edge already withholds. Every bit inspected
  /// therefore belongs to this window rather than connection history.
  public func sackBlocks(maximum: Int = 4) -> TcpSackSet {
    var result = TcpSackSet()
    guard maximum > 0 else { return result }
    let limit = min(capacity, advertisedWindow)
    var offset = 0
    var produced = 0
    while offset < limit, produced < maximum {
      let present = bit(position(receiveNext + offset))
      if present {
        let startOffset = offset
        while offset < limit, bit(position(receiveNext + offset)) { offset += 1 }
        result.insert(
          TcpSequenceRange(start: receiveNext + startOffset, end: receiveNext + offset))
        produced += 1
      } else {
        offset += 1
      }
    }
    return result
  }

  /// Whether sequence space ahead of RCV.NXT is present, including data
  /// a SACK would report.
  public var outOfOrderBytes: Int {
    max(0, occupancy - readNext.bytesForward(to: receiveNext))
  }
  public var hasOutOfOrderBytes: Bool { outOfOrderBytes > 0 }
}
