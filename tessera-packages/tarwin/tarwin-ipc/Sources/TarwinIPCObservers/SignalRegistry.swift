import TarwinIPC
import TarwinObject

/// Initialized storage for one observer list. The optional payload lets the
/// compiler own the list's lifetime: a registry slot is initialized before
/// the table exists, filled when the first observer is armed and emptied when
/// the list is released, with no manually initialized or deinitialized memory.
public struct SignalObserverStorage: ~Copyable {
  fileprivate var list: SignalObservers?
  public init() { self.list = nil }
}

/// Kernel registry binding observable objects to their async-waiter lists.
/// Objects carry no observer storage of their own: the registry owns one
/// small FIFO per object, created lazily on the first Object.waitAsync and
/// reclaimed when the object is destroyed. Entries key on the never-reused
/// KOID but evaluate through the pinned header, so a destroy must reach the
/// registry before the object's storage can be recycled.
///
/// Locking: the caller holds the object's observer lock across every use of
/// a vended entry, exactly as if the list were embedded in the object. Port
/// locks are taken inside the evaluation, never the other way round.
public struct SignalRegistry: ~Copyable {
  public static var observerSlotsPerObject: Int { 8 }

  /// Bookkeeping for one slab position. Public only so callers can allocate
  /// the backing storage; the contents are registry-private in practice.
  public struct Entry {
    public var koid: UInt64 = 0
    public var live = false
    /// Bucket heads live in every slot, including free ones; the prev/next
    /// chains link only live object entries. This keeps lookup and reuse
    /// allocation-free without scanning unrelated registry capacity.
    var bucketHead = -1, hashPrev = -1, hashNext = -1
    var freeNext = -1
    public init() {}
  }

  private let entries: IPCPinnedSlab<Entry>
  /// Initialized fixed storage: position i has a live SignalObservers payload
  /// exactly while entries[i].live. The optional payload owns the lifetime.
  private let observers: IPCPinnedSlab<SignalObserverStorage>
  private let slotStorage: IPCPinnedSlab<ObserverSlot>
  private var freeHead = -1
  public private(set) var count = 0

  /// Fixed slab: capacity objects, each with observerSlotsPerObject wait
  /// slots. All storage is caller-owned, initialized and pinned, and must
  /// outlive the registry; the compiler-owned optional payload of every
  /// observer storage position starts empty.
  public init?(
    entries: UnsafeMutableBufferPointer<ObserverSlot>,
    index: UnsafeMutableBufferPointer<Entry>,
    observers storage: UnsafeMutableBufferPointer<SignalObserverStorage>
  ) {
    guard !entries.isEmpty, index.count == storage.count,
      entries.count == index.count * Self.observerSlotsPerObject,
      unsafe index.baseAddress != nil, unsafe storage.baseAddress != nil, unsafe entries.baseAddress != nil
    else { return nil }
    self.entries = unsafe IPCPinnedSlab(index)
    self.observers = unsafe IPCPinnedSlab(storage)
    unsafe slotStorage = IPCPinnedSlab(entries)
    for i in index.indices {
      self.entries[i] = Entry()
      self.entries[i].freeNext = i + 1 == index.count ? -1 : i + 1
    }
    freeHead = index.isEmpty ? -1 : 0
  }

  /// Split-mix boot-unique object identifiers before reducing them modulo the
  /// fixed slab count. Exact stored KOIDs remain authoritative after bucketing.
  private func bucket(_ koid: UInt64) -> Int {
    fixedBucket(koid, slots: entries.count)
  }

  private mutating func linkEntry(_ index: Int, koid: UInt64) {
    let home = bucket(koid)
    entries[index].hashPrev = -1
    entries[index].hashNext = entries[home].bucketHead
    if entries[index].hashNext >= 0 {
      entries[entries[index].hashNext].hashPrev = index
    }
    entries[home].bucketHead = index
  }

  private mutating func unlinkEntry(_ index: Int, koid: UInt64) {
    let home = bucket(koid)
    let previous = entries[index].hashPrev
    let next = entries[index].hashNext
    if previous >= 0 { entries[previous].hashNext = next }
    else { entries[home].bucketHead = next }
    if next >= 0 { entries[next].hashPrev = previous }
    entries[index].hashPrev = -1
    entries[index].hashNext = -1
  }

  private func slot(for koid: UInt64) -> Int? {
    var index = entries[bucket(koid)].bucketHead
    while index >= 0 {
      if entries[index].live && entries[index].koid == koid { return index }
      index = entries[index].hashNext
    }
    return nil
  }

  /// The storage address of a live list. The registry slab is pinned and a
  /// live payload never moves until the caller's observer lock releases it,
  /// so the borrowed pointer is valid exactly for the lock scope the type
  /// contract already states.
  // Invariant: `index` is inside the slab and names a live entry; the caller
  // does not let the pointer outlive the registry lock under which it asked.
  private func pointer(toLiveListAt index: Int) -> UnsafeMutablePointer<SignalObservers>? {
    guard entries[index].live, observers[index].list != nil else { return nil }
    return unsafe withUnsafeMutablePointer(to: &observers[index].list!) { unsafe $0 }
  }

  /// The live observer list for an object, or nil when none is registered.
  /// nil means no waiters exist, so a signal change needs no work at all.
  /// The pointer borrows the registry and dies with the caller's lock scope.
  public func lookup(_ koid: UInt64) -> UnsafeMutablePointer<SignalObservers>? {
    guard let i = slot(for: koid) else { return nil }
    return unsafe pointer(toLiveListAt: i)
  }

