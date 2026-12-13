import TarwinNetIPv6
private func delta(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

/// Keep the earlier deadline. A free function rather than a nested one: a
/// nested function capturing the mutable accumulator would box it on the
/// heap, and the kernel profile does not allocate.
private func sooner(_ best: inout UInt64?, _ t: UInt64?) {
  guard let t else { return }
  if let b = best, t >= b { return }
  best = t
}
func tcpLater(_ now: UInt64, _ delay: UInt64) -> UInt64 {
  now > UInt64.max - delay ? .max : now + delay
}
/// RFC 9293's sender silly-window override timeout may be anywhere in
/// 0.1...1.0 seconds. The sender uses the same bounded 200 ms scale as the
/// endpoint corking policy; the timer is a liveness backstop, not the normal
/// emission path.
private let tcpSenderSwsOverrideNanos: UInt64 = 200_000_000
/// Congestion control selection. Prague implies L4S: AccECN negotiation on
/// the handshake, ECT(1) on data, and CE-driven window control. Cubic is
/// the classic loss-driven default with no ECN.
public enum TcpControlLaw: Equatable {
  case cubic
  case prague
  /// BBRv3 (draft-cardwell-ccwg-bbr): model-based bandwidth×RTT control.
  /// The spec default per §21.1. Requires pacing enforcement — composing
  /// without it breaks the model's core assumption.
  case bbr
}

private typealias Flight = TcpFlight
private enum DeferredSend {
  case byte(UInt8)
  /// One byte of a pinned source, held for a zero-window probe.
  case referenced(TcpReference)
  case fin
  var flags: UInt8 {
    if case .fin = self { return 17 }
    return 0x18
  }
  var byte: UInt8? {
    if case .byte(let b) = self { return b }
    return nil
  }
  var reference: TcpReference? {
    if case .referenced(let r) = self { return r }
    return nil
  }
  var payloadBytes: Int { (byte == nil ? 0 : 1) + (reference?.count ?? 0) }
}
private struct PersistTimer {
  var deadline: UInt64, interval: UInt64, unanswered = 0
}
/// Active-open Fast Open intent. `requestCookie` is the empty-cookie RFC 7413
/// request; `cookie` is a previously issued server cookie. The mechanism does
/// not cache cookies itself — composition owns the cache keyed by peer.
public enum TcpFastOpenStart: Equatable {
  case disabled, requestCookie, cookie(TcpOptionBytes)
}

/// A stream's not yet transmitted payload, over slab storage (decision
/// NET-107, a step of the kernel-profile conversion program in WORKER.md).
/// The queue is a `TcpOutputRing` exactly: one byte ring and one ring of
/// range records, both in memory fixed at creation and never grown. The
/// byte ring holds the send budget the connection is created with — the
/// endpoint-standard initial budget — so the occupancy admission the
/// connection already applies can never ask for more room than the memory
/// has, and `setSendBufferLimit` refuses to grow the budget past it. The
/// record ring holds `TcpConnectionLayout.referenceRecords` ranges; a
/// referenced write that finds every record taken is refused before
/// anything commits, which the send path answers by copying, exactly the
/// backpressure the owner-supplied layout means. While the flight side
/// still allocates its own storage this memory is the connection's own;
/// once it joins the whole slab is the owner-supplied layout of
/// `TcpConnectionLayout` and nothing here allocates.
private struct TcpOutputSlab: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  /// Attach to the layout's output slices of the connection slab. The
  /// memory is the owner's, fixed for the connection's life; a slice that
  /// does not format is owner corruption, not input.
  init(words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer) {
    self.words = words
    self.bytes = bytes
    precondition(
      TcpOutputRing(
        formatting: words, bytes: bytes, references: TcpConnectionLayout.referenceRecords) != nil)
  }

  private func withRing<R>(_ body: (TcpOutputRing) -> R) -> R {
    // Invariant: the storage was formatted at creation and never leaves.
    body(TcpOutputRing(attaching: words, bytes: bytes)!)
  }

  var byteCapacity: Int { bytes.count }
  var count: Int { withRing { $0.count } }
  var isEmpty: Bool { withRing { $0.isEmpty } }
  var headReference: TcpReference? { withRing { $0.headReference } }
  var headRun: Int { withRing { $0.headRun } }
  var firstByte: UInt8? { withRing { $0.firstByte } }
  /// A range record is free for one more referenced write.
  var referenceRoom: Bool { withRing { $0.referenceCount < $0.referenceCapacity } }

  /// The first `n` owned bytes where they lie in the ring; empty when the
  /// head is a referenced range. The pieces stay valid while the ring's
  /// head is unchanged — the memory never moves and emission completes
  /// before any byte is consumed.
  func headPayload(_ n: Int) -> TcpPayload {
    withRing { ring in
      guard let pieces = ring.headBytes(n) else { return TcpPayload() }
      return TcpPayload(pieces.first, pieces.second)
    }
  }

  /// Queue owned bytes. False when the byte ring has no room, which the
  /// connection's write admission makes impossible: owned bytes never
  /// exceed the occupancy budget the byte ring is sized to.
  func append(_ more: PacketBytes) -> Bool { withRing { $0.append(more) } }
  /// Queue a referenced range. False when every record is taken; the
  /// caller probes `referenceRoom` before committing anything.
  func append(_ range: TcpReference) -> Bool { withRing { $0.append(range) } }
  /// Remove `n` bytes of the head run; the run is never shorter.
  func removeFirst(_ n: Int) {
    precondition(withRing { $0.removeFirst(n) })
  }

  /// Replace every queued range of `source` with owned copies of its
  /// bytes. False when the memory could not be read or the byte ring
  /// cannot hold the copies: a range admitted past the occupancy budget
  /// costs nothing while pinned, but withdrawing it owes real memory the
  /// fixed ring may not have, and the caller answers false by resetting
  /// the connection whose sequence space has no bytes.
  func adopt(_ source: UInt64, read: (Int, UnsafeMutableRawBufferPointer) -> Bool) -> Bool {
    withRing { $0.adopt(source, read: read) }
  }

  func removeAll() { withRing { $0.removeAll() } }
}

/// The transmitted ranges of one connection not yet acknowledged, over slab
/// storage (decision NET-108, a step of the kernel-profile conversion
/// program in WORKER.md). The flights are a `TcpFlightRing` exactly: records
/// and owned payload bytes in memory fixed at creation and never grown. The
/// record capacity is `TcpConnectionLayout.flightRecords`; when every record
/// is taken the connection emits nothing further until acknowledgments free
/// one, which is transport backpressure rather than failure. The byte ring
/// is sized to the endpoint-standard initial send budget. Output owned bytes
/// plus flight owned bytes never exceed that budget together, so either side
/// can independently hold it all and neither needs more memory. While the
/// multipath queues and emission scratch still allocate their own storage
/// this memory is the connection's own; once they join the whole slab is the
/// owner-supplied layout of `TcpConnectionLayout` and nothing here
/// allocates.
private struct TcpFlightSlab: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  /// Attach to the layout's flight slices of the connection slab, fixed
  /// for the connection's life; a slice that does not format is owner
  /// corruption, not input.
  init(
    words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    flights: Int = TcpConnectionLayout.flightRecords
  ) {
    self.words = words
    self.bytes = bytes
    precondition(
      TcpFlightRing(formatting: words, bytes: bytes, flights: flights) != nil)
  }

  /// A view over the storage. The ring is a value because copies name the
  /// same fixed memory, never owned storage of their own.
  func ring() -> TcpFlightRing {
    // Invariant: the storage was formatted at creation and never leaves.
    TcpFlightRing(attaching: words, bytes: bytes)!
  }

  private func withRing<R>(_ body: (TcpFlightRing) -> R) -> R { body(ring()) }

  var capacity: Int { withRing { $0.capacity } }
  var count: Int { withRing { $0.count } }
  var recordsAvailable: Int { capacity - count }
  var isEmpty: Bool { count == 0 }
  var outstanding: Int { withRing { $0.outstanding } }
  var payloadBytes: Int { withRing { $0.payloadBytes } }
  var ownedBytes: Int { withRing { $0.ownedBytes } }
  var byteCapacity: Int { withRing { $0.byteCapacity } }
  var first: TcpFlight? { withRing { $0.first } }
  var last: TcpFlight? { withRing { $0.last } }

  subscript(index: Int) -> TcpFlight {
    get {
      guard let flight = withRing({ $0.flight(index) }) else {
        preconditionFailure()
      }
      return flight
    }
    nonmutating set {
      let replaced = withRing { $0.replace(index, with: newValue) }
      precondition(replaced)
    }
  }

  /// Whether one append of `flight` with `payloadBytes` owned bytes can
  /// commit in the fixed rings. This mirrors `TcpFlightRing.append`'s
  /// admission without changing anything, so emission can remain atomic:
  /// first-transmission publication happens only after this proves the
  /// flight can be recorded.
  func canAppend(_ flight: TcpFlight, payloadBytes: Int) -> Bool {
    withRing { ring in
      let range = (flight.reference?.count ?? 0) > 0 ? flight.reference : nil
      return ring.count < ring.capacity && (payloadBytes == 0 || range == nil)
        && (range == nil ? payloadBytes : 0) <= ring.byteCapacity - ring.ownedBytes
        && (range?.offset ?? 0) >= 0
    }
  }

  /// Add `flight` as the newest. False when no record is free or the bytes
  /// have no room; first-transmission callers probe with `canAppend` before
  /// publishing so a refusal is ordinary backpressure and commits nothing.
  @discardableResult
  func append(_ flight: TcpFlight, payload: TcpPayload = TcpPayload()) -> Bool {
    withRing { $0.append(flight, payload: payload) }
  }

  /// Run `body` over the owned payload of flight `index` where it lies, or
  /// over `count` bytes of it from `from`; the payload is empty when the
  /// flight owns none there.
  func withPayload<R>(
    _ index: Int, from: Int = 0, count: Int? = nil, _ body: (TcpPayload) -> R
  ) -> R {
    withRing { ring in
      guard let flight = ring.flight(index) else { return body(TcpPayload()) }
      let n = min(count ?? Int.max, max(0, flight.ownedBytes - from))
      guard n > 0, let held = ring.payload(index, from: from, n) else {
        return body(TcpPayload())
      }
      return body(TcpPayload(held.first, held.second))
    }
  }

  /// Run `body` over the owned payload of flight `index`, in at most two
  /// pieces; nil when the flight owns no payload.
  func withPayload<R>(_ index: Int, _ body: (PacketBytes, PacketBytes) -> R) -> R? {
    withRing { ring in
      guard let flight = ring.flight(index),
        let held = ring.payload(index, from: 0, flight.ownedBytes)
      else { return nil }
      return body(held.first, held.second)
    }
  }

  func removeFirst() {
    let removed = withRing { $0.removeFirst() }
    precondition(removed)
  }

  /// Drop the first `n` payload bytes of the oldest flight.
  func trimFirst(_ n: Int) {
    let trimmed = withRing { $0.trimFirst(n) }
    precondition(trimmed)
  }

  func removeAll() { withRing { $0.removeAll() } }

  func index(ofSequence sequence: UInt32) -> Int? { withRing { $0.index(ofSequence: sequence) } }

  func acknowledgeSelectively(left: UInt32, right: UInt32, each: (TcpFlight) -> Void) {
    withRing { $0.acknowledgeSelectively(left: left, right: right, each: each) }
  }

  func markLost(
    sentBefore advanced: UInt64, deliveredEnd: UInt32, now: UInt64, window: UInt64
  ) -> Int {
    withRing {
      $0.markLost(sentBefore: advanced, deliveredEnd: deliveredEnd, now: now, window: window)
    }
  }

  func firstLost(from index: Int = 0) -> Int? { withRing { $0.firstLost(from: index) } }

  /// Replace the range of every flight naming `source` with owned copies of
  /// its bytes. False when a range could not be read; the flights are then
  /// unchanged. The byte ring is already sized to every payload byte the
  /// send budget can commit, so capacity is never the reason.
  func adopt(
    _ source: UInt64, read: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    withRing { $0.adopt(source, read: read) }
  }
}

/// The pinned sources one connection holds, over slab storage (decision
/// NET-106, a step of the kernel-profile conversion program in WORKER.md).
/// The records are a `TcpReferenceHolds` exactly, in words fixed at
/// creation and never grown: `TcpConnectionLayout.holdRecords` of them,
/// the same capacity the owner-supplied layout reserves. A full table
/// refuses a further referenced write, which the send path already answers
/// by copying — the memory is the sender's own either way, and holds are
/// freed as bytes are acknowledged. While the output and flight sides
/// still allocate their own storage this memory is the connection's own;
/// once they join it the whole slab is the owner-supplied layout and
/// nothing here allocates.
private struct TcpReferenceHoldSlab: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  /// Attach to the layout's reference-hold slice of the connection slab,
  /// fixed for the connection's life; a slice that does not format is
  /// owner corruption, not input.
  init(words: UnsafeMutableBufferPointer<UInt64>) {
    self.words = words
    precondition(
      TcpReferenceHolds(formatting: words, holds: TcpConnectionLayout.holdRecords) != nil)
  }

  private func withHolds<R>(_ body: (TcpReferenceHolds) -> R) -> R {
    // Invariant: the storage was formatted at creation and never leaves.
    body(TcpReferenceHolds(attaching: words)!)
  }

  var count: Int { withHolds { $0.count } }
  var isEmpty: Bool { count == 0 }

  /// False when the source is already held, `bytes` is not positive, or
  /// every record is taken — the fixed-table backpressure the caller
  /// answers by copying instead of pinning.
  func append(source: UInt64, bytes: Int) -> Bool {
    withHolds { $0.append(source: source, bytes: bytes) }
  }

  func holds(_ source: UInt64) -> Bool { withHolds { $0.holds(source) } }
  func acknowledge(source: UInt64, bytes: Int) -> Bool {
    withHolds { $0.acknowledge(source: source, bytes: bytes) }
  }
  func withdraw(_ source: UInt64) -> Bool { withHolds { $0.withdraw(source) } }
  func each(_ body: (UInt64) -> Void) { withHolds { $0.each(body) } }
  func removeAll() { withHolds { $0.removeAll() } }
}

/// The room a connection writes one segment into before handing it on
/// (decision NET-109, a step of the kernel-profile conversion program in
/// WORKER.md). The memory is fixed at creation and never grown, sized from
/// the connection's path to the largest emission request the sending path can
/// make: the maximum-size IP/TCP header plus the largest of the path MSS, an
/// active open's conservative Fast Open payload and a segmentation
/// superframe's concatenated payload. The hosted growing `TcpSegmentScratch`
/// is retired; once the whole connection slab is owner-supplied this memory
/// is the layout's scratch range.
private struct TcpSegmentScratchSlab: ~Copyable {
  private let bytes: UnsafeMutableRawBufferPointer

  /// Attach to the layout's scratch slice of the connection slab, fixed
  /// for the connection's life.
  init(bytes: UnsafeMutableRawBufferPointer) {
    precondition(bytes.count > 0)
    self.bytes = bytes
  }

  /// Exactly `room` bytes of the fixed memory. A larger request is a sizing
  /// proof failure in the connection, not input and never a reason to grow.
  func slice(room: Int) -> UnsafeMutableRawBufferPointer {
    precondition(room >= 0 && room <= bytes.count)
    return UnsafeMutableRawBufferPointer(rebasing: bytes[..<room])
  }
}

/// Receive half of one connection over slab storage (decision NET-105, the
/// first step of the kernel-profile conversion program in WORKER.md). The
/// reassembly is `TcpReassembly` exactly; the ring bytes and run words it
/// works over are fixed memory made once at creation, never arrays the
/// hosted window sized and grew. While the output and flight sides still
/// allocate their own storage, this memory is the connection's own; once
/// they join it the whole slab is the owner-supplied layout of
/// `TcpConnectionLayout` and nothing here allocates. The operations are the
/// hosted window's, each forwarding onto the core with the slab passed.
private struct TcpReceiveSlab: ~Copyable {
  private var core: TcpReassembly
  private let ring: UnsafeMutableRawBufferPointer
  private let runs: UnsafeMutableBufferPointer<UInt64>

  /// Form the window over the layout's receive slices of the connection
  /// slab. The memory is fixed for the connection's life; `capacity`
  /// past the ring slice or `maxGaps` past the run slice is owner
  /// corruption, never input.
  init?(
    next: UInt32, capacity: Int, maxGaps: Int = 16, sackNegotiated: Bool, swsMss: Int? = nil,
    ring: UnsafeMutableRawBufferPointer, runs: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard
      let core = TcpReassembly(
        next: next, capacity: capacity, maxGaps: maxGaps, sackNegotiated: sackNegotiated,
        swsMss: swsMss)
    else { return nil }
    precondition(capacity <= ring.count)
    precondition(maxGaps <= runs.count)
    self.core = core
    self.ring = ring
    self.runs = runs
    // A fresh window holds no out-of-order runs; the words mean nothing
    // until the first gap, and the core maintains the invariant from here.
    runs.initialize(repeating: 0)
  }

  /// Form the window afresh in the same memory, as the handshake's answer
  /// fixes the scaling, base and SWS avoidance the placeholder SYN-SENT
  /// window was made without. False when the capacity asked for exceeds
  /// the memory made at creation, which no handshake answer can do: an
  /// active opener never widens past its own offer.
  @discardableResult
  mutating func reform(
    next: UInt32, capacity: Int, maxGaps: Int = 16, sackNegotiated: Bool, swsMss: Int? = nil
  ) -> Bool {
    guard capacity <= ring.count, maxGaps <= runs.count,
      let fresh = TcpReassembly(
        next: next, capacity: capacity, maxGaps: maxGaps, sackNegotiated: sackNegotiated,
        swsMss: swsMss)
    else { return false }
    core = fresh
    return true
  }

  var acknowledgement: TcpReceiveAck {
    core.acknowledgement(runs: UnsafeBufferPointer(runs))
  }
  var readable: Int { core.readable }
  var firstSequence: UInt32 { core.firstSequence }
  var capacity: Int { core.capacity }
  var finished: Bool { core.finished }
  var atEnd: Bool { core.atEnd }

  func peek(upTo: Int, view: (PacketBytes) -> Void) -> Int {
    core.peek(upTo: upTo, ring: UnsafeRawBufferPointer(ring), copy: view)
  }

  /// The pieces of `peek(upTo:)` at once: the second is empty unless the
  /// bytes cross the ring's end.
  func withReadable<R>(upTo: Int, _ body: (PacketBytes, PacketBytes) -> R) -> R {
    core.withReadable(upTo: upTo, ring: UnsafeRawBufferPointer(ring), body)
  }

  mutating func acceptInitialContiguous(_ initial: PacketBytes) {
    core.acceptInitialContiguous(initial, ring: ring)
  }

  /// Take one segment's payload; false, changing nothing, for flags
  /// `TcpReassembly.takes(flags:)` refuses.
  @discardableResult
  mutating func receive(sequence: UInt32, flags: UInt8, payload: PacketBytes) -> Bool {
    core.receive(sequence: sequence, flags: flags, payload: payload, ring: ring, runs: runs)
  }

  /// Hand up to `upTo` in-order bytes to `copy` where they lie and take
  /// each piece it accepts.
  @discardableResult
  mutating func read(upTo: Int, view: (PacketBytes) -> Bool) -> Int {
    core.read(upTo: upTo, ring: UnsafeRawBufferPointer(ring), runs: runs, copy: view)
  }
}

/// A subflow's bound multipath mappings, over slab storage (decision
/// NET-110, a step of the kernel-profile conversion program in WORKER.md).
/// The ring is an `MpMappingRing` exactly, in words fixed at creation and
/// never grown: `TcpConnectionLayout.mappingRecords` of them, one per
/// first-transmission flight the fixed flight ring can hold. A full ring
/// is the same backpressure a full flight ring is — first transmissions
/// probe it before committing sequence space, so the connection simply
/// emits nothing further until acknowledgments free records, and the
/// session scheduler holds a chunk it cannot assign. The hosted growing
/// `MpMappingQueue` no longer reaches the connection.
private struct MpMappingSlab: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  /// Attach to the layout's mapping slice of the connection slab, fixed
  /// for the connection's life; a slice that does not format is owner
  /// corruption, not input.
  init(words: UnsafeMutableBufferPointer<UInt64>, mappings: Int = TcpConnectionLayout.mappingRecords) {
    self.words = words
    precondition(
      MpMappingRing(formatting: words, mappings: mappings) != nil)
  }

  private func withRing<R>(_ body: (MpMappingRing) -> R) -> R {
    // Invariant: the storage was formatted at creation and never leaves.
    body(MpMappingRing(attaching: words)!)
  }

  var isEmpty: Bool { withRing { $0.isEmpty } }
  /// No record is free for one more binding: transport backpressure,
  /// never a reason to grow.
  var isFull: Bool { withRing { $0.isFull } }

  /// False when the ring is full or the mapping starts before the last
  /// one ends. Callers probe `isFull` where committing sequence space
  /// would make the refusal a failure rather than backpressure.
  func append(_ mapping: MpSubflowMapping) -> Bool { withRing { $0.append(mapping) } }
  func mapping(startingAt sequence: UInt32) -> MpSubflowMapping? {
    withRing { $0.mapping(startingAt: sequence) }
  }
  func index(of mapping: MpSubflowMapping) -> Int? { withRing { $0.index(of: mapping) } }
  func continuesMapping(at sequence: UInt32) -> Bool {
    withRing { $0.continuesMapping(at: sequence) }
  }
  func shorten(_ index: Int, to length: Int) -> Bool {
    withRing { $0.shorten(index, to: length) }
  }
  func removeAcknowledged(through acknowledged: UInt32, each: (UInt64) -> Void) {
    withRing { ring in _ = ring.removeAcknowledged(through: acknowledged, each: each) }
  }
}

/// The facts a subflow has learned for its session, over slab storage
/// (decision NET-110, a step of the kernel-profile conversion program in
/// WORKER.md). The queues are `MpSubflowEvents` exactly, in words fixed at
/// creation and never grown, at `TcpConnectionLayout.mpEventCapacity`.
/// Composition drains every queue after each input pass, and one pass
/// appends at most a handful of facts per kind — one reset, one
/// acknowledgment fact, one Data ACK, the mappings of one segment's
/// payload and the control options one segment's option space carries —
/// so the capacities hold several undrained passes. A full ring refuses
/// the event: composition that has stopped draining for that long has a
/// subflow it can no longer truthfully treat as live, and the dropped fact
/// is exactly the backpressure its stall answers. The hosted growing
/// `MpSubflowEventQueue` no longer reaches the connection.
private struct MpSubflowEventSlab: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  /// Attach to the layout's event slices of the connection slab, fixed
  /// for the connection's life; a slice that does not format is owner
  /// corruption, not input.
  init(
    words: UnsafeMutableBufferPointer<UInt64>,
    capacity: MpSubflowEventCapacity = TcpConnectionLayout.mpEventCapacity
  ) {
    self.words = words
    precondition(
      MpSubflowEvents(formatting: words, capacity) != nil)
  }

  private func withEvents<R>(_ body: (MpSubflowEvents) -> R) -> R {
    // Invariant: the storage was formatted at creation and never leaves.
    body(MpSubflowEvents(attaching: words)!)
  }

  /// Each append is its ring's, which changes nothing when the kind's
  /// ring is full. The connection cannot report a fact it has no room for
  /// any other way — the peer cannot be backpressured for control it has
  /// already sent — so a refused fact is dropped, which only a composition
  /// that has stopped draining can cause.
  func append(_ mapping: MpInboundMapping) { _ = withEvents { $0.append(mapping) } }
  func append(_ reset: MpSubflowReset) { _ = withEvents { $0.append(reset) } }
  func append(_ fact: MpAcknowledgmentFact) { _ = withEvents { $0.append(fact) } }
  func appendDataAck(_ value: UInt64) { _ = withEvents { $0.appendDataAck(value) } }
  func appendChecksumFailure(_ dsn: UInt64) {
    _ = withEvents { $0.appendChecksumFailure(dsn) }
  }
  /// A body longer than a TCP option can carry is not an option: nothing
  /// is held for it.
  func appendControl(subtype: UInt8, body: PacketBytes) {
    guard body.count <= MpSubflowEvents.controlBodyLimit else { return }
    _ = withEvents { $0.appendControl(subtype: subtype, body: body) }
  }

  func count(_ kind: MpSubflowEventKind) -> Int { withEvents { $0.count(kind) } }
  func peekInbound() -> MpInboundMapping? { withEvents { $0.peekInbound() } }
  func takeInbound() -> MpInboundMapping? { withEvents { $0.takeInbound() } }
  func takeReset() -> MpSubflowReset? { withEvents { $0.takeReset() } }
  func takeAcknowledgment() -> MpAcknowledgmentFact? {
    withEvents { $0.takeAcknowledgment() }
  }
  func takeDataAck() -> UInt64? { withEvents { $0.takeDataAck() } }
  func takeChecksumFailure() -> UInt64? { withEvents { $0.takeChecksumFailure() } }
  func takeControl() -> (subtype: UInt8, body: MpControlBody)? {
    withEvents { $0.takeControl() }
  }
  func takeControl(into body: inout PacketWriter) -> UInt8? {
    withEvents { $0.takeControl(into: &body) }
  }
  func removeAll() { withEvents { $0.removeAll() } }
}

