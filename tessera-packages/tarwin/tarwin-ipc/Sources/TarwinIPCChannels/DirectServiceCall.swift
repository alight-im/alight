import TarwinIPC
import TarwinObject

/// Kernel-private immutable input and pinned, disjoint per-thread output.
/// Handle names must already be captured in the thread's register-save area,
/// not a writable user alias. Both table writers are held in process order.
@safe
public struct ServiceMessage {
  /// The immutable bytes the caller captured. For a message whose payload is
  /// carried by the §16.1 copy-on-write snapshot this is at least the wire
  /// header, not the whole payload; `byteCount` remains the message's size.
  public let bytes: UnsafeRawBufferPointer
  public let names: UnsafeBufferPointer<UInt64>
  /// The message's logical byte count. It equals `bytes.count` everywhere
  /// except a copy-on-write message, whose payload never enters capture
  /// storage.
  public let byteCount: Int
  /// The user address of the payload when it is eligible for the §16.1
  /// copy-on-write channel transfer. Nil means the channel path copies it.
  public let copyOnWriteAddress: UInt64?
  public init(
    bytes: UnsafeRawBufferPointer, names: UnsafeBufferPointer<UInt64>,
    copyOnWriteAddress: UInt64? = nil, byteCount: Int? = nil
  ) {
    unsafe self.bytes = unsafe bytes
    unsafe self.names = unsafe names
    self.byteCount = byteCount ?? bytes.count
    self.copyOnWriteAddress = copyOnWriteAddress
  }

  func deliver(
    to area: ServiceArea, sender: inout HandleTable, receiver: inout HandleTable,
    invalidate: (UInt64) -> Void
  ) -> Bool {
    withUnsafeMutablePointer(to: &receiver) {
      unsafe deliver(to: area, sender: &sender, peer: $0, invalidate: invalidate)
    }
  }

  /// `peer` is the write-locked table of the process `area` belongs to, or
  /// nil when its lock is not held: a message without handles needs nothing
  /// of that table, and one with handles leaves them in the area's transit
  /// storage (IP-080) or, when the area has none, is not delivered (IP-065).
  func deliver(
    to area: ServiceArea, sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?,
    invalidate: (UInt64) -> Void
  ) -> Bool {
    guard unsafe byteCount == bytes.count, byteCount <= 128, unsafe names.count <= 4,
      unsafe byteCount <= area.bytes.count, unsafe names.count <= area.names.count
    else { return false }
    if let peer = unsafe peer {
      guard unsafe peer.pointee.owns(area.table), unsafe peer.pointee.freeCount >= names.count else {
        return false
      }
      var i = 0
      guard
        case .allowed = unsafe sender.moveForChannel(
          names, invalidate: invalidate,
          take: { (g: consuming ObjectGrant) in
            guard case .installed(let name) = unsafe peer.pointee.installMoved(g) else {
              preconditionFailure("receiver table changed under writer lock")
            }
            unsafe area.names[i] = name
            i += 1
          })
      else { return false }
    } else if unsafe names.isEmpty {
      guard !sender.owns(area.table) else { return false }
    } else {
      // The receiver's table is not locked: the handles leave the sender's
      // table and wait in the receiver's area, which the receiving thread
      // installs from under its own table's lock when it runs (IP-080).
      guard let transit = unsafe area.transit, unsafe names.count <= transit.count,
        !sender.owns(area.table)
      else { return false }
      var i = 0
      guard
        case .allowed = unsafe sender.moveForChannel(
          names, invalidate: invalidate,
          take: { (g: consuming ObjectGrant) in
            unsafe (transit.baseAddress! + i).initialize(to: g)
            i += 1
          })
      else { return false }
    }
    if unsafe bytes.count != 0 {
      unsafe area.bytes.baseAddress!.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
    }
    unsafe area.size.pointee = unsafe ChannelSize(bytes: byteCount, handles: names.count)
    return true
  }
}

