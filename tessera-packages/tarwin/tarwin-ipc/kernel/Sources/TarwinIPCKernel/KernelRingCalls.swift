import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// What the kernel does for a machine whose asynchronous calls have
/// deadlines (Tarwin §16.5).
public protocol ChannelCallMachine: PortCallMachine {
  /// A call was taken on whose deadline is earlier than every other
  /// outstanding call's: the kernel programs its timer for `deadline`
  /// (Monotonic) and calls `expireKernelCalls` when it is reached, then
  /// programs it again for `KernelCallSpace.nextDeadline`.
  /// Called under the caller's handle-table lock and a channel's lock, so
  /// it only posts the request. `KernelCallDeadlineSignal` is the IPC
  /// package's exact coalescing post for this boundary; a deep-timer kernel
  /// claims it with `programKernelCallDeadlineFromPost`, and its comparator
  /// interrupt drains with `drainKernelCallDeadline`.
  @_semantics("tarwin.context.any")
  func callDeadlineChanged(_ deadline: UInt64)
}

// The locked table keeps its own reference to what a lookup pinned.
@_semantics("tarwin.context.any")
private func tableStillHolds(_ header: UnsafePointer<ObjectHeader>) {}

@_semantics("tarwin.context.any")
private func callFailed(_ error: UInt32, detail: UInt64 = 0, result1: UInt64 = 0) -> PortPacket {
  var packet = failed(error, detail: detail, result1: result1)
  packet.subsystem = channelCallCompletionKernelSubsystem
  packet.errorFlags = channelCallTerminalImpliedErrorFlags(error)
  return packet
}

@_semantics("tarwin.context.any")
private func callStatus(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

/// Where a call's one completion goes.
private enum CallTarget {
  /// A ring record: the completion was reserved by the turn that consumed
  /// the record.
  case reserved(PortOperation, port: UInt64)
  /// The system call: the port by name, and the completion's key.
  case named(UInt64, key: UInt64)
}

// Invariant: The routing's spaces are pinned kernel storage; the lending
// table override, when present, is pinned initialized storage.
@_semantics("tarwin.context.any")
@discardableResult
private func expireKernelCalls<M: PortCallMachine>(
  _ routing: KernelCallRouting, machine: M, limit: Int,
  completionWaits: UnsafeMutablePointer<PortCompletionWaits>?
) -> Int {
  let now = machine.monotonic()
  let ports = unsafe routing.ports
  let objects = unsafe ports.pointee.objects
  return unsafe routing.calls.pointee.expire(now: now, limit: limit) { pending, _, _ in
    // A call that was cancelled meanwhile is parked and refuses this; its
    // cancellation is what completes it.
    routing.endCompletionWork(
      port: pending.port, source: pending.operation.source,
      operation: pending.transaction, machine: machine)
    unsafe finishKernelRingOperation(
      pending.operation, port: pending.port, ports: ports, objects: objects,
      machine: machine, completionWaits: completionWaits) { callFailed(25) }
  }
}

/// End the calls whose deadline has passed, at most `limit`, as `Timeout`
/// (Tarwin §16.5), and return how many were ended. This is the timer path's
/// kernel-global form: it needs the machine and the pinned routing only,
/// never a calling process, a channel context or user-memory access. Called
/// holding no lock; the cost is the calls ended.
// Invariant: The routing's call, port and object spaces are pinned storage
// by its promise; its completion-lending table is pinned initialized storage
// when present.
@_semantics("tarwin.context.any")
@discardableResult
public func expireKernelCalls<M: PortCallMachine>(
  _ routing: KernelCallRouting, machine: M, limit: Int = 64
) -> Int {
  unsafe expireKernelCalls(
    routing, machine: machine, limit: limit, completionWaits: routing.completionWaits)
}

extension KernelPortContext {
  /// End the calls whose deadline has passed through this context's machine.
  /// Completion lending uses this context's table when it has one, exactly
  /// as the context's other finished port operations do; otherwise it uses
  /// the routing's table.
  // Invariant: As for the kernel-global `expireKernelCalls`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func expireCalls(_ routing: KernelCallRouting, limit: Int = 64) -> Int {
    unsafe expireKernelCalls(
      routing, machine: calls.machine, limit: limit,
      completionWaits: completionWaits ?? routing.completionWaits)
  }
}

