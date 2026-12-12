import Synchronization
import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSync

/// The space's bookkeeping for one call table of the pool.
public struct KernelCallLink {
  // Under the space's gate.
  fileprivate var next = -1  // the free chain
  fileprivate var position = -1  // in the deadline heap, -1 when not in it
  fileprivate var deadline = UInt64.max  // the heap's key
  // Under the lock of the pair the table is bound to; -1 when it is free.
  fileprivate var end = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// What became of a call the space was asked to take on.
public enum KernelCallBegin: Equatable {
  /// The transaction is reserved; the request is not visible yet.
  case reserved(ChannelCallReservation)
  /// The end has as many calls outstanding as an end may have, or every
  /// call table of the pool is in use: `ShouldWait`.
  case noSpace
  /// The deadline had already passed: `Timeout`, and nothing is reserved.
  case expired
  /// A zero or already outstanding transaction, or no owning process.
  case invalid
}

/// The asynchronous `Channel.call` transactions of the native kernel's
/// channel ends (Tarwin §16.4 rule 2, §16.5): which calls are outstanding on
/// an end, where their replies go and when they expire.
///
/// Nothing is allocated. An end with outstanding calls holds one
/// `ChannelCallTable` from a fixed pool, taken with its first call and
/// returned with its last, so the pool is sized by the ends that have calls
/// in flight at once, not by the channels that exist. The table of an end is
/// found from the end's index in the channel space (one load), a call in it
/// by its transaction through the table's own chains, and the table whose
/// call expires next from a heap of tables keyed by their earliest deadline:
/// taking a call on or ending one moves one table in that heap, which is
/// logarithmic in the tables in use and constant when deadlines are taken on
/// in time order, as they are. No operation looks at another end's calls.
///
/// Every operation on an end runs under the lock of that end's pair
/// (`KernelChannelSpace.withPair`), which the caller holds; that lock is
/// what makes a reply, a deadline, a cancellation and a close of the peer
/// exclusive, so each call ends exactly once. The space's own gate is a leaf
/// below it. The kernel programs a timer for `nextDeadline` and calls
/// `expire` when it is reached.
@safe
public struct KernelCallSpace: ~Copyable, @unchecked Sendable {
  public let channels: UnsafePointer<KernelChannelSpace>
  /// The calls one end may have outstanding at once.
  public let callsPerEnd: Int

  private let tables: ChannelSlab<ChannelCallTable>
  private let links: ChannelSlab<KernelCallLink>
  private let bound: ChannelSlab<Int>
  private let heap: ChannelSlab<Int>

