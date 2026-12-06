import TarwinIPC
import TarwinSched

/// One asynchronous operation whose completion will be posted to a port and
/// which a known thread is working on.
public struct PortCompletionWorkSlot {
  var port = -1
  var source: UInt64 = 0
  var operation: UInt64 = 0
  var owner: UInt64 = 0
  /// Bucket heads live in every slot, including free ones.
  var keyHead = -1, keyPrev = -1, keyNext = -1
  var ownerHead = -1, ownerPrev = -1, ownerNext = -1
  /// Position among the port's operations, oldest first.
  var portPrev = -1, portNext = -1
  /// Link in the port's list of operations nobody lends to (`bare`) or of
  /// operations with two or more lenders (`crowded`).
  var shareList = PortCompletionShare.single
  var sharePrev = -1, shareNext = -1
  var lenderHead = -1
  var lenders = 0
  var nextFree = -1

  public init() {}
}

enum PortCompletionShare { case bare, single, crowded }

/// One thread blocked on a port for a completion.
public struct PortCompletionWaiterSlot {
  var thread: UInt64 = 0
  var port = -1
  /// The operation this thread lends to, or -1 while the port has none.
  var work = -1
  /// Whether the scheduler's graph holds this thread's edge.
  var lent = false
  var threadHead = -1, threadPrev = -1, threadNext = -1
  /// Link among the operation's lenders, or among the port's idle waiters.
  var listPrev = -1, listNext = -1
  var nextFree = -1

  public init() {}
}

/// One port with at least one recorded operation or blocked thread.
public struct PortCompletionPortSlot {
  var port: UInt64 = 0
  var portHead = -1, portPrev = -1, portNext = -1
  var workHead = -1, workTail = -1
  var bareHead = -1
  var crowdedHead = -1
  var idleHead = -1
  var works = 0
  var waiters = 0
  var nextFree = -1

  public init() {}
}

/// The outcome of one pairing-table operation in `PortCompletionWaits`
/// (IP-051). The table and the scheduler's propagation graph change together
/// or not at all; `inconsistent` means the graph refused an update the table
/// already made, which is a composition invariant failure, never a reason to
/// retry or to lend twice.
public enum PortCompletionWaitResult: Equatable {
  case done
  /// The operation or the thread is already recorded.
  case duplicate
  /// Nothing is recorded under that identity.
  case absent
  case noSpace
  case invalid
  /// The tables and the graph changed, but the scheduler refused a class
  /// update. The graph is the truth; the composition's invariant is broken.
  case inconsistent
}

/// QoS propagation from threads blocked on a port to the threads producing
/// that port's completions (Tarwin §12.2 rule 3, §16.3).
///
/// An asynchronous operation lends nothing by itself: nobody waits. Once a
/// thread blocks in `Port.wait` or `Port.enter`, it is waiting on a port
/// completion, and the work that will produce one runs at least at its class
/// until the wait ends. The composition records here
///
/// - each operation bound for a port from the moment a known thread works on
///   it (a server thread dequeued an asynchronous `Channel.call` request)
///   until its completion is posted, cancelled or failed, and
/// - each thread from the moment it blocks on the port until it stops
///   waiting.
///
/// The scheduler's graph gives a waiter one edge, so a blocked thread lends to
/// exactly one operation. The pairing keeps this invariant per port: while
/// the port has recorded operations, every blocked thread lends to one of
/// them, and no operation is left without a lender while another has two.
/// A thread that blocks takes an operation nobody lends to, or else the
/// oldest one; when a lender leaves or an operation appears, a lender moves
/// over from a doubly served operation. A port's waiters are a work pool
/// woken one per completion, so with at least as many waiters as operations
/// every operation is raised, and with fewer the ones raised are those the
/// waiters were paired with.
///
/// A `Deadline` waiter lends `UserInteractive`, as in `QueuedServiceWaits`.
/// A thread that blocks on a port while it is itself the worker of the
/// operation it would be paired with stays paired but lends nothing.
///
/// The owner holds the scheduler's propagation lock across every mutating
/// call. Cost of every call follows the threads whose pairing changes, never
/// the number of ports, operations or waiters recorded.
public struct PortCompletionWaits: ~Copyable {
  private let works: IPCPinnedSlab<PortCompletionWorkSlot>
  private let waiters: IPCPinnedSlab<PortCompletionWaiterSlot>
  private let ports: IPCPinnedSlab<PortCompletionPortSlot>
  private var freeWork = -1
  private var freeWaiter = -1
  private var freePort = -1
  public private(set) var workCount = 0
  public private(set) var waiterCount = 0
  public private(set) var portCount = 0

