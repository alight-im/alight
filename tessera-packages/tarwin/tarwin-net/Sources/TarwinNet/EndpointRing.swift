import TarwinNetIPv6
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall

/// What carrying endpoint operations on a port's submission ring needs from
/// the kernel beyond the call context (Tarwin §21.2: "Operations are
/// submitted through port rings"; decision NET-060). `port` is a port's
/// koid, never a handle: the ring's own port, which a ring turn names.
public protocol EndpointRingContext: EndpointCallContext {
  /// Visit the queue of the port `port` under that port's lock. A port that
  /// no longer exists is not visited. The visit does not re-enter the port.
  func withLockedRingPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void)
  /// Wake `count` of the port's waiters, one for each completion that has
  /// become deliverable. Called with the port's lock not held, except from
  /// `submitCall`, where the turn holds it as it does for its own wakes.
  func wakeRingPort(_ port: UInt64, count: Int)
  /// The time completions are stamped with: the clock ring turns are given.
  func ringNow() -> UInt64
}

/// The completion kind of every network operation (LibTessera §5.2, Net).
public let endpointCompletionKind: UInt32 = 7

/// The endpoint operations ring turns have taken and that have not
/// completed, for one network worker. A kernel holds one beside the worker
/// and makes an `EndpointRingCalls` over it wherever it needs one; every
/// use is serialized with the worker, as the endpoint calls are.
///
/// An operation is found by its ticket, a number never used twice that is
/// the attachment of its reservation, the first operand of its parked work
/// and the completion target the worker knows it by: submitting, carrying
/// out and completing one operation cost the same here however many others
/// are outstanding (`EndpointRingScaleTests`). Cancelling one the worker
/// holds costs what the worker's own cancellation does.
public final class EndpointRingOperations {
  /// The hosted owner of the table's storage: an `EndpointRingTable` in
  /// words this owns, moved into storage twice the size when an operation
  /// does not fit (decision NET-079). A kernel composition sizes the
  /// storage once and uses the table directly.
  private var words: [UInt64]
  var nextTicket: UInt64 = 0

  public init() {
    words = Self.formatted(capacity: 16)
  }

  private static func formatted(capacity: Int) -> [UInt64] {
    guard let needed = EndpointRingTable.storageWords(capacity: capacity)
    else { preconditionFailure("ring operation capacity out of range") }
    var fresh = [UInt64](repeating: 0, count: needed)
    fresh.withUnsafeMutableBufferPointer {
      _ = EndpointRingTable(formatting: $0, capacity: capacity)!
    }
    return fresh
  }

  private func withTable<R>(_ body: (EndpointRingTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(EndpointRingTable(attaching: $0)!) }
  }

  private func grow() {
    let capacity = withTable { $0.capacity * 2 }
    var larger = Self.formatted(capacity: capacity)
    let moved = withTable { table in
      larger.withUnsafeMutableBufferPointer { table.move(into: EndpointRingTable(attaching: $0)!) }
    }
    precondition(moved, "ring operations did not fit their larger storage")
    words = larger
  }

  /// The operations taken and not yet completed.
  public var outstanding: Int { withTable { $0.count } }

  /// The operation held under `ticket`.
  func entry(ticket: UInt64) -> EndpointRingEntry? {
    withTable { table in table.number(of: ticket).flatMap { table.entry($0) } }
  }

  /// Mark the operation of `ticket` started: the worker accepted it.
  func markStarted(_ ticket: UInt64) {
    withTable { table in
      if let name = table.number(of: ticket) { table.markStarted(name) }
    }
  }

  func insert(_ entry: EndpointRingEntry, ticket: UInt64) {
    while true {
      let inserted = withTable { $0.insert(entry, ticket: ticket) != nil }
      if inserted { return }
      grow()
    }
  }

  func remove(_ ticket: UInt64) -> EndpointRingEntry? {
    withTable { table in
      guard let name = table.number(of: ticket) else { return nil }
      return table.remove(name)
    }
  }

  /// The tickets and operations outstanding on `port`, for its closing.
  func entries(ofPort port: UInt64) -> [(ticket: UInt64, entry: EndpointRingEntry)] {
    withTable { table in
      var out: [(ticket: UInt64, entry: EndpointRingEntry)] = []
      var name = table.firstOfPort(port)
      while let current = name {
        if let entry = table.entry(current), let ticket = table.ticket(of: current) {
          out.append((ticket, entry))
        }
        name = table.nextInPortChain(current)
      }
      return out
    }
  }
}

