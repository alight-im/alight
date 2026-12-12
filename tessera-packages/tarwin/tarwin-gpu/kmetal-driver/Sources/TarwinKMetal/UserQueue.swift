import Synchronization

// Tarwin.md section 22.8 rules 3 to 7: the user-mode queue transport every
// KMetal hardware family shares. Geometry is negotiated at context setup and
// carried here as trusted driver state; it is never parsed from writable
// ring memory. The transport performs no kernel call, allocation or implicit
// notification: ringing the doorbell after a release-published submission
// position, and raising the bound interrupt after a release-published
// completion position, are the lane owner's work outside this type.

/// Which serialized endpoint owns one ring instance. The role is trusted
/// local composition state: it lets the endpoint distinguish its own
/// published position from the peer's, even though both positions occupy
/// memory shared with a potentially faulty peer.
public enum KMetalRingRole: Equatable {
  case producer
  case consumer
}

/// The answer of publishing one slot into a user-mode queue ring.
public enum KMetalRingWrite: Equatable {
  /// The complete slot was copied and the next producer position was
  /// release-published.
  case written
  /// The caller supplied the wrong endpoint role, the wrong byte count, or
  /// memory overlapping the ring.
  case malformed
  /// The valid ring currently has no free slot. Section 22.8 rule 7: a full
  /// valid submission ring is definite non-submission, distinct from
  /// corruption, so the client waits or drops rather than the lane owner
  /// quarantining legitimate backpressure.
  case full
  /// The shared positions violate the transport rules, or this endpoint
  /// already latched such a violation. The lane owner quarantines the queue
  /// and drains it; the ring is never retried in place.
  case violation
}

/// The answer of consuming the oldest published slot of a ring.
public enum KMetalRingRead: Equatable {
  /// The oldest complete slot was copied into caller memory and the next
  /// consumer position was release-published.
  case copied
  /// The caller supplied the wrong endpoint role, the wrong byte count, or
  /// memory overlapping the ring.
  case malformed
  /// The valid ring currently has no published slot.
  case empty
  /// The shared positions violate the transport rules, or this endpoint
  /// already latched such a violation.
  case violation
}

/// One single-producer/single-consumer fixed-slot ring endpoint of a KMetal
/// user-mode queue, in charged memory shared with exactly one peer (Tarwin.md
/// section 22.8 rules 3 and 4).
///
/// Layout, cache-line separated exactly as the section requires:
///
/// - byte 0: the `u64` monotonic producer position;
/// - byte 64: the `u64` monotonic consumer position;
/// - byte 128: `capacity` fixed-size slots.
///
/// Positions never wrap; the slot index is the position modulo the
/// power-of-two capacity. The producer copies the complete slot into ring
/// memory and then publishes the next producer position with release
/// ordering; the consumer reads the producer position with acquire ordering,
/// copies the slot into private memory — only that copy may be validated —
/// and publishes the next consumer position with release ordering. Valid
/// positions satisfy `consumer <= producer` and
/// `producer - consumer <= capacity`.
///
/// Each endpoint also keeps private high-water state. A peer position may
/// advance in batches but never backwards, and this endpoint's own position
/// must remain exactly the value it last published: both words are writable
/// shared memory, so the canonical ordering at one instant cannot detect a
/// regression or an external rewrite by itself. Any violation is transport
/// corruption (rule 4): it latches in the endpoint, because no later
/// shared-memory rewrite can restore the lost ordering evidence, and the
/// lane owner performs the queue quarantine and drain of rule 7.
///
/// The type never allocates, calls a kernel service or retains the bytes it
/// is handed. Memory lifetime, cache coherence, the doorbell grant and the
/// completion interrupt belong to the lane owner.
public struct KMetalUserRing: ~Copyable {
  /// Trusted geometry of one ring, negotiated at context setup. Capacity is
  /// a power of two from 64 through 65,536; the slot is exactly 64 or 128
  /// bytes, as the family profile negotiates (section 22.8 rule 3).
  public let capacity: Int
  public let slotBytes: Int
  fileprivate let role: KMetalRingRole
  private let head: UnsafeMutablePointer<Atomic<UInt64>>
  private let tail: UnsafeMutablePointer<Atomic<UInt64>>
  fileprivate let slots: UnsafeMutableRawBufferPointer
  /// The value this endpoint last release-published. Exactly one serialized
  /// endpoint owns that position, so even a forward external rewrite is
  /// corruption rather than a batch of legitimate peer publications.
  private var localPosition: UInt64
  /// Highest peer position this endpoint has observed. Batch progress is
  /// legal; regression is transport corruption.
  private var observedPeerPosition: UInt64
  /// Once corruption is observed there is no legitimate rewrite that can
  /// make this endpoint's lost ordering evidence trustworthy again.
  private var violated: Bool

  /// Whether this endpoint latched transport corruption. The lane owner
  /// quarantines the queue and drains its exact outstanding resources
  /// (section 22.8 rule 7); the ring itself never recovers in place.
  public var isViolated: Bool { violated }

  /// The bytes one ring needs for this geometry, or nil when the geometry is
  /// outside the negotiated envelope. Never read from writable ring memory.
  public static func byteCount(capacity: Int, slotBytes: Int) -> Int? {
    guard MemoryLayout<Atomic<UInt64>>.size <= 64, MemoryLayout<Atomic<UInt64>>.stride <= 64,
      MemoryLayout<Atomic<UInt64>>.alignment <= 64,
      capacity >= 64, capacity <= 65_536, capacity.nonzeroBitCount == 1,
      slotBytes == 64 || slotBytes == 128,
      capacity <= (Int.max - 128) / slotBytes
    else { return nil }
    return 128 + capacity * slotBytes
  }

  private static func parts(
    _ memory: UnsafeMutableRawBufferPointer, _ capacity: Int, _ slotBytes: Int
  ) -> (UnsafeMutableRawPointer, UnsafeMutableRawBufferPointer)? {
    guard let base = memory.baseAddress, UInt(bitPattern: base) % 64 == 0,
      let bytes = byteCount(capacity: capacity, slotBytes: slotBytes), memory.count >= bytes
    else { return nil }
    return (base, UnsafeMutableRawBufferPointer(
      start: base.advanced(by: 128), count: bytes - 128))
  }