  // Invariant: the three buffers are pinned storage that outlive this table
  // and are never touched outside it; each element is already initialized by
  // the caller as the slot type of its buffer.
  public init?(
    works: UnsafeMutableBufferPointer<PortCompletionWorkSlot>,
    waiters: UnsafeMutableBufferPointer<PortCompletionWaiterSlot>,
    ports: UnsafeMutableBufferPointer<PortCompletionPortSlot>
  ) {
    let worksBased = unsafe works.baseAddress != nil
    let waitersBased = unsafe waiters.baseAddress != nil
    let portsBased = unsafe ports.baseAddress != nil
    guard works.count != 0, waiters.count != 0, ports.count != 0,
      worksBased, waitersBased, portsBased
    else { return nil }
    unsafe self.works = IPCPinnedSlab(works)
    unsafe self.waiters = IPCPinnedSlab(waiters)
    unsafe self.ports = IPCPinnedSlab(ports)
    for index in self.works.indices {
      self.works[index] = PortCompletionWorkSlot()
      self.works[index].nextFree = index + 1 == self.works.count ? -1 : index + 1
    }
    for index in self.waiters.indices {
      self.waiters[index] = PortCompletionWaiterSlot()
      self.waiters[index].nextFree = index + 1 == self.waiters.count ? -1 : index + 1
    }
    for index in self.ports.indices {
      self.ports[index] = PortCompletionPortSlot()
      self.ports[index].nextFree = index + 1 == self.ports.count ? -1 : index + 1
    }
    freeWork = 0
    freeWaiter = 0
    freePort = 0
  }

  // MARK: Hashing

  private static func mixed(_ key: UInt64) -> UInt64 { mixedIdentifier(key) }

  private func keyBucket(_ port: UInt64, _ source: UInt64, _ operation: UInt64) -> Int {
    reducedBucket(
      Self.mixed(
        port ^ (source &* 0x9e37_79b9_7f4a_7c15) ^ (operation &* 0xbf58_476d_1ce4_e5b9)),
      slots: works.count)
  }

  private func ownerBucket(_ owner: UInt64) -> Int {
    reducedBucket(Self.mixed(owner), slots: works.count)
  }

  private func threadBucket(_ thread: UInt64) -> Int {
    reducedBucket(Self.mixed(thread), slots: waiters.count)
  }

  private func portBucket(_ port: UInt64) -> Int {
    reducedBucket(Self.mixed(port), slots: ports.count)
  }

  private func workIndex(port: UInt64, source: UInt64, operation: UInt64) -> Int? {
    var index = works[keyBucket(port, source, operation)].keyHead
    while index >= 0 {
      if ports[works[index].port].port == port, works[index].source == source,
        works[index].operation == operation
      { return index }
      index = works[index].keyNext
    }
    return nil
  }

  private func waiterIndex(_ thread: UInt64) -> Int? {
    var index = waiters[threadBucket(thread)].threadHead
    while index >= 0 {
      if waiters[index].thread == thread { return index }
      index = waiters[index].threadNext
    }
    return nil
  }

  private func portIndex(_ port: UInt64) -> Int? {
    var index = ports[portBucket(port)].portHead
    while index >= 0 {
      if ports[index].port == port { return index }
      index = ports[index].portNext
    }
    return nil
  }

  // MARK: Port records

