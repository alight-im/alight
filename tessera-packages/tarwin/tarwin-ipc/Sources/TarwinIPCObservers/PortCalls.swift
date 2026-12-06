import Synchronization
import TarwinABI
import TarwinIPC
import TarwinObject
import TarwinSyscall

/// A port's pinned registry entry. Keep the slab and header mapped until
/// final destruction and the last reader epoch; never rebind either one.
@safe
public struct PortObject: ~Copyable {
  public let header: UnsafePointer<ObjectHeader>
  fileprivate var queue: CompletionPort
  private var published = false
  private var rings: OwnedPortRings?
  public static var initialRights: UInt64 { 0x7cf }

  // Invariant: `header` is pinned port-object storage that outlives this
  // value and is never rebindable while the port object exists.
  public init?(header: UnsafePointer<ObjectHeader>, storage: UnsafeMutableBufferPointer<PortSlot>) {
    guard unsafe header.pointee.kind == TarwinKind.port,
      unsafe header.pointee.maximumRights == Self.initialRights,
      let queue = unsafe CompletionPort(storage: storage)
    else { return nil }
    unsafe self.header = header
    self.queue = queue
  }

  var hasCompletionRing: Bool { rings != nil }

  fileprivate mutating func publish(in table: inout HandleTable) -> CallResult {
    guard !published, !queue.closed else { return portError(23) }
    // Invariant: the object header is the pinned storage this port object
    // was constructed over; installation only passes that identity through.
    switch unsafe table.install(header, rights: Self.initialRights) {
    case .installed(let name):
      published = true
      return CallResult(first: name)
    case .limit: return portError(33)
    default: return portError(23)
    }
  }

  /// Before publishing the port, MM must exclusively pin this fresh,
  /// quiescent mapping for this process until final port retirement.
  public mutating func bindFreshRing(process: UInt64, words: UnsafeBufferPointer<Atomic<UInt32>>)
    -> Bool
  {
    guard !published, !queue.closed, rings == nil,
      let binding = unsafe OwnedPortRings(process: process, words: words)
    else { return false }
    rings = consume binding
    return true
  }

  /// Initialize and bind a still-private ring allocation in one port-lock
  /// operation. Composition owns the Memory object, its sharing policy and
  /// the pin; this method never resets memory that may already be live.
  public mutating func initializeFreshRing(
    process: UInt64, memory: UnsafeMutableRawBufferPointer, count: UInt32, stride: UInt32
  ) -> Bool {
    // Prove that the port can accept a binding before touching memory; a
    // failure must not erase bytes that composition may already have shared.
    guard process != 0, stride == 64, !published, !queue.closed, rings == nil,
      let mapping = unsafe RingMapping(initializing: memory, count: count, stride: stride)
    else { return false }
    return unsafe bindFreshRing(process: process, words: mapping.storage)
  }

  /// Ring-backed creation commits ring initialization and handle publication
  /// under the same port/table serialization. Composition has already
  /// resolved and pinned the exact Memory range and keeps that ownership for
  /// the port's lifetime; this object only owns the ring state machine.
  public mutating func publishWithFreshRing(
    process: UInt64, memory: UnsafeMutableRawBufferPointer, count: UInt32, stride: UInt32,
    in table: inout HandleTable
  ) -> CallResult {
    guard unsafe initializeFreshRing(process: process, memory: memory, count: count, stride: stride)
    else { return portError(23) }
    return publish(in: &table)
  }

  /// Hold the port, mapping and caller table locks. If the result is
  /// wouldSleep, enroll under this same port lock before releasing it.
  /// Never install this as a blocking call without a resumable park path.
  public mutating func prepareEnter<W: PortRingWork & ~Copyable>(
    name: UInt64, process: UInt64, table: inout HandleTable, deadline: UInt64,
    now: UInt64, work: inout W
  ) -> PortEnterDecision {
    let code = authorize(name, need: 128, table: table)
    guard code == 0 else { return .error(code) }
    guard rings != nil else { return .error(10) }
    guard rings?.owner == process else { return .error(4) }
    defer { recordReadiness { work.portEvent($0) } }
    return rings!.turn(
      process: process, port: unsafe header.pointee.koid, queue: &queue, table: &table,
      deadline: deadline, now: now, work: &work)
  }