  private func positionsCanonical(_ produced: UInt64, _ consumed: UInt64) -> Bool {
    produced >= consumed && produced - consumed <= UInt64(capacity)
  }

  /// First initialization of unused shared memory (section 22.8 rule 4:
  /// initial ring memory is zeroed before either endpoint is published).
  /// The side that creates the pages performs this before publishing them
  /// to the peer; control positions and every slot byte are zero so no
  /// prior-generation byte can become queue evidence after publication.
  public static func initialize(
    memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: KMetalRingRole
  ) -> Self? {
    guard let (base, slots) = parts(memory, capacity, slotBytes),
      let slotBase = slots.baseAddress
    else { return nil }
    let head = base.initializeMemory(as: Atomic<UInt64>.self, to: Atomic(0))
    let tail = base.advanced(by: 64).initializeMemory(as: Atomic<UInt64>.self, to: Atomic(0))
    slotBase.initializeMemory(as: UInt8.self, repeating: 0, count: slots.count)
    return Self(
      head: head, tail: tail, slots: slots, capacity: capacity, slotBytes: slotBytes,
      role: role, localPosition: 0, observedPeerPosition: 0, violated: false)
  }

  /// Open memory already initialized by
  /// `initialize(memory:capacity:slotBytes:role:)`. Both endpoint objects may
  /// exist at once, but only one thread may use each serialized role
  /// (rule 1: user-mode submission is serial per queue unless the family
  /// contract explicitly documents concurrent lanes). The initial positions
  /// must already be canonically ordered; reopening a live or corrupted ring
  /// as a fresh epoch is transport composition outside this type and is
  /// forbidden by the queue contract.
  public init?(
    opening memory: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: KMetalRingRole
  ) {
    guard let (base, slots) = Self.parts(memory, capacity, slotBytes) else { return nil }
    let head = base.assumingMemoryBound(to: Atomic<UInt64>.self)
    let tail = base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
    let produced = head.pointee.load(ordering: .acquiring)
    let consumed = tail.pointee.load(ordering: .acquiring)
    guard produced >= consumed, produced - consumed <= UInt64(capacity) else { return nil }
    self.init(
      head: head, tail: tail, slots: slots, capacity: capacity, slotBytes: slotBytes,
      role: role,
      localPosition: role == .producer ? produced : consumed,
      observedPeerPosition: role == .producer ? consumed : produced,
      violated: false)
  }

  private init(
    head: UnsafeMutablePointer<Atomic<UInt64>>, tail: UnsafeMutablePointer<Atomic<UInt64>>,
    slots: UnsafeMutableRawBufferPointer, capacity: Int, slotBytes: Int,
    role: KMetalRingRole, localPosition: UInt64, observedPeerPosition: UInt64,
    violated: Bool
  ) {
    self.head = head
    self.tail = tail
    self.slots = slots
    self.capacity = capacity
    self.slotBytes = slotBytes
    self.role = role
    self.localPosition = localPosition
    self.observedPeerPosition = observedPeerPosition
    self.violated = violated
  }

  private func slot(_ position: UInt64) -> UnsafeMutableRawPointer? {
    guard let base = slots.baseAddress else { return nil }
    return base.advanced(by: Int(position & UInt64(capacity - 1)) * slotBytes)
  }

  private func overlaps(_ firstBase: UInt, _ firstBytes: UInt, _ secondBase: UInt,
    _ secondBytes: UInt
  ) -> Bool {
    if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
    return firstBase - secondBase < secondBytes
  }

  /// Caller memory may never overlap the control words or any slot,
  /// including a live slot other than the one this operation would copy.
  /// Rejecting the whole ring prevents a peer-controlled alias from mutating
  /// or corrupting queue evidence while it is copied.
  private func overlapsRing(_ pointer: UnsafeRawPointer) -> Bool {
    guard let slotBase = slots.baseAddress else { return true }
    let ringBase = UInt(bitPattern: slotBase) - 128
    return overlaps(
      UInt(bitPattern: pointer), UInt(slotBytes), ringBase, UInt(slots.count) + 128)
  }

  /// Load and validate both positions as one transport state sample. The
  /// producer needs an acquire read of consumption before reusing a slot;
  /// the consumer needs an acquire read of production before copying a
  /// published slot. Exact local ownership and the peer high-water mark are
  /// part of the same sample.
  private mutating func validatedPositions() -> (produced: UInt64, consumed: UInt64)? {
    guard !violated else { return nil }
    let produced: UInt64
    let consumed: UInt64
    if role == .producer {
      produced = head.pointee.load(ordering: .relaxed)
      consumed = tail.pointee.load(ordering: .acquiring)
    } else {
      produced = head.pointee.load(ordering: .acquiring)
      consumed = tail.pointee.load(ordering: .relaxed)
    }
    guard positionsCanonical(produced, consumed) else {
      violated = true
      return nil
    }
    let local = role == .producer ? produced : consumed
    let peer = role == .producer ? consumed : produced
    guard local == localPosition, peer >= observedPeerPosition else {
      violated = true
      return nil
    }
    observedPeerPosition = peer
    return (produced, consumed)
  }

  /// Copy one exactly sized slot into the ring and release-publish the next
  /// producer position (section 22.8 rule 4). The doorbell write a client
  /// may make after this publication is the lane owner's granted byte range,
  /// outside the ring bytes (rule 6) and outside this type.
  public mutating func write(_ bytes: UnsafeRawBufferPointer) -> KMetalRingWrite {
    guard role == .producer, bytes.count == slotBytes, let source = bytes.baseAddress,
      !overlapsRing(source)
    else { return .malformed }
    guard let (produced, consumed) = validatedPositions() else { return .violation }
    guard produced != .max else {
      // Positions never wrap: a producer position that cannot advance is
      // corruption of the lane's continuation, never a silent wrap to zero.
      violated = true
      return .violation
    }
    let used = produced - consumed
    guard used < UInt64(capacity), let target = slot(produced) else { return .full }
    target.copyMemory(from: source, byteCount: slotBytes)
    let next = produced + 1
    head.pointee.store(next, ordering: .releasing)
    localPosition = next
    return .written
  }