  private mutating func portRecord(_ port: UInt64) -> Int? {
    if let existing = portIndex(port) { return existing }
    let free = freePort
    guard free >= 0 else { return nil }
    freePort = ports[free].nextFree
    let head = ports[free].portHead
    ports[free] = PortCompletionPortSlot()
    ports[free].portHead = head
    ports[free].port = port
    let bucket = portBucket(port)
    ports[free].portNext = ports[bucket].portHead
    if ports[free].portNext >= 0 { ports[ports[free].portNext].portPrev = free }
    ports[bucket].portHead = free
    portCount += 1
    return free
  }

  private mutating func releasePortIfEmpty(_ index: Int) {
    guard ports[index].works == 0, ports[index].waiters == 0 else { return }
    let previous = ports[index].portPrev
    let next = ports[index].portNext
    if previous >= 0 {
      ports[previous].portNext = next
    } else {
      ports[portBucket(ports[index].port)].portHead = next
    }
    if next >= 0 { ports[next].portPrev = previous }
    ports[index].port = 0
    ports[index].portPrev = -1
    ports[index].portNext = -1
    ports[index].nextFree = freePort
    freePort = index
    portCount -= 1
  }

  // MARK: Share lists (bare and crowded operations of a port)

  private mutating func setShare(_ work: Int, _ share: PortCompletionShare) {
    let port = works[work].port
    let old = works[work].shareList
    guard old != share else { return }
    if old != .single {
      let previous = works[work].sharePrev
      let next = works[work].shareNext
      if previous >= 0 {
        works[previous].shareNext = next
      } else if old == .bare {
        ports[port].bareHead = next
      } else {
        ports[port].crowdedHead = next
      }
      if next >= 0 { works[next].sharePrev = previous }
      works[work].sharePrev = -1
      works[work].shareNext = -1
    }
    works[work].shareList = share
    if share != .single {
      let head = share == .bare ? ports[port].bareHead : ports[port].crowdedHead
      works[work].shareNext = head
      if head >= 0 { works[head].sharePrev = work }
      if share == .bare {
        ports[port].bareHead = work
      } else {
        ports[port].crowdedHead = work
      }
    }
  }

  private mutating func refreshShare(_ work: Int) {
    let count = works[work].lenders
    setShare(work, count == 0 ? .bare : count == 1 ? .single : .crowded)
  }

  // MARK: Idle and lender lists

  private mutating func pushIdle(_ waiter: Int) {
    let port = waiters[waiter].port
    waiters[waiter].work = -1
    waiters[waiter].listPrev = -1
    waiters[waiter].listNext = ports[port].idleHead
    if ports[port].idleHead >= 0 { waiters[ports[port].idleHead].listPrev = waiter }
    ports[port].idleHead = waiter
  }

  private mutating func unlinkList(_ waiter: Int) {
    let previous = waiters[waiter].listPrev
    let next = waiters[waiter].listNext
    if previous >= 0 {
      waiters[previous].listNext = next
    } else if waiters[waiter].work >= 0 {
      works[waiters[waiter].work].lenderHead = next
    } else {
      ports[waiters[waiter].port].idleHead = next
    }
    if next >= 0 { waiters[next].listPrev = previous }
    waiters[waiter].listPrev = -1
    waiters[waiter].listNext = -1
  }

  private static func carried(_ base: UInt8?) -> UInt8? {
    guard let base, (SchedClass.background...SchedClass.deadline).contains(base) else { return nil }
    return min(base, SchedClass.interactive)
  }

  private static func cascade(
    from owner: UInt64, graph: borrowing WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    graph.forEachPropagationUpdate(
      from: owner, baseClass: { carried(baseClass($0)) }, body: apply)
  }

  /// Pair a waiter that is in no list with an operation and lend to its
  /// worker. Returns false when the scheduler refused an update.
  private mutating func attach(
    _ waiter: Int, to work: Int, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    waiters[waiter].work = work
    waiters[waiter].listPrev = -1
    waiters[waiter].listNext = works[work].lenderHead
    if works[work].lenderHead >= 0 { waiters[works[work].lenderHead].listPrev = waiter }
    works[work].lenderHead = waiter
    works[work].lenders += 1
    refreshShare(work)
    let thread = waiters[waiter].thread
    let owner = works[work].owner
    guard thread != owner,
      let waiterClass = Self.carried(baseClass(thread)),
      let ownerClass = Self.carried(baseClass(owner)),
      graph.begin(
        .portCompletion, waiter: thread, owner: owner, waiterClass: waiterClass,
        ownerClass: ownerClass) != nil
    else {
      waiters[waiter].lent = false
      return true
    }
    waiters[waiter].lent = true
    return Self.cascade(from: owner, graph: graph, baseClass: baseClass, apply: apply)
  }

