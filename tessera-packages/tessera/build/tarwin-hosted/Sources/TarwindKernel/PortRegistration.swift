import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

struct KernelPortNotifications: PortNotifications {
  let state: KernelState
  mutating func portEvent(_ event: PortQueueEvent) {
    switch event {
    case .readiness(let koid, _):
      // This event is delivered inside the producing port's queue scope, and
      // notify can now evaluate async observers — which take destination port
      // locks, possibly this same port's. Defer by koid; the drain re-resolves
      // the header so a retired object is skipped rather than dereferenced.
      state.pendingSignalNotifications.append(koid)
    case .ringFailed(let koid, let code):
      state.host.console("port \(koid) completion ring failed: \(code)")
    case .rearm(let port, let op):
      // Re-evaluation takes port locks; defer it past the producing scope.
      state.pendingRearms.append((port, op))
    case .notifyPeer, .scheduleTurn:
      break
    }
  }
  mutating func wakeOne(port: UInt64) {
    _ = state.objectWaits.pointee.wake(WaitAddress(frame: port, offset: 4), count: 1) {
      state.changed($0)
    }
  }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    // Async observers reserve their operations in the destination port: a
    // user-initiated portCancel must withdraw the waiter, not just complete
    // the operation. Endpoint operations route to the network worker instead
    // (NetWorker.cancelOperations in the port-cancel composition path). This
    // callback runs inside the cancelled port's queue scope, so the observer
    // withdrawal — which takes port locks — is deferred like rearm events.
    guard state.signalRegistry.pointee.lookup(source) != nil else { return }
    state.pendingObserverCancels.append((port, source, operation))
  }
}

extension CallContext: PortNamespace {
  func withNewPort(_ body: (inout PortObject, inout HandleTable) -> CallResult) -> CallResult {
    guard let header = newHeader(kind: TarwinKind.port, rights: PortObject.initialRights) else {
      return failure(33)
    }
    let storage = state.arena.initialized(PortSlot(), count: 256)
    guard let object = PortObject(header: UnsafePointer(header), storage: storage) else {
      dropCreator(header)
      return failure(33)
    }
    let stored = state.arena.store(consume object)
    state.portObjects[header.pointee.koid] = stored
    let result = process.withHandlesWriter { table in body(&stored.pointee, &table) }
    dropCreator(header)
    return result
  }

  func withPort(
    named name: UInt64,
    _ body: (inout PortObject, borrowing HandleTable, inout KernelPortNotifications, UInt64) -> CallResult
  ) -> CallResult {
    switch process.handleReader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let grant):
      let header = grant.header
      guard let object = state.portObjects[header.pointee.koid] else {
        grant.drop { state.retired.append($0) }
        return failure(2)
      }
      var notifications = KernelPortNotifications(state: state)
      let result = process.withHandlesWriter { table in
        body(&object.pointee, table, &notifications, state.now().monotonic)
      }
      grant.drop { state.retired.append($0) }
      return result
    }
  }
}

extension CallContext: PortWaitUserOutput {
  func withWritableCompletions(
    _ bytes: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult? {
    guard bytes.upperBound >= bytes.lowerBound,
      let span = process.span(bytes.lowerBound, count: bytes.upperBound - bytes.lowerBound)
    else { return nil }
    return body(span)
  }
}

extension CallContext: PortWaitScheduler {
  /// The ticket key shares objectWaits with Object.wait but uses offset 4;
  /// offset 0 remains the object-signal key. The enqueueing port lock is the
  /// kernel lock in this composition, so the empty check and enrolment are one
  /// serialized step.
  func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> SleepTicket? {
    waitObject = port
    waitMask = 1
    let armed = state.objectWaits.pointee.arm(
      slot: threadSlot, key: WaitAddress(frame: port.pointee.koid, offset: 4), width: 4,
      expected: 0, deadline: deadline,
      load: { 0 }, now: { now },
      change: { change($0, deadline: deadline) })
    guard case .blocked(let ticket) = armed else { return nil }
    guard port.pointee.retainIfLive() else { preconditionFailure("lost pinned port") }
    return ticket
  }

  func parkWaiter(_ ticket: SleepTicket) -> PortWaitEnd {
    // Hosted syscalls never park a host thread; split callers consume the
    // continuation instead. This requirement exists only for native parking.
    .cancelled
  }
}

extension CallContext {
  func beginHostedPortWait(_ words: UnsafeBufferPointer<UInt64>) -> SplitWaitResult {
    if words.count == 4 {
      waitName = words[0]
      waitCompletionAddress = words[1]
      waitCompletionCapacity = UInt32(exactly: words[2])
    }
    var space = self
    var memory = self
    var scheduler = self
    switch SplitPortWaitCalls.begin(
      space: &space, memory: &memory, scheduler: &scheduler, words: words)
    {
    case .completed(let result): return .completed(result)
    case .blocked(let ticket): return .blocked(ticket)
    }
  }
}

extension KernelState {
  /// A woken port waiter re-enters the provider with a zero deadline. The
  /// kernel lock serializes the wake and this dequeue, so a packet must be
  /// present unless cancellation or timeout won instead.
  func completePortWait(_ wait: PendingCall, reason: WaitEnd) -> CallResult {
    guard reason == .woken else { return waitCallCompletion(reason) }
    guard let process = processes[wait.process],
      let address = wait.completionAddress, let capacity = wait.completionCapacity
    else { return failure(2) }
    let context = CallContext(state: self, process: process, id: wait.process, threadID: 0, slot: wait.ticket.slot)
    var space = context
    var memory = context
    var scheduler = context
    let words: [UInt64] = [wait.name, address, UInt64(capacity), 0]
    return words.withUnsafeBufferPointer { words in
      switch SplitPortWaitCalls.begin(
        space: &space, memory: &memory, scheduler: &scheduler, words: words)
      {
      case .completed(let result): return result
      case .blocked: return failure(23)
      }
    }
  }
}