  /// Copy out the oldest published slot and release-publish the next
  /// consumer position. The consumer validates only the private copy: a
  /// racing producer never mutates it (section 22.8 rule 4). The interrupt
  /// the device or driver raises after publishing completion positions is
  /// the lane owner's bound interrupt, outside this type.
  public mutating func read(into bytes: UnsafeMutableRawBufferPointer) -> KMetalRingRead {
    guard role == .consumer, bytes.count == slotBytes, let target = bytes.baseAddress,
      !overlapsRing(target)
    else { return .malformed }
    guard let (produced, consumed) = validatedPositions() else { return .violation }
    let available = produced - consumed
    guard available != 0, let source = slot(consumed) else { return .empty }
    target.copyMemory(from: source, byteCount: slotBytes)
    let next = consumed + 1
    tail.pointee.store(next, ordering: .releasing)
    localPosition = next
    return .copied
  }

  /// Diagnostic occupancy for the calling side's serialization point. A peer
  /// can make this stale immediately; it is never admission evidence.
  public var occupancy: UInt64 {
    head.pointee.load(ordering: .acquiring) &- tail.pointee.load(ordering: .acquiring)
  }

  /// Validate the current transport sample and answer whether both positions
  /// are equal. Unlike `occupancy`, this applies the canonical ordering,
  /// exact local-publication and peer high-water rules before equality is
  /// interpreted, so queue teardown never treats wrapping corrupt bytes as
  /// an empty ring. The answer is transport evidence at this endpoint's
  /// serialization point; a peer can of course publish new work afterwards
  /// unless the lane's retirement serialization already stopped it.
  public mutating func validateIdle() -> Bool {
    guard let (produced, consumed) = validatedPositions() else { return false }
    return produced == consumed
  }
}

// MARK: - Serialized queue lanes

/// Lifecycle of one serialized user-mode queue lane. `retiring` stops the
/// client's half from accepting new work while the device half gives every
/// command already accepted exact completion or failure ownership. A
/// quarantined lane never resumes: its shared positions have lost canonical
/// ordering evidence, or its doorbell or lane owner convicted it.
public enum KMetalUserQueueState: Equatable {
  case live
  case retiring
  case quarantined
}

/// One endpoint-local notification edge. The ring positions remain the only
/// work or completion evidence; a notification only tells the peer's owner
/// to look. Implementations write the granted doorbell or raise the bound
/// interrupt. They are invoked strictly after the release publication that
/// makes the edge honest, never before it.
public protocol KMetalQueueNotificationHook: ~Copyable {
  mutating func notify()
}

/// The result of offering one command slot to the client half of a queue.
public enum KMetalQueueSubmission: Equatable {
  /// The complete slot is published and the doorbell edge was raised after
  /// publication.
  case accepted
  /// The byte string is not exactly one slot, or overlaps ring memory.
  case malformed
  /// The valid command ring is full. This is definite non-submission, not
  /// corruption and not ownership of a frame or command ticket.
  case full
  /// The submission endpoint observed transport corruption. The lane is now
  /// quarantined.
  case violation
  /// The lane was already retiring. Quarantine remains a distinct answer.
  case retired
  case quarantined
}

/// The result of polling one completion slot on the client half.
public enum KMetalQueueClientPoll: Equatable {
  case copied
  case empty
  case malformed
  /// The completion endpoint observed transport corruption. The lane is now
  /// quarantined.
  case violation
  case quarantined
}

private func kmetalRingFootprint(
  _ ring: borrowing KMetalUserRing
) -> (base: UInt, bytes: UInt)? {
  guard let slotBase = ring.slots.baseAddress else { return nil }
  return (UInt(bitPattern: slotBase) - 128, UInt(ring.slots.count) + 128)
}

private func kmetalRangesOverlap(
  _ first: (base: UInt, bytes: UInt)?, _ second: (base: UInt, bytes: UInt)?
) -> Bool {
  guard let first, let second, first.bytes != 0, second.bytes != 0 else { return true }
  if first.base <= second.base { return second.base - first.base < first.bytes }
  return first.base - second.base < second.bytes
}

private func kmetalPointerOverlaps(
  _ pointer: UnsafeRawPointer, bytes: UInt, _ range: (base: UInt, bytes: UInt)?
) -> Bool {
  guard let range else { return true }
  let first = (base: UInt(bitPattern: pointer), bytes: bytes)
  if first.base <= range.base { return range.base - first.base < first.bytes }
  return first.base - range.base < range.bytes
}