  /// Unpair a waiter from its operation and stop lending. The waiter is left
  /// in no list. Returns false when the scheduler refused an update.
  private mutating func detach(
    _ waiter: Int, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    let work = waiters[waiter].work
    unlinkList(waiter)
    waiters[waiter].work = -1
    works[work].lenders -= 1
    refreshShare(work)
    guard waiters[waiter].lent else { return true }
    waiters[waiter].lent = false
    let owner = works[work].owner
    guard graph.end(.portCompletion, waiter: waiters[waiter].thread, owner: owner) else {
      return true
    }
    return Self.cascade(from: owner, graph: graph, baseClass: baseClass, apply: apply)
  }

  /// Where a thread that starts lending on this port goes: an operation
  /// nobody lends to, or else the oldest one.
  private func target(port: Int) -> Int {
    ports[port].bareHead >= 0 ? ports[port].bareHead : ports[port].workHead
  }

  /// Give a bare operation one lender from a crowded one, if the port has one.
  private mutating func rebalance(
    port: Int, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    let bare = ports[port].bareHead
    let crowded = ports[port].crowdedHead
    guard bare >= 0, crowded >= 0 else { return true }
    let mover = works[crowded].lenderHead
    let first = detach(mover, graph: &graph, baseClass: baseClass, apply: apply)
    let second = attach(mover, to: bare, graph: &graph, baseClass: baseClass, apply: apply)
    return first && second
  }

  // MARK: Operations

