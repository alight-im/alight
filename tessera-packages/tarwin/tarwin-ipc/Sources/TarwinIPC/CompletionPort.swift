extension RingRecord {
  fileprivate mutating func pair(_ word: Int, _ value: UInt64) {
    words[word] = UInt32(truncatingIfNeeded: value)
    words[word + 1] = UInt32(value >> 32)
  }

  fileprivate func pair(_ word: Int) -> UInt64 {
    UInt64(words[word]) | UInt64(words[word + 1]) << 32
  }
}

/// LibTessera §5.2. Serialize fields explicitly rather than sharing a Swift layout.
public struct PortPacket {
  /// The key supplied when the operation was submitted.
  public var key: UInt64 = 0
  /// The operation's status code.
  public var error: UInt32 = 0
  /// The subsystem that defined `error`.
  public var subsystem: UInt16 = 0
  /// Error-classification flags defined by the completing subsystem.
  public var errorFlags: UInt16 = 0
  /// Error-specific detail such as a required capacity.
  public var detail: UInt64 = 0
  /// The kind of object or operation that completed.
  public var kind: UInt32 = 0
  /// Completion flags, including the multi-shot `MORE` bit.
  public var flags: UInt32 = 0
  /// The first completion-specific result word.
  public var result0: UInt64 = 0
  /// The second completion-specific result word.
  public var result1: UInt64 = 0
  /// Auxiliary completion-specific data.
  public var aux: UInt64 = 0
  /// The monotonic timestamp at which the operation completed.
  public var timestamp: UInt64 = 0
  /// Create an empty completion packet; every field defaults to zero.
  public init() {}

  /// Decode one 64-byte completion-ring record into its packet fields.
  /// Every lane of the fixed record is defined by LibTessera §5.2, so this
  /// is a total decode rather than validation of semantic combinations;
  /// completion consumers still validate kind/error/result relations for
  /// the operation they expect. Userspace ring consumers use this canonical
  /// spelling instead of repeating word packing at every port pump.
  @_semantics("tarwin.context.any")
  public init(record r: borrowing RingRecord) {
    key = r.pair(0)
    error = r.words[2]
    subsystem = UInt16(truncatingIfNeeded: r.words[3])
    errorFlags = UInt16(truncatingIfNeeded: r.words[3] >> 16)
    detail = r.pair(4)
    kind = r.words[6]
    flags = r.words[7]
    result0 = r.pair(8)
    result1 = r.pair(10)
    aux = r.pair(12)
    timestamp = r.pair(14)
  }

  /// Encode the packet as its fixed 64-byte completion-ring record, the
  /// inverse of `init(record:)`.
  @_semantics("tarwin.context.any")
  public func record() -> RingRecord {
    var r = RingRecord()
    r.pair(0, key)
    r.words[2] = error
    r.words[3] = UInt32(subsystem) | UInt32(errorFlags) << 16
    r.pair(4, detail)
    r.words[6] = kind
    r.words[7] = flags
    r.pair(8, result0)
    r.pair(10, result1)
    r.pair(12, aux)
    r.pair(14, timestamp)
    return r
  }
}

/// A generation-checked token for one reserved completion slot of a port.
/// Index and serial are the port's authority: a stale token names nothing,
/// so rearm, cancellation and close callbacks for an operation whose slot
/// was reused cannot touch the operation now living there.
public struct PortOperation: Equatable {
  fileprivate let index: Int
  fileprivate let serial: UInt64
  /// Opaque backend attachment chosen when the operation is reserved. The
  /// port never interprets it; providers use it to make their later rearm,
  /// cancellation and close callbacks direct rather than scanning their own
  /// observer state. It is not user input and cannot make a token valid:
  /// index and serial remain the port's authority.
  public let attachment: UInt64
  /// The object KOID the operation was reserved for, fixed for the life of
  /// the reservation so callbacks can route it without asking the port again.
  public let source: UInt64
  /// The completion kind fixed when the operation was reserved.
  public let kind: UInt32

  /// The nonzero generation-checked serial of this reservation within its
  /// port. It is stable for exactly this operation and changes when the port
  /// slot is reused, unlike `attachment`, which a backend may leave zero or
  /// reuse for its own lookup. A scheduler-facing table that can hold work
  /// from several ports keys it with the port identity as well; the serial
  /// itself is unique only within one port. It remains opaque and cannot rearm, cancel
  /// or finish anything by itself.
  public var completionKey: UInt64 { serial }

