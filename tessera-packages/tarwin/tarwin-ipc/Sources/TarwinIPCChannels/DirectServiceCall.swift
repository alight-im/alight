import TarwinIPC
import TarwinObject

/// Kernel-private immutable input and pinned, disjoint per-thread output.
/// Handle names must already be captured in the thread's register-save area,
/// not a writable user alias. Both table writers are held in process order.
public struct ServiceMessage {
  public let bytes: UnsafeRawBufferPointer
  public let names: UnsafeBufferPointer<UInt64>
  public init(bytes: UnsafeRawBufferPointer, names: UnsafeBufferPointer<UInt64>) {
    self.bytes = bytes
    self.names = names
  }

  func deliver(
    to area: ServiceArea, sender: inout HandleTable, receiver: inout HandleTable,
    invalidate: (UInt64) -> Void
  ) -> Bool {
    withUnsafeMutablePointer(to: &receiver) {
      deliver(to: area, sender: &sender, peer: $0, invalidate: invalidate)
    }
  }

  /// `peer` is the write-locked table of the process `area` belongs to, or
  /// nil when its lock is not held: a message without handles needs nothing
  /// of that table, one with handles is then not delivered (IP-065).
  func deliver(
    to area: ServiceArea, sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?,
    invalidate: (UInt64) -> Void
  ) -> Bool {
    guard bytes.count <= 128, names.count <= 4, bytes.count <= area.bytes.count,
      names.count <= area.names.count
    else { return false }
    if let peer {
      guard peer.pointee.owns(area.table), peer.pointee.freeCount >= names.count else {
        return false
      }
      var i = 0
      guard
        case .allowed = sender.moveForChannel(
          names, invalidate: invalidate,
          take: { (g: consuming ObjectGrant) in
            guard case .installed(let name) = peer.pointee.installMoved(g) else {
              preconditionFailure("receiver table changed under writer lock")
            }
            area.names[i] = name
            i += 1
          })
      else { return false }
    } else {
      guard names.isEmpty, !sender.owns(area.table) else { return false }
    }
    if bytes.count != 0 {
      area.bytes.baseAddress!.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
    }
    area.size.pointee = ChannelSize(bytes: bytes.count, handles: names.count)
    return true
  }
}

public struct ServiceArea {
  let bytes: UnsafeMutableRawBufferPointer
  let names: UnsafeMutableBufferPointer<UInt64>
  let size: UnsafeMutablePointer<ChannelSize>
  let table: HandleReadView
  /// Pin the area and its process table until withdrawal, reply or revocation.
  public init(
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    size: UnsafeMutablePointer<ChannelSize>, table: borrowing HandleTable
  ) {
    self.bytes = bytes
    self.names = names
    self.size = size
    self.table = table.reader
  }
}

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

  /// `replyWouldBlock` for a caller's table that is not locked (IP-065): no
  /// handle can be installed there, so only a reply without handles is inline.
  public func replyWouldBlock(
    transaction: UInt64, channel: borrowing ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: borrowing HandleTable
  ) -> Bool {
    replyWouldBlock(
      transaction: transaction, channel: channel, now: now, cpu: &cpu, message: message,
      sender: sender, receiverOwnsArea: !sender.owns(replyArea.table), receiverFree: 0)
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
    let inline = message.bytes.count <= 128 && message.names.count <= 4
      && message.bytes.count <= replyArea.bytes.count && message.names.count <= replyArea.names.count
      && receiverFree >= message.names.count
    guard !inline else { return false }
    guard let open = channel.serviceOpen(openService), open,
      deadline == .max || now < deadline,
      receiverOwnsArea, sender.owns(serverTable),
      serviceReplyTransactionValid(message.bytes, transaction: transaction)
    else { return false }
    var next = call
    guard next.reply(transaction, cpu.running, now) else { return false }
    return !channel.canSend(
      from: serverEnd, byteCount: message.bytes.count, handleCount: message.names.count)
  }

  public mutating func reply(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    withUnsafeMutablePointer(to: &receiver) {
      reply(
        transaction: transaction, channel: &channel, now: now, cpu: &cpu, message: message,
        sender: &sender, peer: $0, invalidate: invalidate, retire: retire, notify: notify)
    }
  }

  /// `reply` with the caller's table as `peer`, nil when its lock is not
  /// held (IP-065): a reply with handles then goes through the channel, where
  /// the caller installs them itself.
  public mutating func reply(
    transaction: UInt64, channel: inout ChannelPair, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in },
    notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> Bool {
    guard let open = channel.serviceOpen(openService), open else { return false }
    // Deadline and peer death have their own exactly-once owners. If either
    // has already become observable, this reply is merely late: leave the
    // donation live so the expiry or close drain can consume it, revoke the
    // loan and produce the caller's terminal completion exactly once.
    guard deadline == .max || now < deadline else { return false }
    let areaMatches = peer.map { $0.pointee.owns(replyArea.table) } ?? !sender.owns(replyArea.table)
    let free = peer.map { $0.pointee.freeCount } ?? 0
    let inline = areaMatches && message.bytes.count <= 128 && message.names.count <= 4
      && message.bytes.count <= replyArea.bytes.count && message.names.count <= replyArea.names.count
      && free >= message.names.count
    var next = call
    guard serviceReplyTransactionValid(message.bytes, transaction: transaction),
      sender.owns(serverTable), next.reply(transaction, cpu.running, now),
      cpu.reply(
        loan, now: now,
        deliver: {
          if inline {
            return message.deliver(
              to: replyArea, sender: &sender, peer: peer, invalidate: invalidate)
          }
          guard areaMatches,
            channel.canSend(
              from: serverEnd, byteCount: message.bytes.count, handleCount: message.names.count)
          else { return false }
          return channel.send(
            from: serverEnd, message.bytes, names: message.names, table: &sender,
            invalidate: invalidate, retire: retire, notify: notify) == .ok
        })
    else { return false }
    call = next
    return true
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