/// The client half of one KMetal user-mode queue pair (Tarwin.md section
/// 22.8). It owns exactly the producer endpoint of the command ring and the
/// consumer endpoint of the completion ring. Ring memory, cache coherence
/// and the doorbell mapping remain platform composition; this type adds the
/// ordering the transport requires but a bare ring cannot express: no
/// doorbell edge exists before its command position is release-published,
/// a full command ring is honest non-submission rather than corruption or
/// ownership, retirement stops new work without erasing completion evidence
/// already published, and either endpoint's corruption quarantines the whole
/// lane rather than letting later shared bytes rehabilitate it.
///
/// The value is move-only and the endpoints are serialized by ownership.
/// Families that negotiate concurrent lanes use separate queue pairs rather
/// than sharing this value across threads.
public struct KMetalUserQueueClient<Doorbell: KMetalQueueNotificationHook & ~Copyable>:
  ~Copyable
{
  private var commands: KMetalUserRing
  private var completions: KMetalUserRing
  private var doorbell: Doorbell
  public private(set) var state = KMetalUserQueueState.live

  /// Take ownership of the two client endpoints. They must have disjoint
  /// ring storage, the command endpoint must be the producer and the
  /// completion endpoint the consumer. Endpoint construction or opening is
  /// deliberately left to the binding owner: first initialization happens
  /// exactly once before either endpoint is published, while restart opens
  /// positions of the same live epoch without zeroing them.
  public init?(
    commands: consuming KMetalUserRing, completions: consuming KMetalUserRing,
    doorbell: consuming Doorbell
  ) {
    guard commands.role == .producer, completions.role == .consumer,
      !kmetalRangesOverlap(kmetalRingFootprint(commands), kmetalRingFootprint(completions))
    else { return nil }
    self.commands = commands
    self.completions = completions
    self.doorbell = doorbell
  }

  /// Offer exactly one command slot. The doorbell hook runs only after the
  /// ring reports the complete copy and release publication, so a spurious
  /// edge can never make unsubmitted bytes queue evidence. A full ring is
  /// returned to the client without notifying the device (section 22.8
  /// rule 7).
  public mutating func submit(_ bytes: UnsafeRawBufferPointer) -> KMetalQueueSubmission {
    switch state {
    case .retiring: return .retired
    case .quarantined: return .quarantined
    case .live: break
    }
    switch commands.write(bytes) {
    case .written:
      doorbell.notify()
      return .accepted
    case .malformed: return .malformed
    case .full: return .full
    case .violation:
      state = .quarantined
      return .violation
    }
  }

  /// Copy out the oldest published completion. Retirement does not erase or
  /// inhibit this drain: exact ownership of already accepted work still has
  /// to reach the client before the lane's memory can leave.
  public mutating func pollCompletion(
    into bytes: UnsafeMutableRawBufferPointer
  ) -> KMetalQueueClientPoll {
    guard state != .quarantined else { return .quarantined }
    switch completions.read(into: bytes) {
    case .copied: return .copied
    case .empty: return .empty
    case .malformed: return .malformed
    case .violation:
      state = .quarantined
      return .violation
    }
  }

  /// Stop new submissions. Completion polling remains available for the
  /// drain; teardown itself belongs to the lane owner because object,
  /// scanout and memory lifetime are outside the transport.
  public mutating func retire() {
    if state == .live { state = .retiring }
  }

  /// Convict the lane from outside the transport, for example after a
  /// doorbell access fault or device reset. The lane never resumes in the
  /// old epoch.
  public mutating func quarantine() { state = .quarantined }

  /// The doorbell hook, for a caller that owns platform state inside it.
  public mutating func withDoorbell<R>(_ body: (inout Doorbell) -> R) -> R {
    body(&doorbell)
  }
}

/// A token the device half issues when it accepts one ringed command into
/// driver ownership. The token is local serialization evidence, not a
/// client capability and not a command serial: it lets the transport prove
/// that a completion belongs to exactly one command currently owned by the
/// lane, even when a family completes commands out of order. Callers cannot
/// construct one outside this module.
public struct KMetalQueueCommandToken: Equatable {
  internal let raw: UInt64
}

/// Caller-owned state of one bounded command-completion ownership record.
/// The same record tracks an active command and then carries its queued
/// completion bytes until those bytes are published, which is what makes
/// retention capacity exact rather than a second unbounded queue.
public struct KMetalQueueCompletionRecord {
  internal var generation: UInt64 = 0
  internal var next: Int32 = -1
  internal var previous: Int32 = -1
  /// 0 free, 1 an active command, 2 a retained completion, 3 a drain lease.
  internal var state: UInt8 = 0

  public init() {}

  internal var pristine: Bool {
    generation == 0 && next == -1 && previous == -1 && state == 0
  }
}

/// The result of asking the device half for the oldest ringed command.
public enum KMetalQueueDeviceCommand: Equatable {
  /// One complete command slot was copied into the caller's private memory
  /// and accepted into exact driver ownership under the returned token.
  case copied(KMetalQueueCommandToken)
  /// No published command is waiting.
  case empty
  /// Every bounded ownership record is already an active command or a
  /// retained completion. The command remains in the ring; this is honest
  /// backpressure, never loss or consumption.
  case completionCapacity
  /// The caller's scratch is not exactly one command slot or overlaps the
  /// transport.
  case malformed
  /// The command endpoint observed transport corruption. The lane is now
  /// quarantined.
  case violation
  case quarantined
}

/// The result of offering exact completion or failure evidence for one
/// owned command.
public enum KMetalQueueCompletion: Equatable {
  /// The completion reached the completion ring during this call.
  case published
  /// The completion ring was full or older evidence was still retained, so
  /// the exact private receipt is retained in FIFO order. It is not visible
  /// to the client yet and no interrupt was raised for it.
  case retained
  /// The token is not one live command of this lane: foreign, stale,
  /// duplicated or completed before consumption. Nothing is queued.
  case unowned
  /// The byte string is not exactly one completion slot or overlaps the
  /// transport. Nothing is queued.
  case malformed
  case quarantined
}

/// The result of flushing retained completion evidence.
public enum KMetalQueueFlush: Equatable {
  /// There was no retained completion.
  case empty
  /// This many retained completions reached the ring. One coalesced
  /// interrupt edge was raised after their position publications.
  case published(Int)
  /// Older evidence remains because the valid completion ring is full.
  case full
  /// Internal composition memory overlapped the ring. This is driver misuse,
  /// never client transport evidence.
  case malformed
  /// The completion endpoint observed transport corruption. The lane is now
  /// quarantined.
  case violation
  case quarantined
}

/// The result of transferring one command or retained completion out of the
/// transport for reset or quarantine drain. Transfer is ownership, never
/// completion evidence by itself: the lane owner must produce the exact
/// failure or preserve the exact completion evidence and then finish the
/// drain lease before transport memory may be reused.
public enum KMetalQueueDrainTransfer: Equatable {
  /// One ownership record moved to the lane owner under this exactly-once
  /// token. The token remains valid only for ``KMetalUserQueueDevice/finishDrain(_:)``.
  case transferred(KMetalQueueCommandToken)
  /// No ownership record of the requested kind remains.
  case empty
  /// Drain transfer is refused while the lane is live. Normal completion is
  /// the only honest ownership transition of live work.
  case live
  /// The caller's output storage is malformed or overlaps transport or
  /// retention memory. Nothing transferred.
  case malformed
}

