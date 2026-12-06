import TarwinABI
import TarwinIPC
import TarwinObject

/// One of the two ends of a channel pair. Every transport operation is
/// taken from the perspective of the end the caller acts on: a write from
/// one end is queued for the other, and signals are asserted on the end
/// that observes them.
public enum ChannelEnd { case a, b }

/// The owner serializes pair operations and keeps both distinct headers
/// mapped for the pair's lifetime. Retire callbacks only enqueue destruction:
/// they must not synchronously reacquire process or channel locks.
@safe
public struct ChannelPair: ~Copyable {
  private var toA: ChannelQueue, toB: ChannelQueue
  private let a: UnsafePointer<ObjectHeader>, b: UnsafePointer<ObjectHeader>

  public init?(
    a: UnsafePointer<ObjectHeader>, b: UnsafePointer<ObjectHeader>,
    toA: consuming ChannelQueue, toB: consuming ChannelQueue
  ) {
    guard unsafe a != b, unsafe a.pointee.kind == TarwinKind.channel, unsafe b.pointee.kind == TarwinKind.channel else {
      return nil
    }
    unsafe self.a = unsafe a
    unsafe self.b = unsafe b
    self.toA = toA
    self.toB = toB
    unsafe refresh { _ in }
  }

  /// Name the buffer account (`ChannelBufferAccounts.open`) of the process
  /// on whose behalf the pair is about to be used, or zero for the kernel:
  /// the messages copied into the pair's queues until the next call are
  /// charged to it (Tarwin §13.13, §14.5). The owner calls this each time it
  /// takes the pair's lock.
  public mutating func setWriter(_ account: UInt64) {
    toA.writer = account
    toB.writer = account
  }

  /// The exact byte and handle dimensions of the message at the head of
  /// `end`'s incoming queue, or nil when nothing is readable. A reader uses
  /// this to size its output buffers rather than guessing at the wire
  /// maximum.
  public func peek(at end: ChannelEnd) -> ChannelSize? {
    end == .a ? toA.nextSize : toB.nextSize
  }

  /// Match the caller's pinned channel grant, not an integer endpoint selector.
  public func end(of header: UnsafePointer<ObjectHeader>) -> ChannelEnd? {
    if unsafe header == a { return .a }
    if unsafe header == b { return .b }
    return nil
  }

  /// The object header of one end, kept mapped by the owner for the pair's
  /// lifetime.
  public func header(of end: ChannelEnd) -> UnsafePointer<ObjectHeader> {
    unsafe end == .a ? a : b
  }

  /// The kernel object identifier of one end, read from its pinned header.
  /// Service binding, parking and the call tables key on this value, so it
  /// is stable for the pair's whole lifetime.
  public func endpointKoid(_ end: ChannelEnd) -> UInt64 {
    unsafe end == .a ? a.pointee.koid : b.pointee.koid
  }

  /// Transport-only bounded-queue preflight for a write from `end`. It never
  /// moves handles; callers use it when a failed atomic fast-path delivery must
  /// leave the sender's handle list intact for a later retry.
  func canSend(from end: ChannelEnd, byteCount: Int, handleCount: Int) -> Bool {
    switch end {
    case .a: return toB.canWrite(byteCount: byteCount, handleCount: handleCount)
    case .b: return toA.canWrite(byteCount: byteCount, handleCount: handleCount)
    }
  }

  /// The head message's dimensions in the status vocabulary of a read:
  /// `ok` with `size` filled, `peerClosed` when the queue is shut and empty,
  /// or `shouldWait` while it is merely empty. A reader uses this to learn
  /// whether a read would block and what it would deliver.
  public func peek(at end: ChannelEnd, size: inout ChannelSize) -> ChannelStatus {
    if let next = peek(at: end) {
      size = next
      return .ok
    }
    let closed =
      end == .a ? toA.senderClosed || toA.receiverClosed : toB.senderClosed || toB.receiverClosed
    return closed ? .peerClosed : .shouldWait
  }

  private func directWaitingOpen(at end: ChannelEnd) -> Bool {
    switch end {
    case .a: return toA.count == 0 && toA.writable
    case .b: return toB.count == 0 && toB.writable
    }
  }

  private func waitingEndpoint(at end: ChannelEnd) -> UInt64? {
    directWaitingOpen(at: end) ? endpointKoid(end) : nil
  }