/// Connection-level multipath receive plane over slab storage (decision
/// NET-111, the keystone of the kernel-profile conversion program in
/// WORKER.md). The core is `MpReceiveStream` exactly. On the first subflow
/// the connection ingests only bytes exactly at the data-sequence tip — a
/// mapping ahead of the tip is dropped at the input guard rather than
/// reordered, because reordering across subflows is the session layer's
/// plane — so the ring capacity is zero and the run words are never read
/// nor written; they exist because the stream form takes its run storage
/// on every call. The array-owning plane's growth was dead code for
/// exactly this use, which is why nothing here grows either.
private struct MpConnectionPlane {
  private var core: MpReceiveStream
  private let runs: UnsafeMutableBufferPointer<UInt64>

  /// The capacities are the layout's constants, so formation cannot
  /// refuse; a short run slice is owner corruption.
  init(idsn: UInt64, runs: UnsafeMutableBufferPointer<UInt64>) {
    guard let core = MpReceiveStream(
      idsn: idsn, capacity: 0, maxRuns: TcpConnectionLayout.planeRunWords)
    else { preconditionFailure() }
    precondition(runs.count >= TcpConnectionLayout.planeRunWords)
    self.core = core
    self.runs = runs
  }

  /// The cumulative data acknowledgment for the next outgoing DSS option.
  var dataAck: UInt64 { core.dataAck }

  /// Ingest one at-tip mapping whose bytes the caller delivers itself;
  /// true when this call completes the DATA_FIN. The emit is discarded —
  /// the subflow's own window delivers these same bytes to the endpoint,
  /// exactly as the array-owning plane's caller already documented.
  mutating func receive(dsn: UInt64, payload: PacketBytes, dataFin: Bool) -> Bool {
    core.receive(
      dsn: dsn, payload: payload, dataFin: dataFin,
      ring: UnsafeMutableRawBufferPointer(start: nil, count: 0), runs: runs) { _ in }
  }
}

/// Conservative active opener: one unacknowledged segment. Serialize on
/// one lock; callbacks never reenter. The caller authorizes the interface
/// and epoch at ingress and on *every* egress, including retransmissions.
/// Supply an unpredictable kernel-generated ISS and a monotonic clock in ns.
public struct TcpConnection: ~Copyable {
  /// A connection discarded with sources still held reports them, so their
  /// pins never outlive it.
  deinit {
    referenceHolds.each { referenceRelease?($0, false) }
    if let slabOwnerWord { slabOwnerWord.pointee = 0 }
    if slabOwned {
      slabBytes.deallocate()
      slabWords.deallocate()
    }
  }
  /// The slab base memory every ring, table and scratch of this connection
  /// is a slice of, laid out by `TcpConnectionLayout` from the creation
  /// parameters. `slabOwned` is set only by hosted creation, which made the
  /// memory for this one connection and releases it here; a kernel
  /// composition's slot memory outlives every connection made in it and is
  /// never the connection's to release.
  private let slabWords: UnsafeMutableBufferPointer<UInt64>
  private let slabBytes: UnsafeMutableRawBufferPointer
  private let slabOwned: Bool
  /// Owner slab-state word a connection table lends with this slab. The
  /// connection clears it at destruction, so a table slot cannot be lent
  /// again while a moved-out or never-inserted connection still uses it.
  private var slabOwnerWord: UnsafeMutablePointer<UInt64>?
  /// Slab base addresses, internal owner evidence for the connection table.
  var slabWordBase: UnsafeMutablePointer<UInt64>? { slabWords.baseAddress }
  var slabByteBase: UnsafeMutableRawPointer? { slabBytes.baseAddress }

  /// Bind the owner state word after creation. Creation itself cannot take
  /// it through the public slab initializer without exposing table policy;
  /// the table installs it immediately, before the connection can escape.
  mutating func adoptSlabOwner(_ word: UnsafeMutablePointer<UInt64>) {
    precondition(slabOwnerWord == nil)
    slabOwnerWord = word
  }
  public private(set) var state: TcpState = .idle
  public private(set) var path: TcpPath
  private let capacity: Int, retryLimit: Int
  private var next: UInt32, una: UInt32, wl1: UInt32 = 0, wl2: UInt32 = 0, peerWindow = 0,
    peerMss = 0
  private var rx: TcpReceiveSlab, ackPending = false, clock: UInt64 = 0,
    expires: UInt64 = 0
  private let flights: TcpFlightSlab
  /// A previously attempted ACK was rejected by the egress queue.
  private var ackRetryPending = false
  /// RFC 5961 challenge-ACK throttle window. A zero count means no window
  /// is open; the first admitted challenge opens and charges the window.
  private var challengeAckWindowStart: UInt64 = 0
  private var challengeAckWindowCount = 0
  /// RFC 1122 delayed-acknowledgement state. `delayedAcknowledgementDelay`
  /// is composition policy in nanoseconds: zero is the mechanism's immediate-
  /// ACK compatibility mode, while the worker composition installs a positive
  /// delay below RFC 1122's 500 ms ceiling. `ackNotBefore` is the deadline for
  /// a lone in-order segment; `delayedAckSegments` counts contiguous payload
  /// segments since the last acknowledgment so the second one is never delayed.
  private var delayedAcknowledgementDelayValue: UInt64 = 0
  var delayedAcknowledgementDelay: UInt64 {
    get { delayedAcknowledgementDelayValue }
    // RFC 1122's ceiling is strict: below 500 ms, never at it.
    set { delayedAcknowledgementDelayValue = min(newValue, 499_999_999) }
  }
  private var delayedAckPending = false
  private var ackNotBefore: UInt64?
  private var delayedAckSegments = 0
  private var rto: UInt64 = 1_000_000_000, srtt: UInt64?, rttvar: UInt64 = 0
  private var deferred: DeferredSend?, persist: PersistTimer?
  /// The last output-drain publication attempt reached egress and was refused.
  /// This is distinct from Nagle/congestion inhibition: composition must retry
  /// the already accepted bytes when transmit space returns.
  private(set) var outputEgressBackpressured = false
  private var crossed: TcpPeerSyn?
  private let output: TcpOutputSlab
  private var corkUntil: UInt64?
  /// Where each segment is written before it is handed on. The capacity is
  /// fixed from the path at creation; emission bounds are proved against it
  /// rather than the storage growing to meet a mistake.
  private let segmentRoom: TcpSegmentScratchSlab
  /// Sources with bytes not yet acknowledged, oldest first, and the
  /// owner's report of their release (decision NET-077). Acknowledgment is
  /// cumulative, so sources finish in the order they were written.
  private var referenceHolds: TcpReferenceHoldSlab
  private var referenceRelease: ((UInt64, Bool) -> Void)?
  private var fastOpenStart: TcpFastOpenStart = .disabled
  /// Cookie learned from the SYN/ACK, for the composition-owned cache.
  public private(set) var fastOpenCookieReceived: TcpOptionBytes?
  /// SYN payload bytes cumulatively acknowledged by the SYN/ACK.
  public private(set) var fastOpenAcceptedBytes = 0
  /// Accepted SYN payload not yet read by the application or session.
  private var fastOpenReceiveRemaining = 0
  /// Bytes of the accepted Fast Open prefix a session adoption would take:
  /// the preflight a destructive transfer needs before anything commits.
  var fastOpenPrefixBytes: Int { fastOpenReceiveRemaining }
  /// RFC 1191/4443 PMTUD: a discovered ceiling on the effective MSS, only
  /// ever tightened by ICMP too-big errors. Raising requires fresh probing,
  /// which is caller policy — nothing here inflates the ceiling back.
  private var pmtuCap: Int?
  private var readShut = false
  private(set) var writeShut = false
  private let timestampOffset: UInt32?, offeredShift: UInt8
  private var recent: UInt32?, recentAt: UInt64 = 0, lastAckSent: UInt32 = 0
  /// Highest echoed send timestamp observed on an acceptable ACK (RFC 9768
  /// Appendix A: new time can distinguish a fresh duplicate ACK from a
  /// superseded one when the cumulative ACK number does not advance).
  private var latestTimestampEcho: UInt32?
  private var sendShift: UInt8 = 0, receiveShift: UInt8 = 0, maxPeerWindow = 0
  /// RFC 9293 sender silly-window avoidance override deadline. Armed only
  /// while kernel-owned output is buffered and the offered window is too
  /// small for rules 1–3; exact one-shot writes stay retryable backpressure
  /// instead of entering TCP before they can be emitted.
  private var senderSwsOverrideDeadline: UInt64?
  /// The same override for an exact one-shot write repeatedly refused by
  /// sender SWS. The bytes remain outside TCP, so there is no timer-driven
  /// emission; the deadline only makes a later retry admissible. It is not
  /// part of nextDeadline because no kernel-owned output exists to emit.
  private var senderSwsExactOverrideDeadline: UInt64?
  /// RFC 9438 congestion law. Bytes in flight are measured in sequence space;
  /// the window is the law's segment count times the effective peer MSS.
  private var cubic: CubicControl
  /// Consecutive duplicate acknowledgments for fast retransmit.
  private var dupAcks = 0
  /// RFC 8985 RACK state: send time and end sequence of the most recently
  /// delivered flight, plus the minimum round-trip time the reordering
  /// window derives from.
  private var rackAdvanced: UInt64 = 0, rackDelivered: UInt32 = 0
  private var minRtt: UInt64 = 0
  /// RFC 8985 TLP probe timeout; nil disarms until the next new-data
  /// acknowledgment rearms it. Never armed while the persist timer runs.
  private var probeDeadline: UInt64?
  /// RFC 1122 §4.2.3.6 keep-alive configuration in nanoseconds; nil (the
  /// default) disables probes entirely, as the RFC requires. `idle` is the
  /// quiet time before the first probe, `interval` the spacing of later
  /// probes, `count` the unanswered probes before the connection dies.
  public var keepalive: (idle: UInt64, interval: UInt64, count: Int)?
  /// The §15.2 NoDelay knob at mechanism level: when false, the 200 ms
  /// small-write cork never arms and every committed write is pump-eligible
  /// immediately. Default true — corking is the spec'd behavior.
  public var corkSmallWrites = true
  /// RFC 5482 TCP_USER_TIMEOUT at mechanism level (§15.2 TcpUserTimeout):
  /// the ceiling in nanoseconds on anything — data, SYN, FIN — remaining
  /// unacknowledged. Nil (the default) means no ceiling: the retry budget
  /// alone bounds the connection, as before.
  public var userTimeout: UInt64?
  /// RFC 5961 ACK throttling policy for challenge acknowledgments owed to
  /// unacceptable synchronized-state RST or SYN evidence. At most
  /// `challengeAckLimit` challenges are published inside each interval;
  /// composition owns the exact tuning because the RFC leaves it to system
  /// administrators. Zero in either value suppresses challenges, never the
  /// ordinary ACKs TCP itself owes.
  public var challengeAckLimit = 10
  public var challengeAckInterval: UInt64 = 5_000_000_000
  /// Endpoint SendBuffer at mechanism level: the largest amount of
  /// application payload this stream may hold unacknowledged or not yet
  /// committed to sequence space. A live shrink never discards old bytes;
  /// it only stops fresh admission until acknowledgment drains the excess.
  /// The endpoint-standard default is one MiB, matching datagram endpoints.
  /// Byte capacity of the output ring, fixed at creation: the
  /// endpoint-standard initial send budget. The slab's byte storage is
  /// exactly this, so the budget can never honestly grow past it
  /// (decision NET-107).
  static var outputByteCapacity: Int { 1 << 20 }
  public private(set) var sendBufferLimit = TcpConnection.outputByteCapacity
  /// Receive capacity fixed for this connection's handshake window scaling.
  /// Endpoint getOption reports it; mutation after negotiation is impossible
  /// without changing already wire-bound window scaling, so no setter exists.
  public var receiveBufferBytes: Int { capacity }
  /// EndpointInfo counters (§15.2): application-level payload bytes.
  /// bytesSent counts what write/enqueue accepted from the application —
  /// retransmission never inflates it; bytesReceived counts what read
  /// delivered. FIN/SYN carry no payload and count nothing.
  public private(set) var bytesSent: UInt64 = 0, bytesReceived: UInt64 = 0
  /// Mutate endpoint-controlled IP emission fields on every later segment.
  /// Returns false rather than clamping an out-of-contract value.
  @discardableResult
  public mutating func setPathEmission(hops: UInt8, dscp: UInt8) -> Bool {
    guard hops > 0, dscp <= 63 else { return false }
    path.hops = hops
    path.dscp = dscp
    return true
  }

  /// Resize the stream payload budget. Zero is exact — it admits no new
  /// payload — while bytes already accepted remain owned until acknowledged.
  @discardableResult
  public mutating func setSendBufferLimit(_ bytes: Int) -> Bool {
    // The upper end of the range is the output ring's fixed byte storage
    // (NET-107): occupancy admission may shrink and regrow freely inside
    // it, but no budget can exceed memory that was sized at creation.
    guard bytes >= 0, bytes <= output.byteCapacity else { return false }
    sendBufferLimit = bytes
    return true
  }

  /// Application payload bytes currently owned by the stream. Control-only
  /// sequence space (SYN/FIN) is not application memory and does not count;
  /// retransmission never duplicates a byte because flights partition the
  /// unacknowledged payload sequence exactly.
  var sendBufferedBytes: Int {
    // Flights partition committed sequence space exactly. Their payload total
    // is therefore next-una minus the at-most-two control units (SYN/FIN),
    // which are ordered at the head and tail when still unacknowledged. This
    // keeps every write-admission query independent of flight count.
    var controlUnits = 0
    if (flights.first?.flags ?? 0) & 2 != 0 { controlUnits += 1 }
    if (flights.last?.flags ?? 0) & 1 != 0 { controlUnits += 1 }
    let committedPayload = max(0, Int(next &- una) - controlUnits)
    return output.count + (deferred?.payloadBytes ?? 0) + committedPayload
  }
  var sendBufferRemaining: Int { max(0, sendBufferLimit - sendBufferedBytes) }

  /// Time of the last acceptable peer segment, never our own output.
  private var lastInput: UInt64 = 0
  private(set) var peerActivityGeneration: UInt64 = 0
  private var keepaliveUnanswered = 0, keepaliveProbeDue: UInt64?
  /// SND.NXT at the last fast retransmit; acknowledgments beyond it end
  /// fast recovery. Zero when not in recovery.
  private var recoveryPoint: UInt32 = 0
  /// Fast retransmit scheduled for the next pump.
  private var retransmitNeeded = false
  /// RFC 9768 feedback state and the L4S control law. `prague` non-nil
  /// selects the law at construction; `accurate` flips true only when the
  /// handshake confirms AccECN on both half-connections.
  private var prague: PragueControl?
  private var accurate = false
  /// BBRv3 model when selected; the delivery counter feeding its rate
  /// samples counts sequence space confirmed delivered (cumulative ack or
  /// SACK), each flight at most once.
  private var bbr: BbrControl?
  private var deliveredTotal: UInt64 = 0
  /// Loss bytes proven since the last BBR sample, drained per acknowledgment.
  private var newlyLost: UInt64 = 0
  /// The newest delivery this input produced, for the rate sample.
  private var sampleDelivery: (flight: Flight, now: UInt64)?
  private var ecnRx = AccEcnReceiver()
  private var ecnTx = AccEcnSender()
  private var ecnRxBytes = AccEcnByteReceiver()
  private var ecnTxBytes = AccEcnByteSender()
  private var accEcnInitialSent = false
  /// Active-open client path probe owed again on the first data segment:
  /// the pure handshake ACK is unreliable, so RFC 9768 repeats the probe
  /// when forward data first leaves.
  private var accEcnDataProbePending = false
  /// Sequence span of the client first-data probe after its first emission.
  /// A retransmission overlapping it suppresses the option as possible
  /// evidence that a middlebox drops packets carrying unknown TCP options.
  private var accEcnProbeDataRange: (start: UInt32, end: UInt32)?
  /// RFC 9768 §3.2.3.2.4: incorrectly zeroed initial EE0B/EE1B values are
  /// middlebox-mangling evidence. Once detected, this half-connection uses
  /// conservative ACE-only interpretation and never consumes later options.
  private var accEcnOptionsIgnored = false
  /// Feedback mangling proof: CE bytes advanced while the reconciled CE
  /// packet counter did not. RFC 9768 §3.2.3.2.5 then requires Not-ECT
  /// for the remainder of this half-connection.
  private var ecnCapableSendingDisabled = false
  /// The IP-ECN field that arrived on the SYN/ACK, for the Table 3
  /// handshake encoding on its pure ACK.
  private var synAckMark: IpEcn = .notEct
  private var handshakeAcePending = false
  /// Server side of Table 4: the first pure ACK after promotion carries
  /// the handshake encoding, not a counter. Internal for test inspection.
  var expectHandshakeAce = false
  /// CE experience inferred from the handshake encoding, merged into the
  /// next acknowledgment's control-law feedback.
  private var pendingCeBytes: Int64 = 0
  /// Round delimiting for Prague: the round ends when the acknowledgment
  /// passes the sequence space tip recorded at the last round boundary.
  private var roundSeq: UInt32 = 0
  /// MP_CAPABLE negotiation (RFC 8684 §3.1) when the endpoint asked for
  /// multipath. Silent fallback leaves this nil-effect: no options emit.
  private var multipath: MpHandshake?
  /// Passive-side negotiation when accepted through a multipath listener.
  private var mpPassive: MpResponder?
  /// Validated passive join admission, when this connection is a joined
  /// subflow. Composition reads the peer's backup request and address id
  /// for session bookkeeping; arming stays composition-driven because the
  /// session's IDSNs live above the connection.
  private var mpJoinPassive: MpJoinResponder?
  /// Active MP_JOIN machine when this connection is a new subflow of an
  /// existing session. Mutually exclusive with MP_CAPABLE negotiation.
  private var mpJoin: MpJoinHandshake?
  private enum JoinConfirmation {
    case inactive, proofOwed, confirmed
    case awaiting(deadline: UInt64, interval: UInt64, retries: Int)
  }
  private var joinConfirmation = JoinConfirmation.inactive
  private var joinReplyPending = false
  /// A rejected active MP_JOIN must publish its reset before teardown.
  private var mpJoinRejectPending = false
  /// DSS single-subflow data plane (RFC 8684 §3.3). On the first subflow
  /// connection-level order is the subflow's own order, so mappings are
  /// linear: dsn = idsn + (seq - dataBase). The session scheduler takes
  /// over this arithmetic when MP_JOIN adds subflows — the wire image the
  /// peer sees is identical either way.
  private var mpSendBase: UInt32 = 0, mpRecvBase: UInt32 = 0
  /// Next expected connection position on receive, and the highest the
  /// peer has data-acknowledged on send. Both start at the respective
  /// IDSns once negotiation completes.
  private var mpRecvTip: UInt64 = 0, mpSendAcked: UInt64 = 0
  private var mpPeerFin = false
  /// Connection-level receive plane. On the first subflow its input is
  /// strictly in-order so it is a passthrough, but it is the authoritative
  /// data-ack position and fin state — the session's reordering across
  /// subflows plugs into exactly this object.
  private var mpPlane: MpConnectionPlane?
  /// The plane's run words in the slab, kept because negotiation completes
  /// after creation: the plane is formed then, over memory fixed here.
  private let mpPlaneRuns: UnsafeMutableBufferPointer<UInt64>
  /// Subflow-sequence-keyed mapping table: the source of truth for DSS
  /// emission. First-subflow mode populates it linearly at first emission;
  /// session mode installs mappings from the scheduler. Retransmissions
  /// look up by sequence — a mapping, once bound, never changes (RFC 8684
  /// §3.3.1 first-copy binding).
  private let mpMappings: MpMappingSlab
  /// Session mode: mappings arrive from the scheduler instead of being
  /// derived linearly. Set once by composition before data flows.
  private var mpExternalMappings = false
  /// Outbound infinite-mapping fallback. Pending mappings ride data or FIN
  /// segments until TCP acknowledgment proves one carrier arrived; active
  /// means MPTCP signaling has ended for the remainder of the connection.
  private enum MpInfiniteSend {
    case pending(dsn: UInt64, subflowSequence: UInt32)
    case signaled(dsn: UInt64, subflowSequence: UInt32, carrierEnd: UInt32)
    case active
  }
  private var mpInfiniteSend: MpInfiniteSend?
  /// Inbound infinite-mapping anchor, translated to absolute subflow TCP
  /// sequence space. Later plain-TCP payload synthesizes linear mapping
  /// events from this single wire fact.
  private var mpInfiniteReceive: (ssn: UInt32, dsn: UInt64)?
  private var mpInfiniteFallbackNoticed = false
  /// What this subflow has learned for its session, drained by composition
  /// after input(): inbound mappings for the session's receive plane (only
  /// collected in session mode — the first-subflow linear plane handles
  /// everything internally); inbound MP_TCPRST, after which composition
  /// treats the subflow as failed and its data unbinds back to the
  /// schedulable set per RFC 8684 §3.6; inbound control options beyond DSS
  /// and handshake subtypes (ADD_ADDR, REMOVE_ADDR, MP_PRIO, MP_FAIL,
  /// MP_FASTCLOSE), bodies exactly as wired, which session composition
  /// decodes and decides policy on; acknowledgment facts; session-mode
  /// Data ACKs, which require validation by the session send plane; and
  /// the full data sequence numbers of inbound DSS checksum failures —
  /// RFC 8684 §3.7 requires MP_FAIL to name the failing segment's exact
  /// start, not a count or the receiver's ack position.
  private let mpEvents: MpSubflowEventSlab
  /// A finite inbound mapping whose payload spans several contiguous TCP
  /// segments. Payload copies are bounded by the 16-bit wire length and
  /// retained only until the checksum can be validated; no byte enters the
  /// session plane before the whole mapping proves intact.
  private var mpSpanInbound:
    (startSsn: UInt32, dsn: UInt64, ssn: UInt32, length: UInt16, fin: Bool,
      checksum: UInt16?, validatePath: Bool)?
  /// Session-plane acknowledgment position overriding the connection's
  /// own when the session reassembles across subflows.
  private var mpDataAckOverride: UInt64?
  private var mpSendIdsn: UInt64 = 0, mpRecvIdsn: UInt64 = 0
  private var mpChecksum = false
  /// The negotiated MP_CAPABLE ACK option is owed once, on the first pure
  /// ACK after the handshake completes.
  private var mpAckOwed = false
  private struct EmptyCloseProof {
    let started: UInt64
    var deadline: UInt64
    var interval: UInt64
    var retries: Int
    var probePending: Bool
  }
  private var emptyCloseProof: EmptyCloseProof?
  /// Largest scratch any representable path can ask for: the maximum IPv6
  /// header plus TCP header and full option space, then the largest payload
  /// request. That request is the IPv4-mtu MSS (65535 - 20 - 20), larger
  /// than either conservative Fast Open data or a maximum segmentation
  /// superframe's payload after its maximum headers.
  public static var maximumSegmentScratchBytes: Int { 65_595 }

  /// Bytes of fixed emission scratch this path can ever ask for. Ordinary
  /// payload is bounded by the path MSS, an active open's SYN payload by the
  /// conservative RFC 7413 limit and a segmentation superframe by the frame
  /// cap less the maximum headers. The request adds the maximum IP/TCP
  /// header before it knows how many option bytes the segment will actually use.
  static func segmentScratchBytes(path: TcpPath) -> Int {
    let header = path.headerLength(optionBytes: tcpOptionLimit)
    let fastOpenPayload = path.ip == 20 ? 536 : 1220
    let frameCap = min(path.tcpSegmentationFrameBytes, 65_535)
    let segmentedPayload = path.tcpSegmentationFrameBytes > 0 ? max(0, frameCap - path.ip - 60) : 0
    return header + max(max(path.mss, fastOpenPayload), segmentedPayload)
  }

