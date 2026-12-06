/// One outstanding asynchronous Channel.call. The syscall provider owns the
/// response memory and handle-table side effects; this table is the bounded,
/// transaction-indexed matcher that decides which response belongs to it.
public struct PendingServiceCall: Equatable {
  /// The service-wire transaction identifier of the removed call.
  public let transaction: UInt64
  /// The call's absolute deadline.
  public let deadline: UInt64
  /// KOID of the completion port reserved for the call.
  public let port: UInt64
  /// The caller's completion key.
  public let key: UInt64
  /// Provider-owned context attached when the transaction was opened.
  public let context: UInt64

  /// Assemble the state yielded when a transaction is consumed.
  public init(transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64, context: UInt64) {
    self.transaction = transaction
    self.deadline = deadline
    self.port = port
    self.key = key
    self.context = context
  }
}

/// Initialized fixed storage supplied by the channel owner. The internal
/// fields are mutable only inside TarwinIPC, so neither users nor the syscall
/// provider can forge a token or rewrite a live transaction.
public struct ServiceTransactionSlot {
  var generation: UInt32 = 0
  var active = false
  var transaction: UInt64 = 0
  var deadline: UInt64 = 0
  var port: UInt64 = 0
  var key: UInt64 = 0
  var context: UInt64 = 0
  /// Bucket heads live in every slot, including occupied ones; the prev/next
  /// chains link only active slots. This keeps the table allocation-free while
  /// response matching does not scan unrelated asynchronous calls.
  var transactionHead = -1, transactionPrev = -1, transactionNext = -1
  var cancellationHead = -1, cancellationPrev = -1, cancellationNext = -1
  /// The first heapCount slots use deadlineHeapEntry as the fixed embedded
  /// heap array. An active slot's deadlineIndex is its position in that array;
  /// the two fields can coexist when one physical slot is both array storage
  /// and a heap element.
  var deadlineHeapEntry = -1, deadlineIndex = -1
  var activePrev = -1, activeNext = -1
  var nextFree = -1

  /// Create zeroed fixed storage for a freshly allocated transaction slab.
  public init() {}
}

/// The outcome of opening one asynchronous call transaction (IP-005).
/// `opened` carries the generation-checked attachment the activation step
/// pairs with its completion reservation; `invalidTransaction` is a zero
/// id, which the wire format reserves for unsolicited events.
public enum ServiceOpenResult: Equatable {
  /// The transaction opened; the value is its generation-checked cancellation token.
  case opened(UInt64)
  /// The transaction id is zero, which the wire reserves for unsolicited events.
  case invalidTransaction
  /// The transaction id is already live on this endpoint.
  case duplicate
  /// No fixed transaction slot is free.
  case noSpace
  /// The deadline had already passed when the transaction was opened.
  case expired
}

/// The outcome of matching one response transaction against the table.
/// `matched` consumes the entry and yields the pending call exactly once;
/// `expired` means the call's deadline passed before the reply arrived, so
/// the reply is discarded and the call ends as Timeout; `none` means the
/// response is ordinary channel input, not a reply this table owes anyone.
public enum ServiceMatch: Equatable {
  /// The response transaction does not name an outstanding call.
  case none
  /// The response consumed its live call exactly once.
  case matched(PendingServiceCall)
  /// The response named a call whose deadline had already passed; it is
  /// discarded while the call completes as a timeout.
  case expired(PendingServiceCall)
}

/// Bounded per-endpoint asynchronous-call matcher. Transaction and
/// port/key lookup chains plus the deadline heap are embedded in
/// caller-supplied fixed slot storage; there is no heap growth in the kernel
/// allocator and no queued response copy in the kernel. A transaction id of zero is never accepted:
/// the wire format reserves it for unsolicited events. Replies are matched
/// only by transaction, which is what lets calls complete out of order while
/// unrelated responses remain ordinary channel input.
public struct ServiceTransactionTable: ~Copyable {
  private let slots: IPCPinnedSlab<ServiceTransactionSlot>
  private var freeHead = -1
  private var activeHead = -1
  private var heapCount = 0
  public private(set) var count = 0

