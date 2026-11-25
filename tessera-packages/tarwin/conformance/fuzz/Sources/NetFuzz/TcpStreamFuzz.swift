import FuzzCore
import TarwinNet

/// Malformed-input harness for the receive half of one TCP stream
/// (Tarwin section 21, section 34.1 networking suite): a hostile peer's
/// segments in any order, overlapping, conflicting, inside and outside the
/// receive window, with FINs at arbitrary positions, against
/// `TcpReassembly` reassembly, acknowledgement, peek and read.
///
/// Input layout: byte 0 picks the ring capacity, byte 1 the gap table size,
/// the SACK negotiation and the SWS threshold, bytes 2 to 5 the initial
/// sequence number, and the rest a script of operations: segment arrivals,
/// reads (some with a refusing copy), peeks and acknowledgement checks.
///
/// The oracle is independent of the implementation. It records, for every
/// stream position, the bytes of every segment copy that covered the
/// position while it lay inside the receive window, and every FIN end
/// position offered inside the window. What the stream delivers must then
/// hold against what the peer actually sent:
///
/// - a delivered byte is one a legitimately-placed copy carried at that
///   position (never invented, never of a copy that lay outside the window,
///   never of a neighbor position);
/// - positions are delivered contiguously and once, in order (structural,
///   by how the oracle counts);
/// - a byte is never delivered beyond the FIN position the stream reports;
/// - the reported FIN position is one a legitimately-placed FIN offered;
/// - the acknowledgement names exactly the next in-order position, a window
///   inside the ring capacity, and SACK blocks that are non-empty, disjoint,
///   inside the window, beyond the in-order bytes and within the gap table;
/// - the retained bytes never exceed the capacity;
/// - a segment RFC 9293 keeps out of reassembly (SYN, RST or no ACK) is
///   refused, and an admitted one is not;
/// - peek shows a prefix of the same bytes read delivers, and a read the
///   copy refuses partway reports exactly the bytes it accepted.
public enum TcpStreamFuzz: FuzzTarget {
  public static let name = "tcp-stream"
  public static let surface = "network-packet-paths"
  public static let maximumInputBytes = 6 + 24 * 80
  public static let failureVocabulary = [
    "byte-never-offered", "delivered-beyond-fin", "fin-position-invented",
    "finished-without-fin-offer", "ack-next-wrong", "ack-window-over-capacity",
    "sack-block-malformed", "sack-count-over-gaps", "retained-over-capacity",
    "refused-segment-taken", "admitted-segment-refused", "ack-finished-differs",
    "peek-past-readable",
    "peek-byte-differs", "withreadable-differs", "read-past-readable",
    "read-count-miscounted", "read-refusal-mishandled",
  ]

  static let capacities = [8, 24, 64, 200, 1024]
  static let gapCounts = [1, 2, 4, 16, 32]

  /// One segment offer the oracle remembers: payload bytes indexed by
  /// stream position, recorded only for positions inside the receive
  /// window at the time of the offer.
  struct Oracle {
    /// Stream position -> every byte a legitimately placed copy carried there.
    var bytes: [Int: Set<UInt8>] = [:]
    /// FIN end positions offered while inside the window.
    var finEnds: Set<Int> = []

    /// Record segment `payload` at stream positions starting at `start`,
    /// for a receiver whose first unread position is `read` and whose ring
    /// holds `capacity` bytes. Positions outside the window cannot be
    /// legitimately retained, so they are never a provenance for delivery.
    mutating func offer(start: Int, payload: [UInt8], fin: Bool, read: Int, capacity: Int) {
      let edge = read + capacity
      for (index, byte) in payload.enumerated() {
        let position = start + index
        if position >= read && position < edge {
          bytes[position, default: []].insert(byte)
        }
      }
      if fin {
        let end = start + payload.count
        if end >= read && end < edge { finEnds.insert(end) }
      }
    }