  private let gate = KernelSpinLock()
  // Under the gate.
  private let freeHead = Atomic<Int>(-1)
  private let heapCount = Atomic<Int>(0)
  // Read without the gate.
  private let earliest = Atomic<UInt64>(.max)
  private let inUse = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. For `t` call tables of `k` calls each:
  /// `tables`, `links` and `heap` hold `t`, `transactions` and `calls` hold
  /// `t * k` (at most 1,024 per table), and `bound` holds one entry per
  /// channel end of `channels` (`endCount`). Nothing needs to be
  /// initialized. `channels` outlives this space.
  // Invariant: The caller's promise above, taken once. Every region formed
  // below is inside the counts just checked.
  @_semantics("tarwin.context.any")
  public init?(
    channels: UnsafePointer<KernelChannelSpace>,
    tables: UnsafeMutableBufferPointer<ChannelCallTable>,
    links: UnsafeMutableBufferPointer<KernelCallLink>,
    heap: UnsafeMutableBufferPointer<Int>,
    transactions: UnsafeMutableBufferPointer<ServiceTransactionSlot>,
    calls: UnsafeMutableBufferPointer<ChannelCallSlot>,
    bound: UnsafeMutableBufferPointer<Int>
  ) {
    let count = tables.count
    guard count > 0, links.count == count, heap.count == count,
      transactions.count == calls.count, calls.count % count == 0,
      calls.count / count >= 1, calls.count / count <= 1024,
      unsafe bound.count == channels.pointee.endCount,
      let tableSlab = unsafe ChannelSlab(tables), let linkSlab = unsafe ChannelSlab(links),
      let heapSlab = unsafe ChannelSlab(heap), let boundSlab = unsafe ChannelSlab(bound),
      let transactionBase = transactions.baseAddress, let callBase = calls.baseAddress
    else { return nil }
    let each = calls.count / count
    unsafe transactions.initialize(repeating: ServiceTransactionSlot())
    unsafe calls.initialize(repeating: ChannelCallSlot())
    unsafe bound.initialize(repeating: -1)
    unsafe heap.initialize(repeating: -1)
    for index in 0..<count {
      guard
        let table = unsafe ChannelCallTable(
          transactions: UnsafeMutableBufferPointer(
            start: transactionBase + index * each, count: each),
          calls: UnsafeMutableBufferPointer(start: callBase + index * each, count: each))
      else { return nil }
      tableSlab.initialize(index, to: table)
      var link = KernelCallLink()
      link.next = index + 1 == count ? -1 : index + 1
      linkSlab.initialize(index, to: link)
    }
    unsafe self.channels = channels
    callsPerEnd = each
    self.tables = tableSlab
    self.links = linkSlab
    self.bound = boundSlab
    self.heap = heapSlab
    freeHead.store(0, ordering: .relaxed)
  }

  /// The call tables the pool holds, and how many are bound to an end.
  public var tableCount: Int { @_semantics("tarwin.context.any") get { tables.count } }
  public var boundCount: Int {
    @_semantics("tarwin.context.any") get { inUse.load(ordering: .relaxed) }
  }

  /// The earliest deadline of any outstanding call, `.max` when none has
  /// one. One load; the kernel's timer is programmed for it.
  public var nextDeadline: UInt64 {
    @_semantics("tarwin.context.any") get { earliest.load(ordering: .acquiring) }
  }

  // MARK: The deadline heap (under the gate)

  @_semantics("tarwin.context.any")
  private func place(_ table: Int, at position: Int) {
    heap[position] = table
    links[table].position = position
  }

  @_semantics("tarwin.context.any")
  private func siftUp(_ start: Int) {
    var position = start
    let table = heap[position]
    let key = links[table].deadline
    while position > 0 {
      let parent = (position - 1) / 2
      guard links[heap[parent]].deadline > key else { break }
      place(heap[parent], at: position)
      position = parent
    }
    place(table, at: position)
  }

  @_semantics("tarwin.context.any")
  private func siftDown(_ start: Int) {
    let count = heapCount.load(ordering: .relaxed)
    var position = start
    let table = heap[position]
    let key = links[table].deadline
    while true {
      var child = position * 2 + 1
      guard child < count else { break }
      if child + 1 < count, links[heap[child + 1]].deadline < links[heap[child]].deadline {
        child += 1
      }
      guard links[heap[child]].deadline < key else { break }
      place(heap[child], at: position)
      position = child
    }
    place(table, at: position)
  }

  /// Give `table` the key `deadline` (`.max`: it has none and leaves the
  /// heap) and publish the earliest.
  @_semantics("tarwin.context.any")
  private func reschedule(_ table: Int, _ deadline: UInt64) {
    gate.lock()
    let had = links[table].deadline
    if had != deadline {
      links[table].deadline = deadline
      let position = links[table].position
      if deadline == .max {
        // Leave: the last entry takes the place.
        let last = heapCount.load(ordering: .relaxed) - 1
        heapCount.store(last, ordering: .relaxed)
        links[table].position = -1
        if position != last {
          place(heap[last], at: position)
          siftUp(position)
          // Whatever now stands at `position` is no later than the subtree
          // below it unless the moved entry stayed, which this settles.
          siftDown(position)
        }
      } else if position == -1 {
        let at = heapCount.load(ordering: .relaxed)
        heapCount.store(at + 1, ordering: .relaxed)
        place(table, at: at)
        siftUp(at)
      } else if deadline < had {
        siftUp(position)
      } else {
        siftDown(position)
      }
      earliest.store(
        heapCount.load(ordering: .relaxed) == 0 ? .max : links[heap[0]].deadline,
        ordering: .releasing)
    }
    gate.unlock()
  }