  // Invariant: `slots` is pinned storage that outlives this table and is
  // never touched outside it; each element is already initialized by the
  // caller as a `ServiceTransactionSlot`.
  public init?(slots: UnsafeMutableBufferPointer<ServiceTransactionSlot>) {
    let hasBase = unsafe slots.baseAddress != nil
    guard slots.count != 0, slots.count <= 1024, hasBase else { return nil }
    unsafe self.slots = IPCPinnedSlab(slots)
    for index in slots.indices {
      unsafe slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  /// The fixed maximum number of transactions live on this endpoint.
  public var capacity: Int { slots.count }

  private func token(_ index: Int, generation: UInt32) -> UInt64 {
    UInt64(generation) << 32 | UInt64(UInt32(index))
  }

  private func snapshot(_ index: Int) -> PendingServiceCall {
    let slot = slots[index]
    return PendingServiceCall(
      transaction: slot.transaction, deadline: slot.deadline,
      port: slot.port, key: slot.key, context: slot.context)
  }

  /// Split-mix boot-unique identifiers before reducing them modulo the fixed
  /// slot count. Exact stored fields remain authoritative after bucketing.
  private func bucket(_ key: UInt64) -> Int {
    fixedBucket(key, slots: slots.count)
  }

  private func cancellationBucket(port: UInt64, key: UInt64) -> Int {
    bucket(port ^ (key &* 0x9e37_79b9_7f4a_7c15))
  }

  private mutating func linkTransaction(_ index: Int, transaction: UInt64) {
    let home = bucket(transaction)
    slots[index].transactionPrev = -1
    slots[index].transactionNext = slots[home].transactionHead
    if slots[index].transactionNext >= 0 {
      slots[slots[index].transactionNext].transactionPrev = index
    }
    slots[home].transactionHead = index
  }

  private mutating func unlinkTransaction(_ index: Int, transaction: UInt64) {
    let home = bucket(transaction)
    let previous = slots[index].transactionPrev
    let next = slots[index].transactionNext
    if previous >= 0 { slots[previous].transactionNext = next }
    else { slots[home].transactionHead = next }
    if next >= 0 { slots[next].transactionPrev = previous }
    slots[index].transactionPrev = -1
    slots[index].transactionNext = -1
  }

  private mutating func linkCancellation(_ index: Int, port: UInt64, key: UInt64) {
    let home = cancellationBucket(port: port, key: key)
    slots[index].cancellationPrev = -1
    slots[index].cancellationNext = slots[home].cancellationHead
    if slots[index].cancellationNext >= 0 {
      slots[slots[index].cancellationNext].cancellationPrev = index
    }
    slots[home].cancellationHead = index
  }

  private mutating func unlinkCancellation(_ index: Int, port: UInt64, key: UInt64) {
    let home = cancellationBucket(port: port, key: key)
    let previous = slots[index].cancellationPrev
    let next = slots[index].cancellationNext
    if previous >= 0 { slots[previous].cancellationNext = next }
    else { slots[home].cancellationHead = next }
    if next >= 0 { slots[next].cancellationPrev = previous }
    slots[index].cancellationPrev = -1
    slots[index].cancellationNext = -1
  }

  private mutating func linkActive(_ index: Int) {
    slots[index].activePrev = -1
    slots[index].activeNext = activeHead
    if activeHead >= 0 { slots[activeHead].activePrev = index }
    activeHead = index
  }

  private mutating func unlinkActive(_ index: Int) {
    let previous = slots[index].activePrev
    let next = slots[index].activeNext
    if previous >= 0 { slots[previous].activeNext = next }
    else { activeHead = next }
    if next >= 0 { slots[next].activePrev = previous }
    slots[index].activePrev = -1
    slots[index].activeNext = -1
  }

  private func deadlineBefore(_ left: Int, _ right: Int) -> Bool {
    slots[left].deadline < slots[right].deadline
  }

  private mutating func swapDeadlineEntries(_ left: Int, _ right: Int) {
    let leftElement = slots[left].deadlineHeapEntry
    let rightElement = slots[right].deadlineHeapEntry
    slots[left].deadlineHeapEntry = rightElement
    slots[right].deadlineHeapEntry = leftElement
    if rightElement >= 0 { slots[rightElement].deadlineIndex = left }
    if leftElement >= 0 { slots[leftElement].deadlineIndex = right }
  }

  private mutating func siftDeadlineUp(_ start: Int) {
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      let childElement = slots[child].deadlineHeapEntry
      let parentElement = slots[parent].deadlineHeapEntry
      guard childElement >= 0, parentElement >= 0,
        deadlineBefore(childElement, parentElement)
      else { return }
      swapDeadlineEntries(child, parent)
      child = parent
    }
  }

  private mutating func siftDeadlineDown(_ start: Int) {
    var parent = start
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var smallest = parent
      let parentElement = slots[parent].deadlineHeapEntry
      if left < heapCount {
        let leftElement = slots[left].deadlineHeapEntry
        if parentElement >= 0, leftElement >= 0, deadlineBefore(leftElement, parentElement) {
          smallest = left
        }
      }
      let smallestElement = slots[smallest].deadlineHeapEntry
      if right < heapCount {
        let rightElement = slots[right].deadlineHeapEntry
        if smallestElement >= 0, rightElement >= 0, deadlineBefore(rightElement, smallestElement) {
          smallest = right
        }
      }
      guard smallest != parent else { return }
      swapDeadlineEntries(parent, smallest)
      parent = smallest
    }
  }