  fileprivate init(index: Int, serial: UInt64, attachment: UInt64, source: UInt64, kind: UInt32) {
    self.index = index
    self.serial = serial
    self.attachment = attachment
    self.source = source
    self.kind = kind
  }
}

/// The same name (including salt/generation) can exist in two processes.
/// The submitter captures its process KOID and the original object handle
/// under the table epoch; neither field comes from the completion packet.
public struct OperationHandle: Equatable {
  /// The submitting process KOID and exact handle name, including its salt
  /// and generation.
  public let process, name: UInt64
  /// Create a captured operation owner. Nil for either zero operand because
  /// neither can name a live operation submission.
  public init?(process: UInt64, name: UInt64) {
    guard process != 0, name != 0 else { return nil }
    self.process = process
    self.name = name
  }
}

/// The publication state of one completion being committed to a port.
/// `committed` carries the number of waiters to wake, counted under the
/// port lock and acted on after it is dropped; `inFlight` means the slot's
/// packet is being written and must not be observed yet.
public enum PortPulse: Equatable {
  /// No completion is being committed.
  case inactive
  /// A completion slot is being written but is not observable yet.
  case inFlight
  /// A completion became observable; `wake` is the number of waiters to wake
  /// after the port lock is released.
  case committed(wake: Int)
}

/// Fixed storage of one completion reservation in a port: its lifecycle
/// state, the packet being written, the object and serial it was reserved
/// for, the owner process and handle name it was reserved through, and the
/// embedded chain links of every index the port keeps — object tails,
/// cancellation keys and owner names — so no operation ever scans the pool
/// or allocates at completion time.
public struct PortSlot {
  fileprivate enum State { case free, spare, pending, cancelling, held, available, inRing }
  fileprivate var state: State = .free
  fileprivate var object: UInt64 = 0, serial: UInt64 = 0
  fileprivate var owner: OperationHandle?
  fileprivate var packet = PortPacket()
  fileprivate var prev = -1, next = -1, list = -1
  fileprivate var credit = -1, subscription = -1
  fileprivate var firstPending = false
  fileprivate var cancellationLinked = false
  fileprivate var published: UInt32 = 0
  fileprivate var attachment: UInt64 = 0
  // Each slab index also owns independent hash buckets of object tails and
  // live cancellation keys. Bucket heads are metadata even when the same slot
  // is occupied; the prev/next chains link only live operations.
  fileprivate var bucketHead = -1, bucketNext = -1
  fileprivate var keyHead = -1, keyTail = -1, keyPrev = -1, keyNext = -1
  fileprivate var ownerHead = -1, ownerTail = -1, ownerPrev = -1, ownerNext = -1
  // Intrusive chain of signal operations whose backends still own them
  // (pending or cancelling). Close disarms exactly those slots rather than
  // walking unrelated asynchronous operations, spare capacity or operations
  // that already finished.
  fileprivate var liveLinked = false, livePrev = -1, liveNext = -1
  // The slot is on the chain of reservations `takeNewOwner` has still to
  // report. It stays there through the slot's reuse until it is taken.
  fileprivate var unreported = false
  fileprivate var unreportedNext = -1
  // The pending operation here has work parked with it (`deferWork`) that
  // nobody has taken yet; `deferredNext` is the next such slot.
  fileprivate var deferred = false
  fileprivate var deferredNext = -1
  // The pending operation here is parked as work when it is cancelled
  // (`parkWhenCancelled`).
  fileprivate var parksCancel = false
  /// Create zeroed slot storage for a freshly allocated port slab.
  public init() {}
}

/// Work parked with a pending operation (`CompletionPort.deferWork`), as
/// `takeDeferred` hands it out. `cancelled` says the operation was cancelled
/// while it waited: whoever took the work does not carry it out and finishes
/// the cancellation instead.
public struct PortDeferredWork {
  /// The pending operation with which this work was parked.
  public let operation: PortOperation
  /// The first three backend operands captured when the work was parked.
  public let operands: (UInt64, UInt64, UInt64)
  /// The fourth operand (`deferWork(_:operands:extra:)`).
  public let extra: UInt64
  /// Whether the operation was cancelled before the work was claimed.
  public let cancelled: Bool
}

