import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSync
import TarwinSyscall

/// Why a thread that gave up its CPU inside `ServiceCallMachine.onCPU` runs
/// again.
public enum ServiceResume: Equatable {
  /// It never left, or the scheduler runs it again: it was switched to,
  /// woken, or took its scheduling context back.
  case resumed
  /// It was parked in Service.receive and the deadline passed.
  case timeout
  /// It was parked in Service.receive and is being stopped.
  case cancelled
}

/// What the synchronous calls need from the kernel beyond `CallMachine`: the
/// scheduler state of the CPU the call runs on, the scheduler's propagation
/// graph and the service notification between CPUs (Tarwin §16.4, §12.5).
///
/// The kernel that supplies this also owns the paths no system call drives,
/// each a call of `KernelServiceSpace` on the CPU concerned with preemption
/// off: `runWork` from the service notification's handler, `expire` from the
/// timer armed for `nextDeadline(on:)`, `withdraw(thread:)` for a parked
/// receiver whose deadline passed or which is told to stop, and
/// `threadExited` when a thread ends.
public protocol ServiceCallMachine: CallMachine {
  associatedtype CPU: DirectSwitchCPU & ~Copyable

  /// The calling thread, as the scheduler names it.
  var thread: UInt64 { get }

  /// Run `body` with preemption off on the CPU the calling thread runs on,
  /// with that CPU's scheduler state and index. When `body` leaves the state
  /// running another thread, or none (the caller parked in Service.receive,
  /// lent its scheduling context to a server, or gave one back with a
  /// reply), switch to the thread the state runs, selecting one when it runs
  /// none, before preemption comes back, and return once the calling thread
  /// runs again. `body` has dropped every lock by then.
  ///
  /// A caller still parked in Service.receive when `deadline` passes, or when
  /// it is told to stop, is taken out of its wait with
  /// `KernelServiceSpace.withdraw(thread:)` on its CPU and resumes with
  /// `.timeout` or `.cancelled`.
  func onCPU<R>(deadline: UInt64, _ body: (inout CPU, UInt32) -> R) -> (R, ServiceResume)

  /// Run `body` on the scheduler's propagation graph under its lock, with
  /// the scheduler's reading of a thread's own class and its way to make a
  /// thread run at an inherited class (IP-050). Called under a channel's
  /// lock; it takes only the scheduler's locks.
  func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R

  /// Send `cpu` the service notification: its handler calls
  /// `KernelServiceSpace.runWork`. May run under a channel's lock; it only
  /// raises the interrupt.
  @_semantics("tarwin.context.any") func notifyService(cpu: UInt32)
}

/// One thread's share of the synchronous calls: the word that records an
/// inline delivery into its message area, and the blocking call it is in.
@safe
public struct KernelServiceThread {
  var size = ChannelSize()
  /// The caller's end of its blocking call, referenced until the call ends.
  var endpoint: UnsafePointer<ObjectHeader>?
  var service: UInt64 = 0
  /// The last look found a message that is not the reply at the head.
  var behind = false

  @_semantics("tarwin.context.any")
  public init() { unsafe endpoint = nil }
}

/// The per-thread message areas of Tarwin §16.4 rule 3: 128 bytes and four
/// handle names for each thread slot, in pinned kernel memory. A direct call
/// or reply is written into the area of the thread it switches to, which
/// copies it to its own user buffer when it runs: a switch never writes
/// through the memory of a process that is not the one running.
@safe
public struct KernelServiceAreas: @unchecked Sendable {
  let bytes: UnsafeMutableRawBufferPointer
  let names: UnsafeMutableBufferPointer<UInt64>
  let threads: UnsafeMutableBufferPointer<KernelServiceThread>

  public static var areaBytes: Int { 128 }
  public static var areaNames: Int { 4 }

  /// Pinned, uninitialized kernel memory that outlives the areas: one
  /// `KernelServiceThread` per thread slot, 128 bytes and four names each.
  // Invariant: The caller's promise above; the counts are checked.
  @_semantics("tarwin.context.any")
  public init?(
    threads: UnsafeMutableBufferPointer<KernelServiceThread>,
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard threads.count > 0, bytes.count == threads.count * 128,
      names.count == threads.count * 4
    else { return nil }
    unsafe threads.initialize(repeating: KernelServiceThread())
    unsafe names.initialize(repeating: 0)
    unsafe self.bytes = bytes
    unsafe self.names = names
    unsafe self.threads = threads
  }