extension KernelRingPortContext where M: ChannelCallMachine {
  /// Join the kernel's asynchronous `Channel.call` transactions to this
  /// context: its rings then carry `Channel.call` records, `callChannel` is
  /// the system call with a completion port, and every wait on a port
  /// carries out the calls parked on it. The channel contexts of the same
  /// kernel are given the same routing.
  @_semantics("tarwin.context.any")
  public mutating func join(_ routing: KernelCallRouting) {
    self.routing = routing
    if unsafe ports.completionWaits == nil { unsafe ports.completionWaits = routing.completionWaits }
    deadlineHook = { machine, deadline in machine.callDeadlineChanged(deadline) }
  }
}

extension KernelRingPortContext {
  // MARK: Deadlines

  /// End the calls whose deadline has passed, at most `limit`, as `Timeout`
  /// (Tarwin §16.5), and return how many were ended. Called from the timer
  /// the machine programmed (`ChannelCallMachine.callDeadlineChanged`),
  /// holding no lock; the cost is the calls ended.
  // Invariant: The call space is pinned storage by the routing's promise.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func expireCalls(limit: Int = 64) -> Int {
    guard let routing = self.routing else { return 0 }
    return ports.expireCalls(routing, limit: limit)
  }

  // MARK: Parked work

  /// Carry out one piece of parked work of an asynchronous call.
  @_semantics("tarwin.context.any")
  mutating func callWork(_ work: PortDeferredWork, port koid: UInt64) {
    if work.cancelled {
      cancelCall(work, port: koid)
    } else if work.extra & callWorkSubmit != 0 {
      submitCall(work, port: koid)
    } else if work.extra & callWorkClosed != 0 {
      finish(work.operation, port: koid) { callFailed(27) }
    } else if work.extra & callWorkExpired != 0 {
      finish(work.operation, port: koid) { callFailed(25) }
    } else {
      collectReply(work, port: koid)
    }
  }

  /// Whether the message at the head of `end` is the reply to
  /// `transaction`.
  // Invariant: The scratch is this frame's.
  @_semantics("tarwin.context.any")
  private static func headAnswers(
    _ pair: inout ChannelPair, _ end: ChannelEnd, _ transaction: UInt64,
    _ transfers: inout Transfers
  ) -> Bool {
    var words: (UInt64, UInt64, UInt64) = (0, 0, 0)
    return withUnsafeMutableBytes(of: &words) { scratch in
      guard let length = unsafe pair.peekPrefix(at: end, into: scratch, transfers: &transfers)
      else { return false }
      return unsafe serviceReplyTransactionValid(
        UnsafeRawBufferPointer(start: scratch.baseAddress, count: length),
        transaction: transaction)
    }
  }

  /// The Service completion of the exact structured error at the head of
  /// `end`, when the head is the reply to `transaction`. The whole 40-byte
  /// strict shape is copied before interpretation and decoded through the
  /// shared completion mapping: error completion must not depend on either
  /// caller response capacity, because error replies have no result objects.
  // Invariant: The scratch is this frame's; `pair` is locked by the caller.
  @_semantics("tarwin.context.any")
  private static func headServiceCompletion(
    _ pair: inout ChannelPair, _ end: ChannelEnd, _ transaction: UInt64,
    _ transfers: inout Transfers
  ) -> PortPacket? {
    var words: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)
    var size = ChannelSize()
    guard pair.peek(at: end, size: &size) == .ok, size.bytes == 40 else { return nil }
    return withUnsafeMutableBytes(of: &words) { scratch in
      guard unsafe pair.peekPrefix(at: end, into: scratch, transfers: &transfers) == 40
      else { return nil }
      let bytes = unsafe UnsafeRawBufferPointer(start: scratch.baseAddress, count: 40)
      guard let header = unsafe ServiceWireHeader(parsing: bytes),
        header.transaction == transaction
      else { return nil }
      let packet = unsafe serviceCallCompletion(response: bytes, byteCount: 40, handleCount: 0)
      return packet.error == 0 ? nil : packet
    }
  }

  /// A call was cancelled (`Port.cancel`, or the name it was made through
  /// was closed): it leaves the call space, a reply that had already
  /// arrived for it is discarded (Tarwin §16.5), and it completes as
  /// Cancelled.
  // Invariant: The routing's spaces and the object space are pinned
  // storage; the pair is the one the end's koid still names, under its lock.
  @_semantics("tarwin.context.any")
  private mutating func cancelCall(_ work: PortDeferredWork, port koid: UInt64) {
    if let routing = self.routing, work.extra & callWorkSubmit == 0 {
      let channels = unsafe routing.calls.pointee.channels
      let objects = unsafe ports.calls.space
      let machine = ports.calls.machine
      var transfers = self.transfers
      var lifecycle = self.lifecycle
      if let index = unsafe channels.pointee.end(koid: work.operation.source) {
        _ = unsafe channels.pointee.withPair(end: index) { pair, header in
          guard unsafe header.pointee.koid == work.operation.source,
            let end = unsafe pair.end(of: header)
          else { return }
          if work.extra & callWorkReply != 0 {
            routing.endCompletionWork(
              port: koid, source: work.operation.source, operation: work.operands.2,
              machine: machine)
            if Self.headAnswers(&pair, end, work.operands.2, &transfers) {
              _ = unsafe pair.discardNext(
                at: end, transfers: &transfers, retire: { unsafe lifecycle.retire($0) },
                notify: { unsafe publishChannelSignals(objects, machine, $0) })
            }
          } else if let pending = unsafe routing.calls.pointee.cancel(
            end: index, operation: work.operation)
          {
            routing.endCompletionWork(
              port: pending.port, source: pending.operation.source,
              operation: pending.transaction, machine: machine)
          }
          unsafe routing.route(
            &pair, objects: objects, machine: machine, transfers: &transfers,
            retire: { unsafe lifecycle.retire($0) },
            notify: { unsafe publishChannelSignals(objects, machine, $0) })
        }
      }
      self.transfers = transfers
      self.lifecycle = lifecycle
    }
    cancelled(work.operation, port: koid)
  }

  /// The reply to a call stands at the head of the caller's end: copy it
  /// into the buffers the call named and complete the call with its sizes.
  /// An exact service error reply instead completes with the reply's
  /// structured error (LibTessera §10.2), with no result objects and without
  /// pinning response output; handles a malformed service nevertheless
  /// attached are destroyed unread with the transport message because they
  /// are not results. A reply the buffers or
  /// the handle table cannot take is discarded and the call completes with
  /// that error.
  // Invariant: The buffers the memory owner hands to its body are pinned
  // kernel aliases for that body; the pair is the one the end's koid still
  // names, under its lock and the caller's table lock.
  @_semantics("tarwin.context.any")
  private mutating func collectReply(_ work: PortDeferredWork, port koid: UInt64) {
    let operation = work.operation
    let transaction = work.operands.2
    let byteCount = work.extra & 0xffff_ffff
    let nameCount = work.extra >> 32 & 0xff
    var settled = false
    guard let routing = self.routing else {
      finish(operation, port: koid) { callFailed(90) }
      return
    }
    let channels = unsafe routing.calls.pointee.channels
    let objects = unsafe ports.calls.space
    let machine = ports.calls.machine
    var calls = ports.calls
    var memory = self.memory
    var transfers = self.transfers
    defer {
      ports.calls = calls
      self.memory = memory
      self.transfers = transfers
    }
    if let index = unsafe channels.pointee.end(koid: operation.source) {
      // Probe the head before touching response memory: the strict service
      // error shape is completion metadata, so neither response capacity nor
      // response-buffer pinning may decide whether it can complete. If this
      // is ordinary payload instead, the slower path below validates and pins
      // output before re-entering the pair, then repeats the probe there to
      // close the race with another reply becoming the head meanwhile.
      var completedError = false
      calls.withWriter { _, lifecycle in
        _ = unsafe channels.pointee.withPair(end: index) { pair, header in
          guard unsafe header.pointee.koid == operation.source,
            let end = unsafe pair.end(of: header),
            let serviceErrorCompletion = Self.headServiceCompletion(
              &pair, end, transaction, &transfers)
          else { return }
          settled = true
          completedError = true
          var performed = false
          finish(operation, port: koid) {
            performed = true
            guard unsafe pair.discardNext(
              at: end, transfers: &transfers, retire: { unsafe lifecycle.retire($0) },
              notify: { unsafe publishChannelSignals(objects, machine, $0) })
            else { return callFailed(90) }
            return serviceErrorCompletion
          }
          // A cancellation may already have committed the completion. The
          // reply then belongs to nobody (Tarwin §16.5) and is still the head
          // we just proved, so discard it without consulting response memory.
          if !performed, Self.headAnswers(&pair, end, transaction, &transfers) {
            _ = unsafe pair.discardNext(
              at: end, transfers: &transfers, retire: { unsafe lifecycle.retire($0) },
              notify: { unsafe publishChannelSignals(objects, machine, $0) })
          }
          unsafe routing.route(
            &pair, objects: objects, machine: machine, transfers: &transfers,
            retire: { unsafe lifecycle.retire($0) },
            notify: { unsafe publishChannelSignals(objects, machine, $0) })
        }
      }
      if completedError { return }
    }
    if nameCount == 0 || work.operands.1 & 7 == 0,
      let bytes = userSpan(work.operands.0, byteCount, within: memory.userRange),
      let names = userSpan(work.operands.1, nameCount * 8, within: memory.userRange),
      !bytes.overlaps(names), let index = unsafe channels.pointee.end(koid: operation.source)
    {
      _ = unsafe memory.withWritable(bytes: bytes, names: names) { output, handles -> CallResult in
        guard output.count == Int(byteCount), handles.count == Int(nameCount) else {
          return CallResult()
        }
        calls.withWriter { table, lifecycle in
          _ = unsafe channels.pointee.withPair(end: index) { pair, header in
            guard unsafe header.pointee.koid == operation.source,
              let end = unsafe pair.end(of: header)
            else { return }
            let notify: (UnsafePointer<ObjectHeader>) -> Void = {
              unsafe publishChannelSignals(objects, machine, $0)
            }
            settled = true
            var performed = false
            finish(operation, port: koid) {
              performed = true
              if let serviceErrorCompletion = Self.headServiceCompletion(
                &pair, end, transaction, &transfers)
              {
                // The strict error shape is completion metadata, not response
                // payload. Discard the transport message unread so any handles
                // a malformed service attached are destroyed with it rather
                // than requiring or filling response-handle capacity.
                guard unsafe pair.discardNext(
                  at: end, transfers: &transfers, retire: { unsafe lifecycle.retire($0) },
                  notify: notify)
                else { return callFailed(90) }
                return serviceErrorCompletion
              }
              var size = ChannelSize()
              let (status, taken) = unsafe pair.receiveIfValid(
                at: end, into: output, names: handles, table: &table, size: &size,
                transfers: &transfers,
                validate: { unsafe serviceReplyTransactionValid($0, transaction: transaction) },
                notify: notify)
              if taken {
                var packet = PortPacket()
                packet.result0 = UInt64(size.bytes)
                packet.result1 = UInt64(size.handles)
                return packet
              }
              // The caller's own threads read the reply as ordinary input.
              guard Self.headAnswers(&pair, end, transaction, &transfers) else {
                return channelCallTerminalPacket(.busy)
              }
              _ = unsafe pair.discardNext(
                at: end, transfers: &transfers, retire: { unsafe lifecycle.retire($0) },
                notify: notify)
              if case .bufferTooSmall(let needBytes, let needHandles) = status {
                return channelCallTerminalPacket(
                  .bufferTooSmall(
                    requiredBytes: UInt64(needBytes), requiredHandles: UInt64(needHandles)))
              }
              return callFailed(status == .ok ? 90 : channelError(status))
            }
            // Cancelled between the work being taken and now.
            if !performed, Self.headAnswers(&pair, end, transaction, &transfers) {
              _ = unsafe pair.discardNext(
                at: end, transfers: &transfers, retire: { unsafe lifecycle.retire($0) },
                notify: notify)
            }
            unsafe routing.route(
              &pair, objects: objects, machine: machine, transfers: &transfers,
              retire: { unsafe lifecycle.retire($0) }, notify: notify)
          }
        }
        return CallResult()
      }
    }
    // The buffers were unmapped since the call was made, or the end is gone.
    if !settled { finish(operation, port: koid) { callFailed(1) } }
  }

  /// A ring's `Channel.call` record, parked by the turn that consumed it:
  /// read its parameter block and take the call on.
  // Invariant: The scratch is this frame's eight words.
  @_semantics("tarwin.context.any")
  private mutating func submitCall(_ work: PortDeferredWork, port koid: UInt64) {
    let operation = work.operation
    var block: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    var calls = ports.calls
    defer { ports.calls = calls }
    let range = memory.userRange
    let parameters = withUnsafeMutableBytes(of: &block) { raw -> ChannelCallParameters? in
      let words = unsafe raw.bindMemory(to: UInt64.self)
      guard work.operands.0 & 7 == 0, unsafe calls.readWords(from: work.operands.0, into: words),
        let read = unsafe ChannelCallParameters(words: UnsafeBufferPointer(words)),
        userBufferInRange(
          read.responseAddress, read.responseByteCapacity, range.lowerBound, range.upperBound),
        userBufferInRange(
          read.responseHandlesAddress, read.responseHandleCapacity &* 8, range.lowerBound,
          range.upperBound)
      else { return nil }
      return read
    }
    guard let parameters else {
      finish(operation, port: koid) { callFailed(1) }
      return
    }
    let code = startCall(
      channel: work.operands.2, parameters: parameters, deadline: work.operands.1,
      target: .reserved(operation, port: koid))
    if code != 0 { finish(operation, port: koid) { callFailed(code) } }
  }

  // MARK: Taking a call on

  /// Take an asynchronous call on (Tarwin §16.4 rule 2). A large request's
  /// sleeping copy-on-write capture is prepared before any lock, exactly as
  /// for a ring write; ordinary request input and handles are captured before
  /// any lock. Then, under the caller's table lock and the pair's, the
  /// transaction is reserved, the completion reserved on the port and paired
  /// with it, and only then the request sent, so that no reply can arrive for
  /// a call the kernel does not know. Zero when the call was taken on (a
  /// request the channel then refused is the call's error completion),
  /// otherwise the error of the submission.
  // Invariant: The captured buffers are the memory owner's for its body;
  // the routing's spaces and the object space are pinned storage; headers
  // come from names the locked table holds.
  private mutating func startCall(
    channel name: UInt64, parameters: ChannelCallParameters, deadline: UInt64, target: CallTarget
  ) -> UInt32 {
    guard parameters.operandsAreIndexable else { return 1 }
    guard let routing = self.routing else { return 10 }
    let callSpace = unsafe routing.calls
    let channels = unsafe callSpace.pointee.channels
    let portSpace = unsafe ports.ports
    let objects = unsafe ports.calls.space
    let machine = ports.calls.machine
    let process = unsafe ports.calls.process.pointee.koid
    let hook = deadlineHook
    var code: UInt32 = 0
    var space = self.space
    var memory = self.memory
    var transfers = self.transfers
    var lifecycle = self.lifecycle
    var calls = ports.calls
    defer {
      ports.calls = calls
      self.space = space
      self.memory = memory
      self.lifecycle = lifecycle
      self.transfers = transfers
    }
    let length = parameters.requestByteCount
    let count = parameters.requestHandleCount
    let address = parameters.requestAddress
    guard count == 0 || parameters.requestHandlesAddress & 7 == 0,
      let names = userSpan(parameters.requestHandlesAddress, count * 8, within: memory.userRange),
      let byteSpan = userSpan(address, length, within: memory.userRange)
    else { return 1 }
    let copyOnWrite = channelCopyOnWriteEligible(
      address: address, byteCount: Int(length), pageSize: transfers.pageSize)
    // The header of a request whose pages are transferred is read on its
    // own; the kernel routes by it and by nothing else of the request.
    var head: (UInt64, UInt64, UInt64) = (0, 0, 0)
    if copyOnWrite {
      let read = withUnsafeMutableBytes(of: &head) { raw in
        unsafe calls.readWords(from: address, into: raw.bindMemory(to: UInt64.self))
      }
      guard read else { return 1 }
      // The capture itself may revoke translations or copy fallback bytes
      // inside the memory manager. Prepare it now, before the channel,
      // handle-table and port locks below; the queue commit consumes the
      // prepared token without sleeping in that critical section.
      transfers.prepareChannelCapture(address: address, byteCount: Int(length))
    }
    let captured = unsafe memory.withCaptured(names: names, bytes: copyOnWrite ? nil : byteSpan) {
      handles, data -> CallResult in
      guard handles.count == Int(count) else {
        code = 1
        return CallResult()
      }
      if !copyOnWrite {
        guard let data = unsafe data, UInt64(data.count) == length else {
          code = 1
          return CallResult()
        }
        withUnsafeMutableBytes(of: &head) { raw in
          unsafe raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: data[0..<24]))
        }
      }
      var resolvedPort: UInt64 = 0
      var resolvedKey: UInt64 = 0
      let result = unsafe space.withPairForCall(
        named: name,
        authorizePort: { table in
          switch target {
          case .reserved(_, let koid):
            resolvedPort = koid
            resolvedKey = 0
            return 0
          case .named(let portName, let given):
            resolvedKey = given
            switch table.reader.pinWithinEpoch(
              portName, kind: TarwinKind.port, need: TarwinRights.write)
            {
            case .invalidHandle: return 2
            case .wrongType: return 3
            case .accessDenied: return 4
            case .found(let grant):
              unsafe resolvedPort = grant.header.pointee.koid
              unsafe grant.drop { unsafe tableStillHolds($0) }
              return 0
            }
          }
        }
      ) { pair, table, notify in
        let port = resolvedPort
        let key = resolvedKey
        // The end, with Write.
        let end: ChannelEnd
        let index: Int
        switch table.reader.pinWithinEpoch(
          name, kind: TarwinKind.channel, need: TarwinRights.write)
        {
        case .invalidHandle:
          code = 2
          return CallResult()
        case .wrongType:
          code = 3
          return CallResult()
        case .accessDenied:
          code = 4
          return CallResult()
        case .found(let grant):
          let found = unsafe pair.end(of: grant.header)
          let slot = unsafe channels.pointee.end(of: grant.header)
          unsafe grant.drop { unsafe tableStillHolds($0) }
          guard let found, let slot else {
            code = 2
            return CallResult()
          }
          end = found
          index = slot
        }
        // The immutable request bytes were captured before the locks, but
        // their service-header evidence is consumed only after the final
        // capability resolution here. A malformed request therefore cannot
        // mask a handle that raced invalid, and capability refusal never
        // consumes transaction or completion capacity.
        let transaction = UInt64(littleEndian: head.0)
        let valid = withUnsafeBytes(of: &head) {
          unsafe serviceRequestTransactionValid($0, transaction: transaction)
        }
        guard valid else {
          code = 1
          return CallResult()
        }
        let now = machine.monotonic()
        let earliest = unsafe callSpace.pointee.nextDeadline
        let reservation: ChannelCallReservation
        switch unsafe callSpace.pointee.begin(
          end: index, transaction: transaction, deadline: deadline, port: port, key: key,
          response: ChannelCallResponse(
            process: process, bytesAddress: parameters.responseAddress,
            byteCapacity: parameters.responseByteCapacity,
            handlesAddress: parameters.responseHandlesAddress,
            handleCapacity: parameters.responseHandleCapacity),
          now: now)
        {
        case .reserved(let reserved): reservation = reserved
        case .noSpace:
          code = 24
          return CallResult()
        case .invalid:
          code = 1
          return CallResult()
        case .expired:
          // The deadline had passed: that is the call's completion, as it
          // would have been a moment later, not the submission's error.
          guard case .named = target else {
            code = 25
            return CallResult()
          }
          let posted = unsafe portSpace.pointee.withPort(koid: port, cpu: machine.cpuSlot) {
            entry, header -> Bool in
            var notes = unsafe KernelPortNotifications(
              objects: objects, machine: machine, header: header)
            let posted = entry.withQueue(notify: { notes.portEvent($0) }) { queue -> Bool in
              var packet = callFailed(25)
              packet.key = key
              packet.kind = callCompletionKind
              packet.timestamp = now
              return queue.postKernel(packet)
            }
            if posted { notes.wakeOne(port: port) }
            return posted
          }
          if posted != true { code = 24 }
          return CallResult()
        }
        let endKoid = pair.endpointKoid(end)
        let reserved = unsafe portSpace.pointee.withPort(koid: port, cpu: machine.cpuSlot) {
          entry, header -> PortOperation? in
          var notes = unsafe KernelPortNotifications(
            objects: objects, machine: machine, header: header)
          return entry.withQueue(notify: { notes.portEvent($0) }) { queue -> PortOperation? in
            let operation: PortOperation?
            switch target {
            case .reserved(let ring, _):
              operation = queue.isLive(ring) ? queue.attach(ring, reservation.attachment) : nil
            case .named:
              operation = queue.reserve(
                object: endKoid, key: key, kind: callCompletionKind,
                owner: OperationHandle(process: process, name: name),
                attachment: reservation.attachment)
            }
            guard let operation, queue.parkWhenCancelled(operation) else { return nil }
            return operation
          }
        }
        guard let found = reserved, let operation = found else {
          unsafe callSpace.pointee.abandon(end: index, reservation)
          // No room on the port; a ring's operation that is no longer live
          // was cancelled, and its cancellation completes it.
          if case .named = target { code = 24 }
          return CallResult()
        }
        precondition(
          unsafe callSpace.pointee.activate(end: index, reservation, operation: operation),
          "a fresh call reservation failed activation")
        if deadline < earliest, let hook { hook(machine, deadline) }
        let status: ChannelStatus
        if copyOnWrite {
          status = unsafe pair.sendCopyOnWrite(
            from: end, address: address, byteCount: Int(length), names: handles,
            transfers: &transfers, table: &table,
            invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
            notify: notify)
        } else {
          status = unsafe pair.send(
            from: end, data!, names: handles, table: &table,
            invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
            notify: notify)
        }
        if status != .ok,
          let pending = unsafe callSpace.pointee.cancel(end: index, operation: operation)
        {
          // The channel refused the request: the call's error completion.
          routing.endCompletionWork(
            port: pending.port, source: pending.operation.source,
            operation: pending.transaction, machine: machine)
          finish(operation, port: port) { callFailed(channelError(status)) }
        }
        return CallResult()
      }
      // The name stopped naming a channel before the pair was reached.
      if code == 0, result.status != 0 { code = UInt32(truncatingIfNeeded: result.status) }
      return CallResult()
    }
    if copyOnWrite { transfers.finishChannelCapture() }
    if captured == nil { return 1 }
    return code
  }

  /// `Channel.call` with a completion port (Tarwin §16.4 rule 2), the
  /// twelve words of the call. Its result is the submission's alone: a bad
  /// handle, a missing right, a malformed operand or request header, or no
  /// room to take the call on (`ShouldWait`). Once the call is taken on,
  /// everything that happens to it is its one completion on the port.
  // Invariant: Headers come from names the locked table holds.
  public mutating func callChannel(words: UnsafeBufferPointer<UInt64>) -> CallResult {
    // Submission is another bounded no-lock point: asynchronous-call traffic
    // itself retires deadlines that have already passed before a new call is
    // taken on.
    if routing != nil { expireCalls() }
    guard words.count == 12 else { return callStatus(1) }
    let channel = unsafe words[0]
    let portName = unsafe words[10]
    // Handles before memory: the channel with Write, then the port with
    // Write (Tarwin §9.3.2). The submission resolves both again.
    let denied = ports.calls.withWriter { table, _ -> UInt32 in
      var pass = 0
      while pass < 2 {
        let name = pass == 0 ? channel : portName
        let kind = pass == 0 ? TarwinKind.channel : TarwinKind.port
        switch table.reader.pinWithinEpoch(name, kind: kind, need: TarwinRights.write) {
        case .invalidHandle: return 2
        case .wrongType: return 3
        case .accessDenied: return 4
        case .found(let grant): unsafe grant.drop { unsafe tableStillHolds($0) }
        }
        pass += 1
      }
      return 0
    }
    guard denied == 0 else { return callStatus(denied) }
    let range = memory.userRange
    guard
      let parameters = unsafe ChannelCallParameters(
        requestAddress: words[1], requestByteCount: words[2],
        requestHandlesAddress: words[3], requestHandleCount: words[4],
        responseAddress: words[5], responseByteCapacity: words[6],
        responseHandlesAddress: words[7], responseHandleCapacity: words[8]),
      unsafe userBufferInRange(words[5], words[6], range.lowerBound, range.upperBound),
      unsafe userBufferInRange(words[7], words[8] &* 8, range.lowerBound, range.upperBound)
    else { return callStatus(1) }
    let code = unsafe startCall(
      channel: channel, parameters: parameters, deadline: words[9],
      target: .named(portName, key: words[11]))
    ports.settle()
    return callStatus(code)
  }
}