  // MARK: Binding (under the pair's lock)

  /// The table of `end`, taking one from the pool when it has none.
  @_semantics("tarwin.context.any")
  private func bind(_ end: Int) -> Int {
    let have = bound[end]
    if have != -1 { return have }
    gate.lock()
    let table = freeHead.load(ordering: .relaxed)
    if table != -1 { freeHead.store(links[table].next, ordering: .relaxed) }
    gate.unlock()
    guard table != -1 else { return -1 }
    links[table].end = end
    bound[end] = table
    inUse.wrappingAdd(1, ordering: .relaxed)
    return table
  }

  /// After a call left `table`: follow its earliest deadline, and return the
  /// table to the pool when that was its last call.
  @_semantics("tarwin.context.any")
  private func left(_ table: Int, _ end: Int) {
    reschedule(table, tables[table].nextDeadline ?? .max)
    guard tables[table].count == 0 else { return }
    bound[end] = -1
    links[table].end = -1
    gate.lock()
    links[table].next = freeHead.load(ordering: .relaxed)
    freeHead.store(table, ordering: .relaxed)
    gate.unlock()
    inUse.wrappingSubtract(1, ordering: .relaxed)
  }

  // MARK: Calls of one end (under the pair's lock)

  /// The calls outstanding on `end`.
  @_semantics("tarwin.context.any")
  public func count(end: Int) -> Int {
    let table = bound[end]
    return table == -1 ? 0 : tables[table].count
  }

  /// Reserve `transaction` on `end` before its request can be seen (the
  /// order of `ChannelCallTable`): the caller then reserves the call's
  /// completion with the reservation's attachment and calls `activate`, or
  /// `abandon` when the port has no room. Binding a previously unused end
  /// measures pool storage first, as creation of its transaction state must;
  /// once that storage exists, deadline and duplicate validation precede the
  /// end's own call bound and never consume capacity.
  @_semantics("tarwin.context.any")
  public func begin(
    end: Int, transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64,
    response: ChannelCallResponse, now: UInt64
  ) -> KernelCallBegin {
    let table = bind(end)
    guard table != -1 else { return .noSpace }
    let result = tables[table].begin(
      transaction: transaction, deadline: deadline, port: port, key: key, response: response,
      now: now)
    switch result {
    case .reserved(let reservation):
      reschedule(table, tables[table].nextDeadline ?? .max)
      return .reserved(reservation)
    case .noSpace:
      left(table, end)
      return .noSpace
    case .expired:
      left(table, end)
      return .expired
    case .invalidTransaction, .invalidProcess, .duplicate:
      left(table, end)
      return .invalid
    }
  }

  /// Pair the completion operation with a reserved call. False when the
  /// reservation is not one `begin` returned for this end and still holds.
  @_semantics("tarwin.context.any")
  public func activate(end: Int, _ reservation: ChannelCallReservation, operation: PortOperation)
    -> Bool
  {
    let table = bound[end]
    return table != -1 && tables[table].activate(reservation, operation: operation)
  }

  /// Give up a reserved call that was never activated.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func abandon(end: Int, _ reservation: ChannelCallReservation) -> Bool {
    let table = bound[end]
    guard table != -1, tables[table].abandon(reservation) else { return false }
    left(table, end)
    return true
  }

  /// True when `transaction` names a call outstanding on `end`. Nothing
  /// changes: a write that turns out to be malformed ends no call.
  @_semantics("tarwin.context.any")
  public func wouldMatch(end: Int, transaction: UInt64) -> Bool {
    let table = bound[end]
    return table != -1 && tables[table].wouldMatchResponse(transaction: transaction)
  }