/// What `CompletionPort.takeDeferred(holding:process:)` found.
public enum PortDeferredTake {
  /// The oldest parked work; the caller is the port's drainer.
  case work(PortDeferredWork)
  /// Nothing is parked, or another thread is draining.
  case none
  /// The oldest parked work was submitted by another process, whose
  /// buffers and handle names it refers to: it is left for a thread of that
  /// process, and the caller is not the drainer. `first` is true for the
  /// first thread turned away from that piece of work, which wakes the
  /// port's sleepers so that one of the owning process finds it.
  case foreign(first: Bool)
}

/// One slab per port, held exclusively and serialized by the kernel port lock.
/// A provider retains its port until its callback returns. Operation tokens
/// never cross the ABI and are valid only with the port that issued them.
public struct CompletionPort: ~Copyable {
  private let slots: IPCPinnedSlab<PortSlot>
  private var free: Int, head = -1, tail = -1
  private var ringHead = -1, ringTail = -1
  private var mapping: UInt?
  private var publishedThrough: UInt32 = 0, consumedThrough: UInt32 = 0
  private var serial: UInt64 = 0
  private var unreportedHead = -1
  private var liveHead = -1
  private var deferredHead = -1, deferredTail = -1
  private var draining = false
  // A thread of another process was turned away from the head of the parked
  // work since that work reached the head.
  private var declined = false
  public private(set) var available = 0
  public private(set) var closed = false
  /// A published packet stays readable until the mapped consumer advances.
  public var readable: Bool { !closed && (available > 0 || publishedThrough != consumedThrough) }

  // Invariant: `storage` is pinned, uninitialized storage that outlives this
  // port and is never touched outside it; every element is initialized here
  // before `slots` can reach it.
  public init?(storage: UnsafeMutableBufferPointer<PortSlot>) {
    guard (1...65536).contains(storage.count) else { return nil }
    unsafe slots = IPCPinnedSlab(storage)
    free = 0
    for i in storage.indices {
      unsafe storage[i] = PortSlot()
      unsafe storage[i].list = i + 1 < storage.count ? i + 1 : -1
    }
  }

  private func bucket(_ object: UInt64) -> Int { fixedBucket(object, slots: slots.count) }

  private func mixedBucket(_ key: UInt64) -> Int {
    fixedBucket(key, slots: slots.count)
  }

  private func ownerBucket(_ owner: OperationHandle) -> Int {
    mixedBucket(owner.process ^ (owner.name &* 0x9e37_79b9_7f4a_7c15))
  }

  /// Cancellation chains contain only pending operations. They are index
  /// structures, not ownership: finishing or cancelling unlinks a slot before
  /// its completion-order state machine can recycle it.
  private mutating func linkCancellation(_ i: Int) {
    slots[i].cancellationLinked = true
    let keyHome = mixedBucket(slots[i].packet.key)
    slots[i].keyPrev = slots[keyHome].keyTail
    slots[i].keyNext = -1
    if slots[i].keyPrev >= 0 { slots[slots[i].keyPrev].keyNext = i }
    else { slots[keyHome].keyHead = i }
    slots[keyHome].keyTail = i
    guard let owner = slots[i].owner else { return }
    let ownerHome = ownerBucket(owner)
    slots[i].ownerPrev = slots[ownerHome].ownerTail
    slots[i].ownerNext = -1
    if slots[i].ownerPrev >= 0 { slots[slots[i].ownerPrev].ownerNext = i }
    else { slots[ownerHome].ownerHead = i }
    slots[ownerHome].ownerTail = i
  }

  private mutating func unlinkCancellation(_ i: Int) {
    guard slots[i].cancellationLinked else { return }
    slots[i].cancellationLinked = false
    let keyHome = mixedBucket(slots[i].packet.key)
    let keyPrev = slots[i].keyPrev
    let keyNext = slots[i].keyNext
    if keyPrev >= 0 { slots[keyPrev].keyNext = keyNext } else { slots[keyHome].keyHead = keyNext }
    if keyNext >= 0 { slots[keyNext].keyPrev = keyPrev } else { slots[keyHome].keyTail = keyPrev }
    slots[i].keyPrev = -1
    slots[i].keyNext = -1
    guard slots[i].owner != nil else { return }
    let ownerHome = ownerBucket(slots[i].owner!)
    let ownerPrev = slots[i].ownerPrev
    let ownerNext = slots[i].ownerNext
    if ownerPrev >= 0 { slots[ownerPrev].ownerNext = ownerNext }
    else { slots[ownerHome].ownerHead = ownerNext }
    if ownerNext >= 0 { slots[ownerNext].ownerPrev = ownerPrev }
    else { slots[ownerHome].ownerTail = ownerPrev }
    slots[i].ownerPrev = -1
    slots[i].ownerNext = -1
  }