// MARK: Port calls that carry out parked work

extension KernelRingPortContext: PortNamespace {
  public var userRange: Range<UInt64> { ports.userRange }

  // Invariant: `destination` is the provider's kernel scratch, handed on.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe ports.readWords(from: address, into: destination)
  }

  public mutating func withNewPort(
    _ body: (inout PortObject, inout HandleTable) -> CallResult
  ) -> CallResult {
    ports.withNewPort(body)
  }

  public mutating func createRingPort(_ request: PortRingCreate) -> CallResult {
    ports.createRingPort(request)
  }

  /// `KernelPortContext.withPort`, then the work parked on the port
  /// (`drain`): a thread that waits on a port (`Port.wait`) is the one that
  /// carries out the calls waiting there for its process. A thread that
  /// enrolled as a sleeper is woken by the completions it produces; one that
  /// was refused, because nothing was ready and it may not sleep, runs
  /// `body` again once it has produced some.
  // Invariant: The port space, the object space and the process state are
  // the pinned storage the port context was promised. The header comes from
  // a name the locked table holds, so it stays referenced for the whole use.
  public mutating func withPort(
    named name: UInt64,
    _ body: (inout PortObject, borrowing HandleTable, inout KernelPortNotifications<M>, UInt64) ->
      CallResult
  ) -> CallResult {
    let space = unsafe ports.ports
    let objects = unsafe ports.calls.space
    let machine = ports.calls.machine
    // Entering a port is a bounded point at which the caller holds no lock:
    // calls whose deadline passed complete before the wait is taken, even on
    // a kernel whose timer has not run first.
    if routing != nil { expireCalls() }
    while true {
      var owed: UInt64? = nil
      let result = ports.calls.withWriter { table, lifecycle -> CallResult in
        let header: UnsafePointer<ObjectHeader>
        switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
        case .invalidHandle: return callStatus(2)
        case .wrongType: return callStatus(3)
        case .accessDenied: return callStatus(4)
        case .found(let grant):
          unsafe header = grant.header
          // The table's own reference stays under its lock.
          unsafe grant.drop { unsafe lifecycle.retire($0) }
        }
        var work = unsafe KernelPortNotifications(
          objects: objects, machine: machine, header: header)
        return unsafe space.pointee.withPort(header) { port in
          let result = body(&port, table, &work, machine.monotonic())
          if port.owesDeferredWork { owed = unsafe header.pointee.koid }
          return result
        } ?? callStatus(3)
      }
      ports.settle()
      guard let owed, drain(port: owed), result.status != 0 else { return result }
    }
  }
}