/// The pinned per-thread receive area of one parked server thread: the
/// payload and handle buffers a direct delivery writes atomically, a read
/// view of the thread's process handle table, and the transit storage that
/// holds handles delivered while that table is not locked (IP-080).
@safe
public struct ServiceArea {
  let bytes: UnsafeMutableRawBufferPointer
  let names: UnsafeMutableBufferPointer<UInt64>
  let size: UnsafeMutablePointer<ChannelSize>
  let table: HandleReadView
  /// Where the handles of a message wait when it is delivered without the
  /// lock of this area's table: uninitialized storage for as many handles as
  /// the area takes that way, nil when it takes none.
  let transit: UnsafeMutableBufferPointer<ObjectGrant>?
  /// Pin the area and its process table until withdrawal, reply or revocation.
  ///
  /// With `transit`, a message delivered while this area's table is not
  /// locked leaves its handles there, `size.handles` of them, and the thread
  /// the area belongs to ends each exactly once with `ServiceTransit`.
  public init(
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    size: UnsafeMutablePointer<ChannelSize>, table: borrowing HandleTable,
    transit: UnsafeMutableBufferPointer<ObjectGrant>? = nil
  ) {
    unsafe self.bytes = unsafe bytes
    unsafe self.names = unsafe names
    unsafe self.size = unsafe size
    self.table = table.reader
    unsafe self.transit = unsafe transit
  }

  /// The handles a message may carry into this area when its table is not
  /// locked.
  var transitCapacity: Int { unsafe transit?.count ?? 0 }
}

/// The receiving thread's half of a delivery that left handles in transit
/// (IP-080): the handles are in the first `count` slots of the area's
/// transit storage, and each is installed or dropped exactly once.
public enum ServiceTransit {
  /// Install all `count` handles in `table`, the receiving process's, under
  /// its writer lock, and write their names to `names`. False, with nothing
  /// moved and the handles still in transit, when the table has no room for
  /// all of them.
  public static func install(
    _ transit: UnsafeMutableBufferPointer<ObjectGrant>, count: Int,
    into table: inout HandleTable, names: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    precondition(count <= transit.count && count <= names.count)
    guard table.freeCount >= count else { return false }
    for index in 0..<count {
      guard case .installed(let name) = unsafe table.installMoved((transit.baseAddress! + index).move())
      else { preconditionFailure("receiver table changed under writer lock") }
      unsafe names[index] = name
    }
    return true
  }

  /// End the `count` handles without installing them, as closing them would.
  public static func drop(
    _ transit: UnsafeMutableBufferPointer<ObjectGrant>, count: Int,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    precondition(count <= transit.count)
    for index in 0..<count { unsafe (transit.baseAddress! + index).move().drop(retire: retire) }
  }
}

/// A server thread parked in `Service.receive` as it is recorded while the
/// service lock is held: the scheduler's receiver token and the thread's
/// pinned area. Withdrawing the waiter before use — or consuming it in a
/// direct switch — is what keeps a stale token from being switched to.
public struct WaitingService<CPU: DirectSwitchCPU & ~Copyable> {
  let wait: CPU.Receiver
  let area: ServiceArea
  public func withdraw(cpu: inout CPU, now: UInt64) -> Bool {
    cpu.withdraw(wait, now: now)
  }
}