  /// Replaces an object tail in its hash bucket; chains within one object
  /// maintain submission order independently of other objects.
  private func setTail(object: UInt64, to new: Int) -> Int {
    let b = bucket(object)
    var old = slots[b].bucketHead
    var previous = -1
    while old >= 0 && slots[old].object != object {
      previous = old
      old = slots[old].bucketNext
    }
    let rest = old == -1 ? -1 : slots[old].bucketNext
    if new >= 0 { slots[new].bucketNext = rest }
    let link = new == -1 ? rest : new
    if previous == -1 { slots[b].bucketHead = link } else { slots[previous].bucketNext = link }
    if old >= 0 { slots[old].bucketNext = -1 }
    return old
  }

  private mutating func order(_ i: Int) {
    let old = setTail(object: slots[i].object, to: i)
    slots[i].prev = old
    slots[i].next = -1
    if old >= 0 { slots[old].next = i }
  }

  private mutating func recycle(_ i: Int) {
    let bucketHead = slots[i].bucketHead
    let keyHead = slots[i].keyHead
    let keyTail = slots[i].keyTail
    let ownerHead = slots[i].ownerHead
    let ownerTail = slots[i].ownerTail
    let unreported = slots[i].unreported
    let unreportedNext = slots[i].unreportedNext
    slots[i] = PortSlot()
    slots[i].unreported = unreported
    slots[i].unreportedNext = unreportedNext
    slots[i].bucketHead = bucketHead
    slots[i].keyHead = keyHead
    slots[i].keyTail = keyTail
    slots[i].ownerHead = ownerHead
    slots[i].ownerTail = ownerTail
    slots[i].list = free
    free = i
  }

  private mutating func linkLive(_ index: Int) {
    slots[index].liveLinked = true
    slots[index].livePrev = -1
    slots[index].liveNext = liveHead
    if liveHead >= 0 { slots[liveHead].livePrev = index }
    liveHead = index
  }

  private mutating func unlinkLive(_ index: Int) {
    guard slots[index].liveLinked else { return }
    slots[index].liveLinked = false
    let previous = slots[index].livePrev
    let next = slots[index].liveNext
    if previous >= 0 { slots[previous].liveNext = next }
    else if liveHead == index { liveHead = next }
    if next >= 0 { slots[next].livePrev = previous }
    slots[index].livePrev = -1
    slots[index].liveNext = -1
  }

  /// Reserve the terminal packet and, for a subscription, one reusable MORE
  /// packet. Cancellation never needs to wait for space or discard a packet.
  /// A signal reservation joins the close chain: while a backend owns it,
  /// closing the port can find it without scanning unrelated operations,
  /// slots whose operations already finished or slots that were never used.
  public mutating func reserve(
    object: UInt64, key: UInt64, kind: UInt32, owner: OperationHandle? = nil,
    repeating: Bool = false, attachment: UInt64 = 0
  ) -> PortOperation? {
    guard !closed, free >= 0, !repeating || slots[free].list >= 0, object != 0,
      (1...11).contains(kind), serial != .max
    else {
      return nil
    }
    let i = free
    free = slots[i].list
    serial += 1
    slots[i].state = .pending
    slots[i].object = object
    slots[i].owner = owner
    slots[i].serial = serial
    slots[i].packet.key = key
    slots[i].packet.kind = kind
    slots[i].attachment = attachment
    slots[i].parksCancel = false
    linkCancellation(i)
    if kind == 1 { linkLive(i) }
    if owner != nil, !slots[i].unreported {
      slots[i].unreported = true
      slots[i].unreportedNext = unreportedHead
      unreportedHead = i
    }
    if repeating {
      let p = free
      free = slots[p].list
      slots[p].state = .spare
      slots[p].subscription = i
      slots[p].object = object
      slots[i].credit = p
      slots[i].firstPending = true
      order(p)
    } else {
      order(i)
    }
    return PortOperation(
      index: i, serial: serial, attachment: attachment, source: object, kind: kind)
  }

