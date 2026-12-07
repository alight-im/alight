import TarwinBlockWire
import TarwinIPC
import TarwinIoCompletion

/// Completion kind of a block operation reservation on a completion port.
///
/// The kind is ABI evidence shared by asynchronous kernel-mediated I/O
/// completions. It is useful as a consistency check after a machine has
/// already routed a cancellation report to a block device, but it is not
/// routing authority by itself: other asynchronous backends may use the same
/// completion kind for operations on their own objects.
public let blockPortCompletionKind: UInt32 = 3

/// Compatibility name for the unified fixed pending-operation slot.
/// `BlockSlot` lives with the scheduler because scheduling and completion
/// binding are one lifecycle; existing driver composition uses this name.
public typealias BlockPortSlot = BlockSlot

/// A block operation's place on its client's completion port. The port
/// operation is reserved with the block operation's ID as its attachment, so
/// the port's cancellation callback names the slot directly.
struct BlockReservation: ~Copyable {
  private let port: UInt64, token: PortOperation
  init?<P: IoPorts & ~Copyable>(
    port: UInt64, object: UInt64, key: UInt64, owner: OperationHandle?, operation: UInt64,
    ports: inout P
  ) {
    guard port != 0, ports.retainPort(port) else { return nil }
    var token: PortOperation?
    ports.withLockedPort(port) {
      token = $0.reserve(
        object: object, key: key, kind: blockPortCompletionKind, owner: owner,
        attachment: operation)
    }
    guard let token else {
      ports.releasePort(port)
      return nil
    }
    self.port = port
    self.token = token
  }
  func matches(port: UInt64, operation: PortOperation) -> Bool {
    self.port == port && token == operation
  }
  /// Consume exactly once, only after the backend's last buffer access.
  /// The result closure is not run for a cancelled operation or closed port.
  consuming func finish<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, result: () -> PortPacket
  ) {
    var wake = 0
    ports.withLockedPort(port) { wake = $0.finish(token, at: now, result: result) }
    if wake != 0 { ports.wakePort(port, count: wake) }
    ports.releasePort(port)
  }
}

/// The outcome of releasing the oldest terminal port-backed operation.
/// `retry` names the same operation that must be retired again later; no
/// pin, terminal status or port credit was dropped.
public enum BlockTerminalRelease: Equatable {
  case empty
  case released(UInt64)
  case retry(UInt64)
}

/// One serialized scheduler per device, shared by clients of distinct ports.
/// The caller owns the initialized binding slab until removal and the last
/// release. No pointer to a caller's buffer or port crosses the driver ABI.
public struct PortBlockQueue: ~Copyable {
  private var requests: BlockQueue
  private let slots: UnsafeMutableBufferPointer<BlockPortSlot>, blockBytes: UInt32
  private var stopped = false
  public var epoch: UInt64 { requests.epoch }

  /// Whether any operation still occupies the fixed pending slab: scheduled
  /// work, or terminal work whose pins and completion-port credit have not
  /// yet been released. This is constant-time lifecycle evidence for device
  /// removal and teardown, never a scan of the slab.
  public var hasUnresolvedOperations: Bool {
    requests.count != 0 || requests.firstTerminal >= 0
  }