    /// True when `byte` at stream `position` is one a legitimately placed
    /// copy carried. Positions only ever become legitimate while inside
    /// the window; a position the window never covered has no provenance.
    func provenance(_ position: Int, _ byte: UInt8) -> Bool {
      bytes[position]?.contains(byte) ?? false
    }
  }

  public static func seeds() -> [[UInt8]] {
    func script(
      capacity: Int, gaps: Int, sack: Bool, base: UInt32, ops: [[UInt8]]
    ) -> [UInt8] {
      var w = FuzzWriter()
      w.u8(UInt8(capacities.firstIndex(of: capacity) ?? 0))
      w.u8(UInt8(gapCounts.firstIndex(of: gaps) ?? 0) | (sack ? 0x80 : 0))
      w.u32(base)
      for op in ops { w.append(op) }
      return w.bytes
    }
    func segment(_ delta: Int, _ flags: UInt8, _ payload: [UInt8]) -> [UInt8] {
      var w = FuzzWriter()
      w.u8(0)
      w.u16(UInt16(bitPattern: Int16(truncatingIfNeeded: delta)))
      w.u8(flags)
      w.u8(UInt8(payload.count))
      w.append(payload)
      return w.bytes
    }
    func read(_ upTo: Int, refuseAfter: Int? = nil) -> [UInt8] {
      var w = FuzzWriter()
      w.u8(2)
      w.u8(UInt8(upTo))
      w.u8(refuseAfter.map { UInt8($0 << 1 | 1) } ?? 0)
      return w.bytes
    }
    let abc = Array("abcdefghijklmnopqrstuvwxyz".utf8)
    var out: [[UInt8]] = []
    // In-order segments with reads.
    out.append(script(capacity: 64, gaps: 4, sack: true, base: 1000, ops: [
      segment(0, 0x10, Array(abc[0..<8])), read(4), segment(8, 0x10, Array(abc[8..<16])), read(16),
    ]))
    // Out-of-order overlapping copies, then the missing middle, then a FIN.
    out.append(script(capacity: 64, gaps: 4, sack: true, base: 7, ops: [
      segment(16, 0x10, Array(abc[16..<24])), segment(0, 0x10, Array(abc[0..<8])),
      segment(6, 0x10, Array(abc[6..<18])), segment(24, 0x11, []), read(64),
    ]))
    // Conflicting retransmission of the same positions.
    out.append(script(capacity: 24, gaps: 2, sack: false, base: 0xffff_ff00, ops: [
      segment(0, 0x10, Array(abc[0..<8])), segment(0, 0x10, Array("ABCDEFGH".utf8)), read(24),
    ]))
    // Window-edge probes around a small ring, with a refusing reader.
    out.append(script(capacity: 8, gaps: 1, sack: true, base: 5, ops: [
      segment(8, 0x10, Array(abc[0..<4])), segment(7, 0x10, Array(abc[4..<8])),
      segment(0, 0x10, Array(abc[8..<12])), read(8, refuseAfter: 3), read(8),
    ]))
    // A FIN before data, data refused beyond it, and an empty stream end.
    out.append(script(capacity: 200, gaps: 16, sack: true, base: 0, ops: [
      segment(4, 0x11, Array(abc[0..<4])), segment(10, 0x10, Array(abc[4..<10])), read(200),
    ]))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let capacity = capacities[Int(reader.u8() % UInt8(capacities.count))]
    let gapByte = reader.u8()
    let gaps = gapCounts[Int(gapByte % UInt8(gapCounts.count))]
    let sack = gapByte & 0x80 != 0
    let sws: Int? = gapByte & 0x40 != 0 ? 4 : nil
    let base = reader.u32()

    var evaluation = FuzzEvaluation(outcome: "script")
    guard var reassembly = TcpReassembly(
      next: base, capacity: capacity, maxGaps: gaps, sackNegotiated: sack, swsMss: sws)
    else {
      evaluation.fail("admitted-segment-refused")
      return evaluation
    }

    var oracle = Oracle()
    var ring = [UInt8](repeating: 0, count: capacity)
    var runs = [UInt64](repeating: 0, count: gaps)
    var delivered = 0
    var finPosition: Int? = nil
    var sawFinEnd = false

    ring.withUnsafeMutableBytes { ringBuffer in
      runs.withUnsafeMutableBufferPointer { runsBuffer in
        let raw = UnsafeMutableRawBufferPointer(ringBuffer)
        let readOnly = UnsafeRawBufferPointer(raw)

        /// Validate one piece the implementation exposes: every byte must
        /// be one a legitimate copy carried at its position, contiguous
        /// from `at`, and never at or past an established FIN.
        func checkPiece(_ piece: PacketBytes, at start: Int) {
          for index in 0..<piece.count {
            let position = start + index
            evaluation.require(oracle.provenance(position, piece[index]), "byte-never-offered")
            if let fin = finPosition {
              evaluation.require(position < fin, "delivered-beyond-fin")
            }
          }
        }

        /// Validate the acknowledgement the implementation publishes.
        func checkAcknowledgement() {
          let ack = reassembly.acknowledgement(runs: UnsafeBufferPointer(runsBuffer))
          // RCV.NXT counts the FIN's own sequence position once the stream
          // is contiguous to it (RFC 9293 section 3.4).
          let expectNext = base &+ UInt32(truncatingIfNeeded: delivered + reassembly.readable)
            &+ (reassembly.finished ? 1 : 0)
          evaluation.require(ack.next == expectNext, "ack-next-wrong")
          evaluation.require(ack.window <= UInt32(capacity), "ack-window-over-capacity")
          evaluation.require(ack.sackCount <= gaps, "sack-count-over-gaps")
          evaluation.require(ack.finished == reassembly.finished, "ack-finished-differs")
          var retained = reassembly.readable
          var upperBounds: [(Int, Int)] = []
          var index = 0
          while index < ack.sackCount {
            let block = ack.sack(index)
            let left = Int(Int32(bitPattern: block.left &- base))
            let right = Int(Int32(bitPattern: block.right &- base))
            // A run never overlaps or touches the in-order bytes: one that
            // did would have merged into them, so the separation is strict.
            let sound = right > left && left > delivered + reassembly.readable
              && right <= delivered + capacity
            evaluation.require(sound, "sack-block-malformed")
            if sound {
              retained += right - left
              for (otherLeft, otherRight) in upperBounds {
                // Runs never overlap and never touch: a merged run is one.
                evaluation.require(right <= otherLeft - 1 || left >= otherRight + 1,
                  "sack-block-malformed")
              }
              upperBounds.append((left, right))
            }
            index += 1
          }
          evaluation.require(retained <= capacity, "retained-over-capacity")
          if reassembly.finished {
            let end = delivered + reassembly.readable
            evaluation.require(oracle.finEnds.contains(end), "fin-position-invented")
            if finPosition == nil { finPosition = end }
          }
          if reassembly.atEnd {
            evaluation.require(oracle.finEnds.contains(delivered), "finished-without-fin-offer")
            if finPosition == nil { finPosition = delivered }
            sawFinEnd = true
          }
        }

        var operations = 0
        while !reader.exhausted && operations < 24 {
          operations += 1
          switch reader.u8() % 5 {
          case 0, 1:
            let delta = Int(Int16(bitPattern: reader.u16()))
            let flags = reader.u8()
            let length = Int(reader.u8() % 65)
            let payload = reader.take(length)
            let start = delivered + delta
            let sequence = base &+ UInt32(bitPattern: Int32(truncatingIfNeeded: start))
            // RFC 9293: reassembly admits a segment with ACK set and
            // neither SYN nor RST; anything else is for the owner.
            let admitted = flags & 0x16 == 0x10
            let before = reassembly.readable
            let accepted = payload.withUnsafeBytes { payloadBuffer in
              reassembly.receive(
                sequence: sequence, flags: flags, payload: PacketBytes(payloadBuffer),
                ring: raw, runs: runsBuffer)
            }
            evaluation.require(accepted == admitted,
              accepted ? "refused-segment-taken" : "admitted-segment-refused")
            if admitted {
              oracle.offer(start: start, payload: payload, fin: flags & 1 != 0,
                read: delivered, capacity: capacity)
              evaluation.edge(reassembly.readable == before ? "segment:dropped" : "segment:kept")
              if flags & 1 != 0 { evaluation.edge("segment:fin") }
              if payload.isEmpty { evaluation.edge("segment:empty") }
            } else {
              evaluation.edge("segment:refused")
            }
          case 2:
            let upTo = Int(reader.u8()) % (capacity + 2)
            let refuseByte = reader.u8()
            let refuseAfter = refuseByte & 1 != 0 ? Int(refuseByte >> 1) % 7 : nil
            let readableBefore = reassembly.readable
            var acceptedBytes = 0
            var closures = 0
            let taken = reassembly.read(
              upTo: upTo, ring: readOnly, runs: runsBuffer
            ) { piece in
              closures += 1
              if let limit = refuseAfter, acceptedBytes + piece.count > limit {
                // Accept only up to the limit: refuse this piece whole or
                // after part of it. The closure is all-or-nothing per
                // piece, so refuse when it would pass the limit.
                evaluation.edge("read:refusal")
                return false
              }
              checkPiece(piece, at: delivered + acceptedBytes)
              acceptedBytes += piece.count
              return true
            }
            evaluation.require(taken <= readableBefore, "read-past-readable")
            evaluation.require(taken == acceptedBytes, "read-count-miscounted")
            if let limit = refuseAfter, readableBefore > limit, upTo > limit {
              evaluation.require(taken <= limit, "read-refusal-mishandled")
            }
            delivered += taken
            if taken > 0 { evaluation.edge("read:bytes") }
            evaluation.edge("ack-checked")
            checkAcknowledgement()
          case 3:
            let upTo = Int(reader.u8()) % (capacity + 2)
            let readableNow = reassembly.readable
            var shown = 0
            let count = reassembly.peek(upTo: upTo, ring: readOnly) { piece in
              checkPiece(piece, at: delivered + shown)
              shown += piece.count
            }
            evaluation.require(count <= readableNow, "peek-past-readable")
            evaluation.require(count == shown, "peek-byte-differs")
            evaluation.require(count == min(upTo, readableNow), "peek-past-readable")
            // withReadable shows the same prefix.
            let pieces = reassembly.withReadable(upTo: upTo, ring: readOnly) { first, second in
              (0..<first.count).map { first[$0] } + (0..<second.count).map { second[$0] }
            }
            var peeked: [UInt8] = []
            var position = 0
            _ = reassembly.peek(upTo: upTo, ring: readOnly) { piece in
              for index in 0..<piece.count { peeked.append(piece[index]) }
              position += piece.count
            }
            evaluation.require(pieces == peeked, "withreadable-differs")
            evaluation.edge("peek")
          default:
            checkAcknowledgement()
            evaluation.edge("ack-only")
          }
        }
        // Drain: everything still held must come out in order and whole.
        var left = reassembly.readable
        while left > 0 {
          var acceptedBytes = 0
          let taken = reassembly.read(
            upTo: left, ring: readOnly, runs: runsBuffer
          ) { piece in
            checkPiece(piece, at: delivered + acceptedBytes)
            acceptedBytes += piece.count
            return true
          }
          evaluation.require(taken == acceptedBytes, "read-count-miscounted")
          delivered += taken
          if taken == 0 { break }
          left = reassembly.readable
        }
        checkAcknowledgement()
        if sawFinEnd { evaluation.edge("stream:ended") }
        if finPosition != nil { evaluation.edge("stream:fin") }
      }
    }
    return evaluation
  }
}