  /// Thread `owner` started working on an operation whose completion goes to
  /// `port`. `source` and `operation` name it (for an asynchronous
  /// `Channel.call`, the Service and the transaction). `baseClass` returns a
  /// thread's own class or nil for an unknown thread; `apply` installs a
  /// thread's propagated class in the scheduler.
  public mutating func beginWork(
    port: UInt64, source: UInt64, operation: UInt64, owner: UInt64,
    graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> PortCompletionWaitResult {
    guard port != 0, source != 0, operation != 0, owner != 0 else { return .invalid }
    guard workIndex(port: port, source: source, operation: operation) == nil else {
      return .duplicate
    }
    let free = freeWork
    guard free >= 0, let record = portRecord(port) else { return .noSpace }
    freeWork = works[free].nextFree
    works[free].nextFree = -1
    works[free].port = record
    works[free].source = source
    works[free].operation = operation
    works[free].owner = owner
    works[free].lenders = 0
    works[free].lenderHead = -1
    works[free].shareList = .single

    let key = keyBucket(port, source, operation)
    works[free].keyPrev = -1
    works[free].keyNext = works[key].keyHead
    if works[free].keyNext >= 0 { works[works[free].keyNext].keyPrev = free }
    works[key].keyHead = free

    let ownerHead = ownerBucket(owner)
    works[free].ownerPrev = -1
    works[free].ownerNext = works[ownerHead].ownerHead
    if works[free].ownerNext >= 0 { works[works[free].ownerNext].ownerPrev = free }
    works[ownerHead].ownerHead = free

    works[free].portNext = -1
    works[free].portPrev = ports[record].workTail
    if ports[record].workTail >= 0 {
      works[ports[record].workTail].portNext = free
    } else {
      ports[record].workHead = free
    }
    ports[record].workTail = free
    ports[record].works += 1
    workCount += 1
    refreshShare(free)

    var consistent = true
    if ports[record].idleHead >= 0 {
      // The port had no operation: every blocked thread now waits for this one.
      while ports[record].idleHead >= 0 {
        let waiter = ports[record].idleHead
        unlinkList(waiter)
        if !attach(waiter, to: free, graph: &graph, baseClass: baseClass, apply: apply) {
          consistent = false
        }
      }
    } else if !rebalance(port: record, graph: &graph, baseClass: baseClass, apply: apply) {
      consistent = false
    }
    return consistent ? .done : .inconsistent
  }

  private mutating func removeWork(
    _ work: Int, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    let record = works[work].port
    let owner = works[work].owner
    var consistent = true

    // Take the lenders off first, without re-pairing, so that the operation
    // can leave the port's lists before any of them looks for a new one.
    var orphans = works[work].lenderHead
    works[work].lenderHead = -1
    works[work].lenders = 0
    var lentAny = false
    var scan = orphans
    while scan >= 0 {
      if waiters[scan].lent {
        waiters[scan].lent = false
        if graph.end(.portCompletion, waiter: waiters[scan].thread, owner: owner) {
          lentAny = true
        }
      }
      waiters[scan].work = -1
      scan = waiters[scan].listNext
    }
    if lentAny, !Self.cascade(from: owner, graph: graph, baseClass: baseClass, apply: apply) {
      consistent = false
    }

    setShare(work, .single)
    let keyPrev = works[work].keyPrev
    let keyNext = works[work].keyNext
    if keyPrev >= 0 {
      works[keyPrev].keyNext = keyNext
    } else {
      works[
        keyBucket(
          ports[works[work].port].port, works[work].source, works[work].operation)
      ].keyHead = keyNext
    }
    if keyNext >= 0 { works[keyNext].keyPrev = keyPrev }
    let ownerPrev = works[work].ownerPrev
    let ownerNext = works[work].ownerNext
    if ownerPrev >= 0 {
      works[ownerPrev].ownerNext = ownerNext
    } else {
      works[ownerBucket(owner)].ownerHead = ownerNext
    }
    if ownerNext >= 0 { works[ownerNext].ownerPrev = ownerPrev }
    let portPrev = works[work].portPrev
    let portNext = works[work].portNext
    if portPrev >= 0 {
      works[portPrev].portNext = portNext
    } else {
      ports[record].workHead = portNext
    }
    if portNext >= 0 {
      works[portNext].portPrev = portPrev
    } else {
      ports[record].workTail = portPrev
    }
    ports[record].works -= 1
    works[work].port = -1
    works[work].source = 0
    works[work].operation = 0
    works[work].owner = 0
    works[work].keyPrev = -1
    works[work].keyNext = -1
    works[work].ownerPrev = -1
    works[work].ownerNext = -1
    works[work].portPrev = -1
    works[work].portNext = -1
    works[work].nextFree = freeWork
    freeWork = work
    workCount -= 1

    while orphans >= 0 {
      let waiter = orphans
      orphans = waiters[waiter].listNext
      waiters[waiter].listPrev = -1
      waiters[waiter].listNext = -1
      if ports[record].works == 0 {
        pushIdle(waiter)
      } else if !attach(
        waiter, to: target(port: record), graph: &graph, baseClass: baseClass, apply: apply)
      {
        consistent = false
      }
    }
    releasePortIfEmpty(record)
    return consistent
  }

  /// The operation's completion was posted, or it was cancelled or failed.
  /// `(port, source, operation)` is matched exactly: equal serials issued by
  /// different completion ports never end one another. Its lenders move to
  /// the port's other operations, or lend nothing when there are none.
  public mutating func endWork(
    port: UInt64, source: UInt64, operation: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> PortCompletionWaitResult {
    guard let work = workIndex(port: port, source: source, operation: operation) else {
      return .absent
    }
    return removeWork(work, graph: &graph, baseClass: baseClass, apply: apply)
      ? .done : .inconsistent
  }

  /// Thread `thread` is exiting. Every operation it was working on leaves the
  /// table: nobody is producing its completion until another thread takes it
  /// up, which is a new `beginWork`. Returns how many operations were removed,
  /// or nil when the scheduler refused an update. Cost follows the operations
  /// this thread holds and their lenders.
  public mutating func releaseOwner(
    _ thread: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Int? {
    guard thread != 0 else { return 0 }
    var removed = 0
    var consistent = true
    let bucket = ownerBucket(thread)
    var index = works[bucket].ownerHead
    while index >= 0 {
      let next = works[index].ownerNext
      if works[index].owner == thread {
        if !removeWork(index, graph: &graph, baseClass: baseClass, apply: apply) {
          consistent = false
        }
        removed += 1
      }
      index = next
    }
    return consistent ? removed : nil
  }

  /// Thread `waiter` blocks on `port` for a completion.
  public mutating func block(
    port: UInt64, waiter: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> PortCompletionWaitResult {
    guard port != 0, waiter != 0 else { return .invalid }
    guard waiterIndex(waiter) == nil else { return .duplicate }
    let free = freeWaiter
    guard free >= 0, let record = portRecord(port) else { return .noSpace }
    freeWaiter = waiters[free].nextFree
    waiters[free].nextFree = -1
    waiters[free].thread = waiter
    waiters[free].port = record
    waiters[free].work = -1
    waiters[free].lent = false
    let bucket = threadBucket(waiter)
    waiters[free].threadPrev = -1
    waiters[free].threadNext = waiters[bucket].threadHead
    if waiters[free].threadNext >= 0 { waiters[waiters[free].threadNext].threadPrev = free }
    waiters[bucket].threadHead = free
    ports[record].waiters += 1
    waiterCount += 1
    guard ports[record].works != 0 else {
      pushIdle(free)
      return .done
    }
    return attach(
      free, to: target(port: record), graph: &graph, baseClass: baseClass, apply: apply)
      ? .done : .inconsistent
  }

  /// The thread stopped waiting: a completion woke it, its timeout expired or
  /// the wait was interrupted.
  public mutating func unblock(
    waiter: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> PortCompletionWaitResult {
    guard let index = waiterIndex(waiter) else { return .absent }
    let record = waiters[index].port
    var consistent = true
    if waiters[index].work >= 0 {
      if !detach(index, graph: &graph, baseClass: baseClass, apply: apply) { consistent = false }
      if !rebalance(port: record, graph: &graph, baseClass: baseClass, apply: apply) {
        consistent = false
      }
    } else {
      unlinkList(index)
    }
    let previous = waiters[index].threadPrev
    let next = waiters[index].threadNext
    if previous >= 0 {
      waiters[previous].threadNext = next
    } else {
      waiters[threadBucket(waiter)].threadHead = next
    }
    if next >= 0 { waiters[next].threadPrev = previous }
    waiters[index].thread = 0
    waiters[index].port = -1
    waiters[index].threadPrev = -1
    waiters[index].threadNext = -1
    waiters[index].nextFree = freeWaiter
    freeWaiter = index
    ports[record].waiters -= 1
    waiterCount -= 1
    releasePortIfEmpty(record)
    return consistent ? .done : .inconsistent
  }

  /// The blocked thread's own class changed.
  public func reclassify(
    waiter: UInt64, graph: borrowing WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> PortCompletionWaitResult {
    guard let index = waiterIndex(waiter) else { return .absent }
    guard waiters[index].lent else { return .done }
    guard let waiterClass = Self.carried(baseClass(waiter)),
      graph.reclassify(waiter: waiter, to: waiterClass)
    else { return .invalid }
    return Self.cascade(
      from: works[waiters[index].work].owner, graph: graph, baseClass: baseClass, apply: apply)
      ? .done : .inconsistent
  }

  // MARK: Queries

  /// The thread working on the operation a blocked thread is paired with.
  public func worker(for waiter: UInt64) -> UInt64? {
    guard let index = waiterIndex(waiter), waiters[index].work >= 0 else { return nil }
    return works[waiters[index].work].owner
  }

  /// How many blocked threads are paired with an operation, or nil when the
  /// operation is not recorded.
  public func lenders(port: UInt64, source: UInt64, operation: UInt64) -> Int? {
    workIndex(port: port, source: source, operation: operation).map { works[$0].lenders }
  }

  /// The thread recorded as working on an operation.
  public func owner(port: UInt64, source: UInt64, operation: UInt64) -> UInt64? {
    workIndex(port: port, source: source, operation: operation).map { works[$0].owner }
  }
}