  // Invariant: `slot` is a thread slot of the machine the areas were sized
  // for; the regions formed are inside the buffers checked at `init`.
  @_semantics("tarwin.context.any")
  func bytes(_ slot: Int) -> UnsafeMutableRawBufferPointer {
    precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    return unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[(slot * 128)..<(slot * 128 + 128)])
  }

  @_semantics("tarwin.context.any")
  func names(_ slot: Int) -> UnsafeMutableBufferPointer<UInt64> {
    precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    return unsafe UnsafeMutableBufferPointer(rebasing: names[(slot * 4)..<(slot * 4 + 4)])
  }

  @_semantics("tarwin.context.any")
  func thread(_ slot: Int) -> UnsafeMutablePointer<KernelServiceThread> {
    precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    return unsafe threads.baseAddress! + slot
  }
}

@_semantics("tarwin.context.any")
private func done() -> CallResult { CallResult() }

@_semantics("tarwin.context.any")
private func serviceError(_ status: ChannelStatus) -> ServiceCallError {
  switch status {
  case .shouldWait: return .shouldWait
  case .peerClosed: return .peerClosed
  case .outOfRange: return .outOfRange
  case .invalidHandle: return .invalidHandle
  case .accessDenied: return .accessDenied
  case .handleLimit: return .tooManyHandles
  case .invalidArgument: return .invalidArgument
  case .bufferTooSmall(let bytes, _): return .bufferTooSmall(requiredBytes: UInt64(bytes))
  case .ok, .transferFailed: return .internalError
  }
}

/// The kernel's context for the synchronous calls of one thread (Tarwin
/// §16.4): the blocking `Channel.call`, `Service.receive` and
/// `Service.reply` over a `KernelServiceSpace`. It conforms to the
/// providers' contexts, so they compose over it directly:
///
///     BlockingChannelCalls(context: services)
///     ServiceReceiveCalls(context: services)
///     ServiceReplyCalls(context: services)
///
/// A request or reply of up to 128 bytes without handles goes straight into
/// the message area of a thread waiting on the same CPU, which the CPU
/// switches to (rule 2, rule 3). The table of the other process is never
/// locked, so a message with handles, like a larger one, takes the channel
/// path, where the thread that receives it installs the handles in its own
/// table (IP-065).
///
/// It is also the context of the channel and handle providers of a kernel
/// with synchronous calls, in place of `KernelChannelContext`:
///
///     ChannelCreateCalls(context: services)
///     ChannelWriteCalls(space: services, memory: ..., lifecycle: services.retirement(), ...)
///     ChannelReceiveCalls(space: services, memory: ...)
///     HandleCalls(context: services)
///
/// Every close of a channel end is then settled here, where the services
/// bound to the channel are torn down before anything else sees it closed:
/// receivers leave their wait and donated calls fail with PeerClosed
/// (§16.5). A path that releases channels outside these calls, and the
/// timer tick or idle CPU that finishes what a call left, call `settle`.
@safe
public struct KernelServiceContext<
  M: ServiceCallMachine, Memory: ChannelUserInput & ChannelUserOutput,
  Transfers: ChannelPageTransfers