  /// Run one kernel polling turn for a port whose owner process has a
  /// dedicated polling CPU. Unlike prepareEnter this is not a user call and
  /// therefore does not authenticate through a handle name; composition has
  /// already proved both the live port reference and the Power policy that
  /// permits continuous polling. `.wouldSleep` means the rings are idle: the
  /// poller never parks through this path.
  public mutating func pollRing<W: PortRingWork & ~Copyable>(
    process: UInt64, table: inout HandleTable, now: UInt64, work: inout W
  ) -> PortEnterDecision {
    pollTurn(process: process, table: &table, now: now, work: &work).decision
  }

  /// The polling turn with what it found. The first turn puts the ring pair
  /// in its polled state: from then on the kernel side never declares itself
  /// idle, so the process submits and consumes without entering the kernel.
  /// Whoever polls must keep coming back until `stopPolling`.
  public mutating func pollTurn<W: PortRingWork & ~Copyable>(
    process: UInt64, table: inout HandleTable, now: UInt64, work: inout W
  ) -> RingPollTurn {
    guard !queue.closed else { return RingPollTurn(decision: .error(2), consumed: 0) }
    guard rings != nil else { return RingPollTurn(decision: .error(10), consumed: 0) }
    guard rings?.owner == process else { return RingPollTurn(decision: .error(4), consumed: 0) }
    defer { recordReadiness { work.portEvent($0) } }
    rings!.setPolled(true)
    isPolled = true
    var consumed: UInt32 = 0
    let decision = rings!.turn(
      process: process, port: unsafe header.pointee.koid, queue: &queue, table: &table,
      deadline: .max, now: now, work: &work, consumed: &consumed)
    return RingPollTurn(decision: decision, consumed: consumed)
  }

  /// Hand a polled ring pair back to notifications: one ordinary turn, which
  /// declares the kernel side idle when it finds nothing, so a submission
  /// written after the last polling turn is either consumed here or
  /// announced by the process through `Port.enter`. Harmless on a ring that
  /// was never polled.
  public mutating func stopPolling<W: PortRingWork & ~Copyable>(
    process: UInt64, table: inout HandleTable, now: UInt64, work: inout W
  ) -> RingPollTurn {
    guard !queue.closed else { return RingPollTurn(decision: .error(2), consumed: 0) }
    guard rings != nil else { return RingPollTurn(decision: .error(10), consumed: 0) }
    guard rings?.owner == process else { return RingPollTurn(decision: .error(4), consumed: 0) }
    defer { recordReadiness { work.portEvent($0) } }
    rings!.setPolled(false)
    isPolled = false
    var consumed: UInt32 = 0
    let decision = rings!.turn(
      process: process, port: unsafe header.pointee.koid, queue: &queue, table: &table,
      deadline: .max, now: now, work: &work, consumed: &consumed)
    return RingPollTurn(decision: decision, consumed: consumed)
  }

  /// Whether the kernel currently polls this port's rings.
  public private(set) var isPolled = false

