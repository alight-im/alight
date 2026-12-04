/// What the receive half of a stream tells its peer: the next sequence
/// number it expects, the window it offers, and up to four selective
/// acknowledgment blocks, most recently changed first (RFC 2018).
public struct TcpReceiveAck: Equatable {
  public let next: UInt32, window: UInt32, finished: Bool
  public let sackCount: Int
  // Each block is left << 32 | right; entries at or past `sackCount` are 0.
  private let block0: UInt64, block1: UInt64, block2: UInt64, block3: UInt64

  init(
    next: UInt32, window: UInt32, finished: Bool, sackCount: Int,
    blocks: (UInt64, UInt64, UInt64, UInt64)
  ) {
    self.next = next
    self.window = window
    self.finished = finished
    self.sackCount = sackCount
    block0 = blocks.0
    block1 = blocks.1
    block2 = blocks.2
    block3 = blocks.3
  }

  /// Block `index`, which is below `sackCount`.
  public func sack(_ index: Int) -> SackBlock {
    precondition(index >= 0 && index < sackCount, "sack block out of range")
    let packed = index == 0 ? block0 : index == 1 ? block1 : index == 2 ? block2 : block3
    // A block is never empty and never longer than the receive buffer.
    return SackBlock(left: UInt32(truncatingIfNeeded: packed >> 32), right: UInt32(truncatingIfNeeded: packed))!
  }

  /// Write the SACK option alone into `writer`, using at most `available`
  /// bytes; the caller reserves room for other options and pads the header.
  /// Returns the bytes written: zero when no block fits or there is none.
  @discardableResult
  public func writeSackOption(to writer: inout PacketWriter, available: Int) -> Int {
    let room = min(min(available, 40), writer.remaining)
    guard room >= 10 else { return 0 }
    let n = min(min(4, sackCount), (room - 2) / 8)
    guard n > 0 else { return 0 }
    _ = writer.append(5)
    _ = writer.append(UInt8(2 + 8 * n))
    var i = 0
    while i < n {
      let block = sack(i)
      _ = writer.append(long: block.left)
      _ = writer.append(long: block.right)
      i += 1
    }
    return 2 + 8 * n
  }
}

/// Receive half of one established stream: reassembly into a bounded ring.
/// The connection owner does tuple/policy demux, ACK validation, control
/// flags and PAWS before admission. Every byte is retained until the reader
/// takes it; the first copy of a byte to arrive wins.
///
/// Allocation-free (decision NET-039). The state is this inline value; the
/// bytes live in a ring of `capacity` bytes and the out-of-order runs in
/// `maxGaps` words, both supplied by the owner on every call. The same two
/// buffers must be passed for the life of the value.
///
/// A run word is its first offset << 32 | the offset after its last, both
/// relative to the first unread byte. Runs never overlap or touch each
/// other or the in-order bytes, and are kept most recently changed first.
public struct TcpReassembly {
  private var base: UInt32
  private var head = 0, ready = 0, runCount = 0
  /// Offset of the peer's FIN from the first unread byte; -1 before it.
  private var fin = -1
  /// Free bytes the application has already returned but which RFC 9293
  /// receiver SWS avoidance does not yet advertise. The right edge therefore
  /// moves in MSS-sized (or half-buffer) increments rather than trailing
  /// every small read.
  private var withheld = 0
  public let capacity: Int
  public let maxGaps: Int
  private let sack: Bool, swsThreshold: Int

  /// The largest ring one stream can be given.
  public static var capacityLimit: Int { 1_048_576 }
  /// The most out-of-order runs one stream can be asked to hold.
  public static var gapLimit: Int { 32 }

  public init?(
    next: UInt32, capacity: Int, maxGaps: Int = 16, sackNegotiated: Bool, swsMss: Int? = nil
  ) {
    guard capacity >= 1, capacity <= Self.capacityLimit, maxGaps >= 1, maxGaps <= Self.gapLimit
    else { return nil }
    if let mss = swsMss, mss <= 0 { return nil }
    base = next
    self.capacity = capacity
    self.maxGaps = maxGaps
    sack = sackNegotiated
    // RFC 9293 §3.8.6.2.2: open the right edge only when the unadvertised
    // reduction reaches min(1/2 RCV.BUFF, Eff.snd.MSS). Without a connection
    // MSS the half-buffer term is the conservative whole threshold.
    swsThreshold = max(1, min(capacity / 2, swsMss ?? capacity))
  }

  /// True for a segment this half takes: ACK set, no SYN or RST. URG is
  /// not masked out: the composition semantic is in-stream (RFC 9293 urgent
  /// processing with no out-of-band surface), so urgent-marked bytes are
  /// ordinary sequence space and the pointer is advisory only.
  public static func takes(flags: UInt8) -> Bool { flags & 0x16 == 0x10 }