  /// A provider can commit at most one unread MORE packet. Its first packet
  /// occupies the submission's original position; later pulses are new work.
  public mutating func more(_ op: PortOperation, at now: UInt64, _ packet: PortPacket) -> PortPulse
  {
    let i = op.index
    guard !closed, slots.indices.contains(i), slots[i].serial == op.serial,
      slots[i].state == .pending, slots[i].credit >= 0, packet.error == 0
    else { return .inactive }
    let p = slots[i].credit
    guard slots[p].state == .spare else { return .inFlight }
    if !slots[i].firstPending { order(p) }
    slots[i].firstPending = false
    slots[p].packet = packet
    slots[p].packet.kind = slots[i].packet.kind
    slots[p].packet.key = slots[i].packet.key
    slots[p].packet.flags = 1
    slots[p].packet.timestamp = now
    return .committed(wake: complete(p))
  }

  private mutating func enqueue(_ i: Int) {
    slots[i].state = .available
    slots[i].list = -1
    if tail == -1 { head = i } else { slots[tail].list = i }
    tail = i
    available += 1
  }

  /// Post one unsolicited user completion. The packet's kind is forced to
  /// zero because a user process may not speak in the kernel's authenticated
  /// subsystem kinds; `postKernel` is the kernel-originated form. False when
  /// the port is closed or has no free completion slot.
  public mutating func post(_ packet: PortPacket) -> Bool {
    guard !closed, free >= 0 else { return false }
    let i = free
    free = slots[i].list
    slots[i].packet = packet
    slots[i].packet.kind = 0
    enqueue(i)
    return true
  }

  /// Kernel-originated unsolicited completion. Unlike a user Port.post this
  /// preserves the subsystem kind the kernel already authenticated; user
  /// callers must continue through post, which forces kind zero.
  public mutating func postKernel(_ packet: PortPacket) -> Bool {
    guard !closed, free >= 0 else { return false }
    let i = free
    free = slots[i].list
    slots[i].packet = packet
    enqueue(i)
    return true
  }

  /// The callback schedules backend cancellation; it must not re-enter
  /// this port. Publish Cancelled only after the backend stops using buffers.
  public mutating func cancel(key: UInt64, schedule: (PortOperation) -> Void) -> Int {
    cancelKeyChain(key) { object, op in schedule(op) }
  }

  /// Cancel every operation reserved under `key`, as `cancel` does, with
  /// the source object of each operation passed to the scheduler callback so
  /// the backend can route the cancellation without asking the port again.
  /// The callback runs under the port lock and must not re-enter it.
  public mutating func cancelWithSource(
    key: UInt64, schedule: (UInt64, PortOperation) -> Void
  ) -> Int {
    cancelKeyChain(key, schedule: schedule)
  }

  /// Resolve a queued provider callback to its immutable source object.
  public func source(of op: PortOperation) -> UInt64? {
    let i = op.index
    guard !closed, slots.indices.contains(i), slots[i].serial == op.serial,
      slots[i].state == .pending || slots[i].state == .cancelling
    else { return nil }
    return slots[i].object
  }

  /// A detached observer may be destroyed without a prior Port.cancel.
  /// Do not turn an unsolicited cancellation acknowledgement into success.
  public mutating func finishCancellation(
    _ op: PortOperation, at now: UInt64, destroying: Bool = false
  ) -> Int? {
    guard source(of: op) != nil, destroying || slots[op.index].state == .cancelling
    else { return nil }
    unlinkCancellation(op.index)
    slots[op.index].state = .cancelling
    return finish(op, at: now) { preconditionFailure("cancelled operation committed a result") }
  }

  /// The next slot in which an operation was reserved through a handle name
  /// since the slot was last taken here, with the name the operation pending
  /// there now was reserved through (nil when that operation has already
  /// ended), or nil when every reservation has been reported. A slot is
  /// reported once however often it was reused meanwhile. Whoever keeps an
  /// index from handle names to the ports holding their operations takes
  /// these before it lets go of the port's lock; the port itself needs
  /// nobody to.
  public mutating func takeNewOwner() -> (slot: Int, owner: OperationHandle?)? {
    let i = unreportedHead
    guard i >= 0 else { return nil }
    unreportedHead = slots[i].unreportedNext
    slots[i].unreported = false
    slots[i].unreportedNext = -1
    return (i, slots[i].state == .pending ? slots[i].owner : nil)
  }

  /// Closing, replacing or transferring one name does not cancel work
  /// submitted through a duplicate or through a different process's table.
  public mutating func cancel(owner: OperationHandle, schedule: (PortOperation) -> Void) -> Int {
    cancelOwnerChain(owner) { _, op in schedule(op) }
  }