  /// Non-consuming completion-work identity of `transaction` on `end`, nil
  /// when no activated asynchronous call has it. The caller holds the end's
  /// pair lock across lookup and use; the result is how a server dequeue and
  /// the terminal completion paths agree on one scheduler-donation key.
  @_semantics("tarwin.context.any")
  public func completionWork(end: Int, transaction: UInt64) -> ChannelCallCompletionWork? {
    let table = bound[end]
    guard table != -1 else { return nil }
    return tables[table].completionWork(for: transaction)
  }

  /// Take the call a reply with `transaction` answers out of `end`. A call
  /// whose deadline has passed is taken as expired: the deadline won.
  @_semantics("tarwin.context.any")
  public func match(end: Int, transaction: UInt64, now: UInt64) -> ChannelCallMatch {
    let table = bound[end]
    guard table != -1 else { return .none }
    let matched = tables[table].matchResponse(transaction: transaction, now: now)
    if matched != .none { left(table, end) }
    return matched
  }

  /// Take the call whose completion is `operation` out of `end`
  /// (`Port.cancel`, or the close of the name it was started through), or
  /// nil when it has ended already.
  @_semantics("tarwin.context.any")
  public func cancel(end: Int, operation: PortOperation) -> PendingChannelCall? {
    let table = bound[end]
    guard table != -1, let pending = tables[table].cancelOperation(operation) else { return nil }
    left(table, end)
    return pending
  }

  /// Take one call of `end` whose deadline has passed, or nil.
  @_semantics("tarwin.context.any")
  public func takeExpired(end: Int, now: UInt64) -> PendingChannelCall? {
    let table = bound[end]
    guard table != -1, let pending = tables[table].takeExpired(now: now) else { return nil }
    left(table, end)
    return pending
  }

  /// Take one call of `end`, whichever, because the end or its peer closed;
  /// nil when none is left. Repeat until nil.
  @_semantics("tarwin.context.any")
  public func takeClosed(end: Int) -> PendingChannelCall? {
    let table = bound[end]
    guard table != -1, let pending = tables[table].takePeerClosed() else { return nil }
    left(table, end)
    return pending
  }

  // MARK: Deadlines (no pair lock held)

  /// End the calls whose deadline has passed, at most `limit` of them, and
  /// return how many were ended. `ended` is given each one with its end's
  /// pair and header, under the pair's lock: it completes the call as
  /// `Timeout`. Call it holding no handle-table, channel or port lock, from
  /// the timer armed for `nextDeadline`. The cost is the calls ended.
  // Invariant: `channels` is the pinned space the initializer was promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func expire(
    now: UInt64, limit: Int,
    ended: (PendingChannelCall, inout ChannelPair, UnsafePointer<ObjectHeader>) -> Void
  ) -> Int {
    var done = 0
    while done < limit, earliest.load(ordering: .acquiring) <= now {
      gate.lock()
      let table = heapCount.load(ordering: .relaxed) == 0 ? -1 : heap[0]
      gate.unlock()
      guard table != -1 else { break }
      // The table may be returned and bound elsewhere before the pair is
      // locked; what is ended is whatever the end found under the lock has
      // that is due, which is right for either.
      let end = links[table].end
      guard end != -1 else { continue }
      let before = done
      _ = unsafe channels.pointee.withPair(end: end) { pair, header in
        while done < limit, let pending = takeExpired(end: end, now: now) {
          unsafe ended(pending, &pair, header)
          done += 1
        }
      }
      // Another CPU ended them first, or the table moved: look again, but
      // never spin on a head that is not due under its own lock.
      if done == before, earliest.load(ordering: .acquiring) <= now {
        gate.lock()
        let head = heapCount.load(ordering: .relaxed) == 0 ? -1 : heap[0]
        gate.unlock()
        if head == table { break }
      }
    }
    return done
  }
}