  private mutating func insertDeadline(_ index: Int) {
    let position = heapCount
    heapCount += 1
    slots[position].deadlineHeapEntry = index
    slots[index].deadlineIndex = position
    siftDeadlineUp(position)
  }

  private mutating func removeDeadline(_ index: Int) {
    let position = slots[index].deadlineIndex
    guard position >= 0, position < heapCount else { return }
    let last = heapCount - 1
    heapCount -= 1
    if position != last {
      let moved = slots[last].deadlineHeapEntry
      slots[position].deadlineHeapEntry = moved
      if moved >= 0 { slots[moved].deadlineIndex = position }
      if moved >= 0, position < heapCount {
        if slots[moved].deadline < slots[index].deadline { siftDeadlineUp(position) }
        else { siftDeadlineDown(position) }
      }
    }
    slots[last].deadlineHeapEntry = -1
    slots[index].deadlineIndex = -1
  }

  private func transactionIndex(_ transaction: UInt64) -> Int? {
    var index = slots[bucket(transaction)].transactionHead
    while index >= 0 {
      if slots[index].active && slots[index].transaction == transaction { return index }
      index = slots[index].transactionNext
    }
    return nil
  }

  /// Non-consuming exact-match probe used when a transport write must be
  /// validated before it can be accepted as a response. The caller holds the
  /// same channel lock across the probe, transport validation and the later
  /// consuming match, so the result cannot become stale inside that critical
  /// section.
  public func contains(transaction: UInt64) -> Bool {
    transaction != 0 && transactionIndex(transaction) != nil
  }

  /// Non-consuming exact-match lookup of one live transaction. Unlike
  /// `contains`, this exposes the provider-owned context and completion
  /// destination captured at open; it still changes nothing, so transport
  /// validation and any consuming transition must remain under the same
  /// outer channel lock.
  public func lookup(transaction: UInt64) -> PendingServiceCall? {
    guard transaction != 0, let index = transactionIndex(transaction) else { return nil }
    return snapshot(index)
  }