  private func check(_ ring: Int, _ runs: Int) {
    precondition(ring >= capacity && runs >= maxGaps, "receive storage shorter than the stream's")
  }

  private static func run(_ lower: Int, _ upper: Int) -> UInt64 {
    UInt64(lower) << 32 | UInt64(upper)
  }
  private static func lower(_ run: UInt64) -> Int { Int(run >> 32) }
  private static func upper(_ run: UInt64) -> Int { Int(run & 0xffff_ffff) }

  public var readable: Int { ready }
  /// Wire sequence number of the first byte held: the base the in-order
  /// bytes start at. MPTCP spanning mappings validate their start against
  /// exactly this.
  public var firstSequence: UInt32 { base }
  public var finished: Bool { fin == ready }
  public var atEnd: Bool { ready == 0 && fin == 0 }

  public func acknowledgement(runs: UnsafeBufferPointer<UInt64>) -> TcpReceiveAck {
    precondition(runs.count >= maxGaps, "receive storage shorter than the stream's")
    let closed = fin == ready
    let n = sack ? min(4, runCount) : 0
    func block(_ i: Int) -> UInt64 {
      guard i < n else { return 0 }
      // Invariant: `i < runCount <= maxGaps <= runs.count`.
      let r = runs[i]
      return UInt64(base &+ UInt32(Self.lower(r))) << 32 | UInt64(base &+ UInt32(Self.upper(r)))
    }
    return TcpReceiveAck(
      next: base &+ UInt32(ready) &+ (closed ? 1 : 0),
      window: closed ? 0 : UInt32(max(0, capacity - ready - withheld)), finished: closed,
      sackCount: n, blocks: (block(0), block(1), block(2), block(3)))
  }

  /// Copy `bytes` to the ring starting `offset` bytes after the first
  /// unread byte. The caller keeps `offset + bytes.count <= capacity`.
  private func store(_ bytes: PacketBytes, at offset: Int, ring: UnsafeMutableRawBufferPointer) {
    guard bytes.count > 0 else { return }
    let at = (head + offset) % capacity
    let first = min(bytes.count, capacity - at)
    // Invariant: `at < capacity <= ring.count` and `first` ends at or
    // before `capacity`; the remainder wraps to the ring's start and is
    // shorter than `at`, because the whole piece fits the ring.
    ring.baseAddress!.advanced(by: at).copyMemory(
      from: bytes.base.baseAddress!, byteCount: first)
    if first < bytes.count {
      ring.baseAddress!.copyMemory(
        from: bytes.base.baseAddress!.advanced(by: first), byteCount: bytes.count - first)
    }
  }

  /// In-order bytes already accepted during a Fast Open SYN. The base stays
  /// the first byte after SYN, so the acknowledgment advances by exactly
  /// the retained prefix. For passive handshake promotion only.
  mutating func acceptInitialContiguous(_ initial: PacketBytes, ring: UnsafeMutableRawBufferPointer)
  {
    precondition(ring.count >= capacity, "receive storage shorter than the stream's")
    precondition(ready == 0 && runCount == 0 && fin < 0 && initial.count <= capacity)
    store(initial, at: 0, ring: ring)
    ready = initial.count
  }