> {
  public var calls: KernelCallContext<M>
  public let services: UnsafePointer<KernelServiceSpace<M.CPU>>
  public let areas: KernelServiceAreas
  public var memory: Memory
  public var transfers: Transfers
  public let settleLimit: Int
  /// The join to the kernel's asynchronous `Channel.call` transactions
  /// (`KernelCallRouting`), as for `KernelChannelContext.routing`: every
  /// pair a call of this context changes or closes is looked at for the
  /// replies and the closes its outstanding asynchronous calls wait for.
  public var routing: KernelCallRouting? = nil
  /// The calling process's buffer account, as for
  /// `KernelChannelContext.buffers`: a request or a reply that takes the
  /// channel path is charged to it while it is queued (Tarwin §13.13).
  public var buffers: UInt64 = 0

  /// Look at a pair this context changed, under its lock.
  // Invariant: The object space is pinned storage; the pair is locked.
  @_semantics("tarwin.context.any")
  private static func route(
    _ routing: KernelCallRouting?, _ pair: inout ChannelPair,
    _ objects: UnsafePointer<KernelObjectSpace>, _ machine: M, _ transfers: Transfers,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    guard let routing else { return }
    // The transfer owner is a handle on the memory manager; a copy acts on
    // the same pages.
    var transfers = transfers
    unsafe routing.route(
      &pair, objects: objects, machine: machine, transfers: &transfers, retire: retire,
      notify: { unsafe publishChannelSignals(objects, machine, $0) })
  }

  /// `services` and the storage of `areas` are pinned kernel memory that
  /// outlives the call; `areas` has a slot for every thread slot of `M`.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, services: UnsafePointer<KernelServiceSpace<M.CPU>>,
    areas: KernelServiceAreas, memory: Memory, transfers: Transfers, settleLimit: Int = 64
  ) {
    self.calls = calls
    unsafe self.services = services
    self.areas = areas
    self.memory = memory
    self.transfers = transfers
    self.settleLimit = settleLimit
  }

  public var userRange: Range<UInt64> { calls.userRange }

  /// Carry out pending channel closes, at most `settleLimit`, tearing down
  /// the service state of each closed end on this CPU and notifying the
  /// CPUs that hold the rest. The caller holds no table or channel lock.
  // Invariant: `services`, its channel space and the object space are the
  // pinned storage the initializers were promised. A notified or closed
  // header is a live end of a pair whose lock is held.
  @discardableResult
  public mutating func settle() -> Int {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    guard unsafe channels.pointee.pendingCount != 0 else { return 0 }
    let objects = unsafe calls.space
    let machine = calls.machine
    let limit = settleLimit
    let routing = self.routing
    let routed = self.transfers
    var transfers = self.transfers
    var lifecycle = calls.withWriter { _, lifecycle in lifecycle }
    let (count, _) = machine.onCPU(deadline: .max) { cpu, index in
      unsafe channels.pointee.settle(
        limit: limit, cpu: machine.cpuSlot, transfers: &transfers,
        retire: { unsafe lifecycle.retire($0) },
        notify: { unsafe publishChannelSignals(objects, machine, $0) },
        closed: { header, pair in
          unsafe services.pointee.endpointClosed(
            header, pair: pair, cpu: &cpu, on: index, now: machine.monotonic(),
            retire: { unsafe lifecycle.retire($0) }, notify: { machine.notifyService(cpu: $0) })
          unsafe Self.route(
            routing, &pair, objects, machine, routed, retire: { unsafe lifecycle.retire($0) })
        })
    }
    self.transfers = transfers
    return count
  }

  /// The channel end `name` names in `table` with the rights `need`, which
  /// the table keeps referenced while its lock is held.
  // Invariant: The header comes from a name the locked table holds.
  @_semantics("tarwin.context.any")
  private static func end(
    _ name: UInt64, need: UInt64, _ table: borrowing HandleTable,
    _ lifecycle: inout KernelRetirement<M>
  ) -> (UnsafePointer<ObjectHeader>?, UInt32) {
    switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: need) {
    case .invalidHandle: return (nil, 2)
    case .wrongType: return (nil, 3)
    case .accessDenied: return (nil, 4)
    case .found(let grant):
      let header = unsafe grant.header
      // The table's own reference stays under its lock.
      unsafe grant.drop { unsafe lifecycle.retire($0) }
      return unsafe (header, 0)
    }
  }

  /// End a reference this context took on `header`.
  // Invariant: `header` is live: the reference being ended is the caller's.
  @_semantics("tarwin.context.any")
  private static func release(
    _ header: UnsafePointer<ObjectHeader>, _ lifecycle: inout KernelRetirement<M>
  ) {
    if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
  }

  private mutating func check(_ name: UInt64, need: UInt64) -> UInt32 {
    calls.withWriter { table, lifecycle in unsafe Self.end(name, need: need, table, &lifecycle).1 }
  }

  @_semantics("tarwin.context.any")
  private static func error(_ code: UInt32) -> ServiceCallError {
    switch code {
    case 2: return .invalidHandle
    case 3: return .wrongType
    case 4: return .accessDenied
    default: return .internalError
    }
  }
}