  private mutating func remove(_ index: Int) {
    unlinkActive(index)
    removeDeadline(index)
    let transaction = slots[index].transaction
    let port = slots[index].port
    let key = slots[index].key
    unlinkTransaction(index, transaction: transaction)
    unlinkCancellation(index, port: port, key: key)
    slots[index].active = false
    slots[index].transaction = 0
    slots[index].deadline = 0
    slots[index].port = 0
    slots[index].key = 0
    slots[index].context = 0
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  private func expired(_ index: Int, now: UInt64) -> Bool {
    slots[index].deadline != .max && now >= slots[index].deadline
  }

  /// Open after the request has been accepted by the channel. Duplicate live
  /// transaction ids are rejected because a reply cannot then be attributed
  /// unambiguously; the id space itself remains caller-controlled.
  public mutating func open(
    transaction: UInt64, deadline: UInt64, port: UInt64, key: UInt64, context: UInt64, now: UInt64
  ) -> ServiceOpenResult {
    guard transaction != 0 else { return .invalidTransaction }
    if deadline != .max && now >= deadline { return .expired }
    if transactionIndex(transaction) != nil { return .duplicate }
    let free = freeHead
    guard free >= 0 else { return .noSpace }
    freeHead = slots[free].nextFree
    slots[free].nextFree = -1
    var generation = slots[free].generation &+ 1
    if generation == 0 { generation = 1 }
    slots[free].generation = generation
    slots[free].active = true
    slots[free].transaction = transaction
    slots[free].deadline = deadline
    slots[free].port = port
    slots[free].key = key
    slots[free].context = context
    linkTransaction(free, transaction: transaction)
    linkCancellation(free, port: port, key: key)
    linkActive(free)
    insertDeadline(free)
    count += 1
    return .opened(token(free, generation: generation))
  }

  /// Take the call matched by a response. The operation is removed exactly
  /// once, before any user-memory copy or completion is attempted, so a close,
  /// timeout or cancellation racing under the outer channel lock cannot also
  /// complete it. If its deadline has already passed the response is not
  /// consumed as that call's reply; the routing layer consumes and discards
  /// those exact bytes with the expired transaction instead.
  public mutating func match(transaction: UInt64, now: UInt64) -> ServiceMatch {
    guard transaction != 0 else { return .none }
    guard let index = transactionIndex(transaction) else { return .none }
    let call = snapshot(index)
    let wasExpired = expired(index, now: now)
    remove(index)
    return wasExpired ? .expired(call) : .matched(call)
  }

  /// Remove and return one expired call. The caller repeats this until nil;
  /// bounded repetition avoids allocating a list in the kernel.
  public mutating func takeExpired(now: UInt64) -> PendingServiceCall? {
    guard heapCount != 0 else { return nil }
    let index = slots[0].deadlineHeapEntry
    guard index >= 0, slots[index].active, expired(index, now: now) else { return nil }
    let call = snapshot(index)
    remove(index)
    return call
  }

  /// Earliest deadline among live calls, used by the timer wheel. The embedded
  /// binary heap keeps this query independent of unrelated outstanding calls;
  /// deadlines never mutate while a call is live, so insertion and removal are
  /// the only heap maintenance points.
  public var nextDeadline: UInt64? {
    guard heapCount != 0 else { return nil }
    let index = slots[0].deadlineHeapEntry
    guard index >= 0, slots[index].active else { return nil }
    let deadline = slots[index].deadline
    return deadline == .max ? nil : deadline
  }

  /// Token cancellation is generation-checked. A stale token left over after
  /// its slot was reused cannot cancel a newer call.
  public mutating func cancel(token: UInt64) -> PendingServiceCall? {
    let index = Int(UInt32(truncatingIfNeeded: token))
    let generation = UInt32(truncatingIfNeeded: token >> 32)
    guard generation != 0, index < slots.count, slots[index].active,
      slots[index].generation == generation
    else { return nil }
    let call = snapshot(index)
    remove(index)
    return call
  }

  /// Port.cancel removes every operation with this port/key by repeatedly
  /// calling this method until nil. Removal of one at a time lets the caller
  /// deliver each required Cancelled completion without kernel allocation.
  public mutating func takeCancelled(port: UInt64, key: UInt64) -> PendingServiceCall? {
    var index = slots[cancellationBucket(port: port, key: key)].cancellationHead
    while index >= 0 {
      if slots[index].active && slots[index].port == port && slots[index].key == key {
        let call = snapshot(index)
        remove(index)
        return call
      }
      index = slots[index].cancellationNext
    }
    return nil
  }

  /// Peer close completes every outstanding call with PeerClosed. Repeat
  /// until nil; messages already queued on the channel remain independently
  /// readable according to the channel draining rules.
  public mutating func takePeerClosed() -> PendingServiceCall? {
    let index = activeHead
    guard index >= 0, slots[index].active else { return nil }
    let call = snapshot(index)
    remove(index)
    return call
  }
}

/// Return the transaction id when bytes have the service wire header's
/// RESPONSE bit set. The kernel only uses this to route a matching response;
/// nonmatching responses are still ordinary channel input, as Channel.call
/// requires. Unsolicited events use transaction zero and are never matched.
// Invariant: `bytes` is a valid immutable byte range for the call. The count
// check covers every index read below.
public func serviceResponseTransaction(_ bytes: UnsafeRawBufferPointer) -> UInt64? {
  guard bytes.count >= 24 else { return nil }
  var transaction: UInt64 = 0
  for index in 0..<8 {
    transaction |= UInt64(unsafe bytes[index]) << UInt64(index * 8)
  }
  guard transaction != 0 else { return nil }
  var flags: UInt32 = 0
  for index in 0..<4 {
    flags |= UInt32(unsafe bytes[16 + index]) << UInt32(index * 8)
  }
  return flags & 1 != 0 && flags & 4 == 0 ? transaction : nil
}
