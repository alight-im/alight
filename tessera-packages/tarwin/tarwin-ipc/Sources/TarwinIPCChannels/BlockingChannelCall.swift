import TarwinIPC
import TarwinObject

/// How a blocking `Channel.call` left its caller.
public enum BlockingCallStart: Equatable {
  /// A server thread parked on this CPU took the request in registers and its
  /// message area and now runs on the caller's scheduling context (section
  /// 16.4 rule 2). The caller is suspended inside the donation until the
  /// reply, its deadline, a cancellation or the channel's close ends it.
  case switched(transaction: UInt64)
  /// The request is in the channel queue and the caller is recorded as its
  /// blocked waiter (IP-050). The caller parks until its end of the channel
  /// changes or its deadline passes; `wake` names who has to be told that a
  /// request is waiting.
  case blocked(transaction: UInt64, wake: ServiceQueuedWake)
  /// Nothing was sent and nothing is owed. The code is the LibTessera error.
  case failed(code: UInt32)
}

/// What a blocked caller finds when it looks for its reply.
public enum BlockingCallCollect: Equatable {
  /// The reply is in the caller's output with its handles installed.
  case reply(bytes: Int, handles: Int)
  /// No reply yet and no reason to stop waiting.
  case pending
  /// The call is over without a reply in the output. `BufferTooSmall` and
  /// `TooManyHandles` leave the reply queued on the caller's end, where a
  /// channel read with enough room still finds it.
  case failed(code: UInt32, detail: UInt64)
}

/// A server's reply to a request that reached it through the channel queue.
public enum QueuedCallReply: Equatable {
  /// The reply is queued on the caller's end; `caller` is the thread to wake.
  case delivered(caller: UInt64)
  /// No thread is blocked on this transaction: the call was asynchronous, has
  /// ended, or never existed. Nothing moved.
  case notWaiting
  /// The caller's end cannot take the reply now. Nothing moved; the server
  /// retries after `WRITABLE`.
  case wouldBlock
  /// The channel refused the reply for the reason carried. Nothing moved.
  case failed(ChannelStatus)
}

/// The calling thread's pinned response output and the kernel word that
/// records an inline delivery. All three stay pinned from the start of the
/// call until its last `collect`.
@safe
public struct BlockingCallOutput {
  public let bytes: UnsafeMutableRawBufferPointer
  public let names: UnsafeMutableBufferPointer<UInt64>
  public let size: UnsafeMutablePointer<ChannelSize>
  /// Where a direct reply's handles wait when it is delivered without the
  /// caller's table locked (`ServiceArea.transit`); pinned like the rest.
  public let transit: UnsafeMutableBufferPointer<ObjectGrant>?
  public init(
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    size: UnsafeMutablePointer<ChannelSize>,
    transit: UnsafeMutableBufferPointer<ObjectGrant>? = nil
  ) {
    unsafe self.bytes = unsafe bytes
    unsafe self.names = unsafe names
    unsafe self.size = unsafe size
    unsafe self.transit = unsafe transit
  }

  /// The part of the output a direct reply may be delivered into: the
  /// register-path shape of section 16.4 rule 3, or less when the caller
  /// offered less. A reply that does not fit there takes the channel path.
  func area(table: borrowing HandleTable) -> ServiceArea {
    unsafe ServiceArea(
      bytes: UnsafeMutableRawBufferPointer(start: bytes.baseAddress, count: min(bytes.count, 128)),
      names: UnsafeMutableBufferPointer(start: names.baseAddress, count: min(names.count, 4)),
      size: size, table: table,
      transit: transit.map {
        unsafe UnsafeMutableBufferPointer(start: $0.baseAddress, count: min(min($0.count, names.count), 4))
      })
  }
}

private func blockingCallWord(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { unsafe value |= UInt64(bytes[index]) << UInt64(index * 8) }
  return value
}

private func blockingCallError(_ status: ChannelStatus) -> UInt32 {
  switch status {
  case .shouldWait: return 24
  case .peerClosed: return 27
  case .outOfRange: return 6
  case .invalidHandle: return 2
  case .accessDenied: return 4
  case .handleLimit: return 33
  case .invalidArgument: return 1
  case .bufferTooSmall: return 7
  case .ok, .transferFailed: return 90
  }
}

