import TarwinNetIPv6
/// One transmitted range of a stream's sequence space that the peer has
/// not acknowledged: what was sent, when, and what is known of its fate.
/// Its payload is bytes the stream owns (held by the `TcpFlightRing`) or a
/// range of a pinned source, never both.
public struct TcpFlight: Equatable, Sendable {
  public var sequence: UInt32
  /// The TCP flags it was sent with; SYN and FIN each take one unit of
  /// sequence space.
  public var flags: UInt8
  /// When it is retransmitted for want of an acknowledgment.
  public var deadline: UInt64
  /// When it was first sent, and when it was last sent.
  public var first: UInt64
  public var lastSent: UInt64
  /// The timestamp value its last transmission carried.
  public var stamp: UInt32?
  public var retries = 0
  /// Sent as a probe of a closed window: no round-trip sample.
  public var probed = false
  /// A selective acknowledgment covered it.
  public var sacked = false
  /// Declared lost; a retransmission is owed.
  public var lost = false
  /// The stream's delivery counter when it was first sent, and whether
  /// that send emptied the application's queue (rate samples).
  public var deliveredAtFirst: UInt64 = 0
  public var appLimited = false
  /// The rest of a Fast Open SYN payload, whose sequence space the SYN
  /// committed, not yet sent after the handshake.
  public var fastOpenContinuation = false
  /// Payload held as a range of a pinned source. Read when the flight is
  /// appended; afterwards the ring's own.
  public var reference: TcpReference?
  /// Payload bytes the ring holds for it. The ring's own.
  public internal(set) var ownedBytes = 0

  public init(
    sequence: UInt32, flags: UInt8, deadline: UInt64, first: UInt64, lastSent: UInt64,
    stamp: UInt32?
  ) {
    self.sequence = sequence
    self.flags = flags
    self.deadline = deadline
    self.first = first
    self.lastSent = lastSent
    self.stamp = stamp
  }

  /// Payload bytes, owned or referenced.
  public var payloadBytes: Int { ownedBytes + (reference?.count ?? 0) }
  /// Sequence space occupied: payload plus one for a SYN or FIN.
  public var length: Int { payloadBytes + (flags & 3 != 0 ? 1 : 0) }
  /// The sequence number after it.
  public var end: UInt32 { sequence &+ UInt32(truncatingIfNeeded: length) }
  /// It still takes congestion-window budget.
  var outstanding: Bool { !sacked && !lost }
}

