import TarwinIPC
import TarwinObject

/// Fixed storage for one synchronous call whose server is executing under a
/// donated scheduling context. A slot may hold a reservation while the direct
/// switch is attempted; installing the donation is therefore incapable of
/// failing for capacity or transaction duplication after the donation exists.
public struct ActiveServiceCallSlot<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  var service: UInt64 = 0
  var endpoint: UInt64 = 0
  var transaction: UInt64 = 0
  var generation: UInt32 = 0
  var call: DirectServiceCall<CPU>? = nil
  /// Bucket heads live in every slot, including occupied ones. The prev/next
  /// chains link only occupied slots, so lookup does not scan unrelated fixed
  /// storage and no side table or allocation is needed.
  var transactionHead = -1, transactionPrev = -1, transactionNext = -1
  var endpointHead = -1, endpointPrev = -1, endpointNext = -1
  var serverHead = -1, serverPrev = -1, serverNext = -1
  var callerHead = -1, callerPrev = -1, callerNext = -1
  /// The first heapCount slots use deadlineHeapEntry as the fixed embedded
  /// heap array. An installed slot's deadlineIndex is its position in that
  /// array; the two fields can coexist when one physical slot is both array
  /// storage and a heap element.
  var deadlineHeapEntry = -1, deadlineIndex = -1
  var nextFree = -1

  public init() {}
}

/// Move-only proof that one table slot is held for one not-yet-created call.
/// Consuming it in `abandon` or `install` makes stale-token reuse impossible
/// in kernel composition code.
public struct ActiveServiceCallReservation: ~Copyable {
  fileprivate let index: Int
  fileprivate let generation: UInt32
}

/// The outcome of reserving one active-call slot before the direct switch
/// is attempted. `duplicate` means the transaction already has a live direct
/// or reserved call on the service; `invalid` means the operands cannot name
/// a call at all. A reservation that is neither installed nor abandoned
/// would leak its slot, so the result is move-only.
public enum ActiveServiceReservationResult: ~Copyable {
  case reserved(ActiveServiceCallReservation)
  case noSpace, duplicate, invalid
}

/// The outcome of matching one `Service.reply` against the active-call
/// table. Exactly one of these endings consumes the call's slot; the others
/// leave the donation's ownership untouched for the path that still owns it.
public enum ActiveServiceReply: Equatable {
  case replied
  case notFound
  /// The reply itself was malformed or could not be delivered. The donation
  /// remains live, so deadline, cancellation or a corrected later reply still
  /// has exactly one owner.
  case rejected
  /// A valid large reply needs the bounded channel path, whose queue is full.
  /// Nothing was consumed; the server may wait for `WRITABLE` and retry.
  case wouldBlock
  /// Scheduler and table state disagree. This is an invariant failure of the
  /// composition, never a reason to deliver the reply twice.
  case inconsistent
}

/// The outcome of cancelling one active call by transaction, as a deadline
/// expiry or caller cancellation does. `none` means no live call carries the
/// transaction; `inconsistent` means scheduler and table state disagree,
/// which is an invariant failure of the composition.
public enum ActiveServiceCancel: Equatable {
  case none
  case cancelled(transaction: UInt64)
  case inconsistent
}

/// Result of submitting one service call through the exactly-once active
/// table. `direct` means the donation was installed in the table rather than
/// escaping as an untracked token; queued and failed submissions have no
/// donation and consume no active slot beyond the attempt.
public enum TrackedServiceSubmission: Equatable {
  case direct
  case queued
  case failed(ChannelStatus)
  case expired
  case wakeFailed
  case noSpace
  case duplicate
  case invalid
}