  private mutating func cancelKeyChain(_ key: UInt64, schedule: (UInt64, PortOperation) -> Void)
    -> Int
  {
    guard !closed else { return 0 }
    var count = 0
    var i = slots[mixedBucket(key)].keyHead
    while i >= 0 {
      let next = slots[i].keyNext
      if slots[i].state == .pending && slots[i].packet.key == key {
        unlinkCancellation(i)
        slots[i].state = .cancelling
        parkCancelled(i)
        count += 1
        schedule(
          slots[i].object,
          PortOperation(
            index: i, serial: slots[i].serial, attachment: slots[i].attachment,
            source: slots[i].object, kind: slots[i].packet.kind))
      }
      i = next
    }
    return count
  }

  private mutating func cancelOwnerChain(
    _ owner: OperationHandle, schedule: (UInt64, PortOperation) -> Void
  ) -> Int {
    guard !closed else { return 0 }
    var count = 0
    var i = slots[ownerBucket(owner)].ownerHead
    while i >= 0 {
      let next = slots[i].ownerNext
      if slots[i].state == .pending && slots[i].owner == owner {
        unlinkCancellation(i)
        slots[i].state = .cancelling
        parkCancelled(i)
        count += 1
        schedule(
          slots[i].object,
          PortOperation(
            index: i, serial: slots[i].serial, attachment: slots[i].attachment,
            source: slots[i].object, kind: slots[i].packet.kind))
      }
      i = next
    }
    return count
  }

  /// Park the work of a pending operation with its reservation, for whoever
  /// holds the port's lock now to carry out after letting go of it: work
  /// that may sleep, which nothing does under a port's lock. The three
  /// operands are the backend's own. Parked work is handed out again by
  /// `takeDeferred` in the order it was parked, so it needs no storage but
  /// the slot the reservation already holds and is bounded by the port's
  /// capacity. The operation is finished only after its work was taken.
  public mutating func deferWork(
    _ op: PortOperation, operands: (UInt64, UInt64, UInt64), extra: UInt64 = 0
  ) -> Bool {
    let i = op.index
    guard !closed, slots.indices.contains(i), slots[i].serial == op.serial,
      slots[i].state == .pending, slots[i].credit < 0, !slots[i].deferred
    else { return false }
    slots[i].deferred = true
    slots[i].deferredNext = -1
    slots[i].packet.result0 = operands.0
    slots[i].packet.result1 = operands.1
    slots[i].packet.aux = operands.2
    slots[i].packet.detail = extra
    if deferredTail == -1 { deferredHead = i } else { slots[deferredTail].deferredNext = i }
    deferredTail = i
    return true
  }

  /// Give a pending operation the attachment its backend learned only after
  /// the operation was reserved, and return the operation as it now reads.
  /// Nil when the operation is not pending.
  public mutating func attach(_ op: PortOperation, _ attachment: UInt64) -> PortOperation? {
    let i = op.index
    guard !closed, slots.indices.contains(i), slots[i].serial == op.serial,
      slots[i].state == .pending
    else { return nil }
    slots[i].attachment = attachment
    return PortOperation(
      index: i, serial: slots[i].serial, attachment: attachment, source: slots[i].object,
      kind: slots[i].packet.kind)
  }

  /// Have the operation parked as work when it is cancelled, with zero
  /// operands, instead of leaving its cancellation to the `schedule`
  /// callback alone: for a backend whose cancellation takes a lock that
  /// comes before the port's, so that only a thread that holds nothing can
  /// carry it out. An operation that already has work parked keeps it, and
  /// that work is handed out as cancelled. False when the operation is not
  /// pending.
  public mutating func parkWhenCancelled(_ op: PortOperation) -> Bool {
    let i = op.index
    guard !closed, slots.indices.contains(i), slots[i].serial == op.serial,
      slots[i].state == .pending, slots[i].credit < 0
    else { return false }
    slots[i].parksCancel = true
    return true
  }

  private mutating func parkCancelled(_ i: Int) {
    guard slots[i].parksCancel, !slots[i].deferred else { return }
    slots[i].deferred = true
    slots[i].deferredNext = -1
    slots[i].packet.result0 = 0
    slots[i].packet.result1 = 0
    slots[i].packet.aux = 0
    slots[i].packet.detail = 0
    if deferredTail == -1 { deferredHead = i } else { slots[deferredTail].deferredNext = i }
    deferredTail = i
  }