  /// Vend the observer list for an object, creating it on first use. nil
  /// means slab exhaustion, which callers arming a wait map to the limit
  /// error.
  public mutating func vend(
    for object: UnsafePointer<ObjectHeader>
  ) -> UnsafeMutablePointer<SignalObservers>? {
    if let existing = unsafe slot(for: object.pointee.koid) {
      return unsafe pointer(toLiveListAt: existing)
    }
    let i = freeHead
    guard i >= 0 else { return nil }
    freeHead = entries[i].freeNext
    entries[i].freeNext = -1
    entries[i].koid = unsafe object.pointee.koid
    entries[i].live = true
    unsafe linkEntry(i, koid: object.pointee.koid)
    let base = i * Self.observerSlotsPerObject
    let storage = slotStorage.slice(base..<base + Self.observerSlotsPerObject)
    observers[i].list = unsafe SignalObservers(object: object, storage: storage)
    count += 1
    return unsafe pointer(toLiveListAt: i)
  }

  /// Resolve a ring-carried Object.waitAsync source, vend its observer list
  /// and arm it in the port whose ring carried the operation. The caller holds
  /// the registry/object synchronization and the destination port lock. The
  /// object pin is retained across arming so the lazily vended list cannot
  /// observe recycled header storage. A list left empty by immediate one-shot
  /// completion or rejected arming is released again.
  public mutating func armInPort(
    process: UInt64, source: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    guard mask != 0 else { return SignalRingArmResult(status: .invalidArgument, wake: 0) }
    switch table.reader.pinWithinEpoch(source, kind: 0, need: 128) {
    case .invalidHandle: return SignalRingArmResult(status: .invalidHandle, wake: 0)
    case .wrongType: return SignalRingArmResult(status: .wrongType, wake: 0)
    case .accessDenied: return SignalRingArmResult(status: .denied, wake: 0)
    case .found(let ref):
      let koid = unsafe ref.header.pointee.koid
      guard let list = unsafe vend(for: ref.header) else {
        unsafe ref.drop { _ in preconditionFailure("lost locked ring-wait source") }
        return SignalRingArmResult(status: .limit, wake: 0)
      }
      let result = unsafe list.pointee.armInPort(
        process: process, source: source, mask: mask, mode: mode,
        key: key, table: table, at: now, port: port, queue: &queue)
      unsafe ref.drop { _ in preconditionFailure("lost locked ring-wait source") }
      if unsafe list.pointee.count == 0, let index = slot(for: koid) { release(index) }
      return result
    }
  }

  /// Evaluate every waiter of the object after a signal change. A missing
  /// entry is the common no-waiters fast path. The caller holds the object's
  /// observer lock and supplies the port registry for completions.
  public mutating func changed<P: SignalPorts & ~Copyable>(
    _ koid: UInt64, at now: UInt64, ports: inout P
  ) {
    guard let i = slot(for: koid) else { return }
    guard let list = unsafe pointer(toLiveListAt: i) else { return }
    unsafe list.pointee.changed(at: now, ports: &ports)
    if unsafe list.pointee.count == 0 { release(i) }
  }

  /// Cancel every waiter of a dying object and release its entry. Must run
  /// before the object's storage is recycled: waiters evaluate through the
  /// header and a recycled header would resurrect them against the wrong
  /// object.
  public mutating func destroy<P: SignalPorts & ~Copyable>(
    _ koid: UInt64, at now: UInt64, ports: inout P
  ) {
    guard let i = slot(for: koid) else { return }
    guard let list = unsafe pointer(toLiveListAt: i) else { return }
    unsafe list.pointee.destroy(at: now, ports: &ports)
    release(i)
  }

  private mutating func release(_ i: Int) {
    _ = observers[i].list.take()
    unlinkEntry(i, koid: entries[i].koid)
    let bucketHead = entries[i].bucketHead
    entries[i] = Entry()
    entries[i].bucketHead = bucketHead
    entries[i].freeNext = freeHead
    freeHead = i
    count -= 1
  }

  /// A completion consumed or cancelled on a port routes back to the waiter.
  public mutating func consumed<P: SignalPorts & ~Copyable>(
    _ koid: UInt64, op: PortOperation, port: UInt64, at now: UInt64, ports: inout P
  ) {
    guard let i = slot(for: koid) else { return }
    guard let list = unsafe pointer(toLiveListAt: i) else { return }
    unsafe list.pointee.consumed(op, port: port, at: now, ports: &ports)
    if unsafe list.pointee.count == 0 { release(i) }
  }

  public mutating func cancelled<P: SignalPorts & ~Copyable>(
    _ koid: UInt64, op: PortOperation, port: UInt64, at now: UInt64, ports: inout P
  ) {
    guard let i = slot(for: koid) else { return }
    guard let list = unsafe pointer(toLiveListAt: i) else { return }
    unsafe list.pointee.cancelled(op, port: port, at: now, ports: &ports)
    if unsafe list.pointee.count == 0 { release(i) }
  }

  public mutating func portClosed(_ koid: UInt64, op: PortOperation, port: UInt64) {
    guard let i = slot(for: koid) else { return }
    guard let list = unsafe pointer(toLiveListAt: i) else { return }
    unsafe list.pointee.portClosed(op, port: port)
    if unsafe list.pointee.count == 0 { release(i) }
  }
}