/// One transaction in the service owner's table. Closing either peer or
/// cancelling the call must revoke the loan before releasing either task.
public struct DirectServiceCall<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  private let loan: CPU.Donation
  private var call: ServiceCall
  private let replyArea: ServiceArea
  private let serverTable: HandleReadView
  private let openService: UInt64
  private let serverEnd: ChannelEnd
  init(
    loan: CPU.Donation, transaction: UInt64, deadline: UInt64,
    replyArea: ServiceArea, serverTable: HandleReadView, openService: UInt64,
    serverEnd: ChannelEnd
  ) {
    self.loan = loan
    self.replyArea = replyArea
    self.serverTable = serverTable
    self.openService = openService
    self.serverEnd = serverEnd
    self.call = ServiceCall(
      transaction: transaction, deadline: deadline, context: loan.caller,
      server: loan.receiver.thread, state: .serving)
  }
  public var state: ServiceState { call.state }
  public var transaction: UInt64 { call.transaction }
  public var deadline: UInt64 { call.deadline }
  public var server: UInt64 { call.server }
  /// The thread that made the call and lent its scheduling context.
  public var caller: UInt64 { call.context }

  /// True only when every non-queue reply validation passes, the message
  /// needs channel-path delivery, and that bounded queue cannot accept it.
  /// The check is transport-only and moves nothing; the channel lock makes it
  /// atomic with the immediately following reply attempt.
  public func replyWouldBlock(
    transaction: UInt64, channel: borrowing ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: borrowing HandleTable, receiver: borrowing HandleTable
  ) -> Bool {
    replyWouldBlock(
      transaction: transaction, channel: channel, now: now, cpu: &cpu, message: message,
      sender: sender, receiverOwnsArea: receiver.owns(replyArea.table),
      receiverFree: receiver.freeCount)
  }

  /// `replyWouldBlock` for a caller's table that is not locked (IP-065): a
  /// reply is inline with as many handles as the caller's area takes in
  /// transit (IP-080).
  public func replyWouldBlock(
    transaction: UInt64, channel: borrowing ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: borrowing HandleTable
  ) -> Bool {
    replyWouldBlock(
      transaction: transaction, channel: channel, now: now, cpu: &cpu, message: message,
      sender: sender, receiverOwnsArea: !sender.owns(replyArea.table),
      receiverFree: replyArea.transitCapacity)
  }

  private func replyWouldBlock(
    transaction: UInt64, channel: borrowing ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: borrowing HandleTable, receiverOwnsArea: Bool,
    receiverFree: Int
  ) -> Bool {
    // A reply that fits the caller's message area never waits for channel
    // space, whatever else is true of it. Deciding that first keeps the
    // common reply from validating its header and channel twice: `reply`
    // makes every other check itself.
    let inline = unsafe message.byteCount <= 128 && message.names.count <= 4
      && message.byteCount <= replyArea.bytes.count && message.names.count <= replyArea.names.count
      && receiverFree >= message.names.count
    guard !inline else { return false }
    guard let open = channel.serviceOpen(openService), open,
      deadline == .max || now < deadline,
      receiverOwnsArea, sender.owns(serverTable),
      unsafe serviceReplyTransactionValid(message.bytes, transaction: transaction)
    else { return false }
    var next = call
    guard next.reply(transaction, cpu.running, now) else { return false }
    return unsafe !channel.canSend(
      from: serverEnd, byteCount: message.byteCount, handleCount: message.names.count)
  }

  public mutating func reply(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    withUnsafeMutablePointer(to: &receiver) {
      unsafe reply(
        transaction: transaction, channel: &channel, now: now, cpu: &cpu, message: message,
        sender: &sender, peer: $0, invalidate: invalidate, retire: retire, notify: notify)
    }
  }

  /// `reply` with the caller's table as `peer`, nil when its lock is not
  /// held (IP-065): the reply's handles then wait in the caller's area in
  /// transit (IP-080), or, when the area takes none that way, the reply goes
  /// through the channel, where the caller installs them itself.
  public mutating func reply(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    var transfers = NoServicePageTransfers()
    var parked: CPU.Receiver? = nil
    return unsafe reply(
      transaction: transaction, channel: &channel, now: now, cpu: &cpu, message: message,
      sender: &sender, peer: peer, transfers: &transfers, wait: false, parked: &parked,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `reply`: a large aligned reply that cannot use the
  /// register path is committed through the channel's copy-on-write snapshot.
  public mutating func reply<Transfers: ChannelPageTransfers & ~Copyable>(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    var parked: CPU.Receiver? = nil
    return unsafe reply(
      transaction: transaction, channel: &channel, now: now, cpu: &cpu, message: message,
      sender: &sender, peer: peer, transfers: &transfers, wait: false, parked: &parked,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// `reply`; with `wait` the server asks to be left waiting for its next
  /// request (IP-082). `parked` is then the receiver the scheduler parked
  /// it as, for the caller to publish under the service lock it holds, nil
  /// when the scheduler left the server schedulable.
  /// Transfer-aware `reply` with `wait`.
  public mutating func reply<Transfers: ChannelPageTransfers & ~Copyable>(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    wait: Bool, parked: inout CPU.Receiver?,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    parked = nil
    guard let open = channel.serviceOpen(openService), open else { return false }
    // Deadline and peer death have their own exactly-once owners. If either
    // has already become observable, this reply is merely late: leave the
    // donation live so the expiry or close drain can consume it, revoke the
    // loan and produce the caller's terminal completion exactly once.
    guard deadline == .max || now < deadline else { return false }
    let areaMatches = unsafe peer.map { unsafe $0.pointee.owns(replyArea.table) } ?? !sender.owns(replyArea.table)
    let free = unsafe peer.map { unsafe $0.pointee.freeCount } ?? replyArea.transitCapacity
    let inline = unsafe areaMatches && message.byteCount <= 128 && message.names.count <= 4
      && message.byteCount <= replyArea.bytes.count && message.names.count <= replyArea.names.count
      && free >= message.names.count
    var next = call
    guard unsafe serviceReplyTransactionValid(message.bytes, transaction: transaction),
      sender.owns(serverTable), next.reply(transaction, cpu.running, now)
    else { return false }
    if wait {
      let ended = cpu.replyAndWaitResult(
        loan, now: now,
        deliver: {
          unsafe publish(
            message, inline: inline, areaMatches: areaMatches, channel: &channel,
            sender: &sender, peer: peer, transfers: &transfers,
            invalidate: invalidate, retire: retire, notify: notify)
        })
      switch ended {
      case .failed: return false
      case .replied: break
      case .parked(let receiver): parked = receiver
      }
    } else {
      guard
        cpu.reply(
          loan, now: now,
          deliver: {
            unsafe publish(
              message, inline: inline, areaMatches: areaMatches, channel: &channel,
              sender: &sender, peer: peer, transfers: &transfers,
              invalidate: invalidate, retire: retire, notify: notify)
          })
      else { return false }
    }
    call = next
    return true
  }

  public mutating func reply(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, wait: Bool, parked: inout CPU.Receiver?,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    var transfers = NoServicePageTransfers()
    return unsafe reply(
      transaction: transaction, channel: &channel, now: now, cpu: &cpu, message: message,
      sender: &sender, peer: peer, transfers: &transfers, wait: wait, parked: &parked,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Put the reply where its caller takes it: its message area, or its end
  /// of the channel.
  private func publish<Transfers: ChannelPageTransfers & ~Copyable>(
    _ message: ServiceMessage, inline: Bool, areaMatches: Bool, channel: inout ChannelPair,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    if inline {
      return unsafe message.deliver(to: replyArea, sender: &sender, peer: peer, invalidate: invalidate)
    }
    guard areaMatches,
      unsafe channel.canSend(
        from: serverEnd, byteCount: message.byteCount, handleCount: message.names.count)
    else { return false }
    return unsafe channel.sendServiceMessage(
      from: serverEnd, message: message, transfers: &transfers, table: &sender,
      invalidate: invalidate, retire: retire, notify: notify) == .ok
  }

  public mutating func expire(_ now: UInt64, cpu: inout CPU) -> Bool {
    var next = call
    guard next.expire(now), cpu.revoke(loan, now: now) else { return false }
    call = next
    return true
  }

  public mutating func cancel(peerClosed: Bool, now: UInt64, cpu: inout CPU) -> Bool {
    var next = call
    guard next.cancel(peerClosed), cpu.revoke(loan, now: now) else { return false }
    call = next
    return true
  }
}

extension DirectServiceCall where CPU: DirectSwitchEndingCPU, CPU: ~Copyable {
  /// Expire the call and return the donated scheduling context with the
  /// explicit direct-operation end. As in the ordinary form, the local call
  /// state changes only after both the exactly-once expiry transition and
  /// the scheduler revocation succeed.
  public mutating func expire(_ now: UInt64, cpu: inout CPU, end: CPU.End) -> Bool {
    var next = call
    guard next.expire(now), cpu.revoke(loan, now: now, end: end) else { return false }
    call = next
    return true
  }

  /// Cancel the call and return the donated scheduling context with the
  /// explicit direct-operation end. The peer-closed bit keeps its transport
  /// meaning; the scheduler end independently says why this caller resumed.
  public mutating func cancel(
    peerClosed: Bool, now: UInt64, cpu: inout CPU, end: CPU.End
  ) -> Bool {
    var next = call
    guard next.cancel(peerClosed), cpu.revoke(loan, now: now, end: end) else { return false }
    call = next
    return true
  }
}