  /// Whether at least one operation is waiting only for buffer retirement
  /// and completion-port release. The device may have no scheduled work left;
  /// terminal port state is still unresolved operation state.
  public var hasTerminalOperations: Bool { requests.firstTerminal >= 0 }
  public init?(
    limits: BlockLimits, queueCount: UInt32, depth: UInt32,
    slots: UnsafeMutableBufferPointer<BlockPortSlot>
  ) {
    guard queueCount > 0, depth > 0, !slots.isEmpty,
      BlockQueue.indexable(slots: slots.count, queueCount: queueCount)
    else { return nil }
    for index in 0..<slots.count where slots[index].id != 0 { return nil }
    self.slots = slots
    self.blockBytes = limits.blockBytes
    // The guards above prove the scheduler contract; the verified entry point
    // avoids re-checking it through an optional inside this move-only initializer.
    requests = BlockQueue(
      verifiedLimits: limits, queueCount: queueCount, pendingLimit: slots.count,
      depth: depth, slots: slots)
  }
  /// Submit one client operation and reserve its completion before the
  /// scheduler can expose it to the driver. `owner` is the operation-handle
  /// identity through which the client submitted the work when one exists;
  /// keeping it in the port reservation lets handle teardown cancellation
  /// reach this block operation rather than only cancellation by key.
  public mutating func submit<P: IoPorts & ~Copyable>(
    _ c: BlockCommand, object: UInt64, key: UInt64, owner: OperationHandle? = nil,
    port: UInt64, ports: inout P
  ) -> UInt64 {
    guard requests.accepts(c), let i = requests.vacant else { return 0 }
    let data = c.op == .read || c.op == .write || c.op == .fua || c.op == .atomic
    let (n, overflow) = (data ? c.blocks : 0).multipliedReportingOverflow(by: UInt64(blockBytes))
    guard !overflow else { return 0 }
    let id = requests.enqueueAccepted(c, at: i)
    guard id != 0 else { return 0 }
    guard
      let reservation = BlockReservation(
        port: port, object: object, key: key, owner: owner, operation: id, ports: &ports)
    else {
      // The request was never exposed to the driver. Remove the scheduler
      // state before resetting the unified slot; dropping a reservation is
      // not a completion path and must not leak a port credit.
      requests.vacate(at: i)
      return 0
    }
    slots[i].reservation = consume reservation
    slots[i].bytes = n
    return id
  }
  public mutating func publish(
    queue: UInt32, payload: (UInt64, UInt64) -> BlockPayload?, ring: inout RingEndpoint,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockPublish {
    guard !stopped else { return .idle }
    return requests.publish(queue: queue, payload: payload, ring: &ring, events: events)
  }
  /// Snapshot the driver's reply once. Never drop a validated completion if
  /// invalidating mappings or releasing buffer pins later has to retry.
  public mutating func receive(
    queue: UInt32, record: borrowing RingRecord, events: (BlockEvent) -> Void = { _ in }
  ) -> UInt64? {
    guard let r = BlockCompletion(record: record) else { return nil }
    guard r.epoch == epoch, r.queue == queue,
      let at = requests.index(of: r.id), slots[at].terminal == nil,
      let t = requests.lookup(r.id), t.state == .issued, t.command.queue == queue
    else { return nil }
    let i = at
    requests.accountCompletion(at: at)
    // The device has finished the operation even though its pins, terminal
    // status and port credit still belong to this slot until `release`.
    // Leaving it scheduled would keep a hardware lane occupied and keep
    // later overlapping work ordered behind a request no longer in flight.
    requests.finishTerminal(at: i, status: r.status)
    events(.completion(t, queue: queue, epoch: r.epoch, status: r.status))
    return r.id
  }

  /// A cancellation worker (not the port lock callback) identifies the
  /// private reservation. Issued I/O must still complete or be drained.
  public mutating func cancel(port: UInt64, operation: PortOperation) -> UInt64? {
    // The token carries the block operation it was reserved for, so the slot
    // is found through the ID index; the whole token is then compared, which
    // rejects a token left over from an operation whose ID no longer resolves.
    guard let i = requests.index(of: operation.attachment),
      slots[i].reservation?.matches(port: port, operation: operation) == true
    else { return nil }
    let id = slots[i].id
    slots[i].cancelling = true
    if requests.lookup(id)?.state == .pending {
      requests.finishTerminal(at: i, status: .ok)
    }
    return id
  }

  /// retireBuffers synchronously removes driver DMA access and releases
  /// the backend's last buffer reference. False quarantines pins and credit.
  public mutating func release<P: IoPorts & ~Copyable>(
    id: UInt64, at now: UInt64, ports: inout P, retireBuffers: (UInt64) -> Bool
  ) -> Bool {
    guard let at = requests.index(of: id),
      let status = slots[at].terminal,
      retireBuffers(id), let reservation = slots[at].reservation.take()
    else { return false }
    let bytes = slots[at].bytes
    requests.vacate(at: at)
    reservation.finish(at: now, ports: &ports) {
      var packet = PortPacket()
      switch status {
      case .ok: packet.result0 = bytes
      case .media:
        packet.error = 90
        packet.subsystem = 5
      case .unsupported:
        packet.error = 10
        packet.subsystem = 5
      case .removed:
        packet.error = 70
        packet.subsystem = 5
      }
      return packet
    }
    return true
  }

  /// Release the oldest operation whose device work is terminal. This is
  /// the drain a removal or end-of-queue path uses when it no longer has a
  /// driver completion from which to learn each ID: the queue keeps terminal
  /// slots linked in the order they became terminal, so one release costs the
  /// retirement and port completion of that one operation, never a slab scan.
  /// A failed buffer retirement leaves the same operation oldest for retry.
  public mutating func releaseTerminal<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, retireBuffers: (UInt64) -> Bool
  ) -> BlockTerminalRelease {
    guard requests.firstTerminal >= 0 else { return .empty }
    let at = Int(requests.firstTerminal)
    let id = slots[at].id
    guard id != 0 else { return .empty }
    if release(id: id, at: now, ports: &ports, retireBuffers: retireBuffers) {
      return .released(id)
    }
    return .retry(id)
  }

  public mutating func stop() { stopped = true }

  /// Hold new publications from stop through drain. Only outstanding live
  /// work is replayed; old-epoch rings and terminal/cancelled work are not.
  public mutating func recover(removed: Bool, drainOldBackend: () -> Bool) -> Bool {
    guard stopped, !requests.offline, drainOldBackend() else { return false }
    // Visit scheduled operations through the acceptance-order index, never
    // the whole slab: empty capacity and operations whose terminal slots are
    // already waiting only for buffer retirement do not make restart cost
    // grow with unrelated device state.
    var at = requests.oldest
    while at >= 0 {
      let i = Int(at)
      let following = slots[i].after
      if slots[i].terminal == nil && (removed || slots[i].cancelling) {
        requests.finishTerminal(at: i, status: removed ? .removed : .ok)
      }
      at = following
    }
    if removed {
      requests.removeDevice { _ in }
      return true
    }
    guard requests.restart() else { return false }
    stopped = false
    return true
  }
}
