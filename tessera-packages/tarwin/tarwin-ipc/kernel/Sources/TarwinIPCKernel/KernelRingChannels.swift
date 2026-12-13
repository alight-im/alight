import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

// A ring turn resolves a submission's handle in the table it holds locked,
// and a channel operation resolves its end under the same lock: the table
// keeps its own reference, so the one a lookup adds is never the last.
@_semantics("tarwin.context.any")
private func tableStillHolds(_ header: UnsafePointer<ObjectHeader>) {}

private let channelCompletionKind: UInt32 = 3
private let readFlag: UInt64 = 1 << 63

@_semantics("tarwin.context.any")
func channelError(_ status: ChannelStatus) -> UInt32 {
  switch status {
  case .ok: return 0
  case .bufferTooSmall: return 7
  case .shouldWait: return 24
  case .peerClosed: return 27
  case .handleLimit: return 33
  case .outOfRange: return 6
  case .invalidHandle: return 2
  case .accessDenied: return 4
  case .invalidArgument: return 1
  case .transferFailed: return 90
  }
}

@_semantics("tarwin.context.any")
func userSpan(_ address: UInt64, _ count: UInt64, within range: Range<UInt64>)
  -> Range<UInt64>?
{
  if count == 0 { return 0..<0 }
  guard address != 0, range.contains(address), count <= range.upperBound - address else {
    return nil
  }
  return address..<(address + count)
}

@_semantics("tarwin.context.any")
func failed(_ error: UInt32, detail: UInt64 = 0, result1: UInt64 = 0) -> PortPacket {
  var packet = PortPacket()
  packet.error = error
  packet.detail = detail
  packet.result1 = result1
  return packet
}

/// End parked ring work in completion lending whether it completed, failed
/// or was cancelled. `.absent` covers operations whose lending table was not
/// composed or whose work was never begun because cancellation won first.
// Invariant: `completionWaits` is pinned initialized storage. The caller
// holds no lock; the machine boundary takes only propagation locks.
@_semantics("tarwin.context.any")
func endKernelRingCompletionWork<M: PortCallMachine>(
  completionWaits: UnsafeMutablePointer<PortCompletionWaits>?, machine: M,
  port koid: UInt64, source: UInt64, operation: UInt64
) {
  guard let waits = unsafe completionWaits,
    let boundary = machine as? any PortCompletionLendingMachine
  else { return }
  _ = boundary.withPropagation { graph, baseClass, apply in
    unsafe waits.pointee.endWork(
      port: koid, source: source, operation: operation,
      graph: &graph, baseClass: baseClass, apply: apply)
  }
}

/// Finish `operation` on its port. `perform` is the operation itself: it
/// runs under the port's lock only while the operation is still live, so one
/// that was cancelled is not carried out. A port that was closed meanwhile
/// takes no completion, and its operation is not carried out either.
// Invariant: The port space and the object space are the kernel's pinned
// storage; the header handed on is the live port's, under its lock.
@_semantics("tarwin.context.any")
func finishKernelRingOperation<M: PortCallMachine>(
  _ operation: PortOperation, port koid: UInt64,
  ports: UnsafePointer<KernelPortSpace>, objects: UnsafePointer<KernelObjectSpace>, machine: M,
  completionWaits: UnsafeMutablePointer<PortCompletionWaits>?, perform: () -> PortPacket
) {
  let now = machine.monotonic()
  _ = unsafe ports.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, header in
    var notes = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
    let woken = port.withQueue(notify: { notes.portEvent($0) }) { queue -> Int in
      if queue.isLive(operation) {
        let packet = perform()
        return queue.finish(operation, at: now) { packet }
      }
      return queue.finishCancellation(operation, at: now, destroying: false) ?? 0
    }
    for _ in 0..<woken { notes.wakeOne(port: koid) }
  }
  unsafe endKernelRingCompletionWork(
    completionWaits: completionWaits, machine: machine, port: koid,
    source: operation.source, operation: operation.completionKey)
}