  /// Whether work is parked that nobody is carrying out: the caller should
  /// drain it once it has let go of the port's lock.
  public var owesDeferredWork: Bool { !closed && deferredHead >= 0 && !draining }

  /// The next parked work, oldest first. One thread at a time drains a port,
  /// so work parked in order is carried out in order: a caller that is not
  /// the drainer (`holding` false) gets nil while another thread drains, and
  /// becomes the drainer when it is given work. The drainer keeps calling
  /// with `holding` true, carrying out each piece before asking for the
  /// next, until it is given nil, which ends its turn as drainer.
  public mutating func takeDeferred(holding: Bool) -> PortDeferredWork? {
    guard case .work(let work) = takeDeferred(holding: holding, process: 0) else { return nil }
    return work
  }

  /// `takeDeferred(holding:)` for a thread of `process` (zero: any). Parked
  /// work names buffers and handles of the process that submitted it, so a
  /// thread of another process waiting on the same port never carries it
  /// out: it is told `foreign`, stops being the drainer and leaves the work
  /// at the head for a thread of the owner.
  public mutating func takeDeferred(holding: Bool, process: UInt64) -> PortDeferredTake {
    guard !closed, holding == draining else { return .none }
    let i = deferredHead
    guard i >= 0 else {
      draining = false
      return .none
    }
    if process != 0, let owner = slots[i].owner, owner.process != process {
      draining = false
      let first = !declined
      declined = true
      return .foreign(first: first)
    }
    declined = false
    draining = true
    deferredHead = slots[i].deferredNext
    if deferredHead == -1 { deferredTail = -1 }
    slots[i].deferred = false
    slots[i].deferredNext = -1
    let operands = (slots[i].packet.result0, slots[i].packet.result1, slots[i].packet.aux)
    let extra = slots[i].packet.detail
    slots[i].packet.result0 = 0
    slots[i].packet.result1 = 0
    slots[i].packet.aux = 0
    slots[i].packet.detail = 0
    return .work(
      PortDeferredWork(
        operation: PortOperation(
          index: i, serial: slots[i].serial, attachment: slots[i].attachment,
          source: slots[i].object, kind: slots[i].packet.kind),
        operands: operands, extra: extra, cancelled: slots[i].state == .cancelling))
  }

  /// Whether the operation is pending and nobody has cancelled it. Checked
  /// under the port's lock by a backend about to do something it cannot
  /// undo, so that a cancelled operation is never also carried out.
  public func isLive(_ op: PortOperation) -> Bool {
    let i = op.index
    return !closed && slots.indices.contains(i) && slots[i].serial == op.serial
      && slots[i].state == .pending
  }

  /// A provider calls this once after its last buffer access. The returned
  /// count is the number of newly deliverable packets (wake one waiter each).
  /// Commit a result (e.g. install a returned handle) only if still live.
  public mutating func finish(_ op: PortOperation, at now: UInt64, result: () -> PortPacket) -> Int
  {
    var i = op.index
    guard !closed, slots.indices.contains(i), slots[i].serial == op.serial,
      slots[i].state == .pending || slots[i].state == .cancelling, !slots[i].deferred
    else { return 0 }
    let key = slots[i].packet.key
    let kind = slots[i].packet.kind
    let cancelled = slots[i].state == .cancelling
    unlinkCancellation(i)
    unlinkLive(i)
    let p = slots[i].credit
    if p >= 0 {
      slots[p].subscription = -1
      if slots[i].firstPending {
        // Finish in our reserved order position, without emitting MORE.
        recycle(i)
        i = p
      } else {
        if slots[p].state == .spare { recycle(p) }
        slots[i].credit = -1
        order(i)
      }
    }
    if cancelled {
      slots[i].packet = PortPacket()
      slots[i].packet.error = 26
      slots[i].packet.subsystem = 1
    } else {
      slots[i].packet = result()
      if slots[i].packet.error != 0 { slots[i].packet.result0 = 0 }
    }
    slots[i].packet.timestamp = now
    slots[i].packet.key = key
    slots[i].packet.kind = kind
    slots[i].packet.flags = 0
    return complete(i)
  }

  private mutating func complete(_ i: Int) -> Int {
    slots[i].state = .held
    guard slots[i].prev == -1 else { return 0 }
    let before = available
    var j = i
    while j >= 0 && slots[j].state == .held {
      let next = slots[j].next
      if next == -1 {
        _ = setTail(object: slots[j].object, to: -1)
      } else {
        slots[next].prev = -1
      }
      enqueue(j)
      j = next
    }
    return available - before
  }