/// `Channel.call` as a kernel with asynchronous calls registers it: one
/// call number, both forms (Tarwin §16.4). A handle name is never zero, so
/// a zero port word selects the blocking form (`BlockingChannelCalls`) and
/// anything else the asynchronous one (`KernelRingPortContext.callChannel`).
public struct KernelChannelCalls<
  M: PortCallMachine, Space: ChannelCallNamespace, Memory: ChannelUserInput & ChannelUserOutput,
  Lifecycle: HandleRetirement, Transfers: ChannelPageTransfers,
  Blocking: BlockingChannelCallCaller
>: CallProvider {
  public var asynchronous: KernelRingPortContext<M, Space, Memory, Lifecycle, Transfers>
  public var blocking: BlockingChannelCalls<Blocking>

  public init(
    asynchronous: KernelRingPortContext<M, Space, Memory, Lifecycle, Transfers>,
    blocking: Blocking
  ) {
    self.asynchronous = asynchronous
    self.blocking = BlockingChannelCalls(context: blocking)
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.channelCall ? 12 : nil
  }
  /// Copy the twelve-word call's Appendix A.3 tail through the same
  /// immutable-input boundary the request uses, before invocation can take
  /// a port, table or channel lock. The memory owner can be value state, so
  /// it is written back after the capture attempt.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    var memory = asynchronous.memory
    // Invariant: `destination` is the dispatcher's kernel scratch, pinned
    // for the call; the immutable-input boundary reads `address` only as
    // the caller's user memory.
    let copied = unsafe memory.copyUserWordsThroughImmutableInput(
      from: address, into: destination)
    asynchronous.memory = memory
    return copied
  }

  // Invariant: `words` is the dispatcher's kernel copy of the arguments.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard words.count == 12, unsafe words[10] != 0 else {
      return unsafe blocking.invoke(number: number, words: words)
    }
    guard number == TarwinCall.channelCall else { return callStatus(10) }
    return unsafe asynchronous.callChannel(words: words)
  }
}