/// One turn's work for a port whose rings carry channel operations in the
/// native kernel (Tarwin §10.5 rule 2, §16.1). A `Channel.write` or
/// `Channel.read` record is not carried out in the turn: the turn holds the
/// caller's handle-table lock and the port's, and a channel operation pins
/// user memory first, which may sleep. The turn proves the handle, reserves
/// the operation's completion and parks its operands with the reservation
/// (`CompletionPort.deferWork`); `KernelRingPortContext` carries the parked
/// operations out, in submission order, after the locks are dropped. Every
/// other record goes to the machine's ring backend as before.
public struct KernelRingChannelWork<Backend: PortRingBackend & PortNotifications>: PortRingWork {
  public var core: CorePortRingWork<Backend>
  /// The kernel's asynchronous calls are joined to its ports
  /// (`KernelCallRouting`): a `Channel.call` record is parked like a write.
  /// Otherwise it goes to the machine's backend with the rest.
  public var joinsCalls: Bool

  @_semantics("tarwin.context.any")
  public init(core: CorePortRingWork<Backend>, joinsCalls: Bool = false) {
    self.core = core
    self.joinsCalls = joinsCalls
  }

  /// A `Channel.call` record (Tarwin §16.4 rule 2): the handle is proven,
  /// the call's one completion is reserved against the end it names, and
  /// the parameter block's address and the deadline are parked with it.
  // Invariant: The header is read while the locked table references it.
  @_semantics("tarwin.context.any")
  private mutating func captureCall(
    process: UInt64, port: UInt64, name: UInt64, key: UInt64, block: UInt64, deadline: UInt64,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool {
    let end: UInt64
    switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: TarwinRights.write) {
    case .invalidHandle:
      return refuse(2, key: key, port: port, at: now, queue: &queue, kind: callCompletionKind)
    case .wrongType:
      return refuse(3, key: key, port: port, at: now, queue: &queue, kind: callCompletionKind)
    case .accessDenied:
      return refuse(4, key: key, port: port, at: now, queue: &queue, kind: callCompletionKind)
    case .found(let grant):
      unsafe end = grant.header.pointee.koid
      unsafe grant.drop { unsafe tableStillHolds($0) }
    }
    guard
      let operation = queue.reserve(
        object: end, key: key, kind: callCompletionKind,
        owner: OperationHandle(process: process, name: name))
    else { return false }
    let parked =
      queue.parkWhenCancelled(operation)
      && queue.deferWork(operation, operands: (block, deadline, name), extra: callWorkSubmit)
    if !parked {
      for _ in 0..<queue.finish(
        operation, at: now, result: { channelCallTerminalPacket(.transferFailed) })
      {
        core.wakeOne(port: port)
      }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  private mutating func refuse(
    _ error: UInt32, key: UInt64, port: UInt64, at now: UInt64, queue: inout CompletionPort,
    kind: UInt32 = channelCompletionKind
  ) -> Bool {
    var packet = failed(error)
    if kind == callCompletionKind {
      packet.subsystem = channelCallCompletionKernelSubsystem
      packet.errorFlags = channelCallTerminalImpliedErrorFlags(error)
    }
    packet.key = key
    packet.kind = kind
    packet.timestamp = now
    // A full port keeps the record in the ring for a later turn.
    guard queue.postKernel(packet) else { return false }
    core.wakeOne(port: port)
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool {
    guard let frame = PortSubmissionFrame(record: record), PortCallSubmission(frame: frame) == nil,
      PortSubmissionOpcode.namespace(frame.opcode) == 0,
      let submission = PortSubmission(frame: frame)
    else {
      return core.capture(
        process: process, port: port, record: record, table: &table, at: now, queue: &queue)
    }
    let message: ChannelMessageSubmission
    let read: Bool
    switch submission.payload {
    case .channelWrite(let write):
      message = write
      read = false
    case .channelRead(let receive):
      message = receive
      read = true
    case .channelCall(let block) where joinsCalls:
      return captureCall(
        process: process, port: port, name: submission.object, key: frame.key, block: block,
        deadline: submission.deadline, table: &table, at: now, queue: &queue)
    default:
      return core.capture(
        process: process, port: port, record: record, table: &table, at: now, queue: &queue)
    }
    let name = submission.object
    // Tarwin §9.3.2: the handle, its type and its right before anything else.
    switch table.reader.pinWithinEpoch(
      name, kind: TarwinKind.channel, need: read ? TarwinRights.read : TarwinRights.write)
    {
    case .invalidHandle: return refuse(2, key: frame.key, port: port, at: now, queue: &queue)
    case .wrongType: return refuse(3, key: frame.key, port: port, at: now, queue: &queue)
    case .accessDenied: return refuse(4, key: frame.key, port: port, at: now, queue: &queue)
    case .found(let grant):
      // Invariant: the grant pins the object within the table's read epoch,
      // so the object is live for the drop body, and the write epoch the
      // body enters is the table's own.
      unsafe grant.drop { unsafe tableStillHolds($0) }
    }
    // No legal message is longer than 64 KiB or carries more than 64
    // handles; a larger count only has to stay recognizable as too large.
    let bytes = min(message.byteCount, 65537)
    let handles = min(message.handleCount, 65)
    guard
      let operation = queue.reserve(
        object: name, key: frame.key, kind: channelCompletionKind,
        owner: OperationHandle(process: process, name: name))
    else { return false }
    let parked = queue.deferWork(
      operation,
      operands: (
        message.bytesAddress, message.handlesAddress, bytes | handles << 32 | (read ? readFlag : 0)
      ))
    if !parked {
      for _ in 0..<queue.finish(operation, at: now, result: { failed(90) }) {
        core.wakeOne(port: port)
      }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func portEvent(_ event: PortQueueEvent) { core.portEvent(event) }
  @_semantics("tarwin.context.any")
  public mutating func wakeOne(port: UInt64) { core.wakeOne(port: port) }
  @_semantics("tarwin.context.any")
  public mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    core.scheduleCancel(port: port, source: source, operation: operation)
  }
}

/// A channel namespace whose asynchronous `Channel.call` path can consume
/// completion-port capability evidence before final channel resolution under
/// one handle-table serialization (Tarwin §9.3.2, §16.4). `authorizePort`
/// runs first under that lock and returns zero when the completion target is
/// authoritative; the pair resolution and locked body are then exactly
/// `ChannelNamespace.withPair`. A ring-originated call whose completion was
/// already reserved by its ring turn passes an authorizer that returns zero.
public protocol ChannelCallNamespace: ChannelNamespace {
  mutating func withPairForCall(
    named: UInt64,
    authorizePort: (inout HandleTable) -> UInt32,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult
}

/// The kernel's `Port.enter` context for ports whose rings carry channel
/// operations (Tarwin §10.5 rule 2, §16.1): `KernelPortContext`, plus what
/// the channel calls are composed over. A kernel with channels composes
///
///     PortEnterCalls(context: KernelRingPortContext(
///       ports: ports, space: channels, memory: memory,
///       lifecycle: channels.retirement(), transfers: transfers))
///
/// with the same `space`, `memory` and `transfers` it gives `Channel.write`
/// and `Channel.read`, so a ring operation resolves its end, pins its
/// buffers, moves its handles and publishes signals exactly as the call does.
///
/// A turn only parks channel operations (`KernelRingChannelWork`). After it,
/// with no lock held, this context drains the port's parked operations: one
/// thread at a time and oldest first, so the messages of a channel are
/// written in the order they were submitted, whichever thread entered. Each
/// is carried out and its completion finished under the channel's lock and
/// then the port's, unless it was cancelled first; a cancelled operation
/// (`Port.cancel`, or its handle name closed) is never also carried out, and
/// completes as Cancelled. A successful write is routed through the joined
/// asynchronous-call table before the channel is unlocked, so a service
/// response submitted through a ring ends its `Channel.call` exactly as one
/// written by the system call does. A thread whose turn found nothing to
/// return is
/// already enrolled as a sleeper by then, and is woken by the completions
/// it produces itself; one that may not sleep takes its turn again, so
/// `Port.enter` never reports that nothing is ready while the operations it
/// just consumed have completed.
///
/// The machine's `cancelOperation` has nothing to do for these operations
/// (completion kind 3): the drain finishes the cancellation.
@safe
public struct KernelRingPortContext<
  M: PortCallMachine, Space: ChannelCallNamespace, Memory: ChannelUserInput & ChannelUserOutput,
  Lifecycle: HandleRetirement, Transfers: ChannelPageTransfers
> {
  public var ports: KernelPortContext<M>
  public var space: Space
  public var memory: Memory
  public var lifecycle: Lifecycle
  public var transfers: Transfers
  /// The kernel's asynchronous `Channel.call` transactions, once joined
  /// (`join`). Nil in a kernel without them: a `Channel.call` record of a
  /// ring then goes to the machine's backend.
  public internal(set) var routing: KernelCallRouting? = nil
  var deadlineHook: ((M, UInt64) -> Void)? = nil

  @_semantics("tarwin.context.any")
  public init(
    ports: KernelPortContext<M>, space: Space, memory: Memory, lifecycle: Lifecycle,
    transfers: Transfers
  ) {
    self.ports = ports
    self.space = space
    self.memory = memory
    self.lifecycle = lifecycle
    self.transfers = transfers
  }

  /// Record the thread carrying out parked ring work as its producer. A nil
  /// table or a machine without the propagation boundary is the explicitly
  /// uncomposed case; exhaustion is bounded by sizing the table for the
  /// kernel's operation slots, as IP-051 requires.
  // Invariant: `ports.completionWaits` is pinned initialized storage. The
  // caller holds no lock; the machine boundary takes only propagation locks.
  @_semantics("tarwin.context.any")
  private func beginCompletionWork(_ operation: PortOperation, port koid: UInt64) {
    guard let waits = unsafe ports.completionWaits,
      let boundary = ports.calls.machine as? any PortCompletionLendingMachine
    else { return }
    let owner = boundary.thread
    guard owner != 0 else { return }
    _ = boundary.withPropagation { graph, baseClass, apply in
      unsafe waits.pointee.beginWork(
        port: koid, source: operation.source,
        operation: operation.completionKey, owner: owner,
        graph: &graph, baseClass: baseClass, apply: apply)
    }
  }

  /// End parked ring work whether it completed, failed or was cancelled.
  /// `.absent` covers operations whose lending table was not composed or
  /// whose work was never begun because cancellation won first.
  // Invariant: As for `beginCompletionWork`.
  @_semantics("tarwin.context.any")
  private func endCompletionWork(_ operation: PortOperation, port koid: UInt64) {
    unsafe endKernelRingCompletionWork(
      completionWaits: ports.completionWaits, machine: ports.calls.machine, port: koid,
      source: operation.source, operation: operation.completionKey)
  }

  /// Carry out the channel operations parked on the port, unless another
  /// thread is doing so. The caller holds no lock; this may sleep.
  // Invariant: The port space is the pinned storage the port context was
  // promised.
  @discardableResult
  public mutating func drain(port koid: UInt64) -> Bool {
    let space = unsafe ports.ports
    let process = unsafe ports.calls.process.pointee.koid
    var holding = false
    while true {
      let machine = ports.calls.machine
      let next = unsafe space.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, _ in
        port.takeDeferred(holding: holding, process: process)
      }
      let work: PortDeferredWork
      guard let next else { return holding }
      switch next {
      case .work(let found): work = found
      case .foreign(first: true):
        // The work is another process's. Its sleepers on this port are
        // woken, once for this piece of work, so that one of them finds it.
        _ = unsafe ports.calls.space.pointee.objectWaits.pointee.wake(
          waitKey(koid), count: .max, change: { machine.schedule($0, deadline: .max) })
        return holding
      case .foreign(first: false), PortDeferredTake.none: return holding
      }
      holding = true
      if work.operation.kind == callCompletionKind {
        callWork(work, port: koid)
        continue
      }
      let bytes = work.operands.2 & 0xffff_ffff
      let handles = work.operands.2 >> 32 & 0xff
      if work.cancelled {
        cancelled(work.operation, port: koid)
      } else if work.operands.2 & readFlag != 0 {
        beginCompletionWork(work.operation, port: koid)
        read(
          work.operation, port: koid, address: work.operands.0, length: bytes,
          handlesAddress: work.operands.1, count: handles)
      } else {
        beginCompletionWork(work.operation, port: koid)
        write(
          work.operation, port: koid, address: work.operands.0, length: bytes,
          handlesAddress: work.operands.1, count: handles)
      }
    }
  }

  /// Finish `operation` on its port. `perform`, when there is one, is the
  /// operation itself: it runs under the port's lock only while the
  /// operation is still live, so one that was cancelled is not carried out.
  /// A port that was closed meanwhile takes no completion, and its
  /// operation is not carried out either.
  // Invariant: The port space and the object space are the pinned storage
  // the port context was promised; the header handed on is the live port's,
  // under its lock.
  @_semantics("tarwin.context.any")
  func finish(_ operation: PortOperation, port koid: UInt64, perform: () -> PortPacket) {
    unsafe finishKernelRingOperation(
      operation, port: koid, ports: ports.ports, objects: ports.calls.space,
      machine: ports.calls.machine, completionWaits: ports.completionWaits, perform: perform)
  }

  /// Finish an operation that was cancelled before its work was taken.
  // Invariant: As for `finish`.
  @_semantics("tarwin.context.any")
  func cancelled(_ operation: PortOperation, port koid: UInt64) {
    let space = unsafe ports.ports
    let objects = unsafe ports.calls.space
    let machine = ports.calls.machine
    let now = machine.monotonic()
    _ = unsafe space.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, header in
      var notes = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
      let woken = port.withQueue(notify: { notes.portEvent($0) }) { queue -> Int in
        queue.finishCancellation(operation, at: now, destroying: false) ?? 0
      }
      for _ in 0..<woken { notes.wakeOne(port: koid) }
    }
    endCompletionWork(operation, port: koid)
  }

  // Invariant: The buffers the memory owner hands to its body are pinned
  // kernel aliases for that body; the end resolved under the pair's lock is
  // referenced by the locked table.
  private mutating func write(
    _ operation: PortOperation, port koid: UInt64, address: UInt64, length: UInt64,
    handlesAddress: UInt64, count: UInt64
  ) {
    let name = operation.source
    var refusal: UInt32? = nil
    var settled = false
    var space = self.space
    var memory = self.memory
    var transfers = self.transfers
    var lifecycle = self.lifecycle
    var preparedCapture = false
    let routing = self.routing
    let objects = unsafe ports.calls.space
    let machine = ports.calls.machine
    defer {
      self.space = space
      self.memory = memory
      self.lifecycle = lifecycle
      self.transfers = transfers
    }
    if count > 64 {
      refusal = 6
    } else if count != 0 && handlesAddress & 7 != 0 {
      refusal = 1
    } else if let names = userSpan(handlesAddress, count * 8, within: memory.userRange) {
      let byteSpan = length <= 65536 ? userSpan(address, length, within: memory.userRange) : nil
      let copyOnWrite =
        byteSpan != nil
        && channelCopyOnWriteEligible(
          address: address, byteCount: Int(length), pageSize: transfers.pageSize)
      // An eligible large payload is never copied into capture storage: its
      // pages are transferred (Tarwin §16.1). Its sleeping capture is
      // prepared before the channel and port locks below; the commit only
      // consumes the prepared token. The submission turn already proved the
      // channel's Write right for this asynchronous operation, and the final
      // resolution below still decides whether it remained valid.
      let bytes = copyOnWrite ? nil : byteSpan
      preparedCapture = copyOnWrite
      if copyOnWrite {
        transfers.prepareChannelCapture(address: address, byteCount: Int(length))
      }
      let captured = unsafe memory.withCaptured(names: names, bytes: bytes) {
        handles, data -> CallResult in
        guard handles.count == Int(count) else {
          refusal = 1
          return CallResult()
        }
        return unsafe space.withPair(named: name) { pair, table, notify in
          let end: ChannelEnd
          switch table.reader.pinWithinEpoch(
            name, kind: TarwinKind.channel, need: TarwinRights.write)
          {
          case .invalidHandle:
            refusal = 2
            return CallResult()
          case .wrongType:
            refusal = 3
            return CallResult()
          case .accessDenied:
            refusal = 4
            return CallResult()
          case .found(let grant):
            let found = unsafe pair.end(of: grant.header)
            unsafe grant.drop { unsafe tableStillHolds($0) }
            guard let found else {
              refusal = 2
              return CallResult()
            }
            end = found
          }
          for unsafe handle in unsafe handles {
            switch table.reader.pinWithinEpoch(handle, kind: 0, need: TarwinRights.transfer) {
            case .accessDenied:
              refusal = 4
              return CallResult()
            case .invalidHandle:
              refusal = 2
              return CallResult()
            case .wrongType:
              refusal = 2
              return CallResult()
            case .found(let grant): unsafe grant.drop { unsafe tableStillHolds($0) }
            }
          }
          settled = true
          var published = false
          finish(operation, port: koid) {
            let status: ChannelStatus
            if copyOnWrite {
              status = unsafe pair.sendCopyOnWrite(
                from: end, address: address, byteCount: Int(length), names: handles,
                transfers: &transfers, table: &table,
                invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
                notify: notify)
            } else if bytes != nil, let data = unsafe data, UInt64(data.count) == length {
              status = unsafe pair.send(
                from: end, data, names: handles, table: &table,
                invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
                notify: notify)
            } else {
              // A write that fails still consumes its transferable handles,
              // but never part of a list that is not valid as a whole.
              switch unsafe table.moveForChannel(
                handles, invalidate: { lifecycle.invalidate($0) },
                take: { (grant: consuming ObjectGrant) in
                  unsafe grant.drop { unsafe lifecycle.retire($0) }
                })
              {
              case .allowed: return failed(length > 65536 ? 6 : 1)
              case .accessDenied: return failed(4)
              case .invalidHandle, .wrongType: return failed(2)
              }
            }
            guard status == .ok else { return failed(channelError(status)) }
            published = true
            var packet = PortPacket()
            packet.result0 = length
            packet.result1 = count
            return packet
          }
          // A ring write is the same channel mutation as the system-call
          // form. In particular a service response it publishes can be the
          // head reply of an asynchronous Channel.call; route that call to
          // its completion port before this pair is unlocked. Doing it after
          // `finish` rather than inside its packet closure keeps the port
          // lock nesting one deep: the write operation's completion is
          // finished first, then routing may park separate reply work on
          // the caller's port.
          if published, let routing {
            unsafe routing.route(
              &pair, objects: objects, machine: machine, transfers: &transfers,
              retire: { unsafe lifecycle.retire($0) }, notify: notify)
          }
          return CallResult()
        }
      }
      if let captured {
        // The name stopped naming a channel before the pair was reached.
        if !settled, refusal == nil, captured.status != 0 {
          refusal = UInt32(truncatingIfNeeded: captured.status)
        }
      } else {
        refusal = 1
      }
    } else {
      refusal = 1
    }
    if !settled {
      let error = refusal ?? 1
      finish(operation, port: koid) { failed(error) }
    }
    if preparedCapture {
      transfers.finishChannelCapture()
    }
  }

  // Invariant: As for `write`.
  private mutating func read(
    _ operation: PortOperation, port koid: UInt64, address: UInt64, length: UInt64,
    handlesAddress: UInt64, count: UInt64
  ) {
    let name = operation.source
    // The kernel never writes more than one legal whole message.
    let byteCount = min(length, 65536)
    let nameCount = min(count, 64)
    var refusal: UInt32? = nil
    var settled = false
    var space = self.space
    var memory = self.memory
    var transfers = self.transfers
    defer {
      self.space = space
      self.memory = memory
      self.transfers = transfers
    }
    if nameCount == 0 || handlesAddress & 7 == 0,
      let bytes = userSpan(address, byteCount, within: memory.userRange),
      let names = userSpan(handlesAddress, nameCount * 8, within: memory.userRange),
      !bytes.overlaps(names)
    {
      let pinned = unsafe memory.withWritable(bytes: bytes, names: names) {
        output, handles -> CallResult in
        guard output.count == Int(byteCount), handles.count == Int(nameCount) else {
          refusal = 1
          return CallResult()
        }
        return unsafe space.withPair(named: name) { pair, table, notify in
          let end: ChannelEnd
          switch table.reader.pinWithinEpoch(
            name, kind: TarwinKind.channel, need: TarwinRights.read)
          {
          case .invalidHandle:
            refusal = 2
            return CallResult()
          case .wrongType:
            refusal = 3
            return CallResult()
          case .accessDenied:
            refusal = 4
            return CallResult()
          case .found(let grant):
            let found = unsafe pair.end(of: grant.header)
            unsafe grant.drop { unsafe tableStillHolds($0) }
            guard let found else {
              refusal = 2
              return CallResult()
            }
            end = found
          }
          settled = true
          finish(operation, port: koid) {
            var size = ChannelSize()
            let status = unsafe pair.receive(
              at: end, into: output, names: handles, table: &table, size: &size,
              transfers: &transfers, notify: notify)
            if case .bufferTooSmall(let needBytes, let needHandles) = status {
              // A failed completion has no first result: the bytes the
              // message needs are its detail, the handles its second result.
              return failed(7, detail: UInt64(needBytes), result1: UInt64(needHandles))
            }
            guard status == .ok else { return failed(channelError(status)) }
            var packet = PortPacket()
            packet.result0 = UInt64(size.bytes)
            packet.result1 = UInt64(size.handles)
            return packet
          }
          return CallResult()
        }
      }
      if let pinned {
        // The name stopped naming a channel before the pair was reached.
        if !settled, refusal == nil, pinned.status != 0 {
          refusal = UInt32(truncatingIfNeeded: pinned.status)
        }
      } else {
        refusal = 1
      }
    } else {
      refusal = 1
    }
    if !settled {
      let error = refusal ?? 1
      finish(operation, port: koid) { failed(error) }
    }
  }
}

extension KernelRingPortContext: PortEnterCaller {
  public typealias Work = KernelRingChannelWork<M.RingBackend>
  public typealias Scheduler = KernelPortWaiter<M>

  /// Port.enter: one turn of the port's rings under the caller's table lock
  /// and the port's, as `KernelPortContext` runs it, then the channel
  /// operations the turn (or an earlier one) parked.
  // Invariant: The port space, the object space and the process state are
  // the pinned storage the port context was promised. The header comes from
  // a name the locked table holds, so it stays referenced for the whole use.
  public mutating func withPort(
    named name: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Work, inout Scheduler, UInt64
    ) -> PortEnterOutcome<KernelPortWaitTicket>
  ) -> PortEnterOutcome<KernelPortWaitTicket> {
    let space = unsafe ports.ports
    let objects = unsafe ports.calls.space
    let machine = ports.calls.machine
    let process = unsafe ports.calls.process.pointee.koid
    var scheduler = ports.waiter()
    let joinsCalls = routing != nil
    // A ring turn is likewise a bounded no-lock point. Expiring first makes
    // Timeout win over any reply that became ready only after its deadline.
    if joinsCalls { expireCalls() }
    while true {
    var owed: UInt64? = nil
    let result = ports.calls.withWriter {
      table, lifecycle -> PortEnterOutcome<KernelPortWaitTicket> in
      let header: UnsafePointer<ObjectHeader>
      switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
      case .invalidHandle: return .completed(CallResult(status: syscallStatus(2, 1)))
      case .wrongType: return .completed(CallResult(status: syscallStatus(3, 1)))
      case .accessDenied: return .completed(CallResult(status: syscallStatus(4, 1)))
      case .found(let grant):
        unsafe header = grant.header
        // The table's own reference stays under its lock.
        unsafe grant.drop { unsafe lifecycle.retire($0) }
      }
      var work = unsafe KernelRingChannelWork(
        core: CorePortRingWork(
          backend: machine.ringBackend(
            KernelPortNotifications(objects: objects, machine: machine, header: header))),
        joinsCalls: joinsCalls)
      return unsafe space.pointee.withPort(header) { port in
        let outcome = body(&port, &table, process, &work, &scheduler, machine.monotonic())
        if port.owesDeferredWork { owed = unsafe header.pointee.koid }
        return outcome
      } ?? .completed(CallResult(status: syscallStatus(3, 1)))
    }
    ports.settle()
    guard let owed else { return result }
    // Work that is another process's is left where it is, and the turn's
    // answer stands.
    guard drain(port: owed) else { return result }
    // A caller that may not sleep was told nothing is ready before its own
    // operations were carried out. Their completions are in the ring now,
    // so the turn is taken again and answers for them.
    guard case .completed(let early) = result, early.status != 0 else { return result }
    }
  }

  public mutating func park(_ ticket: KernelPortWaitTicket) -> PortWaitEnd { ports.park(ticket) }
}