private func sequenceDelta(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

/// The flights of one stream, oldest first, in storage the owner supplies:
/// one record a flight and one byte ring for the payload the stream owns
/// (Tarwin §21.1). Flights are appended in sequence order and leave from
/// the oldest, as acknowledgment is cumulative. Nothing here allocates,
/// and no answer costs more as flights accumulate: the sequence space
/// still outstanding, the payload held and the lost flights are counted
/// as they change, a sequence number is found by bisection, and the
/// flights not yet delivered are also kept in the order they were last
/// sent, so loss detection reads only the ones old enough to matter. A
/// copy names the same storage.
public struct TcpFlightRing {
  // Words: 0 mark of a formatted ring, 1 records, 2 slot of the oldest
  // flight, 3 flights held, 4 where the owned bytes start, 5 owned bytes
  // held, 6 length of the bytes, 7 owned position of the oldest owned
  // byte, 8 sequence space outstanding, 9 payload bytes held, 10 lost
  // flights, 11 a number no lost flight is below, 12 number of the oldest
  // flight, 13 and 14 the first and last flight in send order (slot + 1),
  // 15 unused. Then ten words a record: sequence, flags, state bits and
  // retries; stamp; deadline; first; last sent; delivered at first;
  // payload bytes; owned position or source offset; source; the flights
  // before and after it in send order (slot + 1, 32 bits each).
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  private static let header = 16
  private static let recordWords = 10
  private static let mark: UInt64 = 0x5463_7046_6c69_5267

  private static let probed: UInt64 = 1 << 40
  private static let sacked: UInt64 = 1 << 41
  private static let lost: UInt64 = 1 << 42
  private static let continuation: UInt64 = 1 << 43
  private static let appLimited: UInt64 = 1 << 44
  private static let stamped: UInt64 = 1 << 45
  private static let referenced: UInt64 = 1 << 46
  private static let linked: UInt64 = 1 << 47

  /// The most flights and owned bytes one ring can be formatted for.
  public static var flightBound: Int { 1 << 20 }
  public static var byteBound: Int { 1 << 30 }

  /// Words of storage for `flights` records; nil outside 1...flightBound.
  public static func storageWords(flights: Int) -> Int? {
    guard flights >= 1, flights <= flightBound else { return nil }
    return header + flights * recordWords
  }

  /// Format `words` and `bytes` as an empty ring. Nil when the words are
  /// too few or the bytes are more than `byteBound`.
  public init?(
    formatting words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    flights: Int
  ) {
    guard let needed = Self.storageWords(flights: flights), words.count >= needed,
      bytes.count <= Self.byteBound
    else { return nil }
    var at = 0
    while at < Self.header {
      words[at] = 0
      at += 1
    }
    words[0] = Self.mark
    words[1] = UInt64(flights)
    words[6] = UInt64(bytes.count)
    self.words = words
    self.bytes = bytes
  }

  /// Use storage a ring was formatted in. Nil when the header does not
  /// describe a ring that fits `words` and `bytes`.
  public init?(
    attaching words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    guard words.count >= Self.header, words[0] == Self.mark,
      words[1] >= 1, words[1] <= UInt64(Self.flightBound),
      words.count >= Self.header + Int(words[1]) * Self.recordWords,
      words[2] < words[1], words[3] <= words[1],
      words[6] == UInt64(bytes.count), bytes.count <= Self.byteBound,
      words[5] <= words[6], words[4] < max(words[6], 1),
      words[10] <= words[3], words[11] >= words[12],
      words[13] <= words[1], words[14] <= words[1]
    else { return nil }
    self.words = words
    self.bytes = bytes
  }

  public var capacity: Int { Int(words[1]) }
  /// Flights held.
  public var count: Int { Int(words[3]) }
  public var isEmpty: Bool { words[3] == 0 }
  public var byteCapacity: Int { Int(words[6]) }
  /// Payload bytes the ring holds for its flights.
  public var ownedBytes: Int { Int(words[5]) }
  /// Sequence space of the flights neither selectively acknowledged nor
  /// declared lost: what still takes congestion-window budget.
  public var outstanding: Int { Int(words[8]) }
  /// Payload bytes of every flight, owned and referenced.
  public var payloadBytes: Int { Int(words[9]) }
  /// Flights declared lost and not retransmitted since.
  public var lostCount: Int { Int(words[10]) }

  // Invariant for the record accessors: a slot is below `capacity`, and
  // both initializers proved the words hold that many records.
  private func slot(_ index: Int) -> Int { (Int(words[2]) + index) % capacity }
  private func record(slot: Int) -> Int { Self.header + slot * Self.recordWords }
  private func record(_ index: Int) -> Int { record(slot: slot(index)) }
  private func index(slot: Int) -> Int { (slot + capacity - Int(words[2])) % capacity }

  private func load(_ r: Int) -> TcpFlight {
    let w = words[r]
    var flight = TcpFlight(
      sequence: UInt32(truncatingIfNeeded: w), flags: UInt8(truncatingIfNeeded: w >> 32),
      deadline: words[r + 2], first: words[r + 3], lastSent: words[r + 4],
      stamp: w & Self.stamped != 0 ? UInt32(truncatingIfNeeded: words[r + 1]) : nil)
    flight.retries = Int(w >> 48)
    flight.probed = w & Self.probed != 0
    flight.sacked = w & Self.sacked != 0
    flight.lost = w & Self.lost != 0
    flight.fastOpenContinuation = w & Self.continuation != 0
    flight.appLimited = w & Self.appLimited != 0
    flight.deliveredAtFirst = words[r + 5]
    if w & Self.referenced != 0 {
      flight.reference = TcpReference(
        source: words[r + 8], offset: Int(words[r + 7]), count: Int(words[r + 6]))
    } else {
      flight.ownedBytes = Int(words[r + 6])
    }
    return flight
  }

  /// Write everything of `flight` but its payload and its place in send
  /// order, which the record keeps.
  private func store(_ r: Int, _ flight: TcpFlight) {
    var w = UInt64(flight.sequence) | UInt64(flight.flags) << 32
    w |= UInt64(min(max(flight.retries, 0), 0xffff)) << 48
    if flight.probed { w |= Self.probed }
    if flight.sacked { w |= Self.sacked }
    if flight.lost { w |= Self.lost }
    if flight.fastOpenContinuation { w |= Self.continuation }
    if flight.appLimited { w |= Self.appLimited }
    if flight.stamp != nil { w |= Self.stamped }
    words[r] = w | (words[r] & (Self.referenced | Self.linked))
    words[r + 1] = UInt64(flight.stamp ?? 0)
    words[r + 2] = flight.deadline
    words[r + 3] = flight.first
    words[r + 4] = flight.lastSent
    words[r + 5] = flight.deliveredAtFirst
  }

  // Send order: a doubly linked list of the flights neither selectively
  // acknowledged nor lost, by the time each was last sent.
  private func before(_ r: Int) -> Int { Int(words[r + 9] & 0xffff_ffff) }
  private func after(_ r: Int) -> Int { Int(words[r + 9] >> 32) }
  private func setBefore(_ r: Int, _ link: Int) {
    words[r + 9] = (words[r + 9] & ~0xffff_ffff) | UInt64(link)
  }
  private func setAfter(_ r: Int, _ link: Int) {
    words[r + 9] = (words[r + 9] & 0xffff_ffff) | UInt64(link) << 32
  }

  private func unlink(_ r: Int) {
    guard words[r] & Self.linked != 0 else { return }
    let previous = before(r)
    let following = after(r)
    if previous == 0 {
      words[13] = UInt64(following)
    } else {
      setAfter(record(slot: previous - 1), following)
    }
    if following == 0 {
      words[14] = UInt64(previous)
    } else {
      setBefore(record(slot: following - 1), previous)
    }
    words[r] &= ~Self.linked
    words[r + 9] = 0
  }

  /// Enter the flight in `slot` in send order. Sends carry the clock, so
  /// it nearly always goes last; an earlier time walks back to its place.
  private func link(slot: Int) {
    let r = record(slot: slot)
    let sent = words[r + 4]
    var following = 0
    var previous = Int(words[14])
    while previous != 0, words[record(slot: previous - 1) + 4] > sent {
      following = previous
      previous = before(record(slot: previous - 1))
    }
    words[r + 9] = UInt64(previous) | UInt64(following) << 32
    if previous == 0 {
      words[13] = UInt64(slot + 1)
    } else {
      setAfter(record(slot: previous - 1), slot + 1)
    }
    if following == 0 {
      words[14] = UInt64(slot + 1)
    } else {
      setBefore(record(slot: following - 1), slot + 1)
    }
    words[r] |= Self.linked
  }

  /// The flight `index` places after the oldest; nil when there is none.
  public func flight(_ index: Int) -> TcpFlight? {
    guard index >= 0, index < count else { return nil }
    return load(record(index))
  }
  public var first: TcpFlight? { flight(0) }
  public var last: TcpFlight? { flight(count - 1) }

  /// Up to two pieces of the bytes: `length` bytes from the logical
  /// offset `from` (zero is the oldest owned byte).
  private func pieces(_ from: Int, _ length: Int) -> (
    first: UnsafeMutableRawBufferPointer, second: UnsafeMutableRawBufferPointer
  ) {
    let empty = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<0])
    guard length > 0 else { return (empty, empty) }
    // Invariant: callers pass a range inside `byteCapacity`, so both
    // pieces lie inside `bytes`.
    let start = (Int(words[4]) + from) % byteCapacity
    let first = min(length, byteCapacity - start)
    return (
      UnsafeMutableRawBufferPointer(rebasing: bytes[start..<start + first]),
      UnsafeMutableRawBufferPointer(rebasing: bytes[0..<length - first])
    )
  }

  /// `length` owned payload bytes of flight `index` from the offset
  /// `from`, in at most two pieces; nil when the flight does not own them.
  public func payload(_ index: Int, from: Int = 0, _ length: Int) -> (
    first: PacketBytes, second: PacketBytes
  )? {
    guard index >= 0, index < count, from >= 0, length >= 0 else { return nil }
    let r = record(index)
    guard words[r] & Self.referenced == 0, from <= Int(words[r + 6]) - length else { return nil }
    // A flight that owns nothing has no place in the bytes.
    let held = pieces(length > 0 ? Int(words[r + 7] - words[7]) + from : 0, length)
    return (
      PacketBytes(UnsafeRawBufferPointer(held.first)),
      PacketBytes(UnsafeRawBufferPointer(held.second))
    )
  }

  /// Add `flight` as the newest, with a copy of `payload` as the bytes it
  /// owns. False, changing nothing, when no record is free, the bytes have
  /// no room for the payload, or the flight has both bytes and a range.
  public func append(_ flight: TcpFlight, payload: PacketBytes) -> Bool {
    append(flight, payload: TcpPayload(payload))
  }

  /// The same with the payload in its one or two pieces.
  func append(_ flight: TcpFlight, payload: TcpPayload) -> Bool {
    var range = flight.reference
    if let named = range, named.count <= 0 { range = nil }
    guard count < capacity, payload.isEmpty || range == nil,
      payload.count <= byteCapacity - ownedBytes, (range?.offset ?? 0) >= 0
    else { return false }
    let place = slot(count)
    let r = record(slot: place)
    words[r] = 0
    words[r + 9] = 0
    store(r, flight)
    var held = flight
    held.reference = range
    held.ownedBytes = payload.count
    if let range {
      words[r] |= Self.referenced
      words[r + 6] = UInt64(range.count)
      words[r + 7] = UInt64(range.offset)
      words[r + 8] = range.source
    } else {
      words[r + 6] = UInt64(payload.count)
      words[r + 7] = words[7] + words[5]
      words[r + 8] = 0
      let room = pieces(ownedBytes, payload.count)
      var first = PacketWriter(room.first)
      var second = PacketWriter(room.second)
      // Every append fits: the pieces are exactly `payload.count` bytes.
      if let a = payload.slice(0, room.first.count),
        let b = payload.slice(room.first.count, payload.count - room.first.count)
      {
        _ = first.append(a.first)
        _ = first.append(a.second)
        _ = second.append(b.first)
        _ = second.append(b.second)
      }
      words[5] += UInt64(payload.count)
    }
    words[9] += UInt64(held.payloadBytes)
    if held.outstanding {
      words[8] += UInt64(held.length)
      link(slot: place)
    }
    if held.lost {
      let number = words[12] + words[3]
      if words[10] == 0 || number < words[11] { words[11] = number }
      words[10] += 1
    }
    words[3] += 1
    return true
  }

  /// Rewrite flight `index` as `flight`: everything but its payload, which
  /// stays as held. False when there is no such flight.
  public func replace(_ index: Int, with flight: TcpFlight) -> Bool {
    guard index >= 0, index < count else { return false }
    let r = record(index)
    let old = load(r)
    var new = flight
    new.reference = old.reference
    new.ownedBytes = old.ownedBytes
    if old.outstanding { words[8] -= UInt64(old.length) }
    if new.outstanding { words[8] += UInt64(new.length) }
    if old.lost != new.lost {
      if new.lost {
        let number = words[12] + UInt64(index)
        if words[10] == 0 || number < words[11] { words[11] = number }
        words[10] += 1
      } else {
        words[10] -= 1
      }
    }
    // Its place in send order changes when it leaves or enters the flights
    // still awaited, or is sent again.
    if !new.outstanding || old.lastSent != new.lastSent { unlink(r) }
    store(r, new)
    if new.outstanding, words[r] & Self.linked == 0 { link(slot: slot(index)) }
    return true
  }

  /// Drop the first `n` payload bytes of the oldest flight, which the
  /// peer acknowledged. Its sequence number is the caller's to advance.
  /// False, changing nothing, when it has fewer.
  public func trimFirst(_ n: Int) -> Bool {
    guard count > 0, n >= 0 else { return false }
    let r = record(0)
    guard n <= Int(words[r + 6]) else { return false }
    if words[r] & Self.referenced != 0 {
      words[r + 7] += UInt64(n)
      words[r + 6] -= UInt64(n)
      if words[r + 6] == 0 {
        words[r] &= ~Self.referenced
        words[r + 7] = words[7]
        words[r + 8] = 0
      }
    } else {
      words[r + 6] -= UInt64(n)
      words[r + 7] += UInt64(n)
      release(n)
    }
    words[9] -= UInt64(n)
    if words[r] & (Self.sacked | Self.lost) == 0 { words[8] -= UInt64(n) }
    return true
  }

  /// Give back the oldest `n` owned bytes.
  private func release(_ n: Int) {
    guard n > 0 else { return }
    words[4] = UInt64((Int(words[4]) + n) % byteCapacity)
    words[5] -= UInt64(n)
    words[7] += UInt64(n)
    if words[5] == 0 { words[4] = 0 }
  }

  /// Remove the oldest flight. False when there is none.
  public func removeFirst() -> Bool {
    guard count > 0 else { return false }
    let r = record(0)
    let old = load(r)
    unlink(r)
    release(old.ownedBytes)
    words[9] -= UInt64(old.payloadBytes)
    if old.outstanding { words[8] -= UInt64(old.length) }
    if old.lost { words[10] -= 1 }
    words[2] = (words[2] + 1) % words[1]
    words[3] -= 1
    words[12] += 1
    if words[11] < words[12] { words[11] = words[12] }
    return true
  }

  /// Forget every flight.
  public func removeAll() {
    words[12] += words[3]
    words[11] = words[12]
    words[7] += words[5]
    words[2] = 0
    words[3] = 0
    words[4] = 0
    words[5] = 0
    words[8] = 0
    words[9] = 0
    words[10] = 0
    words[13] = 0
    words[14] = 0
  }

  /// The first flight whose `key` is not below `target`, counting from
  /// the oldest flight's sequence number; `count` when there is none.
  /// Flights are in sequence order, so their starts and ends both rise.
  private func lowerBound(_ target: UInt32, end: Bool) -> Int {
    guard count > 0 else { return 0 }
    let base = UInt32(truncatingIfNeeded: words[record(0)])
    let wanted = sequenceDelta(target, base)
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      let r = record(middle)
      var key = sequenceDelta(UInt32(truncatingIfNeeded: words[r]), base)
      if end {
        key += Int(words[r + 6]) + ((words[r] >> 32) & 3 != 0 ? 1 : 0)
      }
      if key < wanted {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// The oldest flight that starts at `sequence`.
  public func index(ofSequence sequence: UInt32) -> Int? {
    let index = lowerBound(sequence, end: false)
    guard index < count, UInt32(truncatingIfNeeded: words[record(index)]) == sequence else {
      return nil
    }
    return index
  }

  /// A selective acknowledgment of the sequence numbers from `left` up to
  /// `right`: every flight it covers any part of, and that was not
  /// selectively acknowledged before, is marked so and given to `each` as
  /// it was before the mark.
  public func acknowledgeSelectively(left: UInt32, right: UInt32, each: (TcpFlight) -> Void) {
    // The first flight that ends after `left`.
    var index = lowerBound(left &+ 1, end: true)
    while index < count {
      let r = record(index)
      guard sequenceDelta(UInt32(truncatingIfNeeded: words[r]), right) < 0 else { return }
      if words[r] & Self.sacked == 0 {
        let flight = load(r)
        // A zero-length flight ends where it starts and is not covered.
        if sequenceDelta(flight.end, left) > 0 {
          if flight.outstanding { words[8] -= UInt64(flight.length) }
          unlink(r)
          words[r] |= Self.sacked
          each(flight)
        }
      }
      index += 1
    }
  }

  /// Loss by time (RFC 8985): mark lost every awaited flight that was last
  /// sent before the delivered flight sent at `advanced` and ending at
  /// `deliveredEnd` (an earlier time, or the same time and an earlier
  /// end), and more than `window` before `now`. Answers the sequence space
  /// newly lost. Reads the flights it marks and, beyond them, at most
  /// those sent at the very instant `advanced`.
  public func markLost(
    sentBefore advanced: UInt64, deliveredEnd: UInt32, now: UInt64, window: UInt64
  ) -> Int {
    var lostUnits = 0
    var link = Int(words[13])
    while link != 0 {
      let r = record(slot: link - 1)
      let sent = words[r + 4]
      guard sent <= advanced else { break }
      link = after(r)
      let flight = load(r)
      let overdue = now >= sent && now - sent > window
      // Everything after it in send order was sent no earlier, so it is
      // not overdue either.
      guard overdue else { break }
      // Among flights sent at the same instant as the delivered one, only
      // those ending before it are lost; the others stay and are passed.
      if sent == advanced, sequenceDelta(flight.end, deliveredEnd) >= 0 { continue }
      unlink(r)
      words[r] |= Self.lost
      words[8] -= UInt64(flight.length)
      let number = words[12] + UInt64(index(slot: (r - Self.header) / Self.recordWords))
      if words[10] == 0 || number < words[11] { words[11] = number }
      words[10] += 1
      lostUnits += flight.length
    }
    return lostUnits
  }

  /// The oldest lost flight at or after `index`.
  public func firstLost(from index: Int = 0) -> Int? {
    guard words[10] > 0 else { return nil }
    let known = Int(words[11] - words[12])
    var at = max(max(index, known), 0)
    while at < count {
      if words[record(at)] & Self.lost != 0 {
        // Read from the mark, so nothing lost is older than this one.
        if index <= known { words[11] = words[12] + UInt64(at) }
        return at
      }
      at += 1
    }
    return nil
  }

  /// Replace the range of every flight that names `source` with owned
  /// copies of its bytes, so the stream stops reading that memory. `read`
  /// copies the source's bytes from an offset into the room it is given
  /// and answers false when it cannot. False, with the flights as they
  /// were, when the bytes have no room for the copies or a read failed.
  public func adopt(
    _ source: UInt64, read: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    var total = 0
    var index = 0
    while index < count {
      let r = record(index)
      if words[r] & Self.referenced != 0, words[r + 8] == source { total += Int(words[r + 6]) }
      index += 1
    }
    guard total > 0 else { return true }
    guard total <= byteCapacity - ownedBytes else { return false }
    let head = Int(words[4])
    // Open a gap where each range stands, from the newest: a flight's
    // bytes move up by the gaps still to open below them.
    var shift = total
    var end = ownedBytes
    index = count
    while index > 0, shift > 0 {
      index -= 1
      let r = record(index)
      if words[r] & Self.referenced == 0 {
        let run = Int(words[r + 6])
        slideRingBytes(bytes, head: head, from: end - run, to: end - run + shift, run)
        end -= run
      } else if words[r + 8] == source {
        shift -= Int(words[r + 6])
      }
    }
    // Fill the gaps from the oldest.
    var at = 0
    var readable = true
    index = 0
    while index < count, readable {
      let r = record(index)
      let length = Int(words[r + 6])
      if words[r] & Self.referenced == 0 {
        at += length
      } else if words[r + 8] == source {
        let room = pieces(at, length)
        readable =
          read(Int(words[r + 7]), room.first)
          && (room.second.count == 0 || read(Int(words[r + 7]) + room.first.count, room.second))
        at += length
      }
      index += 1
    }
    guard readable else {
      // Close the gaps from the oldest: a flight's bytes move down by the
      // gaps closed before them.
      shift = 0
      at = 0
      index = 0
      while index < count {
        let r = record(index)
        if words[r] & Self.referenced == 0 {
          let run = Int(words[r + 6])
          slideRingBytes(bytes, head: head, from: at + shift, to: at, run)
          at += run
        } else if words[r + 8] == source {
          shift += Int(words[r + 6])
        }
        index += 1
      }
      return false
    }
    // The flights own the copies; every later flight's bytes moved.
    at = 0
    index = 0
    while index < count {
      let r = record(index)
      if words[r] & Self.referenced == 0 {
        words[r + 7] = words[7] + UInt64(at)
        at += Int(words[r + 6])
      } else if words[r + 8] == source {
        words[r] &= ~Self.referenced
        words[r + 7] = words[7] + UInt64(at)
        words[r + 8] = 0
        at += Int(words[r + 6])
      }
      index += 1
    }
    words[5] += UInt64(total)
    return true
  }

  /// Move every flight into `other`, which must be empty and hold them;
  /// this ring is then empty. False, changing nothing, otherwise.
  public func move(into other: TcpFlightRing) -> Bool {
    guard other.isEmpty, other.words.baseAddress != words.baseAddress,
      other.byteCapacity >= ownedBytes, other.capacity >= count
    else { return false }
    other.removeAll()
    let held = pieces(0, ownedBytes)
    let room = other.pieces(0, ownedBytes)
    var writer = PacketWriter(room.first)
    _ = writer.append(PacketBytes(UnsafeRawBufferPointer(held.first)))
    _ = writer.append(PacketBytes(UnsafeRawBufferPointer(held.second)))
    // A flight `index` places after the oldest goes to slot `index`; the
    // links of send order name slots, so they move the same way.
    func moved(_ link: Int) -> UInt64 { link == 0 ? 0 : UInt64(self.index(slot: link - 1) + 1) }
    var index = 0
    while index < count {
      let r = record(index)
      let to = Self.header + index * Self.recordWords
      var word = 0
      while word < Self.recordWords - 1 {
        other.words[to + word] = words[r + word]
        word += 1
      }
      other.words[to + 9] = moved(before(r)) | moved(after(r)) << 32
      index += 1
    }
    other.words[3] = words[3]
    other.words[5] = words[5]
    other.words[7] = words[7]
    other.words[8] = words[8]
    other.words[9] = words[9]
    other.words[10] = words[10]
    other.words[11] = words[11]
    other.words[12] = words[12]
    other.words[13] = moved(Int(words[13]))
    other.words[14] = moved(Int(words[14]))
    removeAll()
    return true
  }
}