/// The result of moving one valid command still published in the command
/// ring into drain ownership. This is the reset or quarantine path for work
/// the device never consumed: the ring position is consumed exactly once,
/// the command's private copy is already in caller-owned scratch, and the
/// lane owner owes the command the same exact terminal transition as work
/// already accepted by the family.
public enum KMetalQueueDrainSeizure: Equatable {
  /// One unconsumed command moved to the lane owner under this exactly-once
  /// drain token. The token remains valid only for
  /// ``KMetalUserQueueDevice/finishDrain(_:)``.
  case transferred(KMetalQueueCommandToken)
  /// The command ring has no valid published but unconsumed slot.
  case empty
  /// Every fixed ownership record is already active, retained or leased.
  /// The ring position was not advanced; drain older ownership first.
  case completionCapacity
  /// Already consumed commands or retained completions are still in the
  /// transport. They are older than every ringed command, so draining the
  /// newer ring first would invent completion order the transport does not
  /// have.
  case orderedOwnershipOutstanding
  /// Drain seizure is refused while the lane is live. Normal consumption is
  /// the only honest ownership transition of live work.
  case live
  /// The lane was quarantined without evidence that its command-ring
  /// positions remained transport evidence, or corruption was already
  /// observed. Bytes in shared memory cannot then prove which commands were
  /// validly published, so none are seized as owned work.
  case transportLost
  /// The caller's output storage is malformed or overlaps transport or
  /// retention memory. Nothing was consumed.
  case malformed
  /// The seizure operation itself observed transport corruption. The lane
  /// is quarantined and later seizure is `transportLost`.
  case violation
}

private let kmetalQueueMaximumCompletionRecords = 65_536
private let kmetalQueueMaximumGeneration: UInt64 = (1 << 47) - 1

private func kmetalCompletionRecordFootprint(
  _ records: UnsafeMutableBufferPointer<KMetalQueueCompletionRecord>
) -> (base: UInt, bytes: UInt)? {
  guard let base = records.baseAddress else { return nil }
  return (
    base: UInt(bitPattern: base),
    bytes: UInt(records.count) * UInt(MemoryLayout<KMetalQueueCompletionRecord>.stride))
}