// MARK: Channel.call

extension KernelServiceContext: BlockingChannelCallCaller {
  public mutating func authorizeChannel(_ name: UInt64) -> UInt32 {
    check(name, need: TarwinRights.read | TarwinRights.write)
  }

  /// Capture the request and start the call. When a receiver of another
  /// process is parked on this CPU and the request fits its message area,
  /// the CPU runs that receiver on the caller's scheduling context before
  /// this returns `.switched`: the caller is back, and the donation over,
  /// by the time it does.
  // Invariant: `services`, its channel space, the object space and the
  // thread's area are the pinned storage the initializers were promised.
  // The end is referenced by the locked table during the start and by this
  // call from then until `endCall`. Captured buffers live for the closure.
  public mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let slot = calls.threadSlot
    let state = unsafe areas.thread(slot)
    guard unsafe state.pointee.endpoint == nil else { return .failed(code: 23) }
    let output = unsafe BlockingCallOutput(
      bytes: .init(
        rebasing: areas.bytes(slot).prefix(Int(min(128, parameters.responseByteCapacity)))),
      names: .init(
        rebasing: areas.names(slot).prefix(Int(min(4, parameters.responseHandleCapacity)))),
      size: &state.pointee.size)
    var calls = self.calls
    let routing = self.routing
    let buffers = self.buffers
    let routed = self.transfers
    var start = BlockingCallStart.failed(code: 1)
    var notify: UInt32? = nil
    let captured = unsafe memory.withCaptured(
      names: parameters.requestHandlesAddress..<parameters.requestHandlesAddress
        + parameters.requestHandleCount * 8,
      bytes: parameters.requestAddress..<parameters.requestAddress + parameters.requestByteCount
    ) { names, bytes in
      guard let bytes = unsafe bytes else { return done() }
      let message = unsafe ServiceMessage(bytes: bytes, names: names)
      _ = machine.onCPU(deadline: .max) { cpu, index in
        calls.withWriter { table, lifecycle in
          let (found, code) = unsafe Self.end(
            channel, need: TarwinRights.read | TarwinRights.write, table, &lifecycle)
          guard let header = unsafe found else {
            start = .failed(code: code)
            return
          }
          guard unsafe header.pointee.retainIfLive() else {
            start = .failed(code: 2)
            return
          }
          let started = unsafe channels.pointee.withPair(header, writer: buffers) {
            pair -> KernelServiceStart in
            guard let end = unsafe pair.end(of: header) else { return .failed(code: 2) }
            let started = unsafe services.pointee.startCall(
              pair: &pair, from: end, caller: machine.thread, deadline: deadline,
              message: message, output: output, sender: &table, peer: nil, cpu: &cpu, on: index,
              now: machine.monotonic(), invalidate: { lifecycle.invalidate($0) },
              retire: { unsafe lifecycle.retire($0) },
              notify: { unsafe publishChannelSignals(objects, machine, $0) })
            unsafe Self.route(
              routing, &pair, objects, machine, routed, retire: { unsafe lifecycle.retire($0) })
            return started
          }
          switch started {
          case .started(let how, let service, let other):
            unsafe state.pointee.endpoint = header
            unsafe state.pointee.service = service
            unsafe state.pointee.behind = false
            start = how
            notify = other
          case .failed(let code):
            start = .failed(code: code)
            unsafe Self.release(header, &lifecycle)
          case nil:
            start = .failed(code: 2)
            unsafe Self.release(header, &lifecycle)
          }
        }
        if let notify { machine.notifyService(cpu: notify) }
      }
      return done()
    }
    if captured == nil { start = .failed(code: 1) }
    settle()
    return start
  }

  /// A donated wait is over before `startCall` returns. A caller whose
  /// request was queued sleeps on its end of the channel until a message or
  /// the peer's close shows there, its deadline passes or it is stopped.
  // Invariant: The end is referenced by this call until `endCall`; the wait
  // table is the object space's pinned storage.
  public mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    guard !wait.donated else { return .resumed }
    let calls = self.calls
    let state = unsafe areas.thread(calls.threadSlot)
    guard let header = unsafe state.pointee.endpoint else { return .cancelled }
    // Behind a message that is not the reply there is nothing new to see
    // until that message is read; only the close ends the wait early.
    let mask =
      unsafe state.pointee.behind
      ? TarwinSignal.peerClosed : TarwinSignal.readable | TarwinSignal.peerClosed
    let armed = unsafe calls.objectWaits.pointee.armObject(
      slot: calls.threadSlot, key: WaitAddress(frame: header.pointee.koid, offset: 0),
      objectMask: mask, deadline: wait.deadline,
      load: { unsafe UInt64(header.pointee.signals) }, now: { calls.monotonic() },
      change: { calls.change($0, deadline: wait.deadline) })
    switch armed {
    case .ready: return .resumed
    case .timeout: return .timeout
    case .invalidArgument, .badState, .fault: return .cancelled
    case .blocked(let ticket):
      switch calls.park(ticket) {
      case .woken: return .resumed
      case .timeout: return .timeout
      case .cancelled: return .cancelled
      }
    }
  }

  // Invariant: As for `startCall`. The response buffers live for the closure.
  public mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let slot = calls.threadSlot
    let state = unsafe areas.thread(slot)
    guard let header = unsafe state.pointee.endpoint else { return .failed(code: 23, detail: 0) }
    let parameters = wait.parameters
    let inline = unsafe state.pointee.size
    if inline.bytes != 0 {
      // A direct reply is in the thread's message area: it goes to the
      // caller's response output now that the caller runs.
      let bytes = unsafe UnsafeRawBufferPointer(rebasing: areas.bytes(slot).prefix(inline.bytes))
      let names = unsafe UnsafeRawBufferPointer(
        UnsafeMutableBufferPointer(rebasing: areas.names(slot).prefix(inline.handles)))
      guard unsafe calls.writeBytes(to: parameters.responseAddress, from: bytes),
        unsafe inline.handles == 0
          || calls.writeBytes(to: parameters.responseHandlesAddress, from: names)
      else { return .failed(code: 1, detail: 0) }
      return .reply(bytes: inline.bytes, handles: inline.handles)
    }
    var calls = self.calls
    var transfers = self.transfers
    let routing = self.routing
    let buffers = self.buffers
    var result = BlockingCallCollect.failed(code: 1, detail: 0)
    _ = unsafe memory.withWritable(
      bytes: parameters.responseAddress..<parameters.responseAddress
        + parameters.responseByteCapacity,
      names: parameters.responseHandlesAddress..<parameters.responseHandlesAddress
        + parameters.responseHandleCapacity * 8
    ) { bytes, names in
      let output = unsafe BlockingCallOutput(bytes: bytes, names: names, size: &state.pointee.size)
      calls.withWriter { table, lifecycle in
        let found: Void? = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
          guard let end = unsafe pair.end(of: header) else { return }
          result = unsafe BlockingChannelCall<M.CPU>.collect(
            pair: &pair, at: end, transaction: wait.transaction, deadline: wait.deadline,
            now: machine.monotonic(), donated: wait.donated, output: output, table: &table,
            transfers: &transfers,
            notify: { unsafe publishChannelSignals(objects, machine, $0) })
          // A reply to an asynchronous call of the same end that stood
          // behind this call's reply is at the head now.
          unsafe Self.route(
            routing, &pair, objects, machine, transfers, retire: { unsafe lifecycle.retire($0) })
          unsafe state.pointee.behind = result == .pending && pair.peek(at: end) != nil
        }
        if found == nil { result = .failed(code: 27, detail: 0) }
      }
      return done()
    }
    self.transfers = transfers
    return result
  }

  // Invariant: As for `startCall`; the reference `startCall` took ends here.
  public mutating func endCall(_ wait: BlockingCallWait) {
    let services = unsafe self.services
    let state = unsafe areas.thread(calls.threadSlot)
    guard let header = unsafe state.pointee.endpoint else { return }
    let service = unsafe state.pointee.service
    calls.machine.withPropagation { graph, baseClass, apply in
      unsafe services.pointee.endCall(
        service: service, transaction: wait.transaction, graph: &graph, baseClass: baseClass,
        apply: apply)
    }
    unsafe state.pointee = KernelServiceThread()
    calls.withWriter { _, lifecycle in unsafe Self.release(header, &lifecycle) }
    settle()
  }
}