  /// Take one segment for which `takes(flags:)` holds and which the owner
  /// admitted. A duplicate or out-of-window segment changes no bytes; the
  /// owner sends the current acknowledgment either way. Returns false,
  /// changing nothing, for a segment `takes(flags:)` refuses.
  @discardableResult
  public mutating func receive(
    sequence: UInt32, flags: UInt8, payload: PacketBytes,
    ring: UnsafeMutableRawBufferPointer, runs: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    check(ring.count, runs.count)
    guard Self.takes(flags: flags) else { return false }
    guard fin != ready else { return true }
    let start = Int(Int32(bitPattern: sequence &- base))
    let end = start + payload.count
    let lo = max(ready, start)
    let hi = min(fin >= 0 ? fin : capacity, end)
    if lo < hi {
      // The runs the new bytes overlap or touch, and what they merge into.
      var touching = 0
      var mergedLo = lo, mergedHi = hi
      var i = 0
      while i < runCount {
        let l = Self.lower(runs[i]), u = Self.upper(runs[i])
        if l <= hi && u >= lo {
          touching += 1
          mergedLo = min(mergedLo, l)
          mergedHi = max(mergedHi, u)
        }
        i += 1
      }
      // Do not ACK or advertise disjoint bytes we cannot retain.
      if lo > ready && touching == 0 && runCount >= maxGaps { return true }
      // Store only what is not already held, walking the touching runs in
      // offset order: the first copy of a byte wins.
      var cursor = lo
      while cursor < hi {
        var found = false
        var nextLo = hi, nextHi = hi
        i = 0
        while i < runCount {
          let l = Self.lower(runs[i]), u = Self.upper(runs[i])
          if l <= hi && u >= lo && u > cursor && (!found || l < nextLo) {
            found = true
            nextLo = l
            nextHi = u
          }
          i += 1
        }
        let upto = found ? min(nextLo, hi) : hi
        if cursor < upto {
          // Invariant: `start <= lo <= cursor < upto <= hi <= end`, so the
          // slice lies inside the payload, and `upto <= capacity`.
          store(payload.slice(cursor - start, upto - cursor)!, at: cursor, ring: ring)
        }
        if !found { break }
        cursor = max(cursor, nextHi)
      }
      // Drop the touching runs, keeping the order of the rest.
      var kept = 0
      i = 0
      while i < runCount {
        let l = Self.lower(runs[i]), u = Self.upper(runs[i])
        if !(l <= hi && u >= lo) {
          runs[kept] = runs[i]
          kept += 1
        }
        i += 1
      }
      runCount = kept
      if mergedLo == ready {
        ready = mergedHi
      } else {
        // Invariant: a run was dropped above or `runCount < maxGaps` was
        // checked, so one more fits.
        i = runCount
        while i > 0 {
          runs[i] = runs[i - 1]
          i -= 1
        }
        runs[0] = Self.run(mergedLo, mergedHi)
        runCount += 1
      }
    }
    // FIN occupies one sequence position and must itself be in the window.
    // Never retract already acknowledged or retained stream data.
    if flags & 1 != 0, fin < 0, end >= ready, end < capacity {
      var beyond = false
      var i = 0
      while i < runCount {
        if Self.upper(runs[i]) > end { beyond = true }
        i += 1
      }
      if !beyond { fin = end }
    }
    return true
  }

  /// Show up to `upTo` in-order bytes without taking them, in at most two
  /// pieces. Returns how many were shown.
  public func peek(upTo: Int, ring: UnsafeRawBufferPointer, copy: (PacketBytes) -> Void) -> Int {
    precondition(ring.count >= capacity, "receive storage shorter than the stream's")
    let n = max(0, min(upTo, ready))
    let first = min(n, capacity - head)
    // Invariant: `head < capacity <= ring.count`; both pieces lie in the ring.
    if first > 0 { copy(PacketBytes(UnsafeRawBufferPointer(rebasing: ring[head..<head + first]))) }
    if first < n { copy(PacketBytes(UnsafeRawBufferPointer(rebasing: ring[0..<n - first]))) }
    return n
  }

  /// Run `body` over up to `upTo` in-order bytes where they lie, without
  /// taking them: the second piece is empty unless they cross the ring's end.
  public func withReadable<R>(
    upTo: Int, ring: UnsafeRawBufferPointer, _ body: (PacketBytes, PacketBytes) -> R
  ) -> R {
    precondition(ring.count >= capacity, "receive storage shorter than the stream's")
    let n = max(0, min(upTo, ready))
    let first = min(n, capacity - head)
    // Invariant: `head < capacity <= ring.count`; both pieces lie in the ring.
    return body(
      PacketBytes(UnsafeRawBufferPointer(rebasing: ring[head..<head + first])),
      PacketBytes(UnsafeRawBufferPointer(rebasing: ring[0..<n - first])))
  }

  /// Hand up to `upTo` in-order bytes to `copy`, in at most two pieces, and
  /// take each piece it accepts. The advertised right edge advances only by
  /// bytes actually accepted: if the second piece is refused the first
  /// stays taken and must not be copied a second time.
  public mutating func read(
    upTo: Int, ring: UnsafeRawBufferPointer, runs: UnsafeMutableBufferPointer<UInt64>,
    copy: (PacketBytes) -> Bool
  ) -> Int {
    check(ring.count, runs.count)
    var left = min(upTo, ready)
    var done = 0
    while left > 0 {
      let n = min(left, capacity - head)
      // Invariant: `head + n <= capacity <= ring.count`.
      guard copy(PacketBytes(UnsafeRawBufferPointer(rebasing: ring[head..<head + n]))) else {
        break
      }
      head = (head + n) % capacity
      base = base &+ UInt32(n)
      ready -= n
      if fin >= 0 { fin -= n }
      var i = 0
      while i < runCount {
        runs[i] = Self.run(Self.lower(runs[i]) - n, Self.upper(runs[i]) - n)
        i += 1
      }
      left -= n
      done += n
      withheld += n
    }
    if withheld >= swsThreshold { withheld = 0 }
    return done
  }
}