  func authorize(_ name: UInt64, need: UInt64, table: borrowing HandleTable) -> UInt32 {
    switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: need) {
    case .invalidHandle: return 2
    case .wrongType: return 3
    case .accessDenied: return 4
    case .found(let grant):
      // Invariant: both headers are pinned for the lookup; comparing their
      // addresses only distinguishes the two live object registrations.
      let matches = unsafe published && !queue.closed && header == grant.header
      // Invariant: the pin comes from the handle lookup and is still held;
      // dropping it cannot retire the object synchronously here.
      unsafe grant.drop { _ in preconditionFailure("lost locked port reference") }
      return matches ? 0 : 2
    }
  }

  /// Serialize with arming and signal delivery. Record a transition in FIFO
  /// order; do not run an observer that locks a destination port here (the
  /// observer may target this same port). One logical operation per body.
  public mutating func withQueue<R>(
    notify: (PortQueueEvent) -> Void, _ body: (inout CompletionPort) -> R
  ) -> R {
    let result = body(&queue)
    let id = unsafe header.pointee.koid
    if !queue.closed, rings != nil {
      let code = rings!.flush(port: id, queue: &queue, notify: notify)
      if code != 0 { notify(.ringFailed(id, code)) }
    }
    recordReadiness(notify)
    return result
  }

  /// `CompletionPort.takeNewOwner` of the port's queue, for the owner of the
  /// port's lock to drain before it releases the lock.
  public mutating func takeNewOwner() -> (slot: Int, owner: OperationHandle?)? {
    queue.takeNewOwner()
  }

  /// `CompletionPort.owesDeferredWork` of the port's queue: the holder of
  /// the port's lock drains the parked work once it has let go of the lock.
  public var owesDeferredWork: Bool { queue.owesDeferredWork }

  /// `CompletionPort.takeDeferred` of the port's queue.
  public mutating func takeDeferred(holding: Bool) -> PortDeferredWork? {
    queue.takeDeferred(holding: holding)
  }

  /// `takeDeferred(holding:)` for a thread of `process`: work another
  /// process submitted is left for that process.
  public mutating func takeDeferred(holding: Bool, process: UInt64) -> PortDeferredTake {
    queue.takeDeferred(holding: holding, process: process)
  }

  /// Park work with a pending operation of this port from outside a turn
  /// of the port (`CompletionPort.deferWork`): what a backend learned under
  /// its own lock is left for a thread that waits on the port. `readiness`
  /// is given the port's signal word when parking the work changed it; the
  /// caller then wakes one of the port's sleepers.
  public mutating func deferWork(
    _ operation: PortOperation, operands: (UInt64, UInt64, UInt64), extra: UInt64,
    readiness: (UInt32) -> Void
  ) -> Bool {
    let parked = queue.deferWork(operation, operands: operands, extra: extra)
    recordReadiness { event in
      if case .readiness(_, let signals) = event { readiness(signals) }
    }
    return parked
  }

  // Parked work that nobody is carrying out is a completion in waiting: a
  // thread that enters the port for it carries it out and takes the
  // completion, so the port reads as READABLE for those who watch it.
  private func recordReadiness(_ notify: (PortQueueEvent) -> Void) {
    // Invariant: the port header is pinned for the lifetime of this object
    // and its signal word is updated only atomically.
    let old = unsafe header.pointee.signals
    let new = queue.readable || queue.owesDeferredWork ? old | 1 : old & ~1
    if new != old {
      _ = unsafe header.pointee.updateSignals(clear: 1, set: new & 1)
      notify(.readiness(unsafe header.pointee.koid, new))
    }
  }
}

/// Queue scheduler/provider work; neither callback may re-enter the port.
public protocol PortNotifications: ~Copyable {
  mutating func portEvent(_ event: PortQueueEvent)
  mutating func wakeOne(port: UInt64)
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation)
}

/// Parsed private port-ring creation descriptor. The public `Port.create`
/// options word remains zero; a nonzero train-private word is the aligned
/// user address of six u64 words: memory handle, page-aligned offset, exact
/// byte length, entry count, entry stride and zero flags. The memory object
/// and its pin/lifetime stay composition-owned.
public struct PortRingCreate: Equatable {
  public let memory: UInt64
  public let offset: UInt64
  public let length: UInt64
  public let count: UInt32
  public let stride: UInt32
  public static let byteCount: UInt64 = 48

  public static func requiredLength(count: UInt32, stride: UInt32) -> UInt64? {
    guard stride == 64, count >= 64, count <= 65_536, count & (count - 1) == 0
    else { return nil }
    return RingFormat.records + 2 * UInt64(count) * UInt64(stride)
  }

  public init?(
    memory: UInt64, offset: UInt64, length: UInt64,
    count: UInt64, stride: UInt64, flags: UInt64
  ) {
    guard memory != 0, flags == 0, count <= UInt64(UInt32.max),
      stride <= UInt64(UInt32.max), offset & 4095 == 0,
      let required = Self.requiredLength(count: UInt32(count), stride: UInt32(stride)),
      length == required, offset <= UInt64.max - length
    else { return nil }
    self.memory = memory
    self.offset = offset
    self.length = length
    self.count = UInt32(count)
    self.stride = UInt32(stride)
  }
}

/// What the `Port.*` system calls need from the kernel composition they
/// are joined into: port creation and destruction accounting, locked access
/// to one port and the caller's handle table together, the user-memory
/// bounds and a fault-recoverable word copy taken before any lock. Every
/// callback runs under the locks it documents, so implementations compose
/// the port space rather than duplicating its locking.
public protocol PortNamespace {
  associatedtype Notifications: PortNotifications
  /// Create, pin, share and publish a ring-backed port in one serialized
  /// composition operation. The default preserves source compatibility for
  /// compositions that have not yet wired their Memory object owner.
  mutating func createRingPort(_ request: PortRingCreate) -> CallResult
  /// Allocate and charge a fresh port to the caller's job, then hold the
  /// registry/table locks until publication commits or rolls back.
  mutating func withNewPort(_ body: (inout PortObject, inout HandleTable) -> CallResult)
    -> CallResult
  /// Select a candidate by name. Hold its port and caller's table locks
  /// across the callback; the final operand is monotonic kernel time.
  mutating func withPort(
    named: UInt64,
    _ body: (
      inout PortObject, borrowing HandleTable, inout Notifications, UInt64
    ) -> CallResult
  ) -> CallResult
  var userRange: Range<UInt64> { get }
  /// Fault-recoverable copy, before acquiring the port or table lock.
  mutating func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool
}