/// The blocking `Channel.call` of section 16.4, composed from the direct
/// switch (`ActiveServiceCalls.submitTracked`, IP-008), the queued fallback
/// with class lending (`QueuedServiceWaits`, IP-050) and the reply's two ways
/// home (IP-048): inline into the caller's output, or through the caller's
/// end of the channel. Every function runs inside the service lock section of
/// the pair, with the handle tables it is given write-locked.
public enum BlockingChannelCall<CPU: DirectSwitchCPU & ~Copyable> {
  /// Send the request and say how the caller waits. `caller` is the calling
  /// thread, `sender` its process's table and `receiver` the server
  /// process's. The request's transaction is read from its header.
  ///
  /// Room for the blocked caller is checked before anything is sent, so a
  /// queued request always has its waiter recorded. With `direct` false the
  /// request is queued even when a receiver is parked on this CPU.
  public static func start(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    caller: UInt64, deadline: UInt64, now: UInt64,
    cpu: inout CPU, on cpuIndex: UInt32, waiters: inout ServiceWaiters<CPU>,
    active: inout ActiveServiceCalls<CPU>, parking: inout ServiceParking,
    queued: inout QueuedServiceWaits,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, receiver: inout HandleTable,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void, direct: Bool = true
  ) -> BlockingCallStart {
    var transfers = NoServicePageTransfers()
    return unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe start(
        service: service, pair: &pair, from: end, caller: caller, deadline: deadline, now: now,
        cpu: &cpu, on: cpuIndex, waiters: &waiters, active: &active, parking: &parking,
        queued: &queued, message: message, output: output, sender: &sender, peer: $0,
        transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
        direct: direct)
    }
  }

  /// Transfer-aware `start` with the receiver's table locked.
  public static func start<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    caller: UInt64, deadline: UInt64, now: UInt64,
    cpu: inout CPU, on cpuIndex: UInt32, waiters: inout ServiceWaiters<CPU>,
    active: inout ActiveServiceCalls<CPU>, parking: inout ServiceParking,
    queued: inout QueuedServiceWaits,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, receiver: inout HandleTable, transfers: inout Transfers,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void, direct: Bool = true
  ) -> BlockingCallStart {
    unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe start(
        service: service, pair: &pair, from: end, caller: caller, deadline: deadline, now: now,
        cpu: &cpu, on: cpuIndex, waiters: &waiters, active: &active, parking: &parking,
        queued: &queued, message: message, output: output, sender: &sender, peer: $0,
        transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
        direct: direct)
    }
  }

  /// `start` with the server process's table as `peer`, nil when its lock is
  /// not held (IP-065): a request without handles still switches directly to
  /// a receiver of another process; one with handles is queued.
  public static func start(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    caller: UInt64, deadline: UInt64, now: UInt64,
    cpu: inout CPU, on cpuIndex: UInt32, waiters: inout ServiceWaiters<CPU>,
    active: inout ActiveServiceCalls<CPU>, parking: inout ServiceParking,
    queued: inout QueuedServiceWaits,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void, direct: Bool = true
  ) -> BlockingCallStart {
    var transfers = NoServicePageTransfers()
    return unsafe start(
      service: service, pair: &pair, from: end, caller: caller, deadline: deadline, now: now,
      cpu: &cpu, on: cpuIndex, waiters: &waiters, active: &active, parking: &parking,
      queued: &queued, message: message, output: output, sender: &sender, peer: peer,
      transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
      direct: direct)
  }

  /// Transfer-aware `start`: when the request is queued, a large aligned
  /// payload uses the channel's copy-on-write snapshot rather than a second
  /// kernel-buffer copy.
  public static func start<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    caller: UInt64, deadline: UInt64, now: UInt64,
    cpu: inout CPU, on cpuIndex: UInt32, waiters: inout ServiceWaiters<CPU>,
    active: inout ActiveServiceCalls<CPU>, parking: inout ServiceParking,
    queued: inout QueuedServiceWaits,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void, direct: Bool = true
  ) -> BlockingCallStart {
    guard caller != 0, message.byteCount >= 24 else { return .failed(code: 1) }
    let transaction = unsafe blockingCallWord(message.bytes)
    guard unsafe serviceRequestTransactionValid(message.bytes, transaction: transaction),
      queued.caller(service: service.service, transaction: transaction) == nil,
      !active.contains(service: service, transaction: transaction)
    else { return .failed(code: 1) }
    guard queued.count < queued.capacity else { return .failed(code: 24) }
    unsafe output.size.pointee = ChannelSize()
    let (submission, wake) = unsafe active.submitTracked(
      service: service, pair: &pair, from: end, transaction: transaction,
      deadline: deadline, now: now, cpu: &cpu, waiters: &waiters, message: message,
      replyTo: output.area(table: sender), sender: &sender, peer: peer,
      transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
      parking: &parking, on: cpuIndex, direct: direct)
    switch submission {
    case .direct:
      return .switched(transaction: transaction)
    case .queued:
      guard
        queued.admit(service: service.service, transaction: transaction, caller: caller)
          == .admitted
      else { preconditionFailure("queued service wait table changed under the service lock") }
      return .blocked(transaction: transaction, wake: wake)
    case .failed(let status): return .failed(code: blockingCallError(status))
    case .expired: return .failed(code: 25)
    case .noSpace: return .failed(code: 24)
    case .duplicate, .invalid: return .failed(code: 1)
    case .wakeFailed: return .failed(code: 90)
    }
  }

  /// Look for the reply to `transaction` on behalf of its caller, which is
  /// running again: resumed from the donation (`donated`) or woken from its
  /// park. `end` is the caller's end and `table` its process's table.
  ///
  /// The reply is either already in the output (a direct reply that fit the
  /// register path) or the message at the head of the caller's end. Any
  /// other message at the head stays there untouched, in order, for whoever
  /// reads the channel, and the caller keeps waiting behind it. With no reply
  /// to find, a closed peer ends the call with `PeerClosed`, a passed
  /// deadline with `Timeout`, and a donation that ended with nothing queued
  /// (the server thread left without replying) with `Cancelled`.
  public static func collect<Transfers: ChannelPageTransfers & ~Copyable>(
    pair: inout ChannelPair, at end: ChannelEnd, transaction: UInt64,
    deadline: UInt64, now: UInt64, donated: Bool,
    output: BlockingCallOutput, table: inout HandleTable, transfers: inout Transfers,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> BlockingCallCollect {
    let inline = unsafe output.size.pointee
    if inline.bytes != 0 { return .reply(bytes: inline.bytes, handles: inline.handles) }

    var size = ChannelSize()
    let (status, admitted) = unsafe pair.receiveIfValid(
      at: end, into: output.bytes, names: output.names, table: &table, size: &size,
      transfers: &transfers,
      validate: { unsafe serviceReplyTransactionValid($0, transaction: transaction) }, notify: unsafe notify)
    let headIsOther: Bool
    switch status {
    case .ok:
      if admitted { return .reply(bytes: size.bytes, handles: size.handles) }
      headIsOther = true
    case .shouldWait:
      headIsOther = false
    case .peerClosed:
      return .failed(code: 27, detail: 0)
    case .bufferTooSmall, .handleLimit:
      // The refusal came before the message was looked at. Only the caller's
      // own reply may end its call; anything else is somebody else's read.
      guard headIsReply(pair: &pair, at: end, transaction: transaction, transfers: &transfers)
      else {
        headIsOther = true
        break
      }
      if case .bufferTooSmall(let bytes, _) = status {
        return .failed(code: 7, detail: UInt64(bytes))
      }
      return .failed(code: 33, detail: 0)
    case .outOfRange, .invalidHandle, .accessDenied, .invalidArgument, .transferFailed:
      return .failed(code: 90, detail: 0)
    }
    if deadline != .max && now >= deadline { return .failed(code: 25, detail: 0) }
    if donated && !headIsOther { return .failed(code: 26, detail: 0) }
    return .pending
  }

  /// `collect` for a pair whose composition never enabled the copy-on-write
  /// channel path.
  public static func collect(
    pair: inout ChannelPair, at end: ChannelEnd, transaction: UInt64,
    deadline: UInt64, now: UInt64, donated: Bool,
    output: BlockingCallOutput, table: inout HandleTable,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> BlockingCallCollect {
    var none = NoServicePageTransfers()
    return unsafe collect(
      pair: &pair, at: end, transaction: transaction, deadline: deadline, now: now,
      donated: donated, output: output, table: &table, transfers: &none, notify: notify)
  }

  private static func headIsReply<Transfers: ChannelPageTransfers & ~Copyable>(
    pair: inout ChannelPair, at end: ChannelEnd, transaction: UInt64,
    transfers: inout Transfers
  ) -> Bool {
    unsafe withUnsafeTemporaryAllocation(byteCount: 24, alignment: 8) { header in
      guard let count = unsafe pair.peekPrefix(at: end, into: header, transfers: &transfers) else {
        return false
      }
      return unsafe serviceReplyTransactionValid(
        UnsafeRawBufferPointer(start: header.baseAddress, count: count), transaction: transaction)
    }
  }

  /// `Service.reply` for a transaction the direct table does not hold
  /// (`ActiveServiceCalls.reply` returned `.notFound`). When a thread is
  /// blocked on it, the reply is queued on that thread's end and the thread
  /// is named for waking; its `collect` takes the reply and ends the wait.
  /// `sender` is the server process's table.
  public static func replyQueued(
    service: ServiceEnd, transaction: UInt64, pair: inout ChannelPair,
    queued: borrowing QueuedServiceWaits, message: ServiceMessage,
    sender: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> QueuedCallReply {
    var transfers = NoServicePageTransfers()
    return unsafe replyQueued(
      service: service, transaction: transaction, pair: &pair, queued: queued,
      message: message, sender: &sender, transfers: &transfers,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `replyQueued`; an eligible large reply is committed as
  /// the channel's copy-on-write snapshot rather than copied into its buffer.
  public static func replyQueued<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, transaction: UInt64, pair: inout ChannelPair,
    queued: borrowing QueuedServiceWaits, message: ServiceMessage,
    sender: inout HandleTable, transfers: inout Transfers, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> QueuedCallReply {
    guard service.bound(to: pair),
      unsafe serviceReplyTransactionValid(message.bytes, transaction: transaction)
    else { return .failed(.invalidArgument) }
    guard let caller = queued.caller(service: service.service, transaction: transaction) else {
      return .notWaiting
    }
    switch unsafe pair.sendServiceMessage(
      from: service.end, message: message, transfers: &transfers, table: &sender,
      invalidate: invalidate, retire: retire, notify: notify)
    {
    case .ok: return .delivered(caller: caller)
    case .shouldWait: return .wouldBlock
    case let status: return .failed(status)
    }
  }
}
