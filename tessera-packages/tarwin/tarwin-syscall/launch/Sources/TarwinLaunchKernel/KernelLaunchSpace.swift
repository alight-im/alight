import Synchronization
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSync

/// The lock class of the launch space (Tarwin §15.1), 28 of the call
/// kernel's range: a leaf, taken with no other lock held and holding none.
extension LockClass {
  /// `KernelLaunchSpace.lock`.
  public static var launchQueue: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(28) }
  }
}

/// What `Process.launch` needs from the kernel besides the call machine:
/// its ports, the answer about the launch entitlement and the way to tell
/// the Launcher that a request waits.
public protocol LaunchCallMachine: CallMachine {
  associatedtype Ports: IoPorts
  /// The kernel's ports, by koid.
  @_semantics("tarwin.context.any") func ports() -> Ports
  /// Whether `process` may launch processes: its image's signed note grants
  /// `tessera.process.launch` and its job's ceiling keeps it (Tarwin §9.5;
  /// LibTessera §11.2). The name is not one of section 25.4's, so it sets
  /// no bit of the process's mask and is answered by the exact-name query
  /// on the note. Called with no lock held.
  func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool
  /// A request was queued for the Launcher: make its `Launch` resource
  /// readable, or wake its thread. Called with no lock held.
  func launchRequested()
}

/// One `Process.launch` on its way through the Launcher.
@safe
public struct LaunchRecord: ~Copyable {
  // `state`, `generation` and the links are under the space's lock.
  // Everything else belongs to whoever holds the record in a state only one
  // thread can hold: the parent's call while `building`, a `Launch.next`
  // while `delivering`, a `Launch.complete` while `completing`.
  var state = LaunchRecord.free
  var generation: UInt32 = 1
  var next = -1
  var previous = -1
  // The launching process: the record's own reference to its object.
  var parent: UnsafePointer<ObjectHeader>? = nil
  var parentJob: UInt64 = 0
  var flags: UInt32 = 0
  var stackSize: UInt64 = 0
  var name = InlineArray<64, UInt8>(repeating: 0)
  var nameCount = 0
  // How many grants the record's cells hold.
  var count = 0
  var reservation: IoReservation? = nil

  static var free: UInt8 { @_semantics("tarwin.context.any") get { 0 } }
  static var building: UInt8 { @_semantics("tarwin.context.any") get { 1 } }
  static var queued: UInt8 { @_semantics("tarwin.context.any") get { 2 } }
  static var delivering: UInt8 { @_semantics("tarwin.context.any") get { 3 } }
  static var taken: UInt8 { @_semantics("tarwin.context.any") get { 4 } }
  static var completing: UInt8 { @_semantics("tarwin.context.any") get { 5 } }

  @_semantics("tarwin.context.any")
  public init() {}
}

/// The kernel's launch requests (Tarwin §11.2; LibTessera §11.2, §11.3): a
/// pool of records over storage the kernel pins, a first-in first-out queue
/// of the requests the Launcher has not taken, and the list of those it took
/// and has not answered. Every step is constant time: a record is found by
/// its index, queued and unqueued by links, and its handles are in cells of
/// its own. A record carries the handles the parent gives its child (they
/// left the parent's table when the call was accepted, LibTessera §11.2)
/// until the Launcher takes the request.
///
/// The lock covers only the links and the states; no handle is moved, no
/// port touched and no other lock taken under it.
@safe
public struct KernelLaunchSpace: ~Copyable {
  /// The handles one request can carry: the parent's startup entries
  /// (decision EX-125) and the executable, the job and the arguments.
  public static var handlesPerRequest: Int {
    @_semantics("tarwin.context.any") get { 259 }
  }
  /// The bytes `Launch.next` writes at most: the fixed part and one entry
  /// for each handle.
  public static var maximumRequestBytes: Int {
    @_semantics("tarwin.context.any") get { 128 + handlesPerRequest * 16 }
  }