extension PortNamespace {
  public mutating func createRingPort(_ request: PortRingCreate) -> CallResult {
    portError(10)
  }
}

private func portError(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

/// The system-call provider of `Port.create`, `Port.post` and `Port.cancel`.
/// Validation of the register words happens here, before any object lock;
/// every outcome after a call is taken on is its one completion rather than
/// a second result channel.
public struct PortCalls<C: PortNamespace>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.portCreate: return 1
    case TarwinCall.portPost, TarwinCall.portCancel: return 2
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let n = argumentCount(for: number) else { return portError(10) }
    guard words.count == Int(n) else { return portError(1) }
    // Invariant: the syscall layer pins `words` for exactly this invocation
    // and `argumentCount` has already proved its arity.
    let name = unsafe words[0]
    let tail = n == 2 ? unsafe words[1] : 0
    if number == TarwinCall.portCreate {
      guard name != 0 else { return context.withNewPort { $0.publish(in: &$1) } }
      let range = context.userRange
      guard name & 7 == 0,
        syscallTailInRange(name, PortRingCreate.byteCount, range.lowerBound, range.upperBound)
      else { return portError(1) }
      var raw = InlineArray<6, UInt64>(repeating: 0)
      guard
        unsafe withUnsafeMutableBytes(
          of: &raw, {
            // Invariant: `$0` is the initialized storage of the fixed local
            // word array and is passed only to the fault-recoverable copy.
            unsafe context.readWords(from: name, into: $0.bindMemory(to: UInt64.self))
          }),
        let request = PortRingCreate(
          memory: raw[0], offset: raw[1], length: raw[2],
          count: raw[3], stride: raw[4], flags: raw[5])
      else { return portError(1) }
      return context.createRingPort(request)
    }
    var packet = PortPacket()
    if number == TarwinCall.portPost {
      // §9.3.2: prove the port's type and Write right before copying the
      // user packet. authorize runs again under the final locks below.
      let preflight = context.withPort(named: name) { entry, table, _, _ in
        let status = entry.authorize(name, need: 8, table: table)
        return status == 0 ? CallResult() : portError(status)
      }
      guard preflight.status == 0 else { return preflight }
      let range = context.userRange
      guard syscallTailInRange(tail, 64, range.lowerBound, range.upperBound) else {
        return portError(1)
      }
      var raw = InlineArray<8, UInt64>(repeating: 0)
      guard
        unsafe withUnsafeMutableBytes(
          of: &raw, {
            // Invariant: `$0` is the initialized storage of the fixed local
            // word array and is passed only to the fault-recoverable copy.
            unsafe context.readWords(from: tail, into: $0.bindMemory(to: UInt64.self))
          })
      else { return portError(1) }
      packet.key = raw[0]
      packet.error = UInt32(truncatingIfNeeded: raw[1])
      packet.subsystem = UInt16(truncatingIfNeeded: raw[1] >> 32)
      packet.errorFlags = UInt16(truncatingIfNeeded: raw[1] >> 48)
      packet.detail = raw[2]
      packet.flags = UInt32(raw[3] >> 32)
      packet.result0 = raw[4]
      packet.result1 = raw[5]
      packet.aux = raw[6]
    }
    return context.withPort(named: name) { entry, table, work, now in
      let post = number == TarwinCall.portPost
      let status = entry.authorize(name, need: post ? 8 : 0, table: table)
      guard status == 0 else { return portError(status) }
      let id = unsafe entry.header.pointee.koid
      if post {
        packet.timestamp = now
        guard
          entry.withQueue(
            notify: { work.portEvent($0) },
            { $0.post(packet) })
        else { return portError(24) }
        work.wakeOne(port: id)
        return CallResult()
      }
      let count = entry.queue.cancelWithSource(key: tail) { source, op in
        work.scheduleCancel(port: id, source: source, operation: op)
      }
      return CallResult(first: UInt64(count))
    }
  }
}