// MARK: Service.receive

extension KernelServiceContext: ServiceReceiveContext {
  public mutating func preflightReceive(channel: UInt64) -> ServiceCallError? {
    let code = check(channel, need: TarwinRights.read)
    return code == 0 ? nil : Self.error(code)
  }

  /// Take the next queued request, or wait for one as a receiver of the
  /// end's service. A direct call arrives in the thread's message area while
  /// the thread is switched away and is copied to the request buffer when it
  /// runs again, on the caller's scheduling context.
  // Invariant: As for `startCall`. The request buffers live for the closure,
  // which the thread stays inside while it is parked.
  public mutating func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64, requestHandles: UInt64,
    requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let slot = calls.threadSlot
    let state = unsafe areas.thread(slot)
    let areaBytes = areas.bytes(slot)
    let areaNames = areas.names(slot)
    var calls = self.calls
    let routing = self.routing
    let buffers = self.buffers
    let routed = self.transfers
    var outcome: ServiceReceiveOutcome? = nil
    let written = unsafe memory.withWritable(
      bytes: request..<request + requestCapacity,
      names: requestHandles..<requestHandles + UInt64(requestHandleCapacity) * 8
    ) { bytes, names in
      while outcome == nil {
        unsafe state.pointee.size = ChannelSize()
        let (_, resume) = machine.onCPU(deadline: deadline) { cpu, index in
          calls.withWriter { table, lifecycle in
            let (found, code) = unsafe Self.end(channel, need: TarwinRights.read, table, &lifecycle)
            guard let header = unsafe found else {
              outcome = .failed(Self.error(code))
              return
            }
            let received = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
              defer {
                unsafe Self.route(
                  routing, &pair, objects, machine, routed,
                  retire: { unsafe lifecycle.retire($0) })
              }
              return machine.withPropagation { graph, baseClass, apply in
                unsafe services.pointee.receive(
                  endpoint: header, pair: &pair, server: machine.thread, bytes: bytes,
                  names: names, size: &state.pointee.size, table: &table,
                  areaBytes: areaBytes, areaNames: areaNames, cpu: &cpu, on: index,
                  now: machine.monotonic(), graph: &graph, baseClass: baseClass, apply: apply,
                  notify: { unsafe publishChannelSignals(objects, machine, $0) })
              }
            }
            switch received {
            case .received(let transaction, let bytes, let handles):
              outcome = .received(
                transaction: transaction, bytes: UInt64(bytes), handles: UInt64(handles))
            case .parked: break
            case .ordinaryMessage: outcome = .failed(.badState)
            case .failed(let status): outcome = .failed(serviceError(status))
            case .exhausted: outcome = .failed(.outOfMemory)
            case nil: outcome = .failed(.invalidHandle)
            }
          }
        }
        guard outcome == nil else { break }
        // The thread was parked and runs again.
        let size = unsafe state.pointee.size
        if size.bytes != 0 {
          unsafe bytes.baseAddress!.copyMemory(from: areaBytes.baseAddress!, byteCount: size.bytes)
          for index in 0..<size.handles { unsafe names[index] = areaNames[index] }
          var transaction: UInt64 = 0
          for index in 0..<8 {
            unsafe transaction |= UInt64(areaBytes[index]) << UInt64(index * 8)
          }
          outcome = .received(
            transaction: transaction, bytes: UInt64(size.bytes), handles: UInt64(size.handles))
        } else if resume == .timeout {
          outcome = .failed(.timeout)
        } else if resume == .cancelled {
          outcome = .failed(.cancelled)
        } else if deadline != .max && machine.monotonic() >= deadline {
          outcome = .failed(.timeout)
        }
      }
      return done()
    }
    unsafe state.pointee.size = ChannelSize()
    self.calls = calls
    settle()
    guard written != nil, let outcome else { return .failed(.invalidArgument) }
    return outcome
  }
}