  /// Supply a private per-connection timestamp offset to offer timestamps.
  ///
  /// The connection allocates nothing: every ring, table and scratch it
  /// works over is a slice of the owner-supplied slab `slabWords`/`slabBytes`,
  /// laid out by `TcpConnectionLayout` for these creation parameters. The
  /// slab must be at least the layout's `wordCount` words and `byteCount`
  /// bytes; larger memory is a uniform slot the layout uses a prefix of.
  /// `ownsSlab` is only for the hosted creation that made the memory: the
  /// connection releases it at destruction. A creation that returns nil has
  /// touched nothing — the slab remains the caller's.
  public init?(
    path: TcpPath, initialSequence: UInt32, receiveBytes: Int, retries: Int = 5,
    timestampOffset: UInt32? = nil, control: TcpControlLaw = .bbr,
    multipathKey: UInt64? = nil, multipathRequireChecksum: Bool = false,
    multipathJoin: MpJoinHandshake? = nil,
    slabWords: UnsafeMutableBufferPointer<UInt64>,
    slabBytes: UnsafeMutableRawBufferPointer, ownsSlab: Bool
  ) {
    guard multipathKey == nil || multipathJoin == nil, !multipathRequireChecksum || multipathKey != nil,
      (1...1_048_576).contains(receiveBytes), (1...12).contains(retries),
      let layout = TcpConnectionLayout(
        sendBudget: Self.outputByteCapacity, receiveBytes: receiveBytes,
        scratchBytes: Self.segmentScratchBytes(path: path))
    else { return nil }
    precondition(
      slabWords.count >= layout.wordCount && slabBytes.count >= layout.byteCount)
    guard
      let window = TcpReceiveSlab(
        next: 0, capacity: receiveBytes, sackNegotiated: false,
        ring: TcpConnectionLayout.slice(slabBytes, layout.receiveBytesRange),
        runs: TcpConnectionLayout.slice(slabWords, layout.runWords))
    else { return nil }
    if control == .prague { prague = PragueControl(initialCwndSegments: 2) }
    if control == .bbr { bbr = BbrControl(mss: max(1, path.mss)) }
    if let multipathKey {
      multipath = MpHandshake(key: multipathKey, requireChecksum: multipathRequireChecksum)
    }
    mpJoin = multipathJoin
    mpSendBase = initialSequence &+ 1
    roundSeq = initialSequence
    self.path = path
    output = TcpOutputSlab(
      words: TcpConnectionLayout.slice(slabWords, layout.outputWords),
      bytes: TcpConnectionLayout.slice(slabBytes, layout.outputBytesRange))
    flights = TcpFlightSlab(
      words: TcpConnectionLayout.slice(slabWords, layout.flightWords),
      bytes: TcpConnectionLayout.slice(slabBytes, layout.flightBytesRange))
    referenceHolds = TcpReferenceHoldSlab(
      words: TcpConnectionLayout.slice(slabWords, layout.holdWords))
    mpMappings = MpMappingSlab(words: TcpConnectionLayout.slice(slabWords, layout.mappingWords))
    mpEvents = MpSubflowEventSlab(words: TcpConnectionLayout.slice(slabWords, layout.eventWords))
    mpPlaneRuns = TcpConnectionLayout.slice(slabWords, layout.planeWords)
    self.slabWords = slabWords
    self.slabBytes = slabBytes
    slabOwned = ownsSlab
    segmentRoom = TcpSegmentScratchSlab(
      bytes: TcpConnectionLayout.slice(slabBytes, layout.scratchRange))
    next = initialSequence
    una = initialSequence
    capacity = receiveBytes
    retryLimit = retries
    self.timestampOffset = timestampOffset
    offeredShift = tcpWindowShift(receiveBytes)
    rx = window
    // RFC 5681 initial window of two segments is the conservative floor the
    // law supports; loss reduces it from there.
    cubic = CubicControl(initialSegments: 2)!
  }
  // Called only after the bounded listener validates the third handshake
  // segment. No full-sized receive buffer is allocated for the initial SYN.
  // `payload` is the SYN's payload, of which the prefix the listener
  // accepted with a Fast Open cookie becomes the first bytes received.
  /// `slabWords`/`slabBytes`/`ownsSlab` are the owner-supplied slab exactly
  /// as in the active open: the connection allocates nothing, and a refused
  /// creation leaves the slab in the caller's hands.
  init?(
    accepted path: TcpPath, localNext: UInt32, peer: TcpPeerSyn,
    payload: PacketBytes = PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)), capacity: Int,
    timestampOffset: UInt32?, now: UInt64, control: TcpControlLaw = .bbr,
    multipathResponder: MpResponder? = nil,
    multipathJoinResponder: MpJoinResponder? = nil,
    earlySynReceived: Bool = false,
    slabWords: UnsafeMutableBufferPointer<UInt64>,
    slabBytes: UnsafeMutableRawBufferPointer, ownsSlab: Bool
  ) {
    mpPassive = multipathResponder
    mpJoinPassive = multipathJoinResponder
    mpSendBase = localNext
    mpRecvBase = peer.sequence &+ 1 &+ UInt32(peer.fastOpenAcceptedBytes)
    if control == .prague { prague = PragueControl(initialCwndSegments: 2) }
    if control == .bbr { bbr = BbrControl(mss: max(1, path.mss)) }
    roundSeq = localNext
    // Server side of Table 2: an AccECN SYN (1,1,1) answered in kind puts
    // both half-connections in AccECN mode. CE on the SYN never counts
    // toward r.cep — it is fed back reliably in the SYN/ACK itself.
    if control == .prague, peer.ace == 0b111 {
      accurate = true
      expectHandshakeAce = true
    }
    guard
      let layout = TcpConnectionLayout(
        sendBudget: Self.outputByteCapacity, receiveBytes: capacity,
        scratchBytes: Self.segmentScratchBytes(path: path))
    else { return nil }
    precondition(
      slabWords.count >= layout.wordCount && slabBytes.count >= layout.byteCount)
    guard let accepted = payload.slice(0, peer.fastOpenAcceptedBytes),
      let window = TcpReceiveSlab(
        next: peer.sequence &+ 1,
        capacity: peer.scale == nil ? min(65535, capacity) : capacity, sackNegotiated: peer.sack,
        swsMss: min(Int(peer.mss ?? UInt16(path.ip == 20 ? 536 : 1220)), path.mss),
        ring: TcpConnectionLayout.slice(slabBytes, layout.receiveBytesRange),
        runs: TcpConnectionLayout.slice(slabWords, layout.runWords))
    else { return nil }
    self.path = path
    output = TcpOutputSlab(
      words: TcpConnectionLayout.slice(slabWords, layout.outputWords),
      bytes: TcpConnectionLayout.slice(slabBytes, layout.outputBytesRange))
    flights = TcpFlightSlab(
      words: TcpConnectionLayout.slice(slabWords, layout.flightWords),
      bytes: TcpConnectionLayout.slice(slabBytes, layout.flightBytesRange))
    referenceHolds = TcpReferenceHoldSlab(
      words: TcpConnectionLayout.slice(slabWords, layout.holdWords))
    mpMappings = MpMappingSlab(words: TcpConnectionLayout.slice(slabWords, layout.mappingWords))
    mpEvents = MpSubflowEventSlab(words: TcpConnectionLayout.slice(slabWords, layout.eventWords))
    mpPlaneRuns = TcpConnectionLayout.slice(slabWords, layout.planeWords)
    self.slabWords = slabWords
    self.slabBytes = slabBytes
    slabOwned = ownsSlab
    segmentRoom = TcpSegmentScratchSlab(
      bytes: TcpConnectionLayout.slice(slabBytes, layout.scratchRange))
    self.capacity = capacity
    self.timestampOffset = timestampOffset
    retryLimit = 5
    offeredShift = tcpWindowShift(capacity)
    rx = window
    una = earlySynReceived ? localNext &- 1 : localNext
    next = localNext
    lastAckSent = peer.sequence &+ 1
    wl1 = peer.sequence
    wl2 = localNext
    peerMss = Int(peer.mss ?? (path.ip == 20 ? 536 : 1220))
    peerWindow = Int(peer.window)
    maxPeerWindow = peerWindow
    if let s = peer.scale {
      sendShift = s
      receiveShift = offeredShift
    }
    recent = timestampOffset == nil ? nil : peer.timestamp
    recentAt = now
    state = earlySynReceived ? .synReceived : .established
    if !earlySynReceived, multipathJoinResponder?.outcome == .joined {
      joinReplyPending = true
      ackPending = true
    }
    clock = now
    lastInput = now
    cubic = CubicControl(initialSegments: 2)!
    if peer.fastOpenAcceptedBytes > 0 {
      rx.acceptInitialContiguous(accepted)
      fastOpenReceiveRemaining = peer.fastOpenAcceptedBytes
    }
    lastAckSent = rx.acknowledgement.next
    if earlySynReceived {
      crossed = peer
      var synAck = Flight(
        sequence: una, flags: 18, deadline: tcpLater(now, rto), first: now,
        lastSent: now, stamp: localTimestamp)
      synAck.deliveredAtFirst = deliveredTotal
      // A fresh fixed ring always has room for the handshake flight.
      precondition(flights.append(synAck))
    } else {
      armPassiveMultipath()
    }
  }
  public var readable: Int { state == .reset || state == .timedOut ? 0 : rx.readable }
  public var endOfInput: Bool { readShut || rx.atEnd }
  var inputFinished: Bool { readShut || rx.finished }
  var inputLimit: Int { rx.capacity }
  /// Show up to `upTo` in-order bytes to `copy` where they lie, in at most
  /// two pieces, without taking them.
  @_disfavoredOverload
  func peek(upTo: Int, copy: (PacketBytes) -> Void) -> Int {
    guard state != .reset, state != .timedOut else { return 0 }
    return rx.peek(upTo: upTo, view: copy)
  }
  public var unacknowledged: UInt32 { next &- una }
  /// Last serialized transport event time, for session control retries.
  var serviceClock: UInt64 { clock }
  var removalProbeInterval: UInt64 { rto }
  /// RFC 7413 server Fast Open: a cookie-validated passive connection may
  /// send response data before the final ACK. Ordinary simultaneous-open
  /// SYN-RECEIVED state does not gain this permission.
  private var fastOpenServerDataAllowed: Bool {
    state == .synReceived && (crossed?.fastOpenAcceptedBytes ?? 0) > 0
  }
  /// Endpoint sends may enter the TCP output plane in synchronized states,
  /// plus the RFC 7413 cookie-validated server Fast Open case before the
  /// final ACK. SYN-RECEIVED without Fast Open data remains unwritable.
  var outputStateAllowed: Bool {
    state == .established || state == .closeWait || fastOpenServerDataAllowed
  }
  /// Apply fixed flight-record backpressure to an emission of `bytes`,
  /// whose underlying MSS-sized records are `segment` bytes. TSO uses the
  /// largest prefix the records can commit; ordinary emission needs one.
  private func flightRecordEmission(_ bytes: Int, segment: Int) -> Int {
    guard bytes > 0 else { return 0 }
    if tcpSegmentationActive, bytes > segment {
      return min(bytes, flights.recordsAvailable * segment)
    }
    return flights.recordsAvailable == 0 ? 0 : bytes
  }

  /// Bytes a write() would accept right now: zero when corked, shut, or
  /// the congestion/peer windows close. Session composition sizes chunk
  /// assignments by this so writes always consume their full slice —
  /// partial writes corrupt DSS mapping bindings.
  public var writableBytes: Int {
    guard joinCanSend, !mpJoinRejectPending, !multipathProtocolResetPending, emptyCloseProof == nil,
      !writeShut, output.isEmpty,
      outputStateAllowed,
      deferred == nil, !retransmitNeeded
    else { return 0 }
    let payload = tcpSegmentationActive ? tcpSegmentationPayloadLimit : outputLimit
    return flightRecordEmission(
      nagleEmission(max(0, min(sendAllowance, min(payload, sendBufferRemaining)))), segment: outputLimit)
  }
  /// Bytes a buffered endpoint write can accept into kernel ownership right
  /// now. Unlike `writableBytes` this is not a one-shot transmission size:
  /// Nagle or congestion may keep already accepted bytes in `output`, while
  /// the application-facing send buffer can continue to admit memory up to
  /// its configured occupancy budget.
  var bufferedWritableBytes: Int { outputRoom }
  /// One byte can be retained for a zero-window probe without publishing
  /// it yet. The ordinary persist timer owns subsequent retransmissions.
  var canQueuePersistByte: Bool {
    joinCanSend && !mpJoinRejectPending && !multipathProtocolResetPending && emptyCloseProof == nil
      && !writeShut && output.isEmpty && outputStateAllowed
      && deferred == nil && flights.isEmpty && !retransmitNeeded && peerWindow == 0 && outputLimit > 0
      && sendBufferRemaining > 0
  }
  private mutating func clearDelayedAck() {
    delayedAckPending = false
    ackNotBefore = nil
    delayedAckSegments = 0
  }

  /// An event that protocol correctness requires be acknowledged now:
  /// loss evidence, a window update, FIN, a challenge response, or control
  /// state. Immediate acknowledgment also cancels any lone-segment delay.
  private mutating func acknowledgeImmediately() {
    ackPending = true
    clearDelayedAck()
  }

  /// Admit one RFC 5961 challenge ACK under the connection's fixed-rate
  /// window. Throttling only controls whether the acknowledgment is owed;
  /// the unacceptable segment itself is always dropped and never changes
  /// receive or lifecycle state.
  private mutating func admitChallengeAck(at now: UInt64) -> Bool {
    guard challengeAckLimit > 0, challengeAckInterval != 0 else { return false }
    if challengeAckWindowCount != 0,
      now &- challengeAckWindowStart >= challengeAckInterval
    {
      challengeAckWindowCount = 0
    }
    guard challengeAckWindowCount < challengeAckLimit else { return false }
    if challengeAckWindowCount == 0 { challengeAckWindowStart = now }
    challengeAckWindowCount += 1
    return true
  }

  /// Mark the exact current acknowledgement RFC 5961 challenges with when
  /// its rate policy admits one. Since stream acknowledgements are stateless
  /// cumulative facts, the pump publication path already carries the exact
  /// sequence and acknowledgement numbers when this becomes visible.
  private mutating func acknowledgeChallenge(at now: UInt64) {
    guard admitChallengeAck(at: now) else { return }
    acknowledgeImmediately()
  }

  /// One contiguous payload segment under RFC 1122's delayed-ACK rule. The
  /// first segment may wait for the composition's bounded delay; the second
  /// contiguous segment must be acknowledged without waiting longer. Small
  /// segments count too — that is stricter than the full-segment minimum and
  /// keeps interactive streams from depending on sender sizing.
  private mutating func acknowledgeDelayedSegment(at now: UInt64, segments: Int = 1) {
    ackPending = true
    guard delayedAcknowledgementDelay > 0 else {
      clearDelayedAck()
      return
    }
    delayedAckPending = true
    // A receive-coalesced train is the run of segments the peer sent, so
    // it alone can reach the every-second-segment rule.
    delayedAckSegments += max(1, segments)
    if delayedAckSegments >= 2 {
      // The second segment is due now, but it remains a delayed-ACK
      // obligation so a data reply can still piggyback and cancel it.
      ackNotBefore = nil
    } else if ackNotBefore == nil {
      ackNotBefore = tcpLater(now, delayedAcknowledgementDelay)
    }
  }

  /// The earliest time at which pump() can produce new work, for the
  /// composition runtime's timer registry. Deliberately conservative: a
  /// spurious early wakeup costs one idempotent pump, a missed deadline
  /// stalls the connection, so anything uncertain is included. Immediate
  /// work (output drain, pending ACK) is not a deadline — the runtime pumps
  /// on the events that create it.
  public var nextDeadline: UInt64? {
    var best: UInt64?
    if state == .timeWait { sooner(&best, expires) }
    if ackPending, let due = ackNotBefore { sooner(&best, due) }
    if ackPending && ackRetryPending { sooner(&best, clock) }
    if mpJoinRejectPending || multipathProtocolResetPending { sooner(&best, clock) }
    if joinReplyPending { sooner(&best, clock) }
    sooner(&best, emptyCloseProof?.deadline)
    if let proof = emptyCloseProof, let timeout = userTimeout {
      sooner(&best, tcpLater(proof.started, timeout))
    }
    switch joinConfirmation {
    case .proofOwed: sooner(&best, clock)
    case .awaiting(let deadline, _, _): sooner(&best, deadline)
    case .inactive, .confirmed: break
    }
    if persist == nil, let f = flights.first { sooner(&best, f.deadline) }
    sooner(&best, persist?.deadline)
    if persist == nil { sooner(&best, probeDeadline) }
    sooner(&best, corkUntil)
    if !output.isEmpty { sooner(&best, senderSwsOverrideDeadline) }
    if let ka = keepalive, ka.count > 0, ka.interval > 0,
      state == .established || state == .closeWait
    {
      sooner(&best, keepaliveProbeDue ?? tcpLater(lastInput, ka.idle))
    }
    return best
  }
  /// Sequence a keep-alive probe carries: one octet below SND.UNA (RFC 1122
  /// §4.2.3.6). Internal; tests and composition verification use it.
  var unaMinusOne: UInt32 { una &- 1 }
  /// Policy revocation or interface removal cancels the connection locally.
  /// Set when the abort reason was an ICMP hard error in SYN-SENT —
  /// connect completion maps it to Unreachable rather than Refused.
  public private(set) var unreachableAbort = false

  /// Active close abort: emit one RST at the current send sequence when the
  /// state is live, then drop all local retransmission state. Emission failure
  /// is ordinary network loss; the local connection cannot remain half-owned.
  @discardableResult
  @_disfavoredOverload
  public mutating func reset(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      guard stamp(now) else { return false }
      _ = publish(next, 0x04, TcpPayload(), emit)
      abort()
      return true
    }
  }

  public mutating func abort(unreachable: Bool = false) {
    unreachableAbort = unreachableAbort || unreachable
    output.removeAll()
    if deferred?.reference != nil { deferred = nil }
    releaseAllReferences()
    corkUntil = nil
    senderSwsOverrideDeadline = nil
    senderSwsExactOverrideDeadline = nil
    flights.removeAll()
    crossed = nil
    deferred = nil
    persist = nil
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    mpJoinRejectPending = false
    multipathProtocolResetPending = false
    joinConfirmation = .inactive
    joinReplyPending = false
    emptyCloseProof = nil
    una = next
    state = .reset
  }
  private mutating func stamp(_ now: UInt64) -> Bool {
    guard now >= clock else { return false }
    clock = now
    return true
  }
  /// The ACE field for the next outgoing segment with SYN=0: the handshake
  /// encoding while it is owed, the receiver counter afterwards. Only
  /// consulted in AccECN mode.
  private func aceBits() -> UInt8 {
    handshakeAcePending ? accEcnHandshakeAce(synAckMark) : ecnRx.ace
  }
  private mutating func validateInitialAccEcnOption(_ option: AccEcnOption?) {
    guard let option else { return }
    if option.e0b == 0 || option.e1b == 0 { accEcnOptionsIgnored = true }
  }
  /// The options every SYN of this connection starts with. False when
  /// they do not fit; what was written is then not a whole set.
  private func writeSynBaseOptions(to writer: inout PacketWriter) -> Bool {
    guard
      writeTcpSynOptions(
        path, sack: true, shift: offeredShift, timestamp: localTimestamp, echo: 0, to: &writer)
    else { return false }
    if let multipath, multipath.outcome == .proposed,
      writeMultipathOption(to: &writer, { multipath.writeSynOption(to: &$0) }) != .written
    {
      return false
    }
    if let mpJoin, mpJoin.outcome == .proposed,
      writeMultipathOption(to: &writer, { mpJoin.writeSynOption(to: &$0) }) != .written
    {
      return false
    }
    return true
  }
  /// The Fast Open option of the SYN, when the open asked for one. False,
  /// writing nothing, when the cookie cannot be sent or does not fit.
  private func writeFastOpenSynOption(to writer: inout PacketWriter) -> Bool {
    switch fastOpenStart {
    case .disabled: return true
    case .requestCookie: return writeTcpFastOpenOption(cookie: nil, to: &writer)
    case .cookie(let cookie):
      return cookie.with { writeTcpFastOpenOption(cookie: $0, to: &writer) }
    }
  }
  /// Whether the SYN's options, with the Fast Open option asked for, fit a
  /// TCP header.
  private var synOptionsFit: Bool {
    var space = TcpOptionSpace()
    var fit = false
    return space.compose {
      fit = writeSynBaseOptions(to: &$0) && writeFastOpenSynOption(to: &$0)
      return $0.count
    } then: { _ in fit }
  }
  /// The initiator's first data retransmits the MP_CAPABLE proof until a
  /// valid Data ACK confirms that the peer received it.
  private var needsFirstCapableData: Bool {
    multipath != nil && mpSendIdsn != 0 && !mpCapableConfirmed && mpInfiniteSend == nil
  }
  var needsInitialCapableData: Bool { needsFirstCapableData && next == mpSendBase }
  /// The checksum of a mapping (RFC 8684 section 3.3.1) over the bytes flight
  /// `flight` owns, or over `payload` when no flight is named.
  private func dssChecksum(
    dsn: UInt64, subflowSequence: UInt32, length: UInt16, payload: TcpPayload, flight: Int?
  ) -> UInt16 {
    guard let flight else {
      return mpDssChecksum(
        dsn: dsn, subflowSequence: subflowSequence, dataLevelLength: length,
        payload: payload.first, payload.second)
    }
    let held = flights.withPayload(flight) {
      mpDssChecksum(
        dsn: dsn, subflowSequence: subflowSequence, dataLevelLength: length, payload: $0, $1)
    }
    return held
      ?? mpDssChecksum(
        dsn: dsn, subflowSequence: subflowSequence, dataLevelLength: length,
        payload: PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)))
  }
  /// The MP_CAPABLE option of the first data segment, which repeats the
  /// keys with the first mapping; absent for any other segment.
  private func writeFirstCapableData(
    seq: UInt32, data: TcpPayload, to writer: inout PacketWriter
  ) -> TcpOptionWrite {
    guard mpInfiniteSend == nil, needsFirstCapableData, seq == mpSendBase, data.count > 0,
      data.count <= Int(UInt16.max), let multipath
    else { return .absent }
    var original: Int?
    var coveredLength = data.count
    if let mapping = mpMappings.mapping(startingAt: seq) {
      guard mapping.dsn == mpSendIdsn &+ 1, !mapping.fin else { return .absent }
      coveredLength = Int(mapping.length)
      if coveredLength != data.count {
        guard let index = flights.index(ofSequence: seq),
          flights[index].ownedBytes == coveredLength
        else { return .absent }
        original = index
      }
    } else if mpExternalMappings {
      return .absent
    }
    guard coveredLength <= Int(UInt16.max) else { return .absent }
    let length = UInt16(coveredLength)
    let sum =
      mpChecksum
      ? dssChecksum(
        dsn: mpSendIdsn &+ 1, subflowSequence: 1, length: length, payload: data, flight: original)
      : nil
    return writeMultipathOption(to: &writer) {
      multipath.writeFirstDataOption(length: length, checksum: sum, to: &$0)
    }
  }
  /// Whether a segment of `data` at `seq` carries the first-data MP_CAPABLE.
  private func hasFirstCapableData(seq: UInt32, data: TcpPayload) -> Bool {
    var space = TcpOptionSpace()
    return space.compose {
      _ = writeFirstCapableData(seq: seq, data: data, to: &$0)
      return $0.count
    } then: { $0.count > 0 }
  }
  /// Run `body` over `room` bytes of the room segments are written in.
  /// The room is taken out of the connection meanwhile, so `body` may
  /// change the connection.
  private mutating func withSegmentRoom<R>(
    _ room: Int, _ body: (inout TcpConnection, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let storage = segmentRoom.slice(room: room)
    return body(&self, storage)
  }
  /// Hand on a segment with no payload whose options `write` puts
  /// together. False when `write` refuses, the options do not fit or
  /// `emit` refuses the segment.
  private func sendControlSegment(
    _ seq: UInt32, _ flags: UInt8, _ emit: (TcpEmission) -> Bool,
    options write: (inout PacketWriter) -> Bool
  ) -> Bool {
    let ack = rx.acknowledgement
    let window = UInt32(min(65535, ack.window >> receiveShift))
    var space = TcpOptionSpace()
    var whole = false
    return space.compose {
      whole = write(&$0)
      return $0.count
    } then: { options in
      var headers = TcpHeaderSpace()
      return whole
        && headers.compose {
          path.writeSegment(
            sequence: seq, acknowledgment: ack.next, flags: flags, window: window,
            options: options, payload: TcpPayload(), to: &$0)
        } then: { emit(TcpEmission($0)) }
    }
  }
  /// Hand on a reset at the next sequence number that carries one MPTCP
  /// option.
  private func sendResetSegment(
    _ emit: (TcpEmission) -> Bool, _ body: (inout PacketWriter) -> Bool
  ) -> Bool {
    sendControlSegment(
      next, 0x04, emit,
      options: { writeMultipathOption(to: &$0, body) == .written && padTcpOptions(&$0) })
  }
  /// Write one segment of this connection at the writer's cursor: headers,
  /// the options the connection owes with it, and `data`. `referencedBytes`
  /// of further payload follow outside the writer. False when the segment
  /// does not fit the writer or what its path can carry.
  private mutating func writePacket(
    _ seq: UInt32, _ flags: UInt8, _ data: TcpPayload, omitFastOpen: Bool, joinProof: Bool,
    capableProof: Bool, segmentedChecksumSeed: Bool, referencedBytes: Int,
    to writer: inout PacketWriter
  ) -> Bool {
    // Payload length on the wire: owned bytes that follow the header here,
    // or a source range the publisher attaches.
    let payloadBytes = data.count + referencedBytes
    let noPayload = payloadBytes == 0
    let path = self.path
    var space = TcpOptionSpace()
    var whole = true
    if flags == 2 {
      // SYN: AccECN-capable openers request with (AE,CWR,ECE) = (1,1,1).
      let requesting = prague != nil
      let ecnFlags: UInt8 = requesting ? TcpEcnBit.cwr | TcpEcnBit.ece : 0
      let window = UInt32(min(65535, capacity))
      return space.compose { options in
        whole = writeSynBaseOptions(to: &options)
        if whole, !omitFastOpen { _ = writeFastOpenSynOption(to: &options) }
        return options.count
      } then: { options in
        whole
          && path.writeSegment(
            sequence: seq, acknowledgment: 0, flags: 2 | ecnFlags, window: window,
            options: options, payload: data, ae: requesting, to: &writer)
      }
    }
    let ack = rx.acknowledgement
    let stamp = localTimestamp
    // In a hardware-segmented superframe the payload length does not consume
    // one segment's option space: the interface replicates the header with
    // every emitted segment. Measure option room against one logical segment,
    // never against the concatenated payload, and clamp rather than letting a
    // negative length become a large bit-masked option budget.
    let segmentReference = segmentedChecksumSeed ? max(0, outputLimit) : payloadBytes
    let room = max(0, min(40, (noPayload ? path.mss : effectiveMss) - segmentReference))
    let optionLimit = min(40, room & ~3)
    // Post-handshake: ACE rides every segment in AccECN mode, and L4S data
    // leaves as ECT(1). Pure control segments carry the field too — CE
    // counts them on the way in, so they must be marked on the way out.
    let ace = accurate ? aceBits() : 0
    let ecnFlags: UInt8 =
      accurate ? (ace & 2 != 0 ? TcpEcnBit.cwr : 0) | (ace & 1 != 0 ? TcpEcnBit.ece : 0) : 0
    let mark: IpEcn? = accurate && !ecnCapableSendingDisabled ? .ect1 : nil
    let window = min(65535, ack.window >> receiveShift)
    return space.compose { options in
      if let recent, let stamp { _ = writeTcpTimestamp(stamp, echo: recent, to: &options) }
      let stamped = options
      ack.writeSackOption(to: &options, available: (room & ~3) - stamped.count)
      // Congestion feedback has priority over optional signaling after loss
      // feedback. A full three-field option is always used: truncation is an
      // option-space optimization, never a wire requirement.
      let probeOwed = !accEcnInitialSent || (accEcnDataProbePending && !noPayload)
      let dataEnd = seq &+ UInt32(payloadBytes)
      let probeRetransmission =
        accEcnProbeDataRange.map { range in
          delta(seq, range.end) < 0 && delta(dataEnd, range.start) > 0
        } ?? false
      if accurate, !probeRetransmission, options.count + accEcnOptionLength <= optionLimit,
        ecnRxBytes.writeOption(force: probeOwed, to: &options)
      {
        ecnRxBytes.noteOptionSent()
        accEcnInitialSent = true
        if accEcnDataProbePending, !noPayload {
          accEcnProbeDataRange = (start: seq, end: dataEnd)
          accEcnDataProbePending = false
        }
      }
      // Repeat the negotiated keys on pure ACKs while their delivery is
      // unconfirmed, including the response to a retransmitted SYN/ACK.
      // An option the handshake requires displaces the optional ones.
      var placed = placeMultipathOption(
        &options, keeping: stamped, limit: optionLimit, required: true
      ) { writeFirstCapableData(seq: seq, data: data, to: &$0) }
      if placed == .absent, mpInfiniteSend == nil,
        mpAckOwed || capableProof || (needsInitialCapableData && seq == next),
        noPayload, flags & 0x3f == 16, let multipath
      {
        placed = placeMultipathOption(
          &options, keeping: stamped, limit: optionLimit, required: true
        ) { writeMultipathOption(to: &$0) { multipath.writeAckOption(to: &$0) } }
      }
      if placed == .absent, joinProofOwed || joinProof, noPayload, flags & 0x3f == 16, let mpJoin {
        placed = writeMultipathOption(to: &options) { mpJoin.writeAckOption(to: &$0) }
      }
      if placed == .noRoom { whole = false }
      if placed == .absent, mpSendIdsn != 0, flags & 2 == 0 {
        // DSS is mandatory for session data; discard optional SACK blocks
        // rather than sending an oversized packet or omitting the mapping.
        _ = placeMultipathOption(&options, keeping: stamped, limit: optionLimit, required: false) {
          writeDss(
            seq: seq, payloadBytes: payloadBytes, fin: flags & 1 != 0, payload: data, to: &$0)
        }
      }
      return options.count
    } then: { options in
      whole
        && path.writeSegment(
          sequence: seq, acknowledgment: ack.next, flags: flags | ecnFlags, window: window,
          options: options, payload: data, ae: accurate && ace & 4 != 0, mark: mark,
          segmentedChecksumSeed: segmentedChecksumSeed, referencedBytes: referencedBytes,
          to: &writer)
    }
  }
  /// Fix the data-plane constants once negotiation completed. Idempotent.
  private mutating func armMultipath() {
    let outcome = multipath?.outcome ?? mpPassive?.outcome
    guard case .capable(let checksum) = outcome else { return }
    guard mpSendIdsn == 0 else { return }
    let localIdsn = multipath?.localIdsn ?? mpPassive?.localIdsn
    let peerIdsn = multipath?.peerIdsn ?? mpPassive?.peerIdsn
    guard let localIdsn, let peerIdsn else { return }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpConnectionPlane(idsn: peerIdsn &+ 1, runs: mpPlaneRuns)
  }
  /// Passive arming runs in the accepted init, not at establish — accepted
  /// connections are born established and never pass through it. The
  /// responder validated the third ACK before admission, so the outcome
  /// is already final here.
  private mutating func armPassiveMultipath() {
    guard let mpPassive, case .capable(let checksum) = mpPassive.outcome,
      mpSendIdsn == 0, let localIdsn = mpPassive.localIdsn, let peerIdsn = mpPassive.peerIdsn
    else { return }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpConnectionPlane(idsn: peerIdsn &+ 1, runs: mpPlaneRuns)
  }
  /// Connection-level sequence of a subflow position, linear on the first
  /// subflow. nil when not capable.
  private func mpDsn(forSubflowSeq seq: UInt32) -> UInt64? {
    guard mpSendIdsn != 0 else { return nil }
    let low = UInt32(truncatingIfNeeded: mpSendIdsn &+ 1 &+ UInt64(seq &- mpSendBase))
    return expandDss32(UInt64(low), reference: mpSendAcked)
  }
  /// The DSS option bytes for an outgoing segment: mapping when it carries
  /// payload, always the current data acknowledgment. nil when the data
  /// plane is not armed. Infinite fallback supersedes finite table entries:
  /// its zero-length mapping covers the remainder of the subflow, repeats
  /// until one carrier is TCP-acknowledged, and then all DSS emission ends.
  private func writeDss(
    seq: UInt32, payloadBytes: Int, fin: Bool, payload: TcpPayload, to writer: inout PacketWriter
  ) -> TcpOptionWrite {
    guard mpSendIdsn != 0 else { return .absent }
    let ackNow = mpDataAckOverride ?? mpRecvTip
    if mpInfiniteSend != nil {
      if case .active = mpInfiniteSend { return .absent }
      guard payloadBytes > 0 || fin else { return .absent }
      let infiniteDsn: UInt64
      let infiniteSsn: UInt32
      switch mpInfiniteSend {
      case .pending(let dsn, let ssn), .signaled(let dsn, let ssn, _):
        infiniteDsn = dsn
        infiniteSsn = ssn
      case .active, nil:
        return .absent
      }
      // RFC 8684 §3.3.1: length zero is the reserved infinite mapping and
      // its checksum field, when present, is zero rather than computed.
      // Once the peer has fallen back too, Data ACK generation stops here.
      let dss = DssOption(
        dataAck: mpInfiniteReceive == nil ? ackNow : nil,
        dataSequence: infiniteDsn, subflowSequence: infiniteSsn,
        dataLevelLength: 0, checksum: mpChecksum ? 0 : nil, dataFin: false)
      let ack64 = ackNow > UInt64(UInt32.max)
      let dsn64 = infiniteDsn > UInt64(UInt32.max)
      return writeMultipathOption(to: &writer) { dss.write(ack64: ack64, dsn64: dsn64, to: &$0) }
    }
    // The table is authoritative: first-subflow entries are linear because
    // start() made them so, not because the wire format cares.
    let entry = mpMappings.mapping(startingAt: seq)
    // Session mode never guesses: no table entry means no mapping — but
    // the data acknowledgment rides regardless. The table entry is
    // authoritative for length and fin when present: a DATA_FIN riding
    // a data chunk is the entry's truth, not the segment's TCP flags —
    // write() emits data frames without the FIN flag even when the chunk
    // carries the connection-level fin.
    let insidePublishedMapping =
      entry == nil
      && mpMappings.continuesMapping(at: seq)
    let mapping = (payloadBytes > 0 || fin) && !(mpExternalMappings && entry == nil)
      && !insidePublishedMapping
    let dsn = entry?.dsn ?? (mapping ? mpDsn(forSubflowSeq: seq) : nil)
    let length = entry.map { Int($0.length) } ?? (payloadBytes + (fin ? 1 : 0))
    let dataFin = entry?.fin ?? fin
    // DSS subflow sequence numbers are relative to the subflow SYN, not
    // the absolute TCP sequence numbers kept in the retransmission table.
    let relativeSeq: UInt32 =
      mapping && dataFin && length == 1 && payloadBytes == 0 ? 0 : seq &- mpSendBase &+ 1
    // RFC 8684 §3.3.1: when negotiated, every mapping carries the checksum
    // of its pseudo-header and whole covered payload. A persist probe or
    // other partial retransmission repeats the immutable full mapping; its
    // checksum therefore comes from the original flight bytes, not from the
    // partial payload carried by this segment.
    var original: Int?
    if mapping, let entry, payloadBytes < length - (entry.fin ? 1 : 0),
      let index = flights.index(ofSequence: seq),
      flights[index].ownedBytes == length - (entry.fin ? 1 : 0)
    {
      original = index
    }
    let checksum: UInt16? =
      mpChecksum && mapping
      ? dssChecksum(
        dsn: dsn ?? 0, subflowSequence: relativeSeq, length: UInt16(length), payload: payload,
        flight: original)
      : nil
    let dss = DssOption(
      dataAck: ackNow,
      dataSequence: mapping ? dsn : nil,
      subflowSequence: mapping ? relativeSeq : nil,
      dataLevelLength: mapping ? UInt16(length) : nil,
      checksum: checksum, dataFin: mapping ? dataFin : false)
    // 64-bit widths once either space outgrows 32 bits; 32-bit otherwise.
    let ack64 = ackNow > UInt64(UInt32.max)
    let dsn64 = (dsn ?? 0) > UInt64(UInt32.max)
    return writeMultipathOption(to: &writer) { dss.write(ack64: ack64, dsn64: dsn64, to: &$0) }
  }
  /// Parse and apply the peer's DSS: advance our send acknowledgment and
  /// validate the receive mapping's linearity. False on a wire violation
  /// the connection cannot continue — composition treats it as fallback
  /// input, never a reset (RFC 8684 leaves the fallback decision open;
  /// continuing as plain TCP on the same subflow is the safe reading for
  /// the first-subflow case).
  /// Widen a 32-bit wire value against a reference position: the high bits
  /// of the reference complete it, wrapping at the half-space boundary as
  /// in TCP sequence arithmetic.
  private func expandDss32(_ wire: UInt64, reference: UInt64) -> UInt64 {
    var v = (reference & ~UInt64(0xffff_ffff)) | (wire & 0xffff_ffff)
    if v > reference, v - reference > 0x8000_0000 { v = v &- 0x1_0000_0000 }
    else if reference > v, reference - v > 0x8000_0000 { v = v &+ 0x1_0000_0000 }
    return v
  }
  private func advanceDsn(_ dsn: UInt64, by offset: Int) -> UInt64 {
    offset >= 0 ? dsn &+ UInt64(offset) : dsn &- UInt64(-offset)
  }
  /// Convert newly contiguous plain-TCP sequence space after an infinite
  /// mapping into the session plane's mapping-event shape. `before` is the
  /// cumulative subflow receive position before TCP ingestion; afterward,
  /// the advancement may include bytes that arrived out of order earlier and
  /// were unlocked by this segment. A newly contiguous TCP FIN becomes
  /// connection-level end-of-stream because fallback restores regular TCP
  /// close semantics.
  private mutating func appendInfiniteInboundContiguous(before: UInt32, finishedBefore: Bool) {
    guard let anchor = mpInfiniteReceive else { return }
    let acknowledgment = rx.acknowledgement
    let advancement = delta(acknowledgment.next, before)
    guard advancement > 0 else { return }
    let fin = acknowledgment.finished && !finishedBefore
    let payloadBytes = advancement - (fin ? 1 : 0)
    guard payloadBytes >= 0 else { return }
    guard payloadBytes > 0 || fin else { return }
    // Mapping-event lengths are 16-bit. A hole fill may unlock far more
    // than one wire chunk, so split the linear range; only the final event
    // carries the FIN mark.
    var sequence = before
    var dsn = advanceDsn(anchor.dsn, by: delta(before, anchor.ssn))
    var left = payloadBytes
    while left > 0 {
      let n = min(left, Int(UInt16.max) - 1)
      let final = left == n && fin
      mpEvents.append(
        MpInboundMapping(
          dsn: dsn, ssn: sequence &- mpRecvBase &+ 1,
          length: UInt16(n + (final ? 1 : 0)), fin: final))
      sequence = sequence &+ UInt32(n)
      dsn = dsn &+ UInt64(n)
      left -= n
    }
    if payloadBytes == 0, fin {
      mpEvents.append(
        MpInboundMapping(dsn: dsn, ssn: sequence &- mpRecvBase &+ 1, length: 1, fin: true))
    }
  }
  /// Complete a spanning finite mapping once the TCP receive window holds
  /// its whole payload contiguously. Bytes remain unread until this point:
  /// validating only a prefix could expose data the mapping checksum later
  /// condemns. The first contiguous byte must be the mapping start; pipe
  /// input drains prior mappings before later input arrives.
  private mutating func completeSpanningInbound() {
    guard let span = mpSpanInbound else { return }
    let payloadLength = max(0, Int(span.length) - (span.fin ? 1 : 0))
    guard payloadLength > 0, delta(span.startSsn, rx.firstSequence) == 0,
      rx.readable >= payloadLength
    else { return }
    var intact = true
    if mpChecksum, let wired = span.checksum {
      // Summed where the bytes lie, in two pieces when they cross the
      // ring's end.
      intact = rx.withReadable(upTo: payloadLength) { first, second in
        first.count + second.count == payloadLength
          && wired
            == mpDssChecksum(
              dsn: span.dsn, subflowSequence: span.ssn, dataLevelLength: span.length,
              payload: first, second)
      }
    }
    if intact {
      mpEvents.append(
        MpInboundMapping(dsn: span.dsn, ssn: span.ssn, length: span.length, fin: span.fin))
      if span.validatePath { multipathDssValidated = true }
    } else {
      mpEvents.appendChecksumFailure(span.dsn)
      mpChecksumFailed = true
    }
    mpSpanInbound = nil
  }
  private mutating func inputDss(_ p: TcpArrival) {
    guard mpSendIdsn != 0 else { return }
    if let rst = p.multipath(8), let decoded = MpTcpRst.decode(rst) {
      mpEvents.append(MpSubflowReset(transient: decoded.transient, reason: decoded.reason))
    }
    var index = 0
    while index < p.options.multipathCount {
      let subtype = p.options.multipathOption(index).subtype
      if subtype >= 3, subtype <= 7 {
        mpEvents.appendControl(subtype: subtype, body: p.multipathBody(index))
      }
      index += 1
    }
    if mpSpanInbound != nil {
      // A new finite mapping cannot begin before the prior span completes:
      // the wire's sequence-space binding would be ambiguous. ACK-only DSS
      // remains ordinary reverse-direction signaling, and the reserved
      // infinite mapping is the fallback escape that may supersede the span.
      if let option = p.multipath(2) {
        guard let dss = DssOption.decode(option, checksumNegotiated: mpChecksum)
        else {
          mpSegmentRejected = true
          mpSpanInbound = nil
          return
        }
        if let dsn = dss.dataSequence, let ssn = dss.subflowSequence,
          let length = dss.dataLevelLength, length != 0, let span = mpSpanInbound
        {
          // TCP retransmission may repeat the original immutable mapping
          // while the span is still incomplete. That repeat is the same wire
          // fact, not a competing mapping; TCP reassembly owns the duplicate
          // payload bytes. Any different finite mapping remains ambiguous.
          let flags = option.count > 1 ? option[1] : 0
          let fullDsn = flags & DssOption.flagDsn64 != 0
            ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
          let payloadLength = max(0, Int(length) - (dss.dataFin ? 1 : 0))
          let start = mpRecvBase &+ ssn &- 1
          let offset = delta(p.sequence, start)
          if fullDsn == span.dsn, ssn == span.ssn, length == span.length,
            dss.dataFin == span.fin, dss.checksum == span.checksum,
            start == span.startSsn, offset >= 0, offset < payloadLength
          {
            return
          }
          mpSegmentRejected = true
          mpSpanInbound = nil
          return
        }
        if dss.dataSequence != nil {
          guard dss.dataLevelLength == 0 else {
            mpSegmentRejected = true
            mpSpanInbound = nil
            return
          }
          mpSpanInbound = nil
        }
      } else {
        // Continuation bytes are reassembled from the TCP receive window
        // after in-order ingestion below, so out-of-order fragments held by
        // TCP complete when their hole fills.
        return
      }
    }
    // After the peer's infinite mapping, ordinary DSS processing is over:
    // Data ACKs are no longer meaningful and the linear anchor alone maps
    // the plain-TCP remainder. Control options above still surface because
    // a reordered reverse MP_FAIL may complete the fallback exchange.
    if mpInfiniteReceive != nil { return }
    let dss: DssOption
    let flags: UInt8
    let initialCapable: Bool
    if let mp = p.multipath(2) {
      guard let decoded = DssOption.decode(mp, checksumNegotiated: mpChecksum) else {
        if let wrong = DssOption.decode(mp, checksumNegotiated: !mpChecksum),
          wrong.dataSequence != nil
        {
          multipathProtocolResetPending = true
        }
        return
      }
      dss = decoded
      flags = mp.count > 1 ? mp[1] : 0
      initialCapable = false
    } else if let option = p.multipath(0), !p.payload.isEmpty {
      guard let capable = MpCapable.decode(option),
        mpPassive?.verifiesRepeatedAck(capable) == true,
        let length = capable.dataLevelLength
      else {
        mpSegmentRejected = true
        return
      }
      guard (capable.dataChecksum != nil) == mpChecksum else {
        multipathProtocolResetPending = true
        return
      }
      // A first-data mapping may span TCP segments just like a DSS mapping.
      // The first fragment must start the mapping and never overrun it; the
      // spanning accumulator below owns validation until the suffix arrives.
      guard p.sequence == mpRecvBase, p.payload.count <= Int(length),
        Int(length) <= Int(rx.acknowledgement.window)
      else {
        mpSegmentRejected = true
        return
      }
      dss = DssOption(
        dataAck: nil, dataSequence: mpRecvIdsn &+ 1, subflowSequence: 1,
        dataLevelLength: length, checksum: capable.dataChecksum, dataFin: false)
      flags = DssOption.flagDsn64
      initialCapable = true
    } else {
      return
    }
    let standaloneFin = dss.dataFin && dss.dataLevelLength == 1 && p.payload.isEmpty
    if standaloneFin && dss.subflowSequence != 0 {
      mpSegmentRejected = true
      return
    }
    // RFC 8684 §3.3.1: a checksum mismatch means middlebox corruption —
    // the mapping must not ingest, and the failure surfaces for the
    // session's fallback machine. The peer never gets a data ack for
    // corrupt space, so honest peers retransmit; the MP_FAIL decision
    // itself is the integrity machine's.
    if mpChecksum, let dsn = dss.dataSequence, let ssn = dss.subflowSequence,
      let length = dss.dataLevelLength, length != 0, let wired = dss.checksum
    {
      let payloadLength = max(0, Int(length) - (dss.dataFin ? 1 : 0))
      // A spanning mapping cannot be validated yet. Its accumulator below
      // performs exactly this check once the final contiguous byte arrives.
      if let covered = p.payload.slice(0, payloadLength) {
        let fullDsn =
          flags & DssOption.flagDsn64 != 0
          ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
        let expect = mpDssChecksum(
          dsn: fullDsn, subflowSequence: ssn, dataLevelLength: length, payload: covered)
        if wired != expect {
          mpEvents.appendChecksumFailure(fullDsn)
          mpChecksumFailed = true
          return
        }
      }
    }
    // Widths come from the flags octet; 32-bit values widen against the
    // positions they acknowledge or map.
    if let ack = dss.dataAck {
      let full = flags & DssOption.flagAck64 != 0 ? ack : expandDss32(ack, reference: mpSendAcked)
      if mpExternalMappings {
        mpEvents.appendDataAck(full)
      } else if Int64(bitPattern: full &- mpSendAcked) >= 0,
        let sentEnd = mpDsn(forSubflowSeq: next),
        Int64(bitPattern: sentEnd &- full) >= 0
      {
        acceptMultipathDataAck(full)
      }
    }
    guard let dsn = dss.dataSequence, let ssn = dss.subflowSequence else { return }
    guard let mappingLength = dss.dataLevelLength else { return }
    if mappingLength == 0 {
      // RFC 8684 §3.3.1: length zero is the reserved infinite mapping; its
      // checksum is zero when the checksum field exists. It is the one
      // mapping accepted after a checksum failure because it re-establishes
      // linear sequence truth instead of trusting the corrupted finite one.
      guard ssn != 0, !dss.dataFin, !mpChecksum || dss.checksum == 0 else {
        mpSegmentRejected = true
        return
      }
      let fullDsn =
        flags & DssOption.flagDsn64 != 0
        ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
      mpInfiniteReceive = (ssn: mpRecvBase &+ ssn &- 1, dsn: fullDsn)
      mpInfiniteFallbackNoticed = true
      mpChecksumFailed = false
      return
    }
    // Finite mappings after an unresolved checksum failure remain poisoned.
    // They cannot re-ingest the stream; only the infinite fallback above or
    // subflow teardown may resolve the failure.
    if mpChecksumFailed, !p.payload.isEmpty { return }
    let spanningPayloadLength = max(0, Int(mappingLength) - (dss.dataFin ? 1 : 0))
    if spanningPayloadLength > p.payload.count {
      // Hold every spanning mapping before role-specific ingestion. This
      // matters for MP_CAPABLE first data, which is decoded before listener
      // promotion installs session mode but must still enter the pipe as one
      // checksummed mapping after its final contiguous TCP byte arrives.
      guard delta(p.sequence, rx.acknowledgement.next) == 0 else { return }
      let fullDsn = flags & DssOption.flagDsn64 != 0 ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
      mpSpanInbound = (
        startSsn: mpRecvBase &+ ssn &- 1, dsn: fullDsn, ssn: ssn,
        length: mappingLength, fin: dss.dataFin, checksum: dss.checksum,
        validatePath: !initialCapable && dss.dataAck == nil
          && ssn == p.sequence &- mpRecvBase &+ 1
          && Int(mappingLength) > 0 && p.payload.count <= Int(rx.acknowledgement.window))
      return
    }
    if mpExternalMappings {
      // Session mode: cross-subflow ordering is the session plane's
      // business, but within the subflow only bytes accepted exactly in
      // order surface — duplicates, drops and PAWS rejects would
      // desynchronize the event stream from the receive window the
      // composition drains. Retransmitted-in-order data surfaces when it
      // genuinely arrives, never twice.
      guard let length = dss.dataLevelLength else { return }
      guard delta(p.sequence, rx.acknowledgement.next) == 0 else { return }
      let fullDsn = flags & DssOption.flagDsn64 != 0 ? dsn : expandDss32(dsn, reference: mpDataAckOverride ?? mpRecvTip)
      let payloadLength = max(0, Int(length) - (dss.dataFin ? 1 : 0))
      let validatePath = !initialCapable && dss.dataAck == nil
        && ssn == p.sequence &- mpRecvBase &+ 1
        && Int(length) > 0 && p.payload.count <= Int(rx.acknowledgement.window)
      if payloadLength > p.payload.count {
        mpSpanInbound = (
          startSsn: mpRecvBase &+ ssn &- 1, dsn: fullDsn, ssn: ssn,
          length: length, fin: dss.dataFin, checksum: dss.checksum,
          validatePath: validatePath)
        return
      }
      mpEvents.append(MpInboundMapping(dsn: fullDsn, ssn: ssn, length: length, fin: dss.dataFin))
      if !initialCapable, dss.dataAck == nil,
        (standaloneFin || ssn == p.sequence &- mpRecvBase &+ 1),
        Int(length) == p.payload.count + (dss.dataFin ? 1 : 0),
        Int(length) > 0, p.payload.count <= Int(rx.acknowledgement.window)
      {
        multipathDssValidated = true
      }
      return
    }
    // Linearity check: the mapping must be the linear one of the first
    // subflow. A nonlinear mapping means the peer is scheduling across
    // subflows we do not have — out of scope for this plane, ignored.
    guard standaloneFin || ssn == p.sequence &- mpRecvBase &+ 1 else { return }
    let fullDsn = flags & DssOption.flagDsn64 != 0 ? dsn : expandDss32(dsn, reference: mpRecvTip)
    guard standaloneFin || UInt32(truncatingIfNeeded: fullDsn &- mpRecvIdsn &- 1) == ssn &- 1
    else { return }
    guard let length = dss.dataLevelLength else { return }
    // The connection plane ingests only bytes the subflow accepted in
    // order: drops, PAWS rejects and overlaps never data-acknowledge.
    guard delta(p.sequence, rx.acknowledgement.next) == 0 else { return }
    guard fullDsn == mpRecvTip, mpPlane != nil else { return }
    // First-subflow invariant: the accepted payload is exactly the mapping
    // payload, the fin its trailing position. The plane's emit is discarded
    // — the subflow's own rx window delivers these same bytes to the
    // endpoint, and multi-subflow reordering is the session layer's input
    // path, not this one.
    if mpPlane?.receive(dsn: fullDsn, payload: p.payload, dataFin: dss.dataFin) == true {
      mpPeerFin = true
    }
    if let position = mpPlane?.dataAck { mpRecvTip = position }
    if !initialCapable, dss.dataAck == nil,
      Int(length) == p.payload.count + (dss.dataFin ? 1 : 0),
      Int(length) > 0, p.payload.count <= Int(rx.acknowledgement.window)
    {
      multipathDssValidated = true
    }
    if initialCapable {
      // Listener promotion processes this segment before session adoption.
      // Retain its mapping so the new session can take over the bytes.
      mpEvents.append(MpInboundMapping(dsn: fullDsn, ssn: ssn, length: length, fin: false))
    }
  }

  /// Negotiated multipath state, nil when the endpoint never asked.
  public var multipathOutcome: MpHandshake.Outcome? { multipath?.outcome ?? mpPassive?.outcome }
  /// Both session keys once MP_CAPABLE validated, whichever role this
  /// connection played. Composition builds MpSession from exactly this —
  /// never from separately tracked material that could diverge.
  public var multipathSessionKeys: (localKey: UInt64, peerKey: UInt64)? {
    multipath?.sessionKeys ?? mpPassive?.sessionKeys
  }
  /// The local key while this connection's multipath negotiation is live.
  /// Fallback connections do not reserve a token because they never sent it.
  var multipathLocalKey: UInt64? {
    if let mpJoinPassive { return mpJoinPassive.localKey }
    guard multipathOutcome != .fallback else { return nil }
    return multipath?.localKey ?? mpPassive?.localKey
  }
  var multipathPeerProhibitsSourceJoins: Bool {
    multipath?.peerProhibitsSourceJoins ?? mpPassive?.peerProhibitsSourceJoins ?? false
  }
  /// True when this connection is the passive side of a multipath
  /// negotiation (accepted through a listener).
  public var multipathIsPassive: Bool { mpPassive != nil || mpJoinPassive != nil }
  /// Joined-subflow session keys from the validated passive join, nil for
  /// first subflows and non-multipath connections. Joined subflows share
  /// the session's keys — this is how composition correlates them to the
  /// existing session object.
  public var multipathJoinSessionKeys: (localKey: UInt64, peerKey: UInt64)? {
    if let mpJoinPassive, mpJoinPassive.outcome == .joined {
      return (localKey: mpJoinPassive.localKey, peerKey: mpJoinPassive.peerKey)
    }
    if let mpJoin, case .joined = mpJoin.outcome, case .confirmed = joinConfirmation {
      return mpJoin.sessionKeys
    }
    return nil
  }
  var multipathJoinAddressIds: (local: UInt8, remote: UInt8)? {
    if let mpJoinPassive, mpJoinPassive.outcome == .joined {
      return (mpJoinPassive.responderAddressId, mpJoinPassive.initiatorAddressId)
    }
    if let mpJoin, case .joined = mpJoin.outcome, case .confirmed = joinConfirmation,
      let remote = mpJoin.peerAddressId
    {
      return (mpJoin.addressId, remote)
    }
    return nil
  }
  /// The session may disappear after a passive JOIN SYN passed lookup.
  mutating func rejectUnattachedJoin() {
    guard mpJoinPassive?.outcome == .joined else { return }
    joinReplyPending = false
    mpJoinRejectPending = true
  }
  /// The handshake's key derivations once negotiated; composition feeds
  /// these to the token/idsn-indexed session layer.
  public var multipathHandshake: MpHandshake? { multipath }
  /// Arm the data plane for a joined subflow: the session's IDSns come
  /// from the original MP_CAPABLE exchange, not from anything this
  /// subflow negotiated. Composition calls this right after the join
  /// handshake completes, before any data flows.
  @discardableResult
  mutating func armJoinedSubflow(localIdsn: UInt64, peerIdsn: UInt64, checksum: Bool) -> Bool {
    guard mpSendIdsn == 0, mpJoin != nil else { return false }
    guard case .joined = mpJoin?.outcome else { return false }
    guard case .confirmed = joinConfirmation else { return false }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpConnectionPlane(idsn: peerIdsn &+ 1, runs: mpPlaneRuns)
    return true
  }
  /// Passive-side arming of a joined subflow: the listener validated the
  /// join proof before admission; composition knows the admission was a
  /// join from the SYN it demultiplexed and supplies session IDSns.
  @discardableResult
  mutating func armJoinedPassive(localIdsn: UInt64, peerIdsn: UInt64, checksum: Bool) -> Bool {
    guard mpSendIdsn == 0 else { return false }
    mpSendIdsn = localIdsn
    mpRecvIdsn = peerIdsn
    mpChecksum = checksum
    mpRecvTip = peerIdsn &+ 1
    mpSendAcked = localIdsn &+ 1
    mpPlane = MpConnectionPlane(idsn: peerIdsn &+ 1, runs: mpPlaneRuns)
    return true
  }
  /// Join handshake outcome for composition/tests.
  public var multipathJoinOutcome: MpJoinHandshake.Outcome? { mpJoin?.outcome }
  /// Passive join admission: the peer's backup request from its MP_JOIN
  /// SYN, nil when this is not a joined subflow or the join never
  /// validated. Composition feeds it to the session scheduler — the
  /// sender asked that we prefer other subflows for data we send.
  public var multipathJoinPeerBackup: Bool? {
    guard let mpJoinPassive, mpJoinPassive.outcome == .joined else { return nil }
    return mpJoinPassive.peerBackup
  }

  /// Start RFC 8684 §3.7 infinite-mapping fallback for this subflow's
  /// outbound direction. The anchor is the current data-acknowledged
  /// position; on a contiguous single subflow its linear subflow position
  /// is exact, and mapping from there onward duplicates no ordering fact.
  /// The final mapping is carried by data or FIN segments until one such
  /// carrier is TCP-acknowledged, after which no MPTCP options are emitted.
  @discardableResult
  mutating func beginMultipathInfiniteFallback() -> Bool {
    guard mpSendIdsn != 0 else { return false }
    if mpInfiniteSend != nil { return true }
    let first = mpSendIdsn &+ 1
    guard Int64(bitPattern: mpSendAcked &- first) >= 0 else { return false }
    let relative = UInt32(truncatingIfNeeded: (mpSendAcked &- first) &+ 1)
    mpInfiniteSend = .pending(dsn: mpSendAcked, subflowSequence: relative)
    return true
  }
  /// Whether the infinite mapping is confirmed on the wire and MPTCP
  /// signaling has ended outbound.
  var multipathInfiniteFallbackActive: Bool {
    if case .active = mpInfiniteSend { return true }
    return false
  }
  /// Inbound infinite mappings are session decisions, drained once by the
  /// pipe even though the connection retains the translation anchor.
  mutating func drainMultipathInfiniteFallback() -> Bool {
    let out = mpInfiniteFallbackNoticed
    mpInfiniteFallbackNoticed = false
    return out
  }

  /// Install a scheduler-assigned mapping and switch the connection to
  /// session mode: emission from here on consults the table only. Must
  /// happen before any data emission; the first subflow never needs this.
  /// False when the connection is not multipath-capable or data already
  /// flowed linearly.
  @discardableResult
  mutating func installScheduler() -> Bool {
    guard mpSendIdsn != 0, mpMappings.isEmpty, !mpExternalMappings else { return false }
    mpExternalMappings = true
    return true
  }
  /// The unacknowledged portion of a TFO SYN becomes ordinary mapped data.
  /// Where it starts and how many bytes it is; nil when the peer took the
  /// whole of the SYN's data or the connection is not multipath.
  var fastOpenMappingCandidate: (sequence: UInt32, length: Int)? {
    guard multipath != nil, fastOpenDataBytes > fastOpenAcceptedBytes,
      let flight = flights.first, flight.sequence == mpSendBase, flight.ownedBytes > 0
    else { return nil }
    return (flight.sequence, flight.ownedBytes)
  }
  /// Run `body` over those bytes where the flight holds them; nil when
  /// there is no candidate.
  func withFastOpenMappingPayload<R>(_ body: (TcpPayload) -> R) -> R? {
    guard fastOpenMappingCandidate != nil else { return nil }
    return flights.withPayload(0, from: 0) { (payload: TcpPayload) in body(payload) }
  }
  mutating func bindFastOpenMapping(dsn: UInt64) -> Bool {
    guard mpExternalMappings, mpMappings.isEmpty, let flight = fastOpenMappingCandidate else { return false }
    return mpMappings.append(
      MpSubflowMapping(
        ssn: flight.sequence, dsn: dsn, length: UInt32(flight.length), fin: false))
  }
  /// Hand the session the data the SYN was accepted with, which lies
  /// outside DSS space, in at most two pieces, and take it from the stream.
  mutating func takeFastOpenPrefix(_ copy: (PacketBytes) -> Void) {
    _ = read(upTo: fastOpenReceiveRemaining) {
      copy($0)
      return true
    }
  }
  /// Assign one outbound chunk its connection position. The chunk's
  /// subflow sequence must be exactly `next` — scheduling is append-only
  /// per subflow. False on any inconsistency.
  @discardableResult
  mutating func assignMapping(dsn: UInt64, payloadBytes: Int, fin: Bool) -> Bool {
    guard mpExternalMappings, payloadBytes >= 0, payloadBytes < Int(MpMappingRing.lengthLimit)
    else { return false }
    return mpMappings.append(
      MpSubflowMapping(
        ssn: next, dsn: dsn, length: UInt32(payloadBytes + (fin ? 1 : 0)), fin: fin))
  }
  private func unsentMappingIndex(_ mapping: MpMapping) -> Int? {
    mpMappings.index(
      of: MpSubflowMapping(
        ssn: next, dsn: mapping.dsn, length: UInt32(mapping.dataLength), fin: mapping.dataFin))
  }
  func hasUnsentMapping(_ mapping: MpMapping) -> Bool {
    unsentMappingIndex(mapping) != nil
  }
  mutating func shortenUnsentMapping(_ mapping: MpMapping, to length: Int) {
    guard let index = unsentMappingIndex(mapping), mpMappings.shorten(index, to: length) else {
      preconditionFailure()
    }
  }

  /// Session-mode Data ACKs require validation by the session send plane.
  /// The oldest Data ACK not yet taken; nil when there is none. Like every
  /// `take` below it hands the session one event and holds it no longer
  /// (decision NET-075).
  mutating func takeMultipathDataAckCandidate() -> UInt64? { mpEvents.takeDataAck() }
  mutating func acceptMultipathDataAck(_ value: UInt64) {
    mpSendAcked = value
    multipathDssValidated = true
    if multipath != nil, Int64(bitPattern: value &- (mpSendIdsn &+ 1)) >= 0 {
      mpCapableConfirmed = true
      emptyCloseProof = nil
    }
  }
  /// No later payload on this subflow is trustworthy after a checksum
  /// failure; fallback or subflow teardown must settle it first.
  private var mpChecksumFailed = false
  /// A complete mapping or a validated Data ACK arrived in a DSS option.
  private(set) var multipathDssValidated = false
  private var mpCapableConfirmed = false
  private var fastOpenDataBytes = 0
  /// A malformed or not-yet-complete MP_CAPABLE mapping must not advance
  /// the subflow receive sequence.
  private var mpSegmentRejected = false
  /// The peer supplied or omitted a DSS checksum contrary to negotiation.
  /// No subsequent data may be accepted before the required RST is sent.
  private(set) var multipathProtocolResetPending = false
  /// The oldest checksum failure position, for the session integrity
  /// machine.
  mutating func takeMultipathChecksumFailure() -> UInt64? { mpEvents.takeChecksumFailure() }
  /// The oldest acknowledgment fact, for the fallback integrity machine.
  mutating func takeMultipathAckFact() -> MpAcknowledgmentFact? { mpEvents.takeAcknowledgment() }
  /// The oldest inbound MP_TCPRST.
  mutating func takeTcpRst() -> MpSubflowReset? { mpEvents.takeReset() }
  /// Drop every event not yet taken and every acknowledged mapping: what a
  /// session does with a subflow whose reports no longer matter.
  mutating func discardMultipathEvents() {
    mpEvents.removeAll()
    mpMappings.removeAcknowledged(through: una) { _ in }
  }
  /// Emit one MP_TCPRST on this subflow, carrying the DSS data ack along
  /// when capable. Reason codes per RFC 8684 §3.6. The subflow itself
  /// stays open at TCP level — composition closes it; the option is the
  /// multipath-level teardown signal, not a TCP reset.
  @_disfavoredOverload
  mutating func sendTcpRst(transient: Bool, reason: UInt8, at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    guard mpSendIdsn != 0, !multipathProtocolResetPending else { return false }
    let option = MpTcpRst(transient: transient, reason: reason)
    return sendControlSegment(
      una, 16, emit,
      options: {
        writeMultipathOption(to: &$0) { option.write(to: &$0) } == .written
          && padTcpOptions(&$0)
      })
  }
  /// Emit one multipath control option on a pure ACK: ADD_ADDR,
  /// REMOVE_ADDR, MP_PRIO, MP_FASTCLOSE — the session's signaling. The
  /// body must be the fully encoded subtype content (first octet carries
  /// the subtype nibble); composition uses the per-option encoders.
  mutating func sendMultipathControl(
    body held: PacketBytes, at now: UInt64, emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0, !multipathProtocolResetPending, held.count + 2 <= 40,
      stamp(now)
    else { return false }
    // Fallback permits only the required MP_FAIL exchange. Address and
    // priority signaling belong to MPTCP operation that the infinite
    // mapping has ended.
    if mpInfiniteSend != nil, held.isEmpty || held[0] & 0xf0 != 0x60 { return false }
    let stamp = localTimestamp
    let limit = min(tcpOptionLimit, path.mss)
    return sendControlSegment(next, 16, emit) { options in
      guard options.append(30), options.append(UInt8(2 + held.count)), options.append(held)
      else { return false }
      if let recent, let stamp {
        if options.remaining >= tcpTimestampOptionLength {
          _ = writeTcpTimestamp(stamp, echo: recent, to: &options)
        } else {
          // The two alignment NOPs are optional and can make room for IPv6 ADD_ADDR.
          guard options.append(word: 0x080a), options.append(long: stamp),
            options.append(long: recent)
          else { return false }
        }
      }
      return padTcpOptions(&options) && options.count <= limit
    }
  }
  /// Request checksum fallback on the remaining subflow without closing it.
  @_disfavoredOverload
  mutating func sendMultipathFail(
    dataSequence: UInt64, at now: UInt64, emit: (TcpEmission) -> Bool
  ) -> Bool {
    let option = MpFail(dataSequence: dataSequence)
    var space = TcpOptionSpace()
    return space.compose {
      option.write(to: &$0) ? $0.count : 0
    } then: { body in
      !body.isEmpty && sendMultipathControl(body: body, at: now, emit: emit)
    }
  }
  /// Probe a withdrawn peer path without closing a potentially live subflow.
  @_disfavoredOverload
  mutating func sendRemovalProbe(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    guard canProbeRemovalPath, stamp(now) else { return false }
    return publish(una &- 1, 16, TcpPayload(), emit)
  }
  var canProbeRemovalPath: Bool {
    switch state {
    case .established, .closeWait, .finWait1, .finWait2, .closing, .lastAck: return true
    case .idle, .synSent, .synReceived, .timeWait, .closed, .reset, .timedOut: return false
    }
  }
  /// Close this subflow with a TCP RST carrying MP_FAIL (RFC 8684 §3.7).
  /// This is the multi-subflow checksum-fallback action: the affected
  /// subflow cannot recover because middlebox payload mutation desynchronized
  /// subflow sequence truth. Emission failure leaves local state untouched
  /// so composition retries the required signal; once emitted, ordinary TCP
  /// reset loss is indistinguishable from network loss and the subflow is
  /// already closed locally.
  @discardableResult
  @_disfavoredOverload
  mutating func resetWithMultipathFail(
    dataSequence: UInt64, at now: UInt64, emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0 else { return false }
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    guard stamp(now) else { return false }
    let option = MpFail(dataSequence: dataSequence)
    guard sendResetSegment(emit, { option.write(to: &$0) }) else { return false }
    abort()
    return true
  }

  /// Publish a permanent MPTCP-specific subflow reset before teardown.
  @_disfavoredOverload
  mutating func resetForMultipathError(
    reason: UInt8, at now: UInt64, emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0 else { return false }
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    guard stamp(now) else { return false }
    let option = MpTcpRst(transient: false, reason: reason)
    guard sendResetSegment(emit, { option.write(to: &$0) }) else { return false }
    abort()
    return true
  }

  /// A required subflow reset remains pending on publication failure.
  @_disfavoredOverload
  mutating func resetForSubflow(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    guard stamp(now) else { return false }
    guard sendControlSegment(next, 0x04, emit, options: { _ in true }) else { return false }
    abort()
    return true
  }

  /// RFC 8684 §3.5 option R: send the peer's key on a TCP RST and retain
  /// the subflow on publication failure so the required reset can retry.
  @_disfavoredOverload
  mutating func resetWithMultipathFastClose(
    receiverKey: UInt64, emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard mpSendIdsn != 0 else { return false }
    switch state {
    case .idle, .closed, .reset, .timedOut:
      return false
    case .synSent, .synReceived, .established, .closeWait, .finWait1, .finWait2,
      .closing, .lastAck, .timeWait:
      break
    }
    let option = MpFastClose(receiverKey: receiverKey)
    guard sendResetSegment(emit, { option.write(to: &$0) }) else { return false }
    abort()
    return true
  }

  /// Control options the session pipe has not drained. The pipe uses the
  /// count to reserve fixed echo memory before taking wire evidence.
  var multipathControlEventCount: Int { mpEvents.count(.control) }
  /// A conservative upper bound on the pipe surface events the queued
  /// control, reset, checksum and acknowledgment facts can generate.
  var multipathSurfaceEventUpperBound: Int {
    mpEvents.count(.control) + mpEvents.count(.reset) + mpEvents.count(.acknowledgment)
      + mpEvents.count(.checksumFailure)
  }

  /// The oldest inbound control option (subtypes 3–7), in wire order, in
  /// fixed inline form. This is the session pipe's kernel surface: no array
  /// or writer scratch stands between the subflow's owner words and the
  /// option decoder.
  mutating func takeMultipathControl() -> (subtype: UInt8, body: MpControlBody)? {
    mpEvents.takeControl()
  }

  /// The oldest inbound control option with its body written at `body`'s
  /// cursor. Nil, taking nothing, when there is none or `body` has less
  /// room than `MpSubflowEvents.controlBodyLimit`. This writer form is a
  /// compatibility adapter over the fixed inline primitive.
  mutating func takeMultipathControl(into body: inout PacketWriter) -> UInt8? {
    guard body.remaining >= MpSubflowEvents.controlBodyLimit else { return nil }
    return mpEvents.takeControl(into: &body)
  }
  /// The oldest inbound mapping event (session mode only), still queued.
  /// The session pipe uses it to make receive-memory admission atomic at
  /// mapping granularity.
  mutating func peekMultipathInbound() -> MpInboundMapping? { mpEvents.peekInbound() }
  /// The oldest inbound mapping event (session mode only). Composition
  /// feeds these — with the payload bytes the segment carried — into the
  /// session's receive plane.
  mutating func takeMultipathInbound() -> MpInboundMapping? { mpEvents.takeInbound() }
  /// Mappings whose subflow sequence span the peer's TCP acknowledgment
  /// now fully covers, reported once each. The pipe feeds these to the
  /// scheduler's per-chunk subflow acknowledgment — the send plane's
  /// both-levels freeing rule depends on them. A standalone DATA_FIN
  /// rides a TCP FIN, which does consume one subflow sequence position;
  /// a DATA_FIN attached to payload consumes no additional TCP position.
  /// `each` is given the data sequence number of every such mapping, in
  /// order of subflow sequence.
  mutating func removeMultipathSubflowAcked(_ each: (UInt64) -> Void) {
    // Fully acknowledged entries never retransmit — the subflow owes
    // nothing more for those positions, so the table entry is dead
    // weight. Dropping it here is what bounds the table across a long
    // session.
    mpMappings.removeAcknowledged(through: una, each: each)
  }
  /// Override the data acknowledgment emitted in DSS: the session plane's
  /// reassembly position. Session mode only.
  mutating func overrideDataAck(_ value: UInt64) {
    if mpExternalMappings { mpDataAckOverride = value }
  }

  /// Data-plane counters for composition/tests: connection positions.
  public var multipathDataAckSent: UInt64 { mpRecvTip }
  public var multipathDataAcked: UInt64 { mpSendAcked }
  public var multipathPeerFinished: Bool { mpPeerFin }

  private var localTimestamp: UInt32? {
    timestampOffset.map { $0 &+ UInt32(truncatingIfNeeded: clock / 1_000_000) }
  }
  private var joinProofOwed: Bool {
    if case .proofOwed = joinConfirmation { return true }
    return false
  }
  private var joinCanSend: Bool {
    guard mpJoin != nil else { return true }
    if case .confirmed = joinConfirmation { return true }
    return false
  }
  private mutating func publish(
    _ seq: UInt32, _ flags: UInt8, _ bytes: TcpPayload, _ emit: (TcpEmission) -> Bool,
    omitFastOpen: Bool = false, joinProof: Bool = false, capableProof: Bool = false,
    segmentedChecksumSeed: Bool = false, reference: TcpReference? = nil
  ) -> Bool {
    let feedbackBefore = ecnRxBytes
    let initialProbeBefore = accEcnInitialSent
    let dataProbeBefore = accEcnDataProbePending
    let probeRangeBefore = accEcnProbeDataRange
    let segmentBytes = segmentedChecksumSeed ? max(0, outputLimit) : 0
    let partial = reference != nil && !path.checksumOffload && !segmentedChecksumSeed
    func hand(_ wire: PacketBytes) -> Bool {
      emit(
        TcpEmission(
          wire, segmentBytes: segmentBytes, reference: reference,
          referenceChecksumPartial: partial))
    }
    let emitted: Bool
    if flags == 18, let peer = crossed {
      // The answer to a crossed SYN is the one a listener gives.
      var room = TcpHeaderSpace()
      emitted = room.compose {
        peer.writeReply(
          path: path, sequence: seq, capacity: capacity, stamp: localTimestamp,
          accurate: accurate, mpResponder: mpPassive, mpJoinResponder: mpJoinPassive,
          omitFastOpen: true, omitAccEcn: true, to: &$0)
      } then: {
        hand($0)
      }
    } else {
      emitted = withSegmentRoom(path.headerLength(optionBytes: tcpOptionLimit) + bytes.count) {
        connection, raw in
        var writer = PacketWriter(raw)
        guard
          connection.writePacket(
            seq, flags, bytes, omitFastOpen: omitFastOpen, joinProof: joinProof,
            capableProof: capableProof, segmentedChecksumSeed: segmentedChecksumSeed,
            referencedBytes: reference?.count ?? 0, to: &writer)
        else { preconditionFailure() }
        return hand(writer.written)
      }
    }
    guard emitted else {
      // A frame declined by egress was never feedback. Keep the byte-counter
      // deltas pending so the next emitted ACK carries the most recent values.
      ecnRxBytes = feedbackBefore
      accEcnInitialSent = initialProbeBefore
      accEcnDataProbePending = dataProbeBefore
      accEcnProbeDataRange = probeRangeBefore
      return false
    }
    let payloadBytes = bytes.count + (reference?.count ?? 0)
    if payloadBytes > 0 || flags & 1 != 0,
      case .pending(let dsn, let subflowSequence) = mpInfiniteSend
    {
      let end = seq &+ UInt32(payloadBytes + (flags & 1 != 0 ? 1 : 0))
      mpInfiniteSend = .signaled(
        dsn: dsn, subflowSequence: subflowSequence, carrierEnd: end)
    }
    if flags & 16 != 0 {
      lastAckSent = rx.acknowledgement.next
      // Any successfully emitted ACK-carrying segment discharges a delayed
      // TCP acknowledgment by piggybacking it. This deliberately applies
      // only to the delayed state: special immediate control obligations
      // remain owned by their callers.
      if delayedAckPending {
        ackPending = false
        ackRetryPending = false
        clearDelayedAck()
      }
    }
    // RFC 9768 §3.2.2.1: the handshake encoding is owed once, on the first
    // pure ACK of the SYN/ACK. Later segments carry the live counter.
    if handshakeAcePending, flags & 0x3f == 16, payloadBytes == 0 { handshakeAcePending = false }
    if mpAckOwed,
      (flags & 0x3f == 16 && payloadBytes == 0) || hasFirstCapableData(seq: seq, data: bytes)
    {
      mpAckOwed = false
    }
    if joinProofOwed, flags & 0x3f == 16, payloadBytes == 0 {
      joinConfirmation = .awaiting(deadline: tcpLater(clock, rto), interval: rto, retries: 0)
    }
    return true
  }
  private mutating func start(
    _ flags: UInt8, _ bytes: TcpPayload, _ now: UInt64, _ emit: (TcpEmission) -> Bool,
    reference: TcpReference? = nil
  ) -> Bool {
    let firstCapable = hasFirstCapableData(seq: next, data: bytes)
    var flight = Flight(
      sequence: next, flags: flags, deadline: tcpLater(now, rto), first: now,
      lastSent: now, stamp: localTimestamp)
    flight.reference = reference
    flight.deliveredAtFirst = deliveredTotal
    flight.appLimited = output.isEmpty
    // The fixed record ring is transport backpressure: nothing is emitted
    // until its flight can certainly be recorded, keeping publication and
    // sequence commitment atomic. A first transmission that would bind a
    // new mapping probes the fixed mapping ring the same way: one record
    // per first-transmission flight, so it is never fuller than the flight
    // ring this emission already probed, and no room is ordinary
    // backpressure rather than a committed sequence number.
    let bindsMapping =
      mpSendIdsn != 0 && (!bytes.isEmpty || reference != nil || flags & 1 != 0)
      && flags & 2 == 0 && mpMappings.mapping(startingAt: next) == nil
    guard flights.canAppend(flight, payloadBytes: bytes.count),
      !bindsMapping || !mpMappings.isFull,
      publish(next, flags, bytes, emit, reference: reference)
    else { return false }
    precondition(flights.append(flight, payload: bytes))
    if bindsMapping {
      let bound = mpMappings.append(
        MpSubflowMapping(
          ssn: next, dsn: mpDsn(forSubflowSeq: next) ?? 0,
          length: UInt32(bytes.count + (reference?.count ?? 0) + (flags & 1 != 0 ? 1 : 0)),
          fin: flags & 1 != 0))
      // The flight starts at `next`, where the last mapping ended, and the
      // ring's room was probed.
      precondition(bound)
    }
    next = next &+ UInt32(bytes.count + (reference?.count ?? 0) + (flags & 3 != 0 ? 1 : 0))
    ackPending = firstCapable
    if !ackPending {
      ackRetryPending = false
      clearDelayedAck()
    }
    return true
  }
  @_disfavoredOverload
  public mutating func connect(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    connect(
      at: now, fastOpen: .disabled, data: PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)),
      emit: emit)
  }
  /// Active open. Fast Open data is bounded by the conservative pre-MSS RFC
  /// limit and is sequence-space committed even if a SYN retransmission omits
  /// it. If the SYN/ACK does not cumulatively acknowledge it, the suffix is
  /// retransmitted as ordinary data in the first post-handshake segment.
  public mutating func connect(
    at now: UInt64, fastOpen startKind: TcpFastOpenStart, data: PacketBytes,
    emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard state == .idle, mpJoin == nil || data.isEmpty else { return false }
    let limit = path.ip == 20 ? 536 : 1220
    guard data.count <= limit else { return false }
    switch startKind {
    case .disabled, .requestCookie:
      guard data.isEmpty else { return false }
    case .cookie: break
    }
    // A cookie that cannot be sent, or options that do not fit the SYN
    // with it, refuse the open.
    fastOpenStart = startKind
    guard synOptionsFit else {
      fastOpenStart = .disabled
      return false
    }
    guard data.count <= sendBufferLimit else { return false }
    fastOpenDataBytes = data.count
    guard stamp(now), start(2, TcpPayload(data), now, emit) else {
      fastOpenStart = .disabled
      fastOpenDataBytes = 0
      return false
    }
    bytesSent += UInt64(data.count)
    state = .synSent
    return true
  }
  /// Publish one first-transmission TSO superframe while retaining ordinary
  /// MSS-sized flight records underneath it. This split is the core offload
  /// contract: the device may emit many wire segments, but acknowledgment,
  /// SACK, RACK, congestion accounting and retransmission continue to see the
  /// same per-segment sequence ranges they would have seen without TSO.
  /// Publication is atomic at the transport boundary — if egress refuses the
  /// superframe no flight or sequence state advances.
  private mutating func startTsoBatch(
    _ bytes: TcpPayload, reference: TcpReference? = nil, at now: UInt64, emit: (TcpEmission) -> Bool
  ) -> Bool {
    let segment = outputLimit
    let total = bytes.count + (reference?.count ?? 0)
    guard tcpSegmentationActive, segment > 0, total > segment,
      total <= tcpSegmentationPayloadLimit
    else { return false }
    let records = (total + segment - 1) / segment
    // One superframe commits one MSS-granular flight per segment beneath it.
    // All must fit before publication: the ring's fixed capacity is
    // backpressure, never a partially committed batch.
    guard records <= flights.recordsAvailable,
      reference != nil || total <= flights.byteCapacity - flights.ownedBytes,
      publish(next, 0x18, bytes, emit, segmentedChecksumSeed: true, reference: reference)
    else { return false }
    var offset = 0
    while offset < total {
      let count = min(segment, total - offset)
      var flight = Flight(
        sequence: next &+ UInt32(offset),
        flags: 0x18, deadline: tcpLater(now, rto), first: now, lastSent: now,
        stamp: localTimestamp)
      flight.reference = reference?.dropFirst(offset).prefix(count)
      flight.deliveredAtFirst = deliveredTotal
      flight.appLimited = offset + count == total
      let committed = flights.append(
        flight, payload: reference == nil ? bytes.slice(offset, count) ?? TcpPayload() : TcpPayload())
      precondition(committed)
      offset += count
    }
    next = next &+ UInt32(total)
    // The superframe carries the current cumulative ACK in every emitted
    // wire segment, so it discharges the same acknowledgment obligation as
    // an ordinary data segment.
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    return true
  }

  /// Return the accepted prefix length. It is retained until cumulatively ACKed.
  public mutating func write(_ bytes: PacketBytes, at now: UInt64, emit: (TcpEmission) -> Bool)
    -> Int
  {
    guard joinCanSend, !mpJoinRejectPending, !multipathProtocolResetPending, emptyCloseProof == nil,
      !writeShut, output.isEmpty,
      outputStateAllowed,
      deferred == nil, !retransmitNeeded, stamp(now)
    else { return 0 }
    let payload = tcpSegmentationActive ? tcpSegmentationPayloadLimit : outputLimit
    if peerWindow == 0, payload > 0, sendBufferRemaining > 0, bytes.count > 0 {
      deferred = .byte(bytes[0])
      updatePersist(now)
      bytesSent += 1
      return 1
    }
    let offered = min(payload, min(bytes.count, sendBufferRemaining))
    let usable = usablePeerWindowBytes
    var permitted = senderSwsWindowPermits(queued: offered, usable: usable)
    if !permitted, offered > 0, usable > 0 {
      if let deadline = senderSwsExactOverrideDeadline, now >= deadline {
        permitted = true
      } else if senderSwsExactOverrideDeadline == nil {
        senderSwsExactOverrideDeadline = tcpLater(now, tcpSenderSwsOverrideNanos)
      }
    }
    let swsPermitted = permitted ? offered : 0
    // A superframe needs one fixed flight record for each MSS-sized
    // range beneath it. Emit the largest prefix the records can commit
    // rather than refusing useful transmission or committing partially.
    let n = flightRecordEmission(
      nagleEmission(min(sendAllowance, swsPermitted)), segment: outputLimit)
    guard n > 0 else { return 0 }
    if tcpSegmentationActive, n > outputLimit {
      guard let head = bytes.slice(0, n), startTsoBatch(TcpPayload(head), at: now, emit: emit)
      else { return 0 }
      senderSwsExactOverrideDeadline = nil
      bytesSent += UInt64(n)
      return n
    }
    guard let head = bytes.slice(0, n), start(0x18, TcpPayload(head), now, emit) else { return 0 }
    senderSwsExactOverrideDeadline = nil
    bytesSent += UInt64(n)
    return n
  }

  /// Endpoint-facing buffered write. Acceptance means the kernel owns the
  /// prefix independent of immediate wire emission; RFC 9293 small-segment
  /// avoidance may hold it in `output` behind unacknowledged payload. This
  /// is deliberately separate from `write`, whose exact one-shot emission
  /// contract MPTCP uses to preserve DSS mapping boundaries.
  public mutating func writeBuffered(
    _ bytes: PacketBytes, at now: UInt64, drain: Bool = true, emit: (TcpEmission) -> Bool
  ) -> Int {
    // Session subflows assign DSS mappings to the exact sequence span a
    // one-shot write publishes. They must never mix with arbitrarily
    // resegmented buffered output. A negotiation that already fell back to
    // plain TCP has no such boundary and uses the ordinary buffered path.
    if mpJoin != nil || mpJoinPassive != nil || mpExternalMappings || mpSendIdsn != 0
      || (multipathOutcome != nil && multipathOutcome != .fallback)
    {
      return write(bytes, at: now, emit: emit)
    }
    guard outputStateAllowed, !writeShut, stamp(now) else { return 0 }
    let n = min(bytes.count, outputRoom)
    guard n > 0, let head = bytes.slice(0, n) else { return 0 }
    enqueueOutput(head, flags: 0, at: now)
    if drain { _ = drainOutput(at: now, emit: emit) }
    return n
  }

  @_disfavoredOverload
  public mutating func finish(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    if !output.isEmpty {
      corkUntil = nil
      return false
    }
    guard joinCanSend, !mpJoinRejectPending, !multipathProtocolResetPending,
      state == .established || state == .closeWait,
      deferred == nil, stamp(now)
    else { return false }
    if needsInitialCapableData {
      if emptyCloseProof == nil {
        emptyCloseProof = EmptyCloseProof(
          started: now, deadline: now, interval: rto, retries: 0, probePending: false)
      }
      return false
    }
    if peerWindow == 0 {
      deferred = .fin
      updatePersist(now)
    } else if !start(17, TcpPayload(), now, emit) {
      return false
    }
    state = state == .established ? .finWait1 : .lastAck
    return true
  }
  mutating func shutdown(_ how: StreamShutdown) {
    if how != .write {
      readShut = true
      discardShutInput()
    }
    if how != .read {
      writeShut = true
      corkUntil = nil
    }
  }
  private mutating func discardShutInput() {
    if rx.read(upTo: rx.readable, view: { _ in true }) > 0 { acknowledgeImmediately() }
    fastOpenReceiveRemaining = 0
  }
  /// Hand up to `upTo` in-order bytes to `copy` where they lie, in at most
  /// two pieces, and take each piece it accepts.
  @_disfavoredOverload
  public mutating func read(upTo: Int, copy: (PacketBytes) -> Bool) -> Int {
    guard state != .reset, state != .timedOut else { return 0 }
    let n = rx.read(upTo: upTo, view: copy)
    fastOpenReceiveRemaining = max(0, fastOpenReceiveRemaining - n)
    if n > 0 && !rx.acknowledgement.finished { acknowledgeImmediately() }
    bytesReceived += UInt64(n)
    return n
  }
  private mutating func sample(_ elapsed: UInt64) {
    let r = min(elapsed, 60_000_000_000)
    if minRtt == 0 || r < minRtt { minRtt = r }
    if let s = srtt {
      rttvar = (3 * rttvar + (r > s ? r - s : s - r)) / 4
      srtt = (7 * s + r) / 8
    } else {
      srtt = r
      rttvar = r / 2
    }
    rto = min(60_000_000_000, max(1_000_000_000, srtt! + max(1_000_000, 4 * rttvar)))
  }
  private mutating func timeWait(_ now: UInt64) {
    state = .timeWait
    expires = tcpLater(now, 120_000_000_000)
  }
  private mutating func acknowledged(_ f: Flight, _ echo: UInt32?, _ now: UInt64) {
    guard !f.probed else { return }
    if recent != nil {
      if let stamp = f.stamp, echo == stamp, now - f.first < 2_073_600_000_000_000 {
        sample(now - f.lastSent)
      }
    } else if f.retries == 0 {
      sample(now - f.first)
    }
  }
  private mutating func establish(
    _ p: TcpArrival, una acknowledged: UInt32? = nil,
    retainedFlight: Flight? = nil,
    fastOpenDelivered: Int = 0, preserveFlightsForAcknowledgment: Bool = false
  ) {
    if let f = flights.first, f.retries > 0 { rto = max(rto, 3_000_000_000) }
    armMultipath()
    wl1 = p.sequence
    wl2 = p.ack
    if !preserveFlightsForAcknowledgment {
      una = acknowledged ?? next
      if let retainedFlight, flights.count == 1 {
        // The SYN is the only flight of an open in progress. The data the
        // peer did not take stays where the flight holds it: the taken
        // prefix is dropped and the flight restated as ordinary data.
        flights.trimFirst(fastOpenDelivered)
        flights[0] = retainedFlight
        retransmitNeeded = true
      } else {
        flights.removeAll()
      }
    }
    deliveredTotal &+= UInt64(fastOpenDelivered)
    crossed = nil
    state = .established
    ackPending = p.flags & 2 != 0
    recordPeerActivity(clock)
  }
  private mutating func recordPeerActivity(_ now: UInt64) {
    lastInput = now
    peerActivityGeneration &+= 1
    keepaliveUnanswered = 0
    keepaliveProbeDue = nil
  }
  /// Process one already checksum-validated segment. ACK output is scheduled
  /// through pump; a full transmit ring never loses the obligation to ACK.
  @_disfavoredOverload
  public mutating func input(_ p: TcpArrival, at now: UInt64, admit: (TcpArrival) -> Bool) -> Bool {
    guard path.matches(p.segment), state != .idle, state != .closed, state != .timedOut, state != .reset,
      admit(p), stamp(now)
    else { return false }
    if state == .synSent {
      let ack = p.flags & 16 != 0
      let ackAdvance = delta(p.ack, una)
      // Fast Open permits the SYN/ACK to acknowledge the SYN alone, a
      // prefix of SYN data, or the whole data flight. Sequence wrap uses
      // the same signed delta arithmetic as established ACK processing.
      guard !ack || (ackAdvance >= 1 && ackAdvance <= delta(next, una))
      else { return false }
      if p.flags & 4 != 0 {
        guard ack else { return false }
        abort()
        return true
      }
      guard p.flags & 0x3f == (ack ? 18 : 2), p.payload.isEmpty, let f = flights.first,
        rx.reform(
          next: p.sequence &+ 1, capacity: p.options.scale == nil ? min(capacity, 65535) : capacity,
          sackNegotiated: p.options.sackPermitted,
          swsMss: min(Int(p.options.mss ?? UInt16(path.ip == 20 ? 536 : 1220)), path.mss))
      else { return false }
      mpRecvBase = p.sequence &+ 1
      peerMss = Int(p.options.mss ?? (path.ip == 20 ? 536 : 1220))
      peerWindow = Int(p.window)
      maxPeerWindow = peerWindow
      if let shift = p.options.scale {
        receiveShift = offeredShift
        sendShift = shift
      }
      if timestampOffset != nil {
        recent = p.options.timestamp
        recentAt = now
      }
      lastAckSent = p.sequence
      if ack {
        if multipath != nil {
          multipath?.receiveSynAck(option: p.multipath(0))
          if multipath?.ackOptionOwed == true { mpAckOwed = true }
        }
        if mpJoin != nil {
          mpJoin?.receiveSynAck(option: p.multipath(1))
          if mpJoin?.ackOptionOwed == true { joinConfirmation = .proofOwed }
          if mpJoin?.outcome == .failed { mpJoinRejectPending = true }
        }
        if let echo = p.options.timestampEcho { latestTimestampEcho = echo }
        acknowledged(f, p.options.timestampEcho, now)
        var retained: Flight?
        var fastOpenDelivered = 0
        if f.flags & 2 != 0 {
          let dataStart = f.sequence &+ 1
          fastOpenDelivered = max(0, min(f.ownedBytes, delta(p.ack, dataStart)))
          fastOpenAcceptedBytes = fastOpenDelivered
          mpSendBase = mpSendBase &+ UInt32(fastOpenDelivered)
          if fastOpenDelivered < f.ownedBytes {
            var g = f
            g.sequence = p.ack
            g.flags = 0x18
            g.deadline = tcpLater(now, rto)
            g.lost = false
            g.sacked = false
            g.fastOpenContinuation = true
            retained = g
          }
        }
        fastOpenCookieReceived = p.fastOpenCookie.flatMap { TcpOptionBytes($0) }
        // RFC 9768 Table 2: the SYN/ACK's three flags decide the feedback
        // mode for both half-connections. CE on the SYN/ACK itself counts
        // once; the pure ACK of it owes the Table 3 handshake encoding.
        if prague != nil {
          let synAckAce = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
          if case .accurate = AccEcnNegotiation.clientMode(synAckAce: synAckAce) {
            accurate = true
            accEcnDataProbePending = true
            validateInitialAccEcnOption(p.options.accEcn)
            synAckMark = p.ecn
            if p.ecn == .ce { ecnRx.ceSynAck() }
            handshakeAcePending = true
          }
        }
        establish(
          p, una: p.ack, retainedFlight: retained, fastOpenDelivered: fastOpenDelivered)
      } else {
        crossed = TcpPeerSyn(p)
        state = .synReceived
      }
      return true
    }
    if state == .synReceived {
      guard let peer = crossed, let f = flights.first else { return false }
      let seq = peer.sequence &+ 1 &+ UInt32(peer.fastOpenAcceptedBytes)
      if p.flags & 4 != 0 {
        guard p.sequence == seq, p.flags & 16 == 0 || p.ack == next else { return false }
        abort()
        return true
      }
      if p.flags & 0x3f == 2 {
        // Keep the original deadline and receive state on a duplicate SYN.
        return p.sequence == peer.sequence && p.payload.isEmpty
      }
      guard p.flags & 16 != 0 else { return false }
      if let ts = recent {
        guard let stamp = p.options.timestamp, delta(stamp, ts) >= 0 else { return false }
      }
      if p.flags & 2 != 0 {
        guard p.flags & 0x3f == 18, p.sequence == peer.sequence, p.payload.isEmpty else {
          return false
        }
        peerWindow = Int(p.window)  // SYN windows never use the scale factor.
        maxPeerWindow = max(maxPeerWindow, peerWindow)
        if recent != nil {
          recent = p.options.timestamp
          recentAt = now
        }
        establish(p)
        return true
      }
      let earlyResponseInFlight = fastOpenServerDataAllowed && next != mpSendBase
      let ackAdvance = delta(p.ack, una)
      let maximumAckAdvance = earlyResponseInFlight ? delta(next, una) : 1
      guard f.flags == 18, p.flags & 0x10 == 0x10, p.sequence == seq,
        ackAdvance >= 1, ackAdvance <= maximumAckAdvance,
        p.payload.count + (p.flags & 1 != 0 ? 1 : 0) <= min(capacity, 65535)
      else { return false }
      if mpPassive != nil {
        mpPassive?.receiveAck(option: p.multipath(0))
      }
      if mpJoinPassive != nil {
        mpJoinPassive?.receiveAck(option: p.multipath(1))
        if mpJoinPassive?.outcome == .failed {
          abort()
          return true
        }
      }
      // The peer may have established on our SYN-ACK. Its final ACK can
      // carry data and FIN; process those below in synchronized state.
      // Preserve the SYN/ACK and any early Fast Open response flights so
      // ordinary established-state ACK processing below settles exactly the
      // cumulative range the final ACK names. RFC 7413 permits that ACK to
      // acknowledge only the SYN even when response data is already owed.
      establish(p, preserveFlightsForAcknowledgment: earlyResponseInFlight)
      armPassiveMultipath()
      if mpJoinPassive?.outcome == .joined {
        joinReplyPending = true
        acknowledgeImmediately()
      }
    }
    let rc = rx.acknowledgement
    let offset = delta(p.sequence, rc.next)
    let len = p.payload.count + (p.flags & 1 != 0 ? 1 : 0) + (p.flags & 2 != 0 ? 1 : 0)
    if let last = recent, p.flags & 4 == 0 {
      // Negotiated TSopt is mandatory on non-RST segments; a missing one
      // is silently discarded. PAWS rejects are ACKed without moving state.
      guard let timestamp = p.options.timestamp else { return true }
      if delta(timestamp, last) < 0, now - recentAt < 2_073_600_000_000_000 {
        acknowledgeImmediately()
        return true
      }
    }
    let acceptable =
      len == 0
      ? offset == 0 || (offset > 0 && offset < Int(rc.window))
      : rc.window > 0 && offset < Int(rc.window) && offset + len > 0
    if state == .timeWait {
      if p.flags & 4 != 0 {
        // TIME-WAIT is a synchronized state, so RFC 9293's reset receive
        // action still applies under RFC 5961 validation: only the exact
        // receive edge tears the incarnation down, other in-window probes
        // challenge, and out-of-window noise is silent. This must run
        // before the TIME-WAIT fast path below, which otherwise consumes
        // every segment while only looking for a retransmitted FIN.
        if offset == 0 {
          abort()
        } else if acceptable {
          acknowledgeChallenge(at: now)
        }
        return true
      }
      if p.flags & 0x17 == 17, p.sequence &+ UInt32(len) == rc.next {
        timeWait(now)
        acknowledgeImmediately()
      }
      return true
    }
    if !acceptable {
      if p.flags & 4 == 0 {
        // RFC 5961's SYN challenge applies irrespective of sequence number;
        // an out-of-window RST is silent instead of becoming a presence oracle.
        if p.flags & 2 != 0 { acknowledgeChallenge(at: now) } else { acknowledgeImmediately() }
      }
      return true
    }
    if p.flags & 4 != 0 {
      if offset == 0 {
        if mpSendIdsn != 0 {
          var index = 0
          while index < p.options.multipathCount {
            let subtype = p.options.multipathOption(index).subtype
            let body = p.multipathBody(index)
            if subtype == 6, MpFail.decode(body) != nil {
              mpEvents.appendControl(subtype: 6, body: body)
            } else if subtype == 7, MpFastClose.decode(body) != nil {
              mpEvents.appendControl(subtype: 7, body: body)
            } else if subtype == 8, let rst = MpTcpRst.decode(body) {
              mpEvents.append(MpSubflowReset(transient: rst.transient, reason: rst.reason))
            }
            index += 1
          }
        }
        abort()
      } else {
        acknowledgeChallenge(at: now)
      }
      return true
    }
    if p.flags & 2 != 0 {
      acknowledgeChallenge(at: now)
      return true
    }
    // URG is not masked: in-stream composition semantics (RFC 9293 urgent
    // processing with no out-of-band surface) treat urgent-marked bytes as
    // ordinary sequence space; the pointer itself is advisory-only and the
    // wire codec does not even surface it.
    guard p.flags & 0x10 == 0x10 else { return false }
    if joinProofOwed || mpJoinRejectPending || multipathProtocolResetPending { return true }
    // RFC 9768 §3.2: every CE-marked Acceptable segment counts, control
    // packets and retransmissions included. SYN-bearing segments returned
    // above, so everything reaching here is countable.
    if accurate {
      ecnRxBytes.data(p.ecn, bytes: len)
      if p.ecn == .ce { ecnRx.cePacket() }
    }
    let advance = delta(p.ack, una)
    if advance > Int(unacknowledged) || advance < -maxPeerWindow {
      acknowledgeImmediately()
      return true
    }
    if let probe = accEcnProbeDataRange, delta(p.ack, probe.end) >= 0 {
      accEcnProbeDataRange = nil
    }
    var newlyAckedTime = false
    if let echo = p.options.timestampEcho {
      if let latest = latestTimestampEcho {
        newlyAckedTime = delta(echo, latest) > 0
      } else {
        newlyAckedTime = true
      }
      if newlyAckedTime { latestTimestampEcho = echo }
    }
    // Decode byte-counter feedback once per non-superseded ACK. Presence of
    // ECEB is exact byte feedback (including an exact zero); absent fields
    // leave the ACE estimator as fallback.
    var accByteDecode: (e0Bytes: UInt64?, ceBytes: UInt64?, e1Bytes: UInt64?)?
    if accurate, !accEcnOptionsIgnored, let option = p.options.accEcn {
      accByteDecode = ecnTxBytes.decode(
        option, newlyAckedBytes: max(0, advance), newlyAckedTime: newlyAckedTime)
    }
    recordPeerActivity(now)
    if case .awaiting = joinConfirmation, p.ack == next {
      joinConfirmation = .confirmed
      // Composition must attach the subflow before consuming session data.
      if len > 0 {
        acknowledgeImmediately()
        return true
      }
    }
    if let responder = mpJoinPassive, responder.outcome == .joined,
      responder.verifiesAck(option: p.multipath(1))
    {
      joinReplyPending = true
      acknowledgeImmediately()
    }
    if advance >= 0, delta(p.sequence, wl1) > 0 || (p.sequence == wl1 && delta(p.ack, wl2) >= 0) {
      peerWindow = Int(p.window) << sendShift
      persist?.unanswered = 0
      maxPeerWindow = max(maxPeerWindow, peerWindow)
      wl1 = p.sequence
      wl2 = p.ack
    }
    if recent != nil, let stamp = p.options.timestamp, delta(p.sequence, lastAckSent) <= 0 {
      recent = stamp
      recentAt = now
    }
    mpSegmentRejected = false
    let infiniteReceiveBefore = rx.acknowledgement.next
    let infiniteFinishedBefore = rx.acknowledgement.finished
    // DSS parsing must remain live after a checksum failure: the infinite
    // fallback mapping is precisely the wire signal that can restore linear
    // sequence truth. Finite mappings stay poisoned inside inputDss.
    inputDss(p)
    if multipathProtocolResetPending { return true }
    if mpSegmentRejected { acknowledgeImmediately(); return true }
    // Fallback detection facts (RFC 8684 §3.7): an acknowledgment of new
    // data that carried no DSS is evidence of a middlebox stripping
    // options — but only the session composition can judge, so the facts
    // surface raw.
    if mpSendIdsn != 0, advance > 0 {
      var hasDataAck = false
      var index = 0
      while index < p.options.multipathCount, !hasDataAck {
        hasDataAck =
          p.options.multipathOption(index).subtype == 2
          && DssOption.decode(p.multipathBody(index), checksumNegotiated: mpChecksum)?.dataAck
            != nil
        index += 1
      }
      mpEvents.append(MpAcknowledgmentFact(hasDataAck: hasDataAck, forData: true))
    }
    if advance == 0, len == 0, p.ack == una, una != next, !flights.isEmpty, peerWindow > 0 {
      // RFC 5681 duplicate acknowledgment. The third one fast-retransmits
      // the oldest outstanding flight at the next pump and opens recovery.
      // Zero-window replies are persist-probe answers, not loss evidence:
      // the persist timer owns retransmission while the window is closed.
      dupAcks += 1
      if dupAcks == 3, recoveryPoint == 0 {
        if prague != nil {
          prague?.onLoss()
        } else if bbr == nil {
          cubic.congestion(now: now)
        }
        recoveryPoint = next
        retransmitNeeded = true
      }
    }
    // RFC 9768 Table 4: the handshake-completing ACK never advances una —
    // establish() already accounts the SYN — so this inference cannot live
    // inside the advance-positive branch. It fires exactly once, on the
    // first ACK the established connection validates; anything but a pure
    // ACK is undecodable and conservatively drops the inference.
    if accurate, expectHandshakeAce {
      expectHandshakeAce = false
      validateInitialAccEcnOption(p.options.accEcn)
      if len == 0, p.options.sackCount == 0 {
        let ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
        if case .some(.ce) = ecnTx.serverHandshake(ace: ace) {
          pendingCeBytes = Int64(max(1, effectiveMss))
        }
      }
    }
    if advance > 0 {
      if recoveryPoint != 0, delta(p.ack, recoveryPoint) > 0 {
        recoveryPoint = 0
        dupAcks = 0
        cubic.resume(now: now)
      }
      if recoveryPoint == 0 {
        // Growth credit in scaled segments for the newly acknowledged bytes.
        let mss = max(1, effectiveMss - (recent == nil ? 0 : 12))
        if prague != nil {
          // RFC 9768 §3.2.2.2: decode the ACE delta once per non-superseded
          // ACK. `newlyAckedTime` is the strict advance of the highest echoed
          // send timestamp, the RFC's freshness tie-break when bytes do not advance.
          var ceBytes = pendingCeBytes
          pendingCeBytes = 0
          var aceMarks: Int?
          if accurate {
            let ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
            aceMarks = ecnTx.decode(
              ace: ace, newlyAckedBytes: advance, newlyAckedTime: newlyAckedTime, mss: mss)
          }
          if let byteDelta = accByteDecode, let exact = byteDelta.ceBytes {
            ceBytes += Int64(exact)
            if exact > 0, aceMarks == .some(0) { ecnCapableSendingDisabled = true }
          } else if let delta = aceMarks {
            ceBytes += Int64(delta) * Int64(mss)
          }
          let roundEnd = delta(p.ack, roundSeq) >= 0
          if roundEnd { roundSeq = next }
          prague?.onAck(
            ackedBytes: Int64(advance), ceBytes: ceBytes, mss: Int64(mss),
            srtt: (srtt ?? 1_000_000_000) / 1_000_000, roundEnd: roundEnd)
        } else if bbr == nil {
          cubic.acknowledge(
            scaledAcked: UInt64(advance) * CubicControl.scale / UInt64(mss),
            rtt: srtt ?? 1_000_000_000, now: now)
        }
        dupAcks = 0
      }
    }
    // RFC 9768 Appendix A: a duplicate ACK is not superseded when its
    // timestamp echo proves that it answers newly received forward data.
    // Decode its ACE feedback without crediting cumulative bytes a second
    // time. Loss recovery suppresses duplicate-ACK retransmission accounting,
    // not AccECN decoding: RFC 9768 has no recovery exemption.
    if prague != nil, advance <= 0, accurate, newlyAckedTime {
      let mss = max(1, effectiveMss - (recent == nil ? 0 : 12))
      let ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
      let marks = ecnTx.decode(
        ace: ace, newlyAckedBytes: 0, newlyAckedTime: true, mss: mss)
      if let byteDelta = accByteDecode, let exact = byteDelta.ceBytes {
        if exact > 0, marks == .some(0) { ecnCapableSendingDisabled = true }
        if exact > 0 {
          prague?.onAck(
            ackedBytes: 0, ceBytes: Int64(exact), mss: Int64(mss),
            srtt: (srtt ?? 1_000_000_000) / 1_000_000, roundEnd: false)
        }
      } else if let marks, marks > 0 {
        prague?.onAck(
          ackedBytes: 0, ceBytes: Int64(marks) * Int64(mss), mss: Int64(mss),
          srtt: (srtt ?? 1_000_000_000) / 1_000_000, roundEnd: false)
      }
    }
    if advance > 0, !flights.isEmpty {
      una = p.ack
      if case .signaled(_, _, let carrierEnd) = mpInfiniteSend, delta(una, carrierEnd) >= 0 {
        mpInfiniteSend = .active
      }
      var finAcked = false
      while let f = flights.first {
        let end = f.sequence &+ UInt32(f.length)
        if delta(end, una) <= 0 {
          acknowledged(f, p.options.timestampEcho, now)
          rackDeliver(f)
          if f.flags & 1 != 0 { finAcked = true }
          // BBRv3: sequence space confirmed delivered, counted once — a
          // flight SACK already marked is not counted again here.
          if !f.sacked { deliveredTotal &+= UInt64(f.length) }
          recordDelivery(f, now: now)
          flights.removeFirst()
          if let range = f.reference { referenceAcknowledged(range.source, bytes: range.count) }
        } else {
          let trim = delta(una, f.sequence)
          if trim > 0 {
            var g = f
            if let range = g.reference {
              referenceAcknowledged(range.source, bytes: min(trim, range.count))
            }
            flights.trimFirst(min(trim, f.payloadBytes))
            g.sequence = una
            g.deadline = tcpLater(now, rto)
            if !g.sacked {
              deliveredTotal &+= UInt64(trim)
              g.deliveredAtFirst &+= UInt64(trim)
            }
            flights[0] = g
          }
          break
        }
      }
      if finAcked {
        if state == .finWait1 {
          state = .finWait2
        } else if state == .closing {
          timeWait(now)
        } else if state == .lastAck {
          state = .closed
          persist = nil
          ackPending = false
          return true
        }
      }
    }
    if p.options.sackCount > 0, !flights.isEmpty {
      // RFC 8985 step 1: SACK blocks are deliveries. First block is the
      // most recent; all of them mark sequence space proven received.
      // Strict interior overlap: a block marks the flights it covers some
      // of, found by sequence number; the flights it does not reach are
      // not read.
      var delivered: UInt64 = 0
      var deliveredEnd = rackDelivered
      var advanced = rackAdvanced
      var newest: Flight?
      var index = 0
      while index < p.options.sackCount {
        let block = p.options.sack(index)
        flights.acknowledgeSelectively(left: block.left, right: block.right) { f in
          delivered &+= UInt64(f.length)
          Self.rackDeliver(f, delivered: &deliveredEnd, advanced: &advanced)
          newest = f
        }
        index += 1
      }
      deliveredTotal &+= delivered
      rackDelivered = deliveredEnd
      rackAdvanced = advanced
      if let newest { recordDelivery(newest, now: now) }
    }
    rackScan(now)
    if advance > 0 {
      // TLP: quiet spells end here; the probe timeout rearms against the
      // next silence. RFC 8985 PTO is max(2 x SRTT, 10 ms) and must stay
      // below the retransmission timeout.
      if !flights.isEmpty {
        let base = srtt ?? rto / 2
        probeDeadline = tcpLater(now, max(10_000_000, min(2 * base, rto)))
      } else {
        probeDeadline = nil
      }
    }
    updatePersist(now)
    if len > 0 {
      let receiveNextBefore = rx.acknowledgement.next
      if !mpChecksumFailed {
        _ = rx.receive(sequence: p.sequence, flags: p.flags, payload: p.payload)
        completeSpanningInbound()
        appendInfiniteInboundContiguous(
          before: infiniteReceiveBefore, finishedBefore: infiniteFinishedBefore)
        if readShut { discardShutInput() }
      }
      let advancedReceiveEdge = delta(rx.acknowledgement.next, receiveNextBefore) > 0
      if rx.acknowledgement.finished || p.flags & 1 != 0 || offset != 0 || mpChecksumFailed
        || (!p.payload.isEmpty && !advancedReceiveEdge)
      {
        // Holes, FIN/control input, checksum failure and in-order duplicates
        // are feedback the sender uses immediately; none may wait behind the
        // delayed-ACK timer.
        acknowledgeImmediately()
      } else if !p.payload.isEmpty {
        acknowledgeDelayedSegment(at: now, segments: p.coalescedSegments)
      }
      if rx.acknowledgement.finished {
        if state == .established {
          state = .closeWait
        } else if state == .finWait1 {
          state = .closing
        } else if state == .finWait2 {
          timeWait(now)
        }
      }
    }
    if var model = bbr {
      // Round trips are counted in the acknowledgment stream: an ACK for
      // data sent after the round began ends it.
      if advance > 0, delta(p.ack, roundSeq) >= 0 {
        roundSeq = next
        model.endRound(now: now)
      }
      if let (flight, _) = sampleDelivery {
        sampleDelivery = nil
        let interval = now > flight.first ? now - flight.first : 0
        let delivered = deliveredTotal &- flight.deliveredAtFirst
        // Scaled bytes/second in overflow-safe integer order: millisecond
        // resolution is fine for a control law whose RTTs are milliseconds.
        let scaledBandwidth: UInt64 =
          interval > 0 && delivered > 0
          ? delivered * BbrControl.scale * 1_000_000 / max(1, interval / 1_000_000)
          : 0
        let lost = newlyLost
        newlyLost = 0
        model.acknowledge(
          BbrControl.Sample(
            scaledBandwidth: scaledBandwidth, deliveredBytes: delivered,
            lostBytes: lost, inflightBytes: UInt64(max(0, congestionInflight)),
            rtt: srtt ?? max(1, interval), appLimited: flight.appLimited, now: now))
      } else if newlyLost > 0 {
        // Loss-only acknowledgment: the model still needs the signal.
        model.acknowledge(
          BbrControl.Sample(
            scaledBandwidth: 0, deliveredBytes: 0, lostBytes: newlyLost,
            inflightBytes: UInt64(max(0, congestionInflight)),
            rtt: srtt ?? 1_000_000, appLimited: false, now: now))
        newlyLost = 0
      }
      bbr = model
    }
    return true
  }
  /// RFC 8985 step 2: record the newest delivery. Retransmitted deliveries
  /// carry their latest send time so reordering comparisons stay ordered.
  /// BBRv3: remember the newest delivery of this acknowledgment so the
  /// input tail can build one rate sample per ACK. Cheap overwrite — the
  /// newest stamp carries the best information.
  private mutating func recordDelivery(_ f: Flight, now: UInt64) {
    guard bbr != nil else { return }
    sampleDelivery = (f, now)
  }

  private mutating func rackDeliver(_ f: Flight) {
    Self.rackDeliver(f, delivered: &rackDelivered, advanced: &rackAdvanced)
  }
  private static func rackDeliver(_ f: Flight, delivered: inout UInt32, advanced: inout UInt64) {
    let end = f.sequence &+ UInt32(f.length)
    if delta(end, delivered) > 0 {
      delivered = end
      advanced = f.lastSent
    } else if end == delivered, f.lastSent > advanced {
      advanced = f.lastSent
    }
  }
  /// RFC 8985 step 3-4: a flight is lost when a flight sent after it has
  /// been delivered and it has now been outstanding longer than the
  /// reordering window. The window is a quarter of the minimum RTT. Entry
  /// into recovery is one congestion response per episode, as with fast
  /// retransmit.
  private mutating func rackScan(_ now: UInt64) {
    guard minRtt > 0, !flights.isEmpty else { return }
    let reoWnd = minRtt / 4
    // RFC 8985 step 3 ordering: strictly earlier transmission, or the
    // same transmission instant with strictly earlier sequence space.
    // Batched sends share a timestamp and stay distinguishable. The
    // flights are kept in send order, so only those sent no later than
    // the delivered one are read.
    let lost = flights.markLost(
      sentBefore: rackAdvanced, deliveredEnd: rackDelivered, now: now, window: reoWnd)
    guard lost > 0 else { return }
    newlyLost &+= UInt64(lost)
    if recoveryPoint == 0 {
      if prague != nil {
        prague?.onLoss()
      } else if bbr == nil {
        cubic.congestion(now: now)
      }
      recoveryPoint = next
    }
  }
  // Keep the timer independent of loss recovery. A responsive receiver may
  // keep its window closed indefinitely. Its replies do not restart the clock.
  private mutating func updatePersist(_ now: UInt64) {
    if peerWindow == 0 && (!flights.isEmpty || deferred != nil) {
      if persist == nil { persist = PersistTimer(deadline: tcpLater(now, rto), interval: rto) }
    } else {
      if persist != nil, peerWindow > 0, flights.first?.probed == true {
        flights[0].deadline = now
        flights[0].retries = 0
      }
      persist = nil
    }
  }
  private mutating func sendDeferred(_ now: UInt64, _ emit: (TcpEmission) -> Bool) -> Bool {
    guard let d = deferred else { return false }
    // The held byte is viewed where it stands for the length of the send.
    var byte = d.byte ?? 0
    let sent = withUnsafeBytes(of: &byte) {
      start(
        d.flags, TcpPayload(PacketBytes(UnsafeRawBufferPointer(rebasing: $0[0..<(d.byte == nil ? 0 : 1)]))),
        now, emit, reference: d.reference)
    }
    guard sent else { return false }
    deferred = nil
    return true
  }
  /// The effective maximum segment: peer advertisement, path MTU and the
  /// PMTUD ceiling, whichever is tightest.
  var effectiveMss: Int {
    min(peerMss, min(path.mss, pmtuCap ?? Int.max))
  }
  var outputLimit: Int {
    let multipathBytes =
      needsFirstCapableData && next == mpSendBase ? 24 : (mpSendIdsn != 0 ? 28 : 0)
    // Reserve the padded length-11 AccECN option whenever this data segment
    // must carry feedback or the client first-data path probe. Otherwise a
    // full-sized payload would leave no MTU bytes for the required option.
    let accEcnBytes =
      accurate && (accEcnDataProbePending || ecnRxBytes.hasPendingFeedback) ? 12 : 0
    return max(0, effectiveMss - (recent == nil ? 0 : 12) - multipathBytes - accEcnBytes)
  }

  /// Largest concatenated payload this connection may publish as one TSO
  /// superframe. The 60-byte TCP-header reservation is deliberately the
  /// maximum header, not the current one: composition's frame capacity is a
  /// hard memory fact while option use can vary with acknowledgment state.
  /// Zero means no useful superframe can exist on this path.
  private var tcpSegmentationPayloadLimit: Int {
    guard path.tcpSegmentationFrameBytes > 0 else { return 0 }
    let frameCap = min(path.tcpSegmentationFrameBytes, 65_535)
    return max(0, frameCap - path.ip - 60)
  }

  /// TSO is only safe for the plain-TCP data plane. Multipath DSS mappings
  /// bind exact payload spans and AccECN feedback can vary per segment, so
  /// those modes keep independent MSS-sized wire packets. Loss recovery also
  /// keeps ordinary segment-sized retransmission frames; TSO batches only
  /// first transmissions whose flight records remain MSS-granular below.
  private var tcpSegmentationActive: Bool {
    let noMultipath = multipath == nil && mpPassive == nil
    // A failed MP_CAPABLE negotiation leaves a plain-TCP wire connection;
    // TSO is safe there. Proposed or successful multipath is not: DSS bytes
    // bind exact sequence spans and hardware cannot rewrite them per emitted
    // segment.
    let plainAfterFallback = multipathOutcome == .fallback
    guard path.tcpSegmentationFrameBytes > 0, noMultipath || plainAfterFallback,
      mpJoin == nil, mpJoinPassive == nil, mpSendIdsn == 0, mpInfiniteSend == nil, !accurate
    else { return false }
    let segment = outputLimit
    return segment > 0 && tcpSegmentationPayloadLimit > segment
  }


  /// Whether the sequence field quoted by an ICMP error belongs to sequence
  /// space this connection still has outstanding. Tuple equality alone is not
  /// authentication: an off-path or stale error can otherwise move PMTUD or
  /// abort an open merely by naming the four tuple. Pure ACKs and already
  /// acknowledged sequence space are deliberately outside the range.
  func authenticatesIcmpSequence(_ sequence: UInt32) -> Bool {
    let outstanding = next &- una
    return outstanding != 0 && sequence &- una < outstanding
  }

  /// RFC 1191/4443 path-MTU feedback from an ICMP error quoting one of this
  /// connection's own packets. Only decreases apply; errors quoting ancient
  /// larger MTUs or garbage are ignored. Returns the new effective ceiling
  /// when it changed.
  @discardableResult public mutating func reduceMtu(_ mtu: Int) -> Int? {
    let candidate = mtu - path.ip - 20
    guard candidate > 0, candidate < path.mss, pmtuCap == nil || candidate < pmtuCap!
    else { return nil }
    pmtuCap = candidate
    return effectiveMss
  }
  /// Congestion window in bytes.
  var congestionBytes: Int {
    if let bbr { return bbr.congestionBytes }
    let segments = prague != nil ? max(1, prague!.cwndSegmentsX1024 / 1024) : max(1, cubic.segments)
    return segments * max(1, effectiveMss - (recent == nil ? 0 : 12))
  }
  /// Bytes of sequence space sent but not yet cumulatively acknowledged.
  var inFlightBytes: Int { Int(next &- una) }
  /// Bytes still consuming congestion-window budget: outstanding flights
  /// minus what SACK proved delivered and what RACK declared lost.
  var congestionInflight: Int {
    flights.outstanding
  }
  /// RFC 9438 admission: the lesser of the peer window and the congestion
  /// window bounds what may be outstanding, minus what already is.
  /// Congestion-window pacing rate in bytes per second: the window the
  /// control law currently admits over the smoothed RTT. Zero means no
  /// estimate yet (no RTT sample) — the pacer treats it as disarmed rather
  /// than inventing a rate. Headroom policy belongs to the control law and
  /// is not applied here.
  public var pacingBytesPerSecond: UInt64 {
    if let bbr { return bbr.pacingRate / BbrControl.scale }
    guard let srtt, srtt > 0 else { return 0 }
    let segments = prague != nil ? max(1, prague!.cwndSegmentsX1024 / 1024) : max(1, cubic.segments)
    return pacingRate(windowBytes: UInt64(segments) * UInt64(max(1, outputLimit)), srttNanos: srtt)
  }

  /// RFC 9293's usable window U = SND.UNA + SND.WND - SND.NXT in
  /// connection-local arithmetic. Since `peerWindow` is already the window
  /// relative to the latest cumulative acknowledgment, U is what remains
  /// after all outstanding sequence space, including SYN/FIN units.
  private var usablePeerWindowBytes: Int {
    max(0, peerWindow - inFlightBytes)
  }

  var sendAllowance: Int {
    // The receiver window is a hard sequence-space bound. Congestion
    // recovery may subtract SACKed or lost flights from the congestion
    // inflation measure, but it can never create usable receiver window
    // beyond SND.UNA + SND.WND.
    min(usablePeerWindowBytes, max(0, congestionBytes - congestionInflight))
  }

  /// RFC 9293 §3.8.6.2.1 rules 1–3 for data already queued in TCP. Every
  /// data frame this connection publishes carries PSH, so rule 2 applies
  /// when the whole queued amount fits in the usable window. The half-window
  /// comparison rounds up because the rule is a fraction of a byte-counted
  /// window; using floor arithmetic would permit a one-octet emission when
  /// Max(SND.WND) is three.
  private func senderSwsWindowPermits(queued: Int, usable: Int) -> Bool {
    guard queued > 0, usable > 0 else { return false }
    let covered = min(queued, usable)
    let segment = outputLimit
    if segment > 0, covered >= segment { return true }
    // RFC 9293 puts the SND.NXT = SND.UNA conditions in brackets because
    // they are imposed by Nagle. TCP_NODELAY disables exactly that inhibition;
    // it does not relax the usable-window arithmetic itself.
    // SYN/FIN control units occupy sequence space for window arithmetic but
    // are not outstanding payload for Nagle. Fast Open depends on this
    // distinction: a cookie-validated server may send a small response while
    // its SYN/ACK is still the only unacknowledged sequence unit.
    guard !corkSmallWrites || !hasUnacknowledgedPayload else { return false }
    if queued <= usable { return true }
    return covered >= max(1, (maxPeerWindow + 1) / 2)
  }

  /// Sender-SWS admission for kernel-owned buffered output. Rule 4's
  /// override timer starts only when output is actually inside the TCP
  /// sender; exact one-shot writes remain outside until they can publish.
  private mutating func senderSwsOutputAllowance(at now: UInt64) -> Int {
    let queued = output.count
    guard queued > 0 else {
      senderSwsOverrideDeadline = nil
      return 0
    }
    let usable = usablePeerWindowBytes
    if senderSwsWindowPermits(queued: queued, usable: usable) {
      senderSwsOverrideDeadline = nil
      return min(queued, usable)
    }
    guard usable > 0 else { return 0 }
    if let deadline = senderSwsOverrideDeadline, now >= deadline {
      // Keep the fired deadline latched until consumeOutput proves emission.
      // Congestion control can independently make sendAllowance zero exactly
      // when the override fires; rearming then would defeat the RFC's
      // deadlock-avoidance purpose even though no byte could legally leave.
      return min(queued, usable)
    }
    if senderSwsOverrideDeadline == nil {
      senderSwsOverrideDeadline = tcpLater(now, tcpSenderSwsOverrideNanos)
    }
    return 0
  }

  /// RFC 9293's small-segment avoidance (the Nagle algorithm) as an
  /// emission rule: while any payload byte remains unacknowledged, fresh
  /// output is emitted only in whole effective-MSS segments. A writer can
  /// always start a small first flight when nothing is outstanding, and
  /// TCP_NODELAY (`corkSmallWrites == false`) disables the inhibition.
  /// Bytes that fail this test stay kernel-owned in `output`; they are not
  /// rejected back to the endpoint after acceptance.
  private var hasUnacknowledgedPayload: Bool {
    flights.payloadBytes > 0
  }
  private func nagleEmission(_ bytes: Int) -> Int {
    guard bytes > 0, corkSmallWrites, hasUnacknowledgedPayload else { return bytes }
    let segment = outputLimit
    guard segment > 0 else { return 0 }
    return bytes - bytes % segment
  }
  var outputRoom: Int {
    // SendBuffer is a payload-occupancy budget, so already staged bytes count
    // once and only the remaining budget admits fresh application bytes. Keeping partially
    // drained output does not duplicate occupancy: output and flights are
    // disjoint ownership stages, both counted in sendBufferedBytes.
    joinCanSend && !mpJoinRejectPending && !multipathProtocolResetPending
      && emptyCloseProof == nil && outputStateAllowed && !writeShut ? sendBufferRemaining : 0
  }
  /// Called only at send commit under the stream lock. No transport callback
  /// runs while the client's completion port is locked.
  mutating func enqueueOutput(_ bytes: PacketBytes, flags: UInt32, at now: UInt64) {
    precondition(bytes.count <= outputRoom)
    if bytes.isEmpty { return }
    let fresh = output.isEmpty
    // Invariant: admission bounded queued occupancy inside the budget,
    // and the byte ring is sized to the largest budget the connection
    // admits, so the room is always there.
    precondition(output.append(bytes))
    bytesSent += UInt64(bytes.count)
    if flags & 2 == 0 || flags & 1 != 0 || output.count == outputLimit {
      corkUntil = nil
    } else if fresh, corkSmallWrites {
      corkUntil = tcpLater(now, 200_000_000)
    }
  }
  private mutating func consumeOutput(_ count: Int) {
    output.removeFirst(count)
    senderSwsOverrideDeadline = nil
  }
  /// Whether a send may hand the stream a range of pinned memory instead of
  /// bytes. Multipath mappings and Fast Open carry payload the stream must
  /// read, so those connections copy.
  var acceptsReferencedOutput: Bool {
    mpJoin == nil && mpJoinPassive == nil && !mpExternalMappings && mpSendIdsn == 0
      && (multipathOutcome == nil || multipathOutcome == .fallback)
      && state != .synSent && state != .synReceived && outputRoom > 0
  }
  /// Queue a whole range of a pinned source behind the output already
  /// accepted. The stream holds the source until every byte is acknowledged
  /// or given up, then reports it through `release`. The send buffer budget admits
  /// the range when it has any room: the memory is the sender's own.
  mutating func enqueueReferencedOutput(
    _ range: TcpReference, release: @escaping (UInt64, Bool) -> Void, at now: UInt64
  ) -> Bool {
    // A source is held once: a second range of a source still held is
    // refused, since its release could not be told from the first's.
    guard range.count > 0, range.offset >= 0, acceptsReferencedOutput,
      !referenceHolds.holds(range.source), stamp(now), output.referenceRoom,
      referenceHolds.append(source: range.source, bytes: range.count)
    else { return false }
    referenceRelease = release
    // Invariant: `referenceRoom` proved a record is free.
    precondition(output.append(range))
    bytesSent += UInt64(range.count)
    corkUntil = nil
    return true
  }
  /// Queue a source range and drain what the windows admit.
  @_disfavoredOverload
  mutating func writeReferenced(
    _ range: TcpReference, release: @escaping (UInt64, Bool) -> Void, at now: UInt64,
    emit: (TcpEmission) -> Bool
  ) -> Bool {
    guard enqueueReferencedOutput(range, release: release, at: now) else { return false }
    _ = drainOutput(at: now, emit: emit)
    return true
  }
  /// Sources this connection still holds.
  var heldReferenceCount: Int { referenceHolds.count }
  /// Bytes of the oldest held source were acknowledged.
  private mutating func referenceAcknowledged(_ source: UInt64, bytes: Int) {
    if referenceHolds.acknowledge(source: source, bytes: bytes) {
      referenceRelease?(source, true)
    }
  }
  /// The connection gives up every source it holds. Flights keep their
  /// sequence space but no longer name released memory.
  private mutating func releaseAllReferences() {
    guard !referenceHolds.isEmpty else { return }
    referenceHolds.each { referenceRelease?($0, false) }
    referenceHolds.removeAll()
  }
  /// Stop reading `source`: copy the bytes of it that are queued or not yet
  /// acknowledged into the stream, which then owns them like any written
  /// bytes. Used when the sender withdraws its memory before the bytes are
  /// acknowledged. False when the memory could not be read: sequence
  /// space the connection committed then has no bytes and the caller must
  /// reset it.
  /// `read` copies the source's bytes from an offset into the room it is
  /// given and answers false when it cannot.
  mutating func adoptReferences(
    _ source: UInt64, read: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    guard referenceHolds.holds(source) else { return true }
    var readable = output.adopt(source, read: read)
    if readable, case .referenced(let range)? = deferred, range.source == source {
      var byte: UInt8 = 0
      if withUnsafeMutableBytes(of: &byte, { read(range.offset, $0) }) {
        deferred = .byte(byte)
      } else {
        readable = false
      }
    }
    guard readable, flights.adopt(source, read: read) else { return false }
    _ = referenceHolds.withdraw(source)
    referenceRelease?(source, false)
    return true
  }
  /// Frame one retransmission within the current MTU and option budget. A
  /// previously published MPTCP mapping remains immutable when this splits
  /// its payload: the first fragment repeats the original full mapping and
  /// checksum, while the immutable binding lets later contiguous fragments
  /// complete the same mapping. Clearing FIN on a truncated frame preserves
  /// TCP sequence-space truth; the final fragment carries it.
  private func retransmissionFrame(_ index: Int) -> (
    flags: UInt8, owned: Int, reference: TcpReference?
  )? {
    let f = flights[index]
    guard f.flags & 2 == 0 else { return (f.flags, 0, nil) }
    guard f.payloadBytes > 0 else { return (f.flags, 0, nil) }
    let limit = outputLimit
    guard limit > 0 else { return nil }
    if let range = f.reference {
      let count = min(range.count, limit)
      var flags = f.flags
      if count < range.count { flags &= ~1 }
      return (flags, 0, range.prefix(count))
    }
    let count = min(f.ownedBytes, limit)
    var flags = f.flags
    if count < f.ownedBytes { flags &= ~1 }
    return (flags, count, nil)
  }
  /// Publish `owned` bytes of flight `index` from `from`, read where the
  /// flight ring holds them, as the segment at `sequence`. `firstCapable`
  /// is set when the segment carries the first-data MP_CAPABLE.
  private mutating func publishFlight(
    _ index: Int, from: Int = 0, owned: Int, sequence: UInt32, flags: UInt8,
    _ emit: (TcpEmission) -> Bool, omitFastOpen: Bool = false, reference: TcpReference? = nil,
    firstCapable: UnsafeMutablePointer<Bool>? = nil
  ) -> Bool {
    // The ring view names the slab's fixed memory while the segment is put
    // together; publishing changes no flight.
    let held = flights.ring()
    var payload = TcpPayload()
    if let flight = held.flight(index) {
      let count = min(owned, max(0, flight.ownedBytes - from))
      if count > 0, let pieces = held.payload(index, from: from, count) {
        payload = TcpPayload(pieces.first, pieces.second)
      }
    }
    if let firstCapable, hasFirstCapableData(seq: sequence, data: payload) {
      firstCapable.pointee = true
    }
    return publish(
      sequence, flags, payload, emit, omitFastOpen: omitFastOpen, reference: reference)
  }

  /// Drain kernel-owned output as wire transmissions permit. Returning false
  /// means nothing new published; accepted bytes can remain buffered by Nagle,
  /// congestion, the peer window or egress backpressure.
  @discardableResult
  private mutating func drainOutput(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    outputEgressBackpressured = false
    guard deferred == nil, !output.isEmpty, now >= (corkUntil ?? 0) else { return false }
    if peerWindow == 0 {
      if let range = output.headReference {
        deferred = .referenced(range.prefix(1))
      } else if let first = output.firstByte {
        deferred = .byte(first)
      } else {
        return false
      }
      consumeOutput(1)
      updatePersist(now)
      return false
    }
    // Pipeline: drain as much of the backing store as the lesser of the
    // peer and congestion windows admits. Without segmentation offload
    // each flight is one segment. With TSO the first publication may be
    // one superframe, but startTsoBatch still installs MSS-granular
    // flights underneath it, preserving loss and acknowledgment behavior.
    let payload = max(1, outputLimit)
    var progressed = false
    while !output.isEmpty {
      let tsoLimit = tcpSegmentationActive ? tcpSegmentationPayloadLimit : payload
      let swsAllowance = senderSwsOutputAllowance(at: now)
      let allowance = min(sendAllowance, min(tsoLimit, swsAllowance))
      // One segment is owned bytes or one source range, so emission stops
      // at the end of the head run.
      // Use the records still free, but never invent a larger segment
      // than the fixed ring can commit beneath one superframe.
      let n = flightRecordEmission(
        min(nagleEmission(min(allowance, output.count)), output.headRun), segment: payload)
      guard n > 0 else { break }
      let range = output.headReference
      if tcpSegmentationActive, n > payload {
        // The head pieces name ring memory that never moves; the emission
        // completes synchronously before any byte is consumed.
        let head = output.headPayload(range == nil ? n : 0)
        guard startTsoBatch(head, reference: range?.prefix(n), at: now, emit: emit)
        else {
          outputEgressBackpressured = true
          return progressed
        }
        consumeOutput(n)
        progressed = true
        continue
      }
      let ordinary = min(n, payload)
      let head = output.headPayload(range == nil ? ordinary : 0)
      guard ordinary > 0,
        start(0x18, head, now, emit, reference: range?.prefix(ordinary))
      else {
        outputEgressBackpressured = true
        return progressed
      }
      consumeOutput(ordinary)
      progressed = true
    }
    return progressed
  }

  /// Called at incoming events, writable-device notifications and timer expiry.
  /// Egress policy, pacing and challenge-ACK rate limiting precede publication.
  @_disfavoredOverload
  @discardableResult public mutating func pump(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    guard stamp(now) else { return false }
    if mpJoinRejectPending {
      let option = MpTcpRst(transient: false, reason: 1)
      guard sendResetSegment(emit, { option.write(to: &$0) }) else { return false }
      abort()
      return true
    }
    if multipathProtocolResetPending {
      return resetForMultipathError(reason: 1, at: now, emit: emit)
    }
    if joinProofOwed {
      guard publish(next, 16, TcpPayload(), emit) else { return false }
      ackPending = false
      return true
    }
    if case .awaiting(let deadline, let interval, let retries) = joinConfirmation {
      guard now >= deadline else { return false }
      if retries >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      guard publish(next, 16, TcpPayload(), emit, joinProof: true) else { return false }
      let nextInterval = min(60_000_000_000, interval * 2)
      joinConfirmation = .awaiting(
        deadline: tcpLater(now, nextInterval), interval: nextInterval, retries: retries + 1)
      return true
    }
    if joinReplyPending {
      guard publish(next, 16, TcpPayload(), emit) else { return false }
      joinReplyPending = false
      ackPending = false
      return true
    }
    if let proof = emptyCloseProof, let timeout = userTimeout,
      now >= tcpLater(proof.started, timeout)
    {
      abort()
      state = .timedOut
      return false
    }
    if var proof = emptyCloseProof, now >= proof.deadline {
      if proof.retries >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      if !proof.probePending {
        // The proof establishes the listener; the out-of-window probe
        // requests a DSS ACK without consuming TCP or data sequence space.
        guard publish(next, 16, TcpPayload(), emit, capableProof: true) else {
          proof.deadline = tcpLater(now, 1)
          emptyCloseProof = proof
          return false
        }
        proof.probePending = true
      }
      guard publish(una &- 1, 16, TcpPayload(), emit) else {
        proof.deadline = tcpLater(now, 1)
        emptyCloseProof = proof
        return false
      }
      ackPending = false
      proof.probePending = false
      proof.retries += 1
      proof.deadline = tcpLater(now, proof.interval)
      proof.interval = min(60_000_000_000, proof.interval * 2)
      emptyCloseProof = proof
      return true
    }
    // RFC 5482: unacknowledged output outlived the user timeout. Checked
    // before any retransmission — death is death, and the retry budget does
    // not extend a ceiling the application set.
    if let timeout = userTimeout, let first = flights.first,
      now >= tcpLater(first.first, timeout), state != .closed, state != .reset,
      state != .timedOut
    {
      abort()
      state = .timedOut
      return false
    }
    if state == .timeWait, now >= expires {
      state = .closed
      ackPending = false
    }
    if state == .synReceived, var f = flights.first, f.flags == 2 {
      // A crossed SYN changes the response, not SND.NXT. Keep the same
      // outstanding sequence position even if publication has to retry.
      guard publish(f.sequence, 18, TcpPayload(), emit) else { return false }
      f.flags = 18
      f.deadline = tcpLater(now, rto)
      flights[0] = f
      return true
    }
    if var timer = persist, now >= timer.deadline {
      if timer.unanswered >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      if let f = flights.first {
        // Never resend an entire old flight through a newly closed window.
        guard
          publishFlight(
            0, owned: 1, sequence: f.sequence, flags: f.flags, emit,
            reference: f.reference?.prefix(1))
        else { return false }
      } else if !sendDeferred(now, emit) {
        return false
      }
      if !flights.isEmpty { flights[0].probed = true }
      ackPending = false
      timer.interval = min(60_000_000_000, timer.interval * 2)
      timer.deadline = tcpLater(now, timer.interval)
      timer.unanswered += 1
      persist = timer
      return true
    }
    if peerWindow > 0, deferred != nil { return sendDeferred(now, emit) }
    if retransmitNeeded {
      // Fast retransmit: one resend of the oldest outstanding flight, no
      // backoff, no retry-count cost.
      guard var f = flights.first else {
        retransmitNeeded = false
        return pumpTail(at: now, emit: emit)
      }
      if f.fastOpenContinuation {
        // RFC 7413 §5.1: data after SND.UNA belongs in the first ACK. That
        // sequence space was already committed in the SYN, so when it is
        // larger than one post-handshake segment the continuation drains in
        // consecutive MSS-sized packets rather than becoming loss recovery.
        var offset = 0
        var emitted = false
        var firstCapable = false
        let continuation = f.ownedBytes
        while offset < continuation {
          guard outputLimit > 0 else {
            flights[0] = f
            ackPending = firstCapable
            return emitted
          }
          let count = min(outputLimit, continuation - offset)
          let end = offset + count
          var flags = f.flags
          if end < continuation { flags &= ~1 }
          let sequence = f.sequence &+ UInt32(offset)
          guard
            publishFlight(
              0, from: offset, owned: count, sequence: sequence, flags: flags, emit,
              firstCapable: &firstCapable)
          else {
            // A publisher refusal after earlier chunks leaves the marker set;
            // retrying from the head duplicates already emitted bytes, which
            // TCP permits and is safer than skipping unemitted suffix bytes.
            if emitted {
              flights[0] = f
              ackPending = firstCapable
              return true
            }
            return false
          }
          emitted = true
          offset = end
        }
        f.fastOpenContinuation = false
        flights[0] = f
        retransmitNeeded = false
        ackPending = firstCapable
        return emitted
      }
      guard let frame = retransmissionFrame(0) else {
        retransmitNeeded = false
        return pumpTail(at: now, emit: emit)
      }
      var firstCapable = false
      guard
        publishFlight(
          0, owned: frame.owned, sequence: f.sequence, flags: frame.flags, emit,
          reference: frame.reference, firstCapable: &firstCapable)
      else { return false }
      retransmitNeeded = false
      ackPending = firstCapable
      return true
    }
    // RFC 8985 loss repair: RACK-declared flights rejoin the congestion
    // budget as they retransmit, so the same admission math bounds repair
    // and new data. Sequence order is flight order.
    var rackProgress = false
    var repair = flights.firstLost()
    while let i = repair {
      let f = flights[i]
      if f.length > sendAllowance { break }
      guard let frame = retransmissionFrame(i),
        publishFlight(
          i, owned: frame.owned, sequence: f.sequence, flags: frame.flags, emit,
          reference: frame.reference)
      else { return rackProgress }
      var g = f
      g.lost = false
      g.lastSent = now
      g.deadline = tcpLater(now, rto)
      flights[i] = g
      rackProgress = true
      repair = flights.firstLost(from: i + 1)
    }
    if rackProgress { return true }
    if let probe = probeDeadline, now >= probe, persist == nil, !flights.isEmpty,
      let head = flights.first, now < head.deadline
    {
      // RFC 8985 TLP: the timeout fired before any retransmission deadline,
      // so loss is uncertain rather than sure. Prefer new data when the
      // drain below can publish it; otherwise resend the tail flight to
      // force an acknowledgment that feeds RACK.
      probeDeadline = nil
      if output.isEmpty || sendAllowance <= 0 {
        guard let last = flights.last, let frame = retransmissionFrame(flights.count - 1),
          publishFlight(
            flights.count - 1, owned: frame.owned, sequence: last.sequence, flags: frame.flags,
            emit, reference: frame.reference)
        else { return false }
        var g = last
        let stamp = localTimestamp
        g.stamp = stamp == g.stamp ? nil : stamp
        g.lastSent = now
        flights[flights.count - 1] = g
        ackPending = false
        return true
      }
    }
    if persist == nil, var f = flights.first, now >= f.deadline {
      if f.retries >= retryLimit {
        abort()
        state = .timedOut
        return false
      }
      let synResend = f.flags & 2 != 0
      // RFC 7413 compatibility: SYN retransmissions omit Fast Open data and
      // cookie options. The original data remains sequence-space committed
      // in the flight and falls back to post-handshake retransmission.
      let frame =
        synResend ? (flags: f.flags, owned: 0, reference: nil) : retransmissionFrame(0)
      guard let frame,
        publishFlight(
          0, owned: frame.owned, sequence: f.sequence, flags: frame.flags, emit,
          omitFastOpen: synResend, reference: frame.reference)
      else { return false }
      let stamp = localTimestamp
      f.stamp = stamp == f.stamp ? nil : stamp
      f.lastSent = now
      f.retries += 1
      rto = min(60_000_000_000, rto * 2)
      f.deadline = tcpLater(now, rto)
      flights[0] = f
      if prague != nil {
        prague?.onTimeout()
      } else {
        if var model = bbr {
          model.timeout(inflight: UInt64(max(0, congestionInflight)))
          bbr = model
        } else {
          cubic.timeout(now: now)
        }
      }
      probeDeadline = nil
      ackPending = false
      return true
    }
    if drainOutput(at: now, emit: emit) { return true }
    if writeShut, output.isEmpty, flights.isEmpty, deferred == nil,
      state == .established || state == .closeWait
    {
      return finish(at: now, emit: emit)
    }
    if let r = keepaliveProbe(at: now, emit: emit) { return r }
    guard ackPending else { return false }
    if delayedAckPending, let due = ackNotBefore, now < due { return false }
    guard publish(next, 16, TcpPayload(), emit) else {
      ackRetryPending = true
      return false
    }
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    return true
  }
  /// Reentered when a scheduled fast retransmit finds nothing outstanding.
  /// RFC 1122 §4.2.3.6: a probe is a bare acknowledgment one octet below
  /// SND.UNA — stale enough that a live peer must answer with a fresh ACK
  /// and a half-open peer must reset, without consuming sequence space.
  /// Probes run only while nothing is owed in either direction: a busy or
  /// retransmitting connection is already bounded by its own timers.
  private mutating func keepaliveProbe(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool? {
    guard let ka = keepalive, ka.count > 0, ka.interval > 0,
      state == .established || state == .closeWait,
      flights.isEmpty, deferred == nil, persist == nil, output.isEmpty
    else { return nil }
    guard now - lastInput >= ka.idle else { return nil }
    let due = keepaliveProbeDue ?? lastInput &+ ka.idle
    guard now >= due else { return nil }
    if keepaliveUnanswered >= ka.count {
      abort()
      state = .timedOut
      return false
    }
    guard publish(una &- 1, 16, TcpPayload(), emit) else { return false }
    keepaliveUnanswered += 1
    keepaliveProbeDue = tcpLater(now, ka.interval)
    ackPending = false
    return true
  }
  private mutating func pumpTail(at now: UInt64, emit: (TcpEmission) -> Bool) -> Bool {
    guard ackPending else { return false }
    if delayedAckPending, let due = ackNotBefore, now < due { return false }
    guard publish(next, 16, TcpPayload(), emit) else {
      ackRetryPending = true
      return false
    }
    ackPending = false
    ackRetryPending = false
    clearDelayedAck()
    return true
  }
}