/// The device or driver half of one KMetal user-mode queue pair (Tarwin.md
/// section 22.8 rules 3 to 7). It owns the command ring's consumer endpoint
/// and the completion ring's producer endpoint, and adds the ownership rule
/// the bare rings cannot know: a command is consumed only when a bounded
/// record exists that can carry its exact terminal evidence all the way to
/// completion-ring publication. Consequently completion evidence for honest
/// work is never dropped for lack of transport retention.
///
/// `completionRecords` and `completionBytes` are fixed caller-owned storage
/// of the same capacity. Record `i` owns byte slice `i` throughout. When a
/// command is consumed its record becomes active; when the family reports
/// completion or failure the exact slot bytes are copied into that record's
/// private slice before the record enters the FIFO. If the completion ring
/// is full the record remains retained. In a live lane a record and its token
/// generation recycle only after the complete slot is copied to the ring and
/// its producer position is release-published. Newer completion evidence can
/// therefore never bypass older evidence, and internal retention never makes
/// a frame or command visible before publication.
///
/// Retirement, reset and quarantine have a second exact path because the
/// shared rings may no longer be evidence. Accepted commands are linked in
/// consumption order as they arrive; `takeActiveCommandForDrain` transfers
/// the oldest one exactly once, while `takeRetainedCompletionForDrain` copies
/// the oldest retained receipt before transferring its record. Both become
/// generation-tagged drain leases. The lane owner must make or preserve the
/// exact terminal transition, drain every reference and call `finishDrain`
/// before the fixed record can recycle or transport drain can be positive.
/// When the lane stops with a valid command still published but never
/// consumed, `takeUnconsumedCommandForDrain` moves that ring publication
/// itself into the same drain-lease form after the older ownership above,
/// so teardown does not mistake a validly published command for reusable
/// memory merely because the family never copied it.
///
/// The family remains responsible for validating the private command copy,
/// executing or refusing it, and passing the token back exactly once. The
/// lane deliberately treats the command and completion payloads as opaque:
/// their format belongs to the negotiated family profile. The bound
/// interrupt hook runs once after a batch in which at least one completion
/// position was release-published; edges coalesce because ring positions
/// remain authoritative.
public struct KMetalUserQueueDevice<Interrupt: KMetalQueueNotificationHook & ~Copyable>:
  ~Copyable
{
  private var commands: KMetalUserRing
  private var completions: KMetalUserRing
  private var interrupt: Interrupt
  private let records: UnsafeMutableBufferPointer<KMetalQueueCompletionRecord>
  private let completionBytes: UnsafeMutableRawBufferPointer
  private var freeHead: Int32 = -1
  private var queueHead: Int32 = -1
  private var queueTail: Int32 = -1
  private var activeHead: Int32 = -1
  private var activeTail: Int32 = -1
  public private(set) var activeCommands = 0
  public private(set) var retainedCompletions = 0
  /// Ownership records transferred to the lane owner for reset or quarantine
  /// drain whose exact terminal transition and references have not yet been
  /// proved finished through ``finishDrain(_:)``.
  public private(set) var drainingLeases = 0
  public private(set) var state = KMetalUserQueueState.live
  /// Whether command-ring bytes are still admissible transport evidence in a
  /// quarantined lane. Ordinary `quarantine()` deliberately does not assert
  /// that: it is the conservative conviction used when corruption is already
  /// known or the ring cannot be sampled before teardown, so its positions
  /// can no longer prove which shared slots were validly published.
  /// `quarantinePreservingCommandRingEvidence()` is the narrower external
  /// conviction — for example a doorbell-access fault observed while the
  /// ring endpoint itself remains valid — under which valid
  /// unconsumed commands can still be seized exactly once for drain.
  public private(set) var commandRingEvidenceIntact = true

  /// Take ownership of the two device endpoints and the fixed completion
  /// ownership storage. `completionBytes.count` must be exactly
  /// `completionRecords.count * completion-slot-bytes`; record and byte
  /// storage must be disjoint from each other and from both rings. The
  /// capacity is the family's
  /// negotiated upper bound of commands accepted but not yet visible as
  /// completions. It may be smaller than the ring capacity: consumption then
  /// backpressures honestly at that bound instead of accepting work whose
  /// terminal evidence could not be retained.
  public init?(
    commands: consuming KMetalUserRing, completions: consuming KMetalUserRing,
    completionRecords: UnsafeMutableBufferPointer<KMetalQueueCompletionRecord>,
    completionBytes: UnsafeMutableRawBufferPointer,
    interrupt: consuming Interrupt
  ) {
    guard commands.role == .consumer, completions.role == .producer,
      !completionRecords.isEmpty, completionRecords.count <= kmetalQueueMaximumCompletionRecords,
      completionRecords.count <= Int(Int32.max),
      completionBytes.count == completionRecords.count * completions.slotBytes,
      !kmetalRangesOverlap(kmetalRingFootprint(commands), kmetalRingFootprint(completions)),
      completionBytes.baseAddress != nil
    else { return nil }
    let completionRange = kmetalRingFootprint(completions)
    let commandRange = kmetalRingFootprint(commands)
    guard let recordRange = kmetalCompletionRecordFootprint(completionRecords),
      let backlogBase = completionBytes.baseAddress
    else { return nil }
    let backlog = (
      base: UInt(bitPattern: backlogBase), bytes: UInt(completionBytes.count))
    guard !kmetalRangesOverlap(backlog, commandRange),
      !kmetalRangesOverlap(backlog, completionRange),
      !kmetalRangesOverlap(recordRange, commandRange),
      !kmetalRangesOverlap(recordRange, completionRange),
      !kmetalRangesOverlap(recordRange, backlog)
    else { return nil }
    for index in completionRecords.indices where !completionRecords[index].pristine {
      return nil
    }
    for index in completionRecords.indices {
      completionRecords[index] = KMetalQueueCompletionRecord()
      completionRecords[index].generation = 1
      completionRecords[index].next =
        index + 1 == completionRecords.count ? -1 : Int32(index + 1)
    }
    self.commands = commands
    self.completions = completions
    self.records = completionRecords
    self.completionBytes = completionBytes
    self.interrupt = interrupt
    freeHead = 0
  }

  private func token(at index: Int) -> KMetalQueueCommandToken {
    KMetalQueueCommandToken(raw: records[index].generation << 16 | UInt64(index))
  }

  private func tokenIndex(_ token: KMetalQueueCommandToken) -> Int? {
    let index = Int(token.raw & 0xffff)
    guard index < records.count,
      records[index].generation == token.raw >> 16,
      records[index].generation < kmetalQueueMaximumGeneration
    else { return nil }
    return index
  }

  private func completionSlot(_ index: Int) -> UnsafeMutableRawPointer? {
    completionBytes.baseAddress?.advanced(by: index * completions.slotBytes)
  }

  private func overlapsTransport(_ pointer: UnsafeRawPointer, bytes count: Int) -> Bool {
    let range = (base: UInt(bitPattern: pointer), bytes: UInt(count))
    return kmetalPointerOverlaps(
      pointer, bytes: UInt(count), kmetalRingFootprint(commands))
      || kmetalPointerOverlaps(
        pointer, bytes: UInt(count), kmetalRingFootprint(completions))
      || completionBytes.baseAddress.map {
        kmetalRangesOverlap(
          range, (base: UInt(bitPattern: $0), bytes: UInt(completionBytes.count)))
      } == true
      || kmetalCompletionRecordFootprint(records).map {
        kmetalRangesOverlap(range, $0)
      } == true
  }

  /// Copy out the oldest ringed command into private scratch and accept it
  /// into driver ownership. No command is consumed when completion ownership
  /// storage is full, so the ring position remains the honest backpressure
  /// evidence. The returned token must be passed to `complete` exactly once,
  /// whether the family executes the command or rejects its private copy.
  public mutating func nextCommand(
    into bytes: UnsafeMutableRawBufferPointer
  ) -> KMetalQueueDeviceCommand {
    guard state != .quarantined else { return .quarantined }
    guard freeHead >= 0 else { return .completionCapacity }
    let index = Int(freeHead)
    guard records[index].generation < kmetalQueueMaximumGeneration else {
      return .completionCapacity
    }
    guard let scratch = bytes.baseAddress,
      !overlapsTransport(UnsafeRawPointer(scratch), bytes: bytes.count)
    else { return .malformed }
    switch commands.read(into: bytes) {
    case .copied:
      freeHead = records[index].next
      appendActiveCommand(record: index)
      return .copied(token(at: index))
    case .empty: return .empty
    case .malformed: return .malformed
    case .violation:
      state = .quarantined
      commandRingEvidenceIntact = false
      return .violation
    }
  }

  /// Link a newly accepted command at the tail of the active ownership list.
  /// The list is what makes reset/quarantine drain proportional to accepted
  /// work rather than to the completion-storage capacity.
  private mutating func appendActiveCommand(record index: Int) {
    records[index].state = 1
    records[index].next = -1
    records[index].previous = activeTail
    if activeTail >= 0 {
      records[Int(activeTail)].next = Int32(index)
    } else {
      activeHead = Int32(index)
    }
    activeTail = Int32(index)
    activeCommands += 1
  }

  /// Remove one active command wherever it sits in the ownership list.
  /// Families may complete commands out of order; removal is still constant
  /// work because active records are doubly linked.
  private mutating func unlinkActiveCommand(record index: Int) {
    let previous = records[index].previous
    let next = records[index].next
    if previous >= 0 {
      records[Int(previous)].next = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      records[Int(next)].previous = previous
    } else {
      activeTail = previous
    }
    records[index].next = -1
    records[index].previous = -1
  }

  private mutating func enqueueCompletion(record index: Int) {
    records[index].state = 2
    records[index].next = -1
    if queueTail >= 0 {
      records[Int(queueTail)].next = Int32(index)
    } else {
      queueHead = Int32(index)
    }
    queueTail = Int32(index)
    retainedCompletions += 1
  }

  private mutating func recycleCompletionRecord(record index: Int) {
    let generation = records[index].generation
    records[index] = KMetalQueueCompletionRecord()
    records[index].generation = generation + 1
    records[index].next = freeHead
    freeHead = Int32(index)
  }

  private mutating func freePublishedCompletion(record index: Int) {
    recycleCompletionRecord(record: index)
    retainedCompletions -= 1
  }

  /// Publish as much retained completion evidence as the completion ring
  /// honestly accepts, oldest first. Full ring space is backpressure only;
  /// nothing is discarded or reordered. The interrupt hook runs after the
  /// batch if at least one completion position was release-published.
  @discardableResult
  public mutating func serviceCompletions() -> KMetalQueueFlush {
    guard state != .quarantined else { return .quarantined }
    var published = 0
    var answer = KMetalQueueFlush.empty
    while queueHead >= 0 {
      let index = Int(queueHead)
      guard let slot = completionSlot(index) else { return .malformed }
      let outcome = completions.write(UnsafeRawBufferPointer(
        start: slot, count: completions.slotBytes))
      switch outcome {
      case .written:
        queueHead = records[index].next
        if queueHead < 0 { queueTail = -1 }
        freePublishedCompletion(record: index)
        published += 1
        answer = .published(published)
      case .full:
        answer = published == 0 ? .full : .published(published)
      case .violation:
        state = .quarantined
        answer = .violation
      case .malformed:
        answer = .malformed
      }
      if outcome != .written { break }
    }
    if published != 0 { interrupt.notify() }
    return answer
  }

  /// Accept exact terminal evidence for one active command. The bytes are
  /// copied into private fixed storage before publication, so caller memory
  /// cannot mutate the receipt afterwards and a full completion ring cannot
  /// lose it. Publication is then attempted in FIFO order. `.retained` is
  /// successful acceptance into the lane, not loss; the family must not
  /// retry the same token. `.unowned` means the token is stale, duplicated
  /// or foreign and nothing was queued.
  public mutating func complete(
    _ token: KMetalQueueCommandToken, bytes: UnsafeRawBufferPointer
  ) -> KMetalQueueCompletion {
    guard state != .quarantined else { return .quarantined }
    guard bytes.count == completions.slotBytes, let source = bytes.baseAddress,
      !overlapsTransport(source, bytes: bytes.count)
    else { return .malformed }
    guard let index = tokenIndex(token), records[index].state == 1,
      activeCommands != 0, let target = completionSlot(index)
    else { return .unowned }
    target.copyMemory(from: source, byteCount: completions.slotBytes)
    unlinkActiveCommand(record: index)
    activeCommands -= 1
    enqueueCompletion(record: index)
    switch serviceCompletions() {
    case .violation: return .quarantined
    case .malformed: return .malformed
    case .quarantined: return .quarantined
    case .empty, .full, .published(_):
      return records[index].state == 0 ? .published : .retained
    }
  }

  /// Transfer the oldest valid command still published in the command ring
  /// into a drain lease, copying it into caller-owned private scratch first.
  /// This is the retirement/reset half of section 22.8 rule 7 for work the
  /// family never consumed: publication made the command part of the lane,
  /// so teardown cannot leave it as unowned bytes merely because no consumer
  /// position advanced before the lane was stopped.
  ///
  /// Seizure is deliberately ordered after older transport ownership. Every
  /// command already consumed by `nextCommand` precedes every slot still in
  /// the ring, and every retained completion is terminal evidence of such an
  /// older command. The caller therefore drains active commands and retained
  /// completions first; this operation answers `orderedOwnershipOutstanding`
  /// rather than inventing a different order. Completion-capacity refusal
  /// consumes nothing. The fixed record still bounds the seizure, so no
  /// teardown path allocates or queues unbounded private work.
  ///
  /// The operation is meaningful in a retiring lane and in the narrower
  /// quarantine established by `quarantinePreservingCommandRingEvidence()`.
  /// Ordinary `quarantine()` asserts that the ring bytes are no longer
  /// evidence — for example when corruption is already known or teardown can
  /// no longer sample them — and then answers `transportLost`: a byte
  /// pattern in memory the peer can rewrite cannot prove it was a valid
  /// published command. If the seizure itself observes corruption the
  /// violation latches exactly as ordinary consumption does.
  ///
  /// Transfer is ownership, never failure evidence. The lane owner receives
  /// the exact copied command bytes and token, performs the command's exact
  /// terminal transition, drains every reference and calls `finishDrain`.
  /// The token never becomes valid for normal `complete`.
  public mutating func takeUnconsumedCommandForDrain(
    into bytes: UnsafeMutableRawBufferPointer
  ) -> KMetalQueueDrainSeizure {
    guard state != .live else { return .live }
    guard commandRingEvidenceIntact else { return .transportLost }
    guard activeCommands == 0, retainedCompletions == 0
    else { return .orderedOwnershipOutstanding }
    guard bytes.count == commands.slotBytes, let target = bytes.baseAddress,
      !overlapsTransport(UnsafeRawPointer(target), bytes: bytes.count)
    else { return .malformed }
    guard freeHead >= 0 else { return .completionCapacity }
    let index = Int(freeHead)
    guard records[index].generation < kmetalQueueMaximumGeneration else {
      return .completionCapacity
    }
    switch commands.read(into: bytes) {
    case .copied:
      freeHead = records[index].next
      records[index].state = 3
      records[index].next = -1
      records[index].previous = -1
      drainingLeases += 1
      return .transferred(token(at: index))
    case .empty: return .empty
    case .malformed: return .malformed
    case .violation:
      state = .quarantined
      commandRingEvidenceIntact = false
      return .violation
    }
  }

  /// Transfer the oldest accepted command out of the transport for reset,
  /// retirement or quarantine drain. The transfer is exactly once and in
  /// command-consumption order. It is not failure evidence: the lane owner
  /// receives the token, performs the exact timeline failure or other terminal
  /// transition required by recovery, waits for every family reference to
  /// drain, and only then calls ``finishDrain(_:)``. Until that finishing
  /// call the fixed record remains leased, so a recycled token can never
  /// alias the drained command and transport memory cannot honestly be released.
  ///
  /// The operation is refused while the lane is live because live work must
  /// use normal exact completion evidence. In a quarantined lane the shared
  /// rings are no longer usable as evidence, but the accepted-command list is
  /// private driver memory and remains exact ownership evidence.
  public mutating func takeActiveCommandForDrain() -> KMetalQueueDrainTransfer {
    guard state != .live else { return .live }
    guard activeHead >= 0 else { return .empty }
    let index = Int(activeHead)
    let answer = token(at: index)
    unlinkActiveCommand(record: index)
    records[index].state = 3
    activeCommands -= 1
    drainingLeases += 1
    return .transferred(answer)
  }

  /// Transfer the oldest retained completion out of the transport for reset,
  /// retirement or quarantine drain, copying its exact receipt bytes first.
  /// FIFO order is preserved. The copied bytes are terminal evidence the lane
  /// owner may use outside the untrusted completion ring; transferring them
  /// does not publish them and raises no interrupt. The lease finishes only
  /// through ``finishDrain(_:)`` after that evidence has reached its exact
  /// owner and every family reference has drained.
  public mutating func takeRetainedCompletionForDrain(
    into bytes: UnsafeMutableRawBufferPointer
  ) -> KMetalQueueDrainTransfer {
    guard state != .live else { return .live }
    guard bytes.count == completions.slotBytes, let target = bytes.baseAddress,
      !overlapsTransport(UnsafeRawPointer(target), bytes: bytes.count)
    else { return .malformed }
    guard queueHead >= 0 else { return .empty }
    let index = Int(queueHead)
    guard records[index].state == 2, let source = completionSlot(index)
    else { return .malformed }
    target.copyMemory(from: source, byteCount: completions.slotBytes)
    let answer = token(at: index)
    queueHead = records[index].next
    if queueHead < 0 { queueTail = -1 }
    records[index].next = -1
    records[index].state = 3
    retainedCompletions -= 1
    drainingLeases += 1
    return .transferred(answer)
  }

  /// Finish one drain lease after its exact terminal transition and every
  /// software, command-copy, timeline and diagnostic reference have drained.
  /// This recycles the fixed record and advances its generation. A stale,
  /// duplicated or foreign token finishes nothing.
  public mutating func finishDrain(_ token: KMetalQueueCommandToken) -> Bool {
    guard drainingLeases != 0, let index = tokenIndex(token),
      records[index].state == 3
    else { return false }
    recycleCompletionRecord(record: index)
    drainingLeases -= 1
    return true
  }

  /// Stop treating the lane as part of the current device epoch. Already
  /// ringed commands still have to be consumed and completed or failed;
  /// retirement itself does not erase ownership.
  public mutating func retire() {
    if state == .live { state = .retiring }
  }

  /// Convict the lane from outside the transport without asserting that its
  /// shared command-ring bytes still prove valid publication. This is the
  /// conservative conviction for corruption already known elsewhere or for
  /// teardown that can no longer sample the ring. Outstanding private
  /// ownership still drains exactly, but unconsumed ring bytes cannot be
  /// seized as owned commands because the positions may no longer be
  /// transport evidence.
  public mutating func quarantine() {
    state = .quarantined
    commandRingEvidenceIntact = false
  }

  /// Convict the lane for a reason outside the rings while preserving the
  /// command ring as evidence. A doorbell access fault is the example: the
  /// notification lane is convicted, but the ring endpoint has not observed
  /// corruption and its private high-water state can still distinguish valid
  /// publication from corrupt shared bytes. The caller must already have
  /// stopped new submission at its own serialization point; seizure then
  /// validates each remaining position sample before consuming it. If that
  /// validation later observes corruption, seizure becomes impossible and
  /// the conservative private-ownership drain remains.
  public mutating func quarantinePreservingCommandRingEvidence() {
    if state != .quarantined { state = .quarantined }
  }

  /// Positive drain evidence for the transport's private ownership memory.
  /// In a live-or-retiring lane whose positions remain trustworthy this also
  /// requires the canonical command ring to have no unpublished work. A lane
  /// quarantined through `quarantinePreservingCommandRingEvidence()` has the
  /// same requirement: valid published commands must either have been seized
  /// into drain ownership and finished, or have become private ownership
  /// through ordinary consumption. A conservatively quarantined lane instead treats
  /// the positions as corruption evidence rather than drain evidence; there
  /// the private accepted-command, retained-completion and drain-lease lists
  /// are the exact ownership remainder. A true answer for such a lane means
  /// every command the transport could still prove it accepted was either
  /// published or transferred and finished exactly once. It does not by
  /// itself prove that the client stopped writing ring memory: doorbell
  /// revocation, CPU unmapping, object drain, scanout drain and client
  /// teardown remain the lane owner's additional steps before memory reuse.
  public mutating func transportDrained() -> Bool {
    guard activeCommands == 0, retainedCompletions == 0, drainingLeases == 0
    else { return false }
    if state == .quarantined, !commandRingEvidenceIntact { return true }
    let idle = commands.validateIdle()
    if commands.isViolated {
      commandRingEvidenceIntact = false
      state = .quarantined
    }
    return idle
  }

  /// The interrupt hook, for a caller that owns platform state inside it.
  public mutating func withInterrupt<R>(_ body: (inout Interrupt) -> R) -> R {
    body(&interrupt)
  }
}