/// The call context an operation taken from a ring is carried out with: the
/// kernel's own, except that the operation's completion target is its
/// ticket and its completion finishes the reservation a ring turn made.
final class EndpointRingCallContext<Base: EndpointRingContext>: EndpointCallContext {
  let base: Base
  let operations: EndpointRingOperations
  init(base: Base, operations: EndpointRingOperations) {
    self.base = base
    self.operations = operations
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult { base.pinCaller(visit) }
  func callerEntitlements() -> UInt64 { base.callerEntitlements() }
  func callerApplication() -> UInt64 { base.callerApplication() }
  func callerIsBackground() -> Bool { base.callerIsBackground() }
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? { base.copyIn(address: address, bytes: bytes) }
  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool { base.copyOut(address: address, bytes: bytes) }
  func copyOutSlice(address: UInt64, bytes: ArraySlice<UInt8>) -> Bool {
    base.copyOutSlice(address: address, bytes: bytes)
  }
  func copyOutPacket(address: UInt64, bytes: PacketBytes) -> Bool {
    base.copyOutPacket(address: address, bytes: bytes)
  }
  func checksumIn(address: UInt64, bytes: Int) -> UInt32? {
    base.checksumIn(address: address, bytes: bytes)
  }
  func checksumIn(spans: [(address: UInt64, length: Int)]) -> UInt32? {
    base.checksumIn(spans: spans)
  }
  var canPinContiguousTransmit: Bool { base.canPinContiguousTransmit }
  var canPinTransmit: Bool { base.canPinTransmit }
  func pinContiguousTransmit(
    header: [UInt8], payloadAddress: UInt64, payloadBytes: Int
  ) -> TransmitScatterPin? {
    base.pinContiguousTransmit(
      header: header, payloadAddress: payloadAddress, payloadBytes: payloadBytes)
  }
  func pinTransmit(header: [UInt8], spans: [(address: UInt64, length: Int)]) -> TransmitScatterPin? {
    base.pinTransmit(header: header, spans: spans)
  }
  func pinTransmitPacket(
    header: PacketBytes, spans: [(address: UInt64, length: Int)]
  ) -> TransmitScatterPin? {
    base.pinTransmitPacket(header: header, spans: spans)
  }
  func releaseTransmit(pin: UInt64) { base.releaseTransmit(pin: pin) }
  var worker: NetWorker { base.worker }
  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    base.mintEndpoint(rights: rights)
  }
  func retire(_ object: UnsafePointer<ObjectHeader>) { base.retire(object) }

  /// `port` is the ticket the operation was carried out under.
  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    var packet = PortPacket()
    packet.error = UInt32(truncatingIfNeeded: error)
    packet.subsystem = packet.error == 0 ? 0 : UInt16(truncatingIfNeeded: error >> 32)
    packet.result0 = result0
    packet.result1 = result1
    packet.aux = aux
    finish(ticket: port, packet)
  }

  /// End the operation of `ticket` with `packet`, or as Cancelled when it
  /// was cancelled meanwhile: the port decides which, under its lock.
  func finish(ticket: UInt64, _ packet: PortPacket) {
    guard let entry = operations.remove(ticket) else { return }
    let now = base.ringNow()
    var woken = 0
    base.withLockedRingPort(entry.port) { queue in
      woken = queue.finish(entry.operation, at: now) { packet }
    }
    if woken != 0 { base.wakeRingPort(entry.port, count: woken) }
  }
}

/// The network stack's half of a port's submission ring (Tarwin §21.2,
/// §10.5): `Endpoint.connect`, `accept`, `send`, `receive`, `sendTo`,
/// `receiveFrom`, `sendMany` and `receiveMany` as ring records. A record's
/// operands are the call's arguments without its last two, the port and the
/// key: the port is the ring's own and the key is the record's.
///
/// A turn holds the submitter's handle table and the port, and an endpoint
/// operation reads user memory, which may sleep. So the turn (`submitCall`)
/// only reserves the operation's completion in the ring's port and parks
/// the operation with it (`CompletionPort.deferWork`). Whoever drains the
/// port's parked work after the turn, in the submitting process and with no
/// lock held, gives each piece whose kind is `endpointCompletionKind` to
/// `carryOut`, which runs the call's own code (`EndpointSyncCalls`): the
/// handle, its type and right, the entitlement, the buffers and every
/// refusal are those of the system call, and a refusal the call would
/// return is the operation's completion. `cancel` is the port's
/// `scheduleCancel` for these operations and `portClosed` its closing.
public struct EndpointRingCalls<Context: EndpointRingContext>: PortRingAsyncCallBackend {
  public let context: Context
  public let operations: EndpointRingOperations

  public init(context: Context, operations: EndpointRingOperations) {
    self.context = context
    self.operations = operations
  }

  /// The number of operands a ring record of `call` carries, nil for a call
  /// this backend does not carry.
  public static func operandCount(of call: UInt64) -> Int? {
    switch call {
    case TarwinCall.endpointConnect, TarwinCall.endpointAccept: return 2
    case TarwinCall.endpointSend, TarwinCall.endpointReceive: return 4
    case TarwinCall.endpointSendTo, TarwinCall.endpointReceiveFrom: return 5
    case TarwinCall.endpointSendMany, TarwinCall.endpointReceiveMany: return 4
    default: return nil
    }
  }

  /// Whether a ring record of `call` is this backend's.
  public static func carries(_ call: UInt64) -> Bool { operandCount(of: call) != nil }