/// Bounded per-service-owner table of direct synchronous calls. The table is
/// the single exactly-once owner for reply, deadline and peer-close outcomes:
/// a successful outcome consumes its slot before user-visible completion work
/// is queued, and a failed scheduler revocation never discards the token.
/// Lookup chains and the deadline heap are embedded in caller-supplied fixed
/// storage, so reply, cancellation and expiry do not scan unrelated calls and
/// no outcome allocates.
public struct ActiveServiceCalls<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  private let slots: IPCPinnedSlab<ActiveServiceCallSlot<CPU>>
  private var freeHead = -1
  private var heapCount = 0
  /// Occupied slots, including a reservation for the direct switch currently
  /// being attempted. The reservation is invisible to replies and cancellation.
  public private(set) var count = 0
  /// The Service object of the call released most recently. An owner that
  /// keeps a directory of calls by service reads it right after an operation
  /// reported that a call ended (a reply, an expiry, a cancellation).
  public private(set) var lastEndedService: UInt64 = 0

  // Invariant: `slots` is pinned storage that outlives this table and is
  // never touched outside it; each element is already initialized by the
  // caller as an `ActiveServiceCallSlot`.
  public init?(slots: UnsafeMutableBufferPointer<ActiveServiceCallSlot<CPU>>) {
    let hasBase = unsafe slots.baseAddress != nil
    guard slots.count != 0, hasBase else { return nil }
    unsafe self.slots = IPCPinnedSlab(slots)
    for index in slots.indices {
      unsafe slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  public var capacity: Int { slots.count }

  private static func live(_ state: ServiceState) -> Bool {
    state == .waiting || state == .serving
  }

  /// Split-mix the exact lookup key before reducing it to a bucket. Boot-unique
  /// object and thread identifiers often share low-bit allocation patterns;
  /// the exact fields remain authoritative after the hash chain is chosen.
  private func bucket(_ key: UInt64) -> Int {
    fixedBucket(key, slots: slots.count)
  }

  private func transactionBucket(service: UInt64, transaction: UInt64) -> Int {
    bucket(service ^ (transaction &* 0x9e37_79b9_7f4a_7c15))
  }

  private mutating func linkTransaction(_ index: Int, service: UInt64, transaction: UInt64) {
    let home = transactionBucket(service: service, transaction: transaction)
    slots[index].transactionPrev = -1
    slots[index].transactionNext = slots[home].transactionHead
    if slots[index].transactionNext >= 0 {
      slots[slots[index].transactionNext].transactionPrev = index
    }
    slots[home].transactionHead = index
  }

  private mutating func unlinkTransaction(_ index: Int, service: UInt64, transaction: UInt64) {
    let home = transactionBucket(service: service, transaction: transaction)
    let previous = slots[index].transactionPrev
    let next = slots[index].transactionNext
    if previous >= 0 { slots[previous].transactionNext = next }
    else { slots[home].transactionHead = next }
    if next >= 0 { slots[next].transactionPrev = previous }
    slots[index].transactionPrev = -1
    slots[index].transactionNext = -1
  }

  private mutating func linkRuntime(_ index: Int, endpoint: UInt64, server: UInt64, caller: UInt64) {
    let endpointHome = bucket(endpoint)
    slots[index].endpointPrev = -1
    slots[index].endpointNext = slots[endpointHome].endpointHead
    if slots[index].endpointNext >= 0 {
      slots[slots[index].endpointNext].endpointPrev = index
    }
    slots[endpointHome].endpointHead = index

    let serverHome = bucket(server)
    slots[index].serverPrev = -1
    slots[index].serverNext = slots[serverHome].serverHead
    if slots[index].serverNext >= 0 {
      slots[slots[index].serverNext].serverPrev = index
    }
    slots[serverHome].serverHead = index

    let callerHome = bucket(caller)
    slots[index].callerPrev = -1
    slots[index].callerNext = slots[callerHome].callerHead
    if slots[index].callerNext >= 0 {
      slots[slots[index].callerNext].callerPrev = index
    }
    slots[callerHome].callerHead = index
  }

  private mutating func unlinkRuntime(
    _ index: Int, endpoint: UInt64, server: UInt64, caller: UInt64
  ) {
    let endpointHome = bucket(endpoint)
    let endpointPrevious = slots[index].endpointPrev
    let endpointNext = slots[index].endpointNext
    if endpointPrevious >= 0 { slots[endpointPrevious].endpointNext = endpointNext }
    else { slots[endpointHome].endpointHead = endpointNext }
    if endpointNext >= 0 { slots[endpointNext].endpointPrev = endpointPrevious }
    slots[index].endpointPrev = -1
    slots[index].endpointNext = -1

    let serverHome = bucket(server)
    let serverPrevious = slots[index].serverPrev
    let serverNext = slots[index].serverNext
    if serverPrevious >= 0 { slots[serverPrevious].serverNext = serverNext }
    else { slots[serverHome].serverHead = serverNext }
    if serverNext >= 0 { slots[serverNext].serverPrev = serverPrevious }
    slots[index].serverPrev = -1
    slots[index].serverNext = -1

    let callerHome = bucket(caller)
    let callerPrevious = slots[index].callerPrev
    let callerNext = slots[index].callerNext
    if callerPrevious >= 0 { slots[callerPrevious].callerNext = callerNext }
    else { slots[callerHome].callerHead = callerNext }
    if callerNext >= 0 { slots[callerNext].callerPrev = callerPrevious }
    slots[index].callerPrev = -1
    slots[index].callerNext = -1
  }

  private func deadline(of index: Int) -> UInt64 {
    slots[index].call?.deadline ?? .max
  }

  private func deadlineBefore(_ left: Int, _ right: Int) -> Bool {
    deadline(of: left) < deadline(of: right)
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
        if deadline(of: moved) < deadline(of: index) { siftDeadlineUp(position) }
        else { siftDeadlineDown(position) }
      }
    }
    slots[last].deadlineHeapEntry = -1
    slots[index].deadlineIndex = -1
  }

  private mutating func clear(_ index: Int) {
    let service = slots[index].service
    let endpoint = slots[index].endpoint
    let transaction = slots[index].transaction
    unlinkTransaction(index, service: service, transaction: transaction)
    if let server = slots[index].call?.server, let caller = slots[index].call?.caller {
      removeDeadline(index)
      unlinkRuntime(index, endpoint: endpoint, server: server, caller: caller)
    }
    lastEndedService = slots[index].service
    slots[index].service = 0
    slots[index].endpoint = 0
    slots[index].transaction = 0
    _ = slots[index].call.take()
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  private func transactionIndex(service: UInt64, transaction: UInt64, liveOnly: Bool) -> Int? {
    var index = slots[transactionBucket(service: service, transaction: transaction)].transactionHead
    while index >= 0 {
      if slots[index].service == service && slots[index].transaction == transaction
        && (!liveOnly || slots[index].call != nil)
      {
        return index
      }
      index = slots[index].transactionNext
    }
    return nil
  }

  private func transactionInUse(service: UInt64, transaction: UInt64) -> Bool {
    transactionIndex(service: service, transaction: transaction, liveOnly: false) != nil
  }

  private func indexOf(service: UInt64, transaction: UInt64) -> Int? {
    transactionIndex(service: service, transaction: transaction, liveOnly: true)
  }

  /// The live call whose donated scheduling context belongs to `thread`.
  /// Caller lookup is a hash chain like the other exact runtime keys: a
  /// direct-deadline interrupt never scans this CPU's whole fixed slot array.
  private func indexOfCaller(_ thread: UInt64) -> Int? {
    var index = slots[bucket(thread)].callerHead
    while index >= 0 {
      if slots[index].call?.caller == thread { return index }
      index = slots[index].callerNext
    }
    return nil
  }

  private func valid(_ reservation: borrowing ActiveServiceCallReservation) -> Bool {
    slots.indices.contains(reservation.index)
      && slots[reservation.index].generation == reservation.generation
      && slots[reservation.index].service != 0 && slots[reservation.index].call == nil
  }

  /// Reserve capacity before attempting the direct switch. Transaction ids
  /// are unique among live and being-created calls of one Service object;
  /// otherwise a reply cannot be attributed unambiguously.
  public mutating func reserve(
    service: ServiceEnd, transaction: UInt64
  ) -> ActiveServiceReservationResult {
    guard service.service != 0, service.endpoint != 0, transaction != 0 else {
      return .invalid
    }
    guard !transactionInUse(service: service.service, transaction: transaction) else {
      return .duplicate
    }
    let index = freeHead
    guard index >= 0 else { return .noSpace }
    freeHead = slots[index].nextFree
    slots[index].nextFree = -1
    var generation = slots[index].generation &+ 1
    if generation == 0 { generation = 1 }
    slots[index].generation = generation
    slots[index].service = service.service
    slots[index].endpoint = service.endpoint
    slots[index].transaction = transaction
    linkTransaction(index, service: service.service, transaction: transaction)
    count += 1
    return .reserved(ActiveServiceCallReservation(index: index, generation: generation))
  }

  /// Abandon a reservation after the direct switch was not consumed. This
  /// does not represent a cancelled call: no donation or message delivery
  /// exists yet.
  public mutating func abandon(_ reservation: consuming ActiveServiceCallReservation) {
    guard valid(reservation) else { preconditionFailure("stale service-call reservation") }
    clear(reservation.index)
  }

  /// Install the donation in its already reserved slot. Because reservation
  /// ownership is move-only, failure here is a kernel composition invariant,
  /// not a runtime capacity condition.
  public mutating func install(
    _ call: consuming DirectServiceCall<CPU>,
    reservation: consuming ActiveServiceCallReservation
  ) {
    guard valid(reservation), Self.live(call.state),
      slots[reservation.index].transaction == call.transaction
    else { preconditionFailure("service-call donation does not match its reservation") }
    let server = call.server
    let caller = call.caller
    slots[reservation.index].call = consume call
    linkRuntime(
      reservation.index, endpoint: slots[reservation.index].endpoint, server: server, caller: caller)
    insertDeadline(reservation.index)
  }

  /// Submit a call with the reservation discipline required by IP-008. The
  /// reservation is made before the scheduler can create a donation; only the
  /// direct branch installs it, while queued, expired and failed branches
  /// abandon it. Keeping the direct token inside this table makes exactly-once
  /// reply and cancellation ownership part of the submission API rather than
  /// a separate composition-time discipline.
  public mutating func submitTracked(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    waiters: inout ServiceWaiters<CPU>, message: ServiceMessage, replyTo area: ServiceArea,
    sender: inout HandleTable, receiver: inout HandleTable,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> TrackedServiceSubmission {
    var transfers = NoServicePageTransfers()
    return unsafe submitTracked(
      service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
      now: now, cpu: &cpu, waiters: &waiters, message: message, replyTo: area,
      sender: &sender, receiver: &receiver, transfers: &transfers,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `submitTracked`; its queued fallback is the §16.1
  /// copy-on-write channel write when the message is eligible.
  public mutating func submitTracked<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    waiters: inout ServiceWaiters<CPU>, message: ServiceMessage, replyTo area: ServiceArea,
    sender: inout HandleTable, receiver: inout HandleTable, transfers: inout Transfers,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> TrackedServiceSubmission {
    switch reserve(service: service, transaction: transaction) {
    case .invalid: return .invalid
    case .duplicate: return .duplicate
    case .noSpace: return .noSpace
    case .reserved(let reservation):
      let submission = unsafe withUnsafeMutablePointer(to: &receiver) { peer in
        unsafe waiters.submitCall(
          service: service, pair: &pair, from: end,
          transaction: transaction, deadline: deadline, now: now, cpu: &cpu,
          message: message, replyTo: area, sender: &sender, peer: peer,
          transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify)
      }
      switch consume submission {
      case .direct(let call):
        install(call, reservation: reservation)
        return .direct
      case .queued:
        abandon(reservation)
        return .queued
      case .failed(let status):
        abandon(reservation)
        return .failed(status)
      case .expired:
        abandon(reservation)
        return .expired
      case .wakeFailed:
        abandon(reservation)
        return .wakeFailed
      }
    }
  }

  /// The server thread's reply. A channel-close or already-expired call is
  /// consumed even though the user-visible reply is not delivered; malformed
  /// reply input leaves a live call in place without publishing anything.
  public mutating func reply(
    service: ServiceEnd, transaction: UInt64, channel: inout ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, receiver: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ActiveServiceReply {
    unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe reply(
        service: service, transaction: transaction, channel: &channel, now: now, cpu: &cpu,
        message: message, sender: &sender, peer: $0, invalidate: invalidate, retire: retire,
        notify: notify)
    }
  }

  /// Transfer-aware `reply` with the caller's table locked.
  public mutating func reply<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, transaction: UInt64, channel: inout ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, receiver: inout HandleTable, transfers: inout Transfers,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ActiveServiceReply {
    unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe reply(
        service: service, transaction: transaction, channel: &channel, now: now, cpu: &cpu,
        message: message, sender: &sender, peer: $0, transfers: &transfers,
        invalidate: invalidate, retire: retire, notify: notify)
    }
  }

  /// `reply` with the caller's table as `peer`, nil when its lock is not
  /// held (IP-065).
  public mutating func reply(
    service: ServiceEnd, transaction: UInt64, channel: inout ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ActiveServiceReply {
    var parked: CPU.Receiver? = nil
    return unsafe reply(
      service: service, transaction: transaction, channel: &channel, now: now, cpu: &cpu,
      message: message, sender: &sender, peer: peer, wait: false, parked: &parked,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `reply` with the caller's table as `peer`, nil when its
  /// lock is not held.
  public mutating func reply<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, transaction: UInt64, channel: inout ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ActiveServiceReply {
    var parked: CPU.Receiver? = nil
    return unsafe reply(
      service: service, transaction: transaction, channel: &channel, now: now, cpu: &cpu,
      message: message, sender: &sender, peer: peer, transfers: &transfers,
      wait: false, parked: &parked, invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `reply` with `wait`; a large aligned reply that takes
  /// the channel path uses the §16.1 copy-on-write snapshot.
  public mutating func reply<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, transaction: UInt64, channel: inout ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    wait: Bool, parked: inout CPU.Receiver?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ActiveServiceReply {
    parked = nil
    guard service.bound(to: channel), transaction != 0,
      let index = indexOf(service: service.service, transaction: transaction),
      slots[index].call != nil
    else { return .notFound }
    // Invariant: `peer` is nil or a live caller handle table whose lock the
    // composition holds across this reply; `retire` and `notify` receive only
    // live pinned kernel object headers.
    let blocked: Bool
    if let peer = unsafe peer {
      blocked = unsafe slots[index].call!.replyWouldBlock(
        transaction: transaction, channel: channel, now: now, cpu: &cpu,
        message: message, sender: sender, receiver: peer.pointee)
    } else {
      blocked = slots[index].call!.replyWouldBlock(
        transaction: transaction, channel: channel, now: now, cpu: &cpu,
        message: message, sender: sender)
    }
    if blocked { return .wouldBlock }
    let delivered = unsafe slots[index].call!.reply(
      transaction: transaction, channel: &channel, now: now, cpu: &cpu,
      message: message, sender: &sender, peer: peer, transfers: &transfers,
      wait: wait, parked: &parked, invalidate: invalidate, retire: retire, notify: notify)
    guard let state = slots[index].call?.state else { return .inconsistent }
    if delivered {
      clear(index)
      return .replied
    }
    if !Self.live(state) {
      clear(index)
    }
    return state == .serving ? .rejected : .notFound
  }

  /// `reply`; with `wait` the server asks to be left waiting for its next
  /// request on `service` (IP-082). After `.replied`, `parked` is the
  /// receiver the scheduler parked it as, which the caller publishes
  /// (`ServiceWaiters.adopt`) before it releases the service lock; nil when
  /// the server was left schedulable.
  public mutating func reply(
    service: ServiceEnd, transaction: UInt64, channel: inout ChannelPair,
    now: UInt64, cpu: inout CPU, message: ServiceMessage,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?,
    wait: Bool, parked: inout CPU.Receiver?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ActiveServiceReply {
    parked = nil
    guard service.bound(to: channel), transaction != 0,
      let index = indexOf(service: service.service, transaction: transaction),
      slots[index].call != nil
    else { return .notFound }
    // Invariant: `peer` is nil or a live caller handle table whose lock the
    // composition holds across this reply; `retire` and `notify` receive only
    // live pinned kernel object headers.
    let blocked: Bool
    if let peer = unsafe peer {
      blocked = unsafe slots[index].call!.replyWouldBlock(
        transaction: transaction, channel: channel, now: now, cpu: &cpu,
        message: message, sender: sender, receiver: peer.pointee)
    } else {
      blocked = slots[index].call!.replyWouldBlock(
        transaction: transaction, channel: channel, now: now, cpu: &cpu,
        message: message, sender: sender)
    }
    if blocked { return .wouldBlock }
    let delivered = unsafe slots[index].call!.reply(
      transaction: transaction, channel: &channel, now: now, cpu: &cpu,
      message: message, sender: &sender, peer: peer, wait: wait, parked: &parked,
      invalidate: invalidate, retire: retire, notify: notify)
    guard let state = slots[index].call?.state else { return .inconsistent }
    if delivered {
      clear(index)
      return .replied
    }
    if !Self.live(state) {
      clear(index)
    }
    return state == .serving ? .rejected : .notFound
  }

  /// Earliest deadline among installed calls. The embedded binary heap keeps
  /// this query independent of unrelated calls and reservations; deadlines
  /// never mutate while a donation is live, so installation and clearing are
  /// the only heap maintenance points.
  public var nextDeadline: UInt64? {
    guard heapCount != 0 else { return nil }
    let index = slots[0].deadlineHeapEntry
    guard index >= 0, slots[index].call != nil else { return nil }
    let deadline = deadline(of: index)
    return deadline == .max ? nil : deadline
  }

  /// Expire one due call. The owner repeats this until `.none`; returning one
  /// at a time lets it wake or complete callers without kernel allocation.
  public mutating func expireNext(now: UInt64, cpu: inout CPU) -> ActiveServiceCancel {
    guard heapCount != 0 else { return .none }
    let index = slots[0].deadlineHeapEntry
    guard index >= 0, slots[index].call != nil else { return .inconsistent }
    let deadline = deadline(of: index)
    guard deadline != .max, now >= deadline else { return .none }
    guard slots[index].call!.expire(now, cpu: &cpu) else { return .inconsistent }
    let transaction = slots[index].transaction
    clear(index)
    return .cancelled(transaction: transaction)
  }

  /// Cancel one outstanding call on a closed transport endpoint. The channel
  /// owner repeats this until `.none` while close processing holds its locks;
  /// each victim is then completed with PeerClosed exactly once.
  public mutating func cancelNextOnPeerClose(endpoint: UInt64, now: UInt64, cpu: inout CPU)
    -> ActiveServiceCancel
  {
    var index = slots[bucket(endpoint)].endpointHead
    while index >= 0 {
      if slots[index].endpoint == endpoint && slots[index].call != nil {
        guard slots[index].call!.cancel(peerClosed: true, now: now, cpu: &cpu) else {
          return .inconsistent
        }
        let transaction = slots[index].transaction
        clear(index)
        return .cancelled(transaction: transaction)
      }
      index = slots[index].endpointNext
    }
    return .none
  }

  /// Cancel one call whose server thread is exiting without replying. This is
  /// not PeerClosed: the transport may remain usable for other server threads.
  public mutating func cancelNextForServer(_ thread: UInt64, now: UInt64, cpu: inout CPU)
    -> ActiveServiceCancel
  {
    var index = slots[bucket(thread)].serverHead
    while index >= 0 {
      if slots[index].call?.server == thread {
        guard slots[index].call!.cancel(peerClosed: false, now: now, cpu: &cpu) else {
          return .inconsistent
        }
        let transaction = slots[index].transaction
        clear(index)
        return .cancelled(transaction: transaction)
      }
      index = slots[index].serverNext
    }
    return .none
  }

  /// The thread whose scheduling context a live call runs on: the caller a
  /// direct reply switches back to.
  public func caller(service: ServiceEnd, transaction: UInt64) -> UInt64? {
    guard let index = indexOf(service: service.service, transaction: transaction) else {
      return nil
    }
    return slots[index].call?.caller
  }

  /// Whether a direct or reserved call of `transaction` is live on the
  /// service. This is the duplicate-transaction check of the blocking
  /// call's admission rule: one transaction carries at most one direct or
  /// blocked call on the same service at a time (IP-056).
  public func contains(service: ServiceEnd, transaction: UInt64) -> Bool {
    indexOf(service: service.service, transaction: transaction) != nil
  }
}

extension ActiveServiceCalls where CPU: DirectSwitchEndingCPU {
  /// Expire one due call while reporting the explicit scheduler end to the
  /// caller whose donation is revoked. The deadline heap rule is unchanged:
  /// only the earliest entry is examined, and an inconsistent or stale token
  /// is surfaced rather than hidden by deleting call state.
  public mutating func expireNext(now: UInt64, cpu: inout CPU, end: CPU.End) -> ActiveServiceCancel {
    guard heapCount != 0 else { return .none }
    let index = slots[0].deadlineHeapEntry
    guard index >= 0, slots[index].call != nil else { return .inconsistent }
    let deadline = deadline(of: index)
    guard deadline != .max, now >= deadline else { return .none }
    guard slots[index].call!.expire(now, cpu: &cpu, end: end) else { return .inconsistent }
    let transaction = slots[index].transaction
    clear(index)
    return .cancelled(transaction: transaction)
  }

  /// Expire the due call whose scheduling context belongs to `thread`.
  /// A direct-operation deadline interrupt names that exact thread; using
  /// the heap there could revoke an unrelated earlier call and leave the
  /// interrupted one asleep. Caller lookup follows the exact-thread hash
  /// chain rather than scanning unrelated fixed storage in the interrupt.
  public mutating func expireForCaller(
    _ thread: UInt64, now: UInt64, cpu: inout CPU, end: CPU.End
  ) -> ActiveServiceCancel {
    guard let index = indexOfCaller(thread) else { return .none }
    let deadline = deadline(of: index)
    guard deadline != .max, now >= deadline else { return .none }
    guard slots[index].call!.expire(now, cpu: &cpu, end: end) else { return .inconsistent }
    let transaction = slots[index].transaction
    clear(index)
    return .cancelled(transaction: transaction)
  }

  /// Cancel the live call whose scheduling context belongs to `thread`,
  /// whatever its deadline. This is the exact-caller form needed when that
  /// thread is stopped: peer death and server exit have their own chains,
  /// and neither may be substituted for cancellation of the caller itself.
  public mutating func cancelForCaller(
    _ thread: UInt64, now: UInt64, cpu: inout CPU, end: CPU.End
  ) -> ActiveServiceCancel {
    guard let index = indexOfCaller(thread) else { return .none }
    guard slots[index].call!.cancel(peerClosed: false, now: now, cpu: &cpu, end: end)
    else { return .inconsistent }
    let transaction = slots[index].transaction
    clear(index)
    return .cancelled(transaction: transaction)
  }
}
