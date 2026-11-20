import TarwinBlockWire
import TarwinIPC
import TarwinIoCompletion

/// Compatibility name for the unified fixed pending-operation slot.
/// `BlockSlot` lives with the scheduler because scheduling and completion
/// binding are one lifecycle; existing driver composition uses this name.
public typealias BlockPortSlot = BlockSlot

/// One serialized scheduler per device, shared by clients of distinct ports.
/// The caller owns the initialized binding slab until removal and the last
/// release. No pointer to a caller's buffer or port crosses the driver ABI.
public struct PortBlockQueue: ~Copyable {
  private var requests: BlockQueue
  private let slots: UnsafeMutableBufferPointer<BlockPortSlot>, blockBytes: UInt32
  private var stopped = false
  public var epoch: UInt64 { requests.epoch }
  public init?(
    limits: BlockLimits, queueCount: UInt32, depth: UInt32,
    slots: UnsafeMutableBufferPointer<BlockPortSlot>
  ) {
    guard queueCount > 0, depth > 0, !slots.isEmpty else { return nil }
    for index in 0..<slots.count where slots[index].id != 0 { return nil }
    self.slots = slots
    self.blockBytes = limits.blockBytes
    // The guards above prove the scheduler contract; the verified entry point
    // avoids re-checking it through an optional inside this move-only initializer.
    requests = BlockQueue(
      verifiedLimits: limits, queueCount: queueCount, pendingLimit: slots.count,
      depth: depth, slots: slots)
  }
  public mutating func submit<P: IoPorts & ~Copyable>(
    _ c: BlockCommand, object: UInt64, key: UInt64,
    port: UInt64, ports: inout P
  ) -> UInt64 {
    var empty = -1
    if requests.accepts(c) {
      for index in 0..<slots.count where slots[index].id == 0 {
        empty = index
        break
      }
    }
    guard empty >= 0 else { return 0 }
    let i = empty
    let data = c.op == .read || c.op == .write || c.op == .fua || c.op == .atomic
    let (n, overflow) = (data ? c.blocks : 0).multipliedReportingOverflow(by: UInt64(blockBytes))
    guard !overflow else { return 0 }
    let id = requests.enqueueAccepted(c, at: i)
    guard id != 0 else { return 0 }
    guard let reservation = IoReservation(port: port, object: object, key: key, kind: 3, ports: &ports)
    else {
      // The request was never exposed to the driver. Remove the scheduler
      // state before resetting the unified slot; dropping a reservation is
      // not a completion path and must not leak a port credit.
      requests.forget(id)
      slots[i] = BlockPortSlot()
      return 0
    }
    slots[i].reservation = consume reservation
    slots[i].bytes = n
    return id
  }
  public mutating func publish(
    queue: UInt32, payload: (UInt64, UInt64) -> BlockPayload?, ring: inout RingEndpoint
  ) -> BlockPublish {
    guard !stopped else { return .idle }
    return requests.publish(queue: queue, payload: payload, ring: &ring)
  }
  /// Snapshot the driver's reply once. Never drop a validated completion if
  /// invalidating mappings or releasing buffer pins later has to retry.
  public mutating func receive(queue: UInt32, record: borrowing RingRecord) -> UInt64? {
    guard let r = BlockCompletion(record: record) else { return nil }
    var at = -1
    for index in 0..<slots.count where slots[index].id == r.id {
      at = index
      break
    }
    guard r.epoch == epoch, r.queue == queue,
      at >= 0, slots[at].terminal == nil,
      let t = requests.lookup(r.id), t.state == .issued, t.command.queue == queue
    else { return nil }
    let i = at
    requests.accountCompletion(t)
    slots[i].terminal = r.status
    return r.id
  }

  /// A cancellation worker (not the port lock callback) identifies the
  /// private reservation. Issued I/O must still complete or be drained.
  public mutating func cancel(port: UInt64, operation: PortOperation) -> UInt64? {
    var matching = -1
    for index in 0..<slots.count {
      if slots[index].reservation?.matches(port: port, operation: operation) == true {
        matching = index
        break
      }
    }
    guard matching >= 0 else { return nil }
    let i = matching
    let id = slots[i].id
    slots[i].cancelling = true
    if requests.lookup(id)?.state == .pending {
      requests.forget(id)
      if slots[i].terminal == nil { slots[i].terminal = .ok }
    }
    return id
  }

  /// retireBuffers synchronously removes driver DMA access and releases
  /// the backend's last buffer reference. False quarantines pins and credit.
  public mutating func release<P: IoPorts & ~Copyable>(
    id: UInt64, at now: UInt64, ports: inout P, retireBuffers: (UInt64) -> Bool
  ) -> Bool {
    var at = -1
    for index in 0..<slots.count where slots[index].id == id {
      at = index
      break
    }
    guard id != 0, at >= 0,
      let status = slots[at].terminal,
      retireBuffers(id), let reservation = slots[at].reservation.take()
    else { return false }
    let bytes = slots[at].bytes
    requests.forget(id)
    slots[at] = BlockPortSlot()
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

  public mutating func stop() { stopped = true }

  /// Hold new publications from stop through drain. Only outstanding live
  /// work is replayed; old-epoch rings and terminal/cancelled work are not.
  public mutating func recover(removed: Bool, drainOldBackend: () -> Bool) -> Bool {
    guard stopped, !requests.offline, drainOldBackend() else { return false }
    for i in 0..<slots.count where slots[i].id != 0 {
      if slots[i].terminal == nil && (removed || slots[i].cancelling) {
        slots[i].terminal = removed ? .removed : .ok
      }
      if slots[i].terminal != nil { requests.forget(slots[i].id) }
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