  public mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    guard Self.carries(call.call) else { return .unsupported(call.call) }
    let kind = endpointCompletionKind
    // No object is named by handle zero; every other refusal is the call's.
    guard call.operand0 != 0 else { return RingCallOutcome(kind: kind, outcome: .failure(2)) }
    let ticket = operations.nextTicket &+ 1
    // A port delivers the completions reserved for one object in the order
    // they were reserved. An endpoint's operations complete in the order
    // they complete (Tarwin §10.5 rule 3): a receive that waits for the
    // peer must not hold back the completion of a later send on the same
    // endpoint. So each operation is its own ordering source; the worker
    // already completes the sends of one stream, and its receives, in the
    // order they were submitted. The high bit keeps the source apart from
    // the koids and handle names other backends order by.
    guard ticket != 0, ticket < 1 << 63,
      let operation = queue.reserve(
        object: ticket | 1 << 63, key: call.key, kind: kind,
        owner: OperationHandle(process: process, name: call.operand0), attachment: ticket)
    else { return RingCallOutcome(kind: kind, outcome: .capacity) }
    operations.nextTicket = ticket
    guard queue.deferWork(operation, operands: (ticket, 0, 0)) else {
      // The port refuses work for a reservation it has just made only when
      // it is no longer a port; the operation ends rather than waiting for a
      // drain that would never find it.
      var packet = PortPacket()
      packet.error = 23
      packet.subsystem = 6
      let woken = queue.finish(operation, at: now) { packet }
      if woken != 0 { context.wakeRingPort(port, count: woken) }
      return RingCallOutcome(kind: kind, outcome: .submitted)
    }
    operations.insert(
      EndpointRingEntry(
        port: port, operation: operation, call: call.call, key: call.key,
        operand0: call.operand0, operand1: call.operand1, operand2: call.operand2,
        operand3: call.operand3, operand4: call.operand4, started: false),
      ticket: ticket)
    return RingCallOutcome(kind: kind, outcome: .submitted)
  }

  /// Carry out one piece of parked work the drain of `port` took
  /// (`CompletionPort.takeDeferred`), whose operation has the kind
  /// `endpointCompletionKind`. The caller is the submitting process, holds
  /// no lock and is serialized with the worker. Work that was cancelled
  /// while parked is not carried out and completes as Cancelled.
  public func carryOut(_ work: PortDeferredWork, port: UInt64) {
    let ticket = work.operands.0
    guard let entry = operations.entry(ticket: ticket), entry.port == port,
      entry.operation == work.operation, !entry.started
    else { return }
    // A cancellation may have come between the drain taking this work and
    // now, when `cancel` could not yet find anything to withdraw: the port
    // knows, and an operation it no longer holds live is never carried out.
    var live = !work.cancelled
    var woken = 0
    context.withLockedRingPort(port) { queue in
      live = live && queue.isLive(entry.operation)
      if !live { woken = queue.finishCancellation(entry.operation, at: context.ringNow()) ?? 0 }
    }
    guard live else {
      _ = operations.remove(ticket)
      if woken != 0 { context.wakeRingPort(port, count: woken) }
      return
    }
    operations.markStarted(ticket)
    let ring = EndpointRingCallContext(base: context, operations: operations)
    let count = Self.operandCount(of: entry.call) ?? 0
    let operands = [
      entry.operands.0, entry.operands.1, entry.operands.2, entry.operands.3, entry.operands.4,
    ]
    let words = Array(operands.prefix(count)) + [ticket, entry.key]
    var provider = EndpointSyncCalls(ring)
    let result = words.withUnsafeBufferPointer { provider.invoke(number: entry.call, words: $0) }
    guard result.status != 0 else { return }
    // The call refused: nothing was submitted, and the refusal is the
    // completion.
    var packet = PortPacket()
    packet.error = result.code
    packet.subsystem = result.subsystem
    packet.detail = result.detail
    ring.finish(ticket: ticket, packet)
  }

  /// The port asks for `operation` to stop (`Port.cancel` on its key, or
  /// the handle name it was submitted through was closed, replaced or
  /// transferred). An operation still parked is finished by the drain that
  /// takes it; one the worker holds is withdrawn from the worker, which
  /// stops using its buffers before the port reports Cancelled.
  public func cancel(port: UInt64, operation: PortOperation) {
    let ticket = operation.attachment
    guard let entry = operations.entry(ticket: ticket), entry.port == port,
      entry.operation == operation, entry.started
    else { return }
    _ = context.worker.cancelOperations(port: ticket, key: entry.key)
  }

  /// The port `port` is closed: its operations are withdrawn from the
  /// worker and forgotten. Nothing is posted to a closed port.
  public func portClosed(_ port: UInt64) {
    for (ticket, entry) in operations.entries(ofPort: port) {
      if entry.started { _ = context.worker.cancelOperations(port: ticket, key: entry.key) }
      _ = operations.remove(ticket)
    }
  }
}