  func serviceOpen(_ id: UInt64) -> Bool? {
    guard unsafe id == a.pointee.koid || id == b.pointee.koid else { return nil }
    return !toA.senderClosed && !toA.receiverClosed && !toB.senderClosed && !toB.receiverClosed
  }

  /// The service owner holds the channel lock across parking the receiver
  /// and publishing its pinned per-thread message area.
  public func waitForRequest<CPU: DirectSwitchCPU & ~Copyable>(
    at end: ChannelEnd, into area: ServiceArea, cpu: inout CPU, now: UInt64
  )
    -> WaitingService<CPU>?
  {
    guard let endpoint = waitingEndpoint(at: end), let wait = cpu.waitForService(endpoint, now: now)
    else { return nil }
    return WaitingService(wait: wait, area: area)
  }

  /// Park a server under the Service object's identity rather than the
  /// transport endpoint's identity. The endpoint still supplies queue and
  /// peer-close state; the Service object is what a caller waits on.
  public func waitForRequest<CPU: DirectSwitchCPU & ~Copyable>(
    service: ServiceEnd, into area: ServiceArea, cpu: inout CPU, now: UInt64
  ) -> WaitingService<CPU>? {
    guard service.bound(to: self), directWaitingOpen(at: service.end),
      let wait = cpu.waitForService(service.service, now: now)
    else { return nil }
    return WaitingService(wait: wait, area: area)
  }

  /// Whether `waitForRequest(service:)` would park a receiver now.
  func canWaitForRequest(service: ServiceEnd) -> Bool {
    service.bound(to: self) && directWaitingOpen(at: service.end)
  }