  let records: UnsafeMutableBufferPointer<LaunchRecord>
  // `handlesPerRequest` cells for each record; a cell below the record's
  // count holds a grant, the others are uninitialized.
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  // Two words for each cell, the `StartupEntry` the Launcher reads: the tag
  // and the rights mask, then the name the handle has in its table.
  let words: UnsafeMutableBufferPointer<UInt64>
  /// How many unanswered requests one process may have.
  public let perProcess: UInt32
  private let lock = KernelSpinLock(class: .launchQueue)
  // Under the lock; -1 ends a chain.
  private var free = -1
  private var head = -1
  private var tail = -1
  private var taken = -1
  /// The requests waiting for the Launcher.
  public let waiting = Atomic<UInt32>(0)

  /// `records` is initialized (`LaunchRecord()`), `grants` is uninitialized
  /// storage of `handlesPerRequest` cells for each record and `words` of two
  /// words for each cell; all three are pinned and the space's from now on.
  /// Nil when the sizes disagree, there is no record or more than fit an id.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    records: UnsafeMutableBufferPointer<LaunchRecord>,
    grants: UnsafeMutableBufferPointer<ObjectGrant>, words: UnsafeMutableBufferPointer<UInt64>,
    perProcess: UInt32
  ) {
    guard records.count > 0, records.count < 1 << 31, perProcess > 0,
      grants.count == records.count * KernelLaunchSpace.handlesPerRequest,
      words.count == grants.count * 2
    else { return nil }
    unsafe self.records = records
    unsafe self.grants = grants
    unsafe self.words = words
    self.perProcess = perProcess
    for index in records.indices {
      unsafe records[index].next = index + 1 < records.count ? index + 1 : -1
    }
    free = 0
  }

  /// The first cell of a record.
  @_semantics("tarwin.context.any")
  func base(_ record: Int) -> Int { record * KernelLaunchSpace.handlesPerRequest }

  /// The id the Launcher names a request by: never zero, and different each
  /// time a record is used.
  // Invariant: `record` is a record this caller holds, so inside the pool.
  @_semantics("tarwin.context.any")
  func id(of record: Int) -> UInt64 {
    unsafe UInt64(records[record].generation) << 32 | UInt64(record + 1)
  }

  /// A free record, for the parent's call to fill; nil when the pool is
  /// used up.
  // Invariant: The links are indices of the pool, written only under the
  // lock.
  @_semantics("tarwin.context.any")
  mutating func allocate() -> Int? {
    lock.lock()
    defer { lock.unlock() }
    let record = free
    guard record >= 0 else { return nil }
    unsafe free = records[record].next
    unsafe records[record].next = -1
    unsafe records[record].state = LaunchRecord.building
    return record
  }

  /// Give back a record its holder emptied. Its id names nothing from now
  /// on.
  // Invariant: As `allocate`; the caller holds `record`.
  @_semantics("tarwin.context.any")
  mutating func discard(_ record: Int) {
    lock.lock()
    unsafe records[record].generation =
      records[record].generation == .max ? 1 : records[record].generation + 1
    unsafe records[record].state = LaunchRecord.free
    unsafe records[record].previous = -1
    unsafe records[record].next = free
    free = record
    lock.unlock()
  }

  /// The parent's call filled `record`: it waits for the Launcher, behind
  /// the requests already waiting (or ahead of them, for one a `Launch.next`
  /// could not deliver and puts back).
  // Invariant: As `allocate`; the caller holds `record`.
  @_semantics("tarwin.context.any")
  mutating func enqueue(_ record: Int, first: Bool = false) {
    lock.lock()
    unsafe records[record].state = LaunchRecord.queued
    if first {
      unsafe records[record].next = head
      head = record
      if tail < 0 { tail = record }
    } else {
      unsafe records[record].next = -1
      if tail >= 0 { unsafe records[tail].next = record } else { head = record }
      tail = record
    }
    lock.unlock()
    waiting.add(1, ordering: .relaxed)
  }

  /// The oldest waiting request, now the caller's to deliver.
  // Invariant: As `allocate`.
  @_semantics("tarwin.context.any")
  mutating func dequeue() -> Int? {
    lock.lock()
    let record = head
    if record >= 0 {
      unsafe head = records[record].next
      if head < 0 { tail = -1 }
      unsafe records[record].next = -1
      unsafe records[record].state = LaunchRecord.delivering
    }
    lock.unlock()
    guard record >= 0 else { return nil }
    waiting.subtract(1, ordering: .relaxed)
    return record
  }

  /// The Launcher has `record`'s handles: it is answered by its id.
  // Invariant: As `allocate`; the caller holds `record`.
  @_semantics("tarwin.context.any")
  mutating func delivered(_ record: Int) {
    lock.lock()
    unsafe records[record].state = LaunchRecord.taken
    unsafe records[record].previous = -1
    unsafe records[record].next = taken
    if taken >= 0 { unsafe records[taken].previous = record }
    taken = record
    lock.unlock()
  }

  /// Take one unanswered request of `parent` out of the queue or the taken
  /// list and make the caller its owner. The boolean is true when the record
  /// came from the queue and therefore still holds the parent's startup
  /// grants; one that the Launcher took holds no grants. Nil when no
  /// unanswered request of the parent is in a state cancellation can own.
  /// Records already being delivered or answered belong to those calls and
  /// are finished by them.
  ///
  /// This is the launch side of process termination. The state transition is
  /// made under the same lock as `dequeue` and `claim`, so exactly one of
  /// cancellation, delivery and completion owns a record; every capability,
  /// reservation and parent reference is still released exactly once.
  // Invariant: As `allocate`; the scan only follows links written under the
  // lock, and the caller becomes the record's sole owner before the lock is
  // released.
  @_semantics("tarwin.context.any")
  mutating func cancelOne(parent: UnsafePointer<ObjectHeader>) -> (record: Int, queued: Bool)? {
    lock.lock()
    defer { lock.unlock() }

    var previous = -1
    var record = head
    while record >= 0 {
      if unsafe records[record].parent == parent {
        let after = unsafe records[record].next
        if previous >= 0 { unsafe records[previous].next = after } else { head = after }
        if tail == record { tail = previous }
        unsafe records[record].next = -1
        unsafe records[record].state = LaunchRecord.completing
        waiting.subtract(1, ordering: .relaxed)
        return (record, true)
      }
      previous = record
      record = unsafe records[record].next
    }

    record = taken
    while record >= 0 {
      if unsafe records[record].parent == parent {
        let (before, after) = unsafe (records[record].previous, records[record].next)
        if before >= 0 { unsafe records[before].next = after } else { taken = after }
        if after >= 0 { unsafe records[after].previous = before }
        unsafe records[record].previous = -1
        unsafe records[record].next = -1
        unsafe records[record].state = LaunchRecord.completing
        return (record, false)
      }
      record = unsafe records[record].next
    }
    return nil
  }

  /// The request the Launcher took and names by `id`, now the caller's to
  /// answer; with id zero, any request it took. Nil when there is none: the
  /// id is stale, was answered, or is being answered by another thread.
  // Invariant: As `allocate`; the index is checked against the pool before
  // it is used.
  @_semantics("tarwin.context.any")
  mutating func claim(_ id: UInt64) -> Int? {
    lock.lock()
    defer { lock.unlock() }
    var record = taken
    if id != 0 {
      record = Int(id & 0xffff_ffff) - 1
      guard record >= 0, unsafe record < records.count,
        unsafe records[record].state == LaunchRecord.taken,
        unsafe UInt64(records[record].generation) == id >> 32
      else { return nil }
    }
    guard record >= 0 else { return nil }
    let (before, after) = unsafe (records[record].previous, records[record].next)
    if before >= 0 { unsafe records[before].next = after } else { taken = after }
    if after >= 0 { unsafe records[after].previous = before }
    unsafe records[record].previous = -1
    unsafe records[record].next = -1
    unsafe records[record].state = LaunchRecord.completing
    return record
  }
}