// MARK: Service.reply

extension KernelServiceContext: ServiceReplyContext {
  public mutating func preflightReply(channel: UInt64) -> ServiceCallError? {
    let code = check(channel, need: TarwinRights.write)
    return code == 0 ? nil : Self.error(code)
  }

  /// Answer `transaction`. A call served on this CPU's donated context is
  /// answered into its caller's message area and the CPU runs the caller
  /// again before this returns; any other reply goes through the channel.
  // Invariant: As for `startCall`.
  public mutating func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    var calls = self.calls
    let routing = self.routing
    let buffers = self.buffers
    let routed = self.transfers
    var outcome = ServiceReplyOutcome.failed(.invalidArgument)
    let captured = unsafe memory.withCaptured(
      names: responseHandles..<responseHandles + UInt64(responseHandleCount) * 8,
      bytes: response..<response + responseCount
    ) { names, bytes in
      guard let bytes = unsafe bytes else { return done() }
      let message = unsafe ServiceMessage(bytes: bytes, names: names)
      _ = machine.onCPU(deadline: .max) { cpu, index in
        calls.withWriter { table, lifecycle in
          let (found, code) = unsafe Self.end(channel, need: TarwinRights.write, table, &lifecycle)
          guard let header = unsafe found else {
            outcome = .failed(Self.error(code))
            return
          }
          let replied = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
            defer {
              unsafe Self.route(
                routing, &pair, objects, machine, routed, retire: { unsafe lifecycle.retire($0) })
            }
            return unsafe services.pointee.reply(
              endpoint: header, pair: &pair, transaction: transaction, message: message,
              sender: &table, receiver: nil, cpu: &cpu, on: index, now: machine.monotonic(),
              invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
              notify: { unsafe publishChannelSignals(objects, machine, $0) })
          }
          switch replied {
          case .switched, .queued: outcome = .replied
          case .notFound: outcome = .failed(.notFound)
          case .rejected: outcome = .failed(.invalidArgument)
          case .wouldBlock: outcome = .failed(.shouldWait)
          case .failed(let status): outcome = .failed(serviceError(status))
          case .inconsistent: outcome = .failed(.internalError)
          case nil: outcome = .failed(.invalidHandle)
          }
        }
      }
      return done()
    }
    if captured == nil { outcome = .failed(.invalidArgument) }
    self.calls = calls
    settle()
    return outcome
  }
}