  /// An older queued message always wins. On nil nothing was sent: continue
  /// through the ordinary channel path, including its handle error semantics.
  public func directCall<CPU: DirectSwitchCPU & ~Copyable>(
    service: ServiceEnd, from end: ChannelEnd, waiting: WaitingService<CPU>,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void
  ) -> DirectServiceCall<CPU>? {
    unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe directCall(
        service: service, from: end, waiting: waiting, transaction: transaction,
        deadline: deadline, now: now, cpu: &cpu, message: message, replyTo: area,
        sender: &sender, peer: $0, invalidate: invalidate)
    }
  }

  /// `directCall` with the waiting receiver's table as `peer`, nil when its
  /// lock is not held: only a request without handles is then delivered, to
  /// a receiver of another process (IP-065).
  public func directCall<CPU: DirectSwitchCPU & ~Copyable>(
    service: ServiceEnd, from end: ChannelEnd, waiting: WaitingService<CPU>,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void
  ) -> DirectServiceCall<CPU>? {
    guard service.bound(to: self), service.end != end,
      transaction != 0, deadline == .max || now < deadline,
      unsafe serviceRequestTransactionValid(message.bytes, transaction: transaction),
      sender.owns(area.table), unsafe !(peer.map { unsafe $0.pointee.owns(area.table) } ?? sender.owns(waiting.area.table)), directWaitingOpen(at: service.end),
      let loan = cpu.call(
        service.service, waiting: waiting.wait, now: now,
        deliver: {
          unsafe message.deliver(
            to: waiting.area, sender: &sender, peer: peer, invalidate: invalidate)
        })
    else { return nil }
    return DirectServiceCall<CPU>(
      loan: loan, transaction: transaction, deadline: deadline,
      replyArea: area, serverTable: waiting.area.table, openService: service.endpoint,
      serverEnd: service.end)
  }

  /// Compatibility edge for bootstrap and older composition code that has no
  /// Service object yet. New service implementations use the ServiceEnd form.
  public func directCall<CPU: DirectSwitchCPU & ~Copyable>(
    from end: ChannelEnd, waiting: WaitingService<CPU>,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void
  ) -> DirectServiceCall<CPU>? {
    guard transaction != 0, deadline == .max || now < deadline,
      unsafe serviceRequestTransactionValid(message.bytes, transaction: transaction),
      sender.owns(area.table), !receiver.owns(area.table),
      let endpoint = waitingEndpoint(at: end == .a ? .b : .a),
      let loan = cpu.call(
        endpoint, waiting: waiting.wait, now: now,
        deliver: {
          message.deliver(
            to: waiting.area, sender: &sender, receiver: &receiver, invalidate: invalidate)
        })
    else { return nil }
    return DirectServiceCall<CPU>(
      loan: loan, transaction: transaction, deadline: deadline,
      replyArea: area, serverTable: waiting.area.table, openService: endpoint,
      serverEnd: end == .a ? .b : .a)
  }

  /// Exclusively owned, unpublished pair. The caller holds the child task,
  /// job, staging/child table and channel locks. Staging names are selected
  /// and narrowed by trusted launch policy, never by a user-provided header.
  /// Success moves them into B's only message and closes A for further sends.
  public mutating func preloadStartup(
    child: inout ProcessExecution, tree: borrowing JobTree, app: UInt64, flags: UInt32,
    tags: UnsafeBufferPointer<UInt32>, names: UnsafeBufferPointer<UInt64>,
    staging: inout HandleTable, scratch: UnsafeMutableRawBufferPointer,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChildBootstrap? {
    let member = child.member
    let childMap = child.initialMap
    guard child.phase == .created, unsafe b.pointee.ownerJob == child.job.id,
      toA.writable, toB.writable, toA.count == 0, toB.count == 0, tags.count == names.count,
      let id = StartupIdentity(flags: flags, app: app, process: member.id, job: child.job.id),
      let size = unsafe id.encode(tags: tags, into: scratch)
    else { return nil }
    let bytes = unsafe UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(scratch)[..<size])
    return child.withHandles(tree: tree) { table -> ChildBootstrap? in
      guard table.count == 0, table.freeCount > names.count,
        case .installed(let name) = unsafe table.install(b, rights: 1 << 2)
      else { return nil }
      // Startup installation is kernel-mediated only in its destination: the
      // Launcher still needs Transfer on every source handle. Preflight the
      // whole batch after taking the bootstrap slot and before the privileged
      // move; failure withdraws that slot and leaves no visible handle.
      for unsafe source in unsafe names {
        guard case .found(let pin) = staging.reader.pinWithinEpoch(
          source, kind: 0, need: TarwinRights.transfer)
        else {
          _ = unsafe table.close(name, retire: retire)
          return nil
        }
        unsafe pin.drop { _ in preconditionFailure("lost locked startup source") }
      }
      // Preload happens before either end is published: no waiter can exist.
      let result = unsafe toB.writeKernel(
        bytes, names: names, from: &staging,
        invalidate: invalidate, retire: retire)
      unsafe refresh { _ in }
      guard result == .ok else {
        _ = unsafe table.close(name, retire: retire)
        return nil
      }
      unsafe close(.a, retire: retire, notify: { _ in })
      return unsafe ChildBootstrap(
        process: member, initialMap: childMap, endpoint: b.pointee.koid, name: name)
    } ?? nil
  }

  /// Validate immediately before constructing the first frame, under the same
  /// locks, for the child whose VM root is being installed. No pointer escapes.
  public func entryName(
    _ token: ChildBootstrap, child: borrowing ProcessExecution,
    tree: borrowing JobTree, initialMap: UInt64? = nil
  ) -> UInt64? {
    guard token.process == child.member, token.initialMap == initialMap,
      initialMap == child.initialMap,
      unsafe token.endpoint == b.pointee.koid,
      tree.returnGate(child.member) == .run, toB.senderClosed, toB.count == 1, toB.readable,
      unsafe child.soleStartupHandle(token.name, channel: b)
    else { return nil }
    return token.name
  }

  /// Transport-only room check for the kernel's privileged startup write.
  /// It is a reservation only for an exclusively owned, unpublished bootstrap
  /// peer in the serialized boot chain: no other writer can change the queue
  /// before publication. Handle authorization remains the caller's separate
  /// exact-batch preflight.
  public func canSendStartup(from end: ChannelEnd, byteCount: Int, handleCount: Int) -> Bool {
    canSend(from: end, byteCount: byteCount, handleCount: handleCount)
  }

  /// Publish the startup write with kernel authority. Unlike a user write,
  /// the already narrowed startup capabilities do not need Transfer in the
  /// source table; they are still unique, live and consumed exactly once.
  /// Signal publication is the same queue-committed transition as `send`.
  public mutating func sendKernelStartup(
    from end: ChannelEnd, _ bytes: UnsafeRawBufferPointer,
    names: UnsafeBufferPointer<UInt64>, table: inout HandleTable,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    let result: ChannelStatus
    switch end {
    case .a:
      result = unsafe toB.writeKernel(
        bytes, names: names, from: &table, invalidate: invalidate, retire: retire)
    case .b:
      result = unsafe toA.writeKernel(
        bytes, names: names, from: &table, invalidate: invalidate, retire: retire)
    }
    unsafe refresh(notify)
    return result
  }

  /// notify runs under the pair lock for every end whose signal bits the
  /// operation changed, so object waiters observe the mutation in FIFO order
  /// with respect to registration. It enqueues registry work and never
  /// re-enters the pair.
  public mutating func send(
    from end: ChannelEnd, _ bytes: UnsafeRawBufferPointer,
    names: UnsafeBufferPointer<UInt64>, table: inout HandleTable,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    let result: ChannelStatus
    switch end {
    case .a:
      result = unsafe toB.write(bytes, names: names, from: &table, invalidate: invalidate, retire: retire)
    case .b:
      result = unsafe toA.write(bytes, names: names, from: &table, invalidate: invalidate, retire: retire)
    }
    unsafe refresh(notify)
    return result
  }

  /// Large-message write using the memory manager's copy-on-write snapshot
  /// boundary. Signal publication is exactly the same as for `send`: the
  /// logical byte quota still applies and WRITABLE changes are reported only
  /// after the queue transition commits.
  public mutating func sendCopyOnWrite<Transfers: ChannelPageTransfers & ~Copyable>(
    from end: ChannelEnd, address: UInt64, byteCount: Int,
    names: UnsafeBufferPointer<UInt64>, transfers: inout Transfers, table: inout HandleTable,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    let result: ChannelStatus
    switch end {
    case .a:
      result = unsafe toB.writeCopyOnWrite(
        address: address, byteCount: byteCount, names: names, transfers: &transfers,
        from: &table, invalidate: invalidate, retire: retire)
    case .b:
      result = unsafe toA.writeCopyOnWrite(
        address: address, byteCount: byteCount, names: names, transfers: &transfers,
        from: &table, invalidate: invalidate, retire: retire)
    }
    unsafe refresh(notify)
    return result
  }

  /// Send one service message through the channel path, using the §16.1
  /// copy-on-write snapshot when the caller supplied an eligible user address
  /// and copying otherwise. The decision is transport-local: service callers
  /// pass the original user address with the immutable captured bytes and do
  /// not need a second copy of the payload in the circular kernel buffer.
  public mutating func sendServiceMessage<Transfers: ChannelPageTransfers & ~Copyable>(
    from end: ChannelEnd, message: ServiceMessage, transfers: inout Transfers,
    table: inout HandleTable,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    if let address = message.copyOnWriteAddress,
      channelCopyOnWriteEligible(
        address: address, byteCount: message.byteCount, pageSize: transfers.pageSize)
    {
      return unsafe sendCopyOnWrite(
        from: end, address: address, byteCount: message.byteCount, names: message.names,
        transfers: &transfers, table: &table,
        invalidate: invalidate, retire: retire, notify: notify)
    }
    // A partial captured prefix has no copy fallback: the payload bytes are
    // only in the user pages the copy-on-write capture was chosen for.
    guard unsafe message.byteCount == message.bytes.count else { return .invalidArgument }
    return unsafe send(
      from: end, message.bytes, names: message.names, table: &table,
      invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Dequeue one message arriving at `end` and refresh both headers'
  /// signals afterwards: draining the queue may assert `WRITABLE` for a
  /// blocked sender and clears `READABLE` when it empties, which `notify`
  /// reports to the object's observers.
  public mutating func receive(
    at end: ChannelEnd, into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, table: inout HandleTable, size: inout ChannelSize,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    let result: ChannelStatus
    switch end {
    case .a: result = unsafe toA.read(into: bytes, names: names, to: &table, size: &size)
    case .b: result = unsafe toB.read(into: bytes, names: names, to: &table, size: &size)
    }
    unsafe refresh(notify)
    return result
  }

  /// Transfer-aware receive. Composition that enables the §16.1 large-message
  /// path uses this overload for every read on the pair, even when the next
  /// message happens to be kernel-copied.
  public mutating func receive<Transfers: ChannelPageTransfers & ~Copyable>(
    at end: ChannelEnd, into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, table: inout HandleTable, size: inout ChannelSize,
    transfers: inout Transfers, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    unsafe receiveIfValid(
      at: end, into: bytes, names: names, table: &table, size: &size,
      transfers: &transfers, validate: { _ in true }, notify: unsafe notify).0
  }

  /// The leading bytes of the message at the head of `end`'s queue, left
  /// queued with its handles. See `ChannelQueue.peekPrefix`.
  public mutating func peekPrefix<Transfers: ChannelPageTransfers & ~Copyable>(
    at end: ChannelEnd, into bytes: UnsafeMutableRawBufferPointer, transfers: inout Transfers
  ) -> Int? {
    switch end {
    case .a: return unsafe toA.peekPrefix(into: bytes, transfers: &transfers)
    case .b: return unsafe toB.peekPrefix(into: bytes, transfers: &transfers)
    }
  }

  /// Transfer-aware receive with an admission predicate. The service path uses
  /// this to leave ordinary channel input queued rather than consuming it as a
  /// malformed service request; a false admission result means no handle moved
  /// and no queue entry was consumed.
  public mutating func receiveIfValid<Transfers: ChannelPageTransfers & ~Copyable>(
    at end: ChannelEnd, into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, table: inout HandleTable, size: inout ChannelSize,
    transfers: inout Transfers, validate: (UnsafeRawBufferPointer) -> Bool,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> (ChannelStatus, Bool) {
    let result: (ChannelStatus, Bool)
    switch end {
    case .a:
      result = unsafe toA.readIfValid(
        into: bytes, names: names, to: &table, size: &size, transfers: &transfers,
        validate: validate)
    case .b:
      result = unsafe toB.readIfValid(
        into: bytes, names: names, to: &table, size: &size, transfers: &transfers,
        validate: validate)
    }
    unsafe refresh(notify)
    return result
  }

  /// Destroy the message at the head of `end`'s queue unread (a reply
  /// nobody is waiting for any more, Tarwin §16.5). False when the end has
  /// nothing to read.
  public mutating func discardNext<Transfers: ChannelPageTransfers & ~Copyable>(
    at end: ChannelEnd, transfers: inout Transfers,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    let dropped: Bool
    switch end {
    case .a: dropped = unsafe toA.discardNext(transfers: &transfers, retire: retire)
    case .b: dropped = unsafe toB.discardNext(transfers: &transfers, retire: retire)
    }
    unsafe refresh(notify)
    return dropped
  }

  /// Whether `end` will be sent nothing more: it was closed, or its peer
  /// was. Messages already queued for it may still be read.
  public func isShut(at end: ChannelEnd) -> Bool {
    switch end {
    case .a: return toA.senderClosed || toA.receiverClosed
    case .b: return toB.senderClosed || toB.receiverClosed
    }
  }

  /// Close one end: its incoming queue's unread messages are destroyed and
  /// the peer's outgoing queue is shut, so the peer observes `PEER_CLOSED`
  /// while still draining what was sent to it. Both headers' signals are
  /// refreshed through `notify`.
  public mutating func close(
    _ end: ChannelEnd, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    switch end {
    case .a:
      unsafe toA.closeReceiver(retire: retire)
      toB.closeSender()
    case .b:
      unsafe toB.closeReceiver(retire: retire)
      toA.closeSender()
    }
    unsafe refresh(notify)
  }

  /// Transfer-aware close. Unread copy-on-write captures in the closing
  /// receiver's incoming queue are released exactly once.
  public mutating func close<Transfers: ChannelPageTransfers & ~Copyable>(
    _ end: ChannelEnd, transfers: inout Transfers,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    switch end {
    case .a:
      unsafe toA.closeReceiver(transfers: &transfers, retire: retire)
      toB.closeSender()
    case .b:
      unsafe toB.closeReceiver(transfers: &transfers, retire: retire)
      toA.closeSender()
    }
    unsafe refresh(notify)
  }

  private func refresh(_ notify: (UnsafePointer<ObjectHeader>) -> Void) {
    unsafe set(a, incoming: toA, outgoing: toB, notify: notify)
    unsafe set(b, incoming: toB, outgoing: toA, notify: notify)
  }

  private func set(
    _ header: UnsafePointer<ObjectHeader>, incoming: borrowing ChannelQueue,
    outgoing: borrowing ChannelQueue, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    let state: UInt32 =
      (incoming.readable ? 1 : 0) | (outgoing.writable ? 2 : 0) | (incoming.senderClosed ? 4 : 0)
    if unsafe header.pointee.signals & 7 != state {
      _ = unsafe header.pointee.updateSignals(clear: 7, set: state)
      unsafe notify(header)
    }
  }
}

/// Only a successful preload can construct this witness. It neither
/// authenticates an image nor owns a VM root; the launch owner binds those.
public struct ChildBootstrap {
  fileprivate let process: ProcessKey
  fileprivate let initialMap: UInt64?
  fileprivate let endpoint, name: UInt64
}