  private mutating func unlinkHead() -> Int {
    let i = head
    head = slots[i].list
    if head == -1 { tail = -1 }
    available -= 1
    return i
  }

  private mutating func consumed(_ i: Int, _ rearm: (PortOperation) -> Void) {
    let s = slots[i].subscription
    if s >= 0 {
      slots[i].state = .spare
      if slots[s].state == .pending {
        rearm(PortOperation(
            index: s, serial: slots[s].serial, attachment: slots[s].attachment,
            source: slots[s].object, kind: slots[s].packet.kind))
      }
    } else {
      recycle(i)
    }
  }

  /// Queue re-evaluation after dequeue; the callback must not re-enter this port.
  public mutating func take(rearm: (PortOperation) -> Void = { _ in }) -> PortPacket? {
    guard head >= 0 else { return nil }
    let packet = slots[head].packet
    consumed(unlinkHead(), rearm)
    return packet
  }

  /// One bound, pinned completion ring per port. Retain a subscription's
  /// unread credit until the *consumer* acknowledges its sequence.
  public mutating func acknowledgeConsumed(
    from ring: inout RingEndpoint, armNotification: Bool = false, rearm: (PortOperation) -> Void
  ) -> RingStep? {
    guard ring.isPortCompletionProducer, mapping == nil || mapping == ring.completionMapping
    else { return .wrongSide }
    if mapping == nil {
      // Nothing was published yet: the ring's own index is where this port
      // starts. Indices are free-running, so only differences matter.
      publishedThrough = ring.publishedThrough
      consumedThrough = publishedThrough
    }
    guard ring.publishedThrough == publishedThrough else { return .wrongSide }
    guard let seen = ring.consumedThrough(armNotification: armNotification) else {
      return .invalidPeer
    }
    consumedThrough = seen
    // A packet published at index p is consumed once the consumer's index
    // is no further behind the producer's than p is (32-bit differences).
    let unread = publishedThrough &- seen
    while ringHead >= 0 && publishedThrough &- slots[ringHead].published >= unread {
      let i = ringHead
      ringHead = slots[i].list
      if ringHead == -1 { ringTail = -1 }
      consumed(i, rearm)
    }
    return nil
  }

  /// Leave the packet queued on backpressure, malformed cursors or a wrong endpoint.
  public mutating func publishNext(
    to ring: inout RingEndpoint, rearm: (PortOperation) -> Void = { _ in }
  ) -> RingStep? {
    if let error = acknowledgeConsumed(from: &ring, armNotification: head < 0, rearm: rearm) {
      return error
    }
    guard head >= 0 else { return nil }
    let result = ring.push(slots[head].packet.record())
    if case .transferred = result {
      mapping = ring.completionMapping
      publishedThrough = ring.publishedThrough
      let i = unlinkHead()
      if slots[i].subscription >= 0 {
        slots[i].state = .inRing
        slots[i].published = publishedThrough
        slots[i].list = -1
        if ringTail == -1 { ringHead = i } else { slots[ringTail].list = i }
        ringTail = i
      } else {
        recycle(i)
      }
    }
    return result
  }

  /// Closing the port discards results; it does not cancel backend I/O.
  /// The signal observers still owned by their backends are found through
  /// the close chain, so a port does not scan unrelated pending operations,
  /// its completed history or its reserved capacity. The callback runs
  /// under the caller's port serialization and must not re-enter the port.
  public mutating func close(disarmSignal: (UInt64, PortOperation) -> Void = { _, _ in }) {
    guard !closed else { return }
    closed = true
    var index = liveHead
    while index >= 0 {
      let next = slots[index].liveNext
      let disarm = slots[index].packet.kind == 1
        && (slots[index].state == .pending || slots[index].state == .cancelling)
      let operation = PortOperation(
        index: index, serial: slots[index].serial, attachment: slots[index].attachment,
        source: slots[index].object, kind: slots[index].packet.kind)
      slots[index].liveLinked = false
      slots[index].livePrev = -1
      slots[index].liveNext = -1
      if disarm { disarmSignal(slots[index].object, operation) }
      index = next
    }
    liveHead = -1
    unreportedHead = -1
    deferredHead = -1
    deferredTail = -1
    draining = false
    declined = false
    available = 0
    head = -1
    tail = -1
    ringHead = -1
    ringTail = -1
  }
}