// MARK: The channel and handle calls of a kernel with services

extension KernelServiceContext {
  // Invariant: `services` is the pinned space the initializer was promised.
  private var plain: KernelChannelContext<M, Transfers> {
    @_semantics("tarwin.context.any") get {
      var plain = unsafe KernelChannelContext(
        unsettled: calls, channels: services.pointee.channels, transfers: transfers)
      plain.routing = routing
      plain.buffers = buffers
      return plain
    }
  }

  /// Where the references a channel operation releases go.
  @_semantics("tarwin.context.any")
  public mutating func retirement() -> KernelRetirement<M> {
    calls.withWriter { _, lifecycle in lifecycle }
  }
}

extension KernelServiceContext: ChannelCreateContext {
  public mutating func withNewChannel(
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    var plain = self.plain
    let result = plain.withNewChannel(body)
    settle()
    return result
  }
}

extension KernelServiceContext: ChannelNamespace {
  public mutating func withPair(
    named name: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    var plain = self.plain
    let result = plain.withPair(named: name, body)
    settle()
    return result
  }
}

extension KernelServiceContext: HandleCallContext {
  // Invariant: `destination` is the provider's kernel scratch, handed on.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe calls.readWords(from: address, into: destination)
  }

  // Invariant: `source` is the provider's kernel scratch, handed on.
  public mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    unsafe calls.writeBytes(to: address, from: source)
  }

  /// The native context's writer, then the channel and service work its
  /// closes left.
  public mutating func withWriter<R>(
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R {
    let result = calls.withWriter(body)
    settle()
    return result
  }

  public mutating func withRead<R>(_ body: (HandleReadView, inout KernelRetirement<M>) -> R) -> R {
    let result = calls.withRead(body)
    settle()
    return result
  }
}
