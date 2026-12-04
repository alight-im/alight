import TarwinBlockWire
import VirtioGuest

/// One hardware queue's replay owner inside a multi-queue block service. A
/// class box is only storage indirection: the enclosing multi-queue value is
/// move-only, so the per-queue owners still have exactly one owner.
private final class VirtioBlockReplayLane {
  var owner: VirtioBlockReplayQueue

  init?(count: Int) {
    guard let owner = VirtioBlockReplayQueue(count: count) else { return nil }
    self.owner = owner
  }
}

/// The virtio-blk service's multi-queue composition. It owns one
/// `VirtioBlockReplayQueue` per chosen hardware queue and the establishment
/// evidence of `BlockMultiQueue`: a request may be submitted only on the
/// queue named by its kernel ring record, only after that queue was part of
/// the validated plan, completely established and enabled.
///
/// Ordering is exact where virtio can prove it. Each hardware queue replays
/// its own live requests in original publication order. Replacement replay is
/// one deterministic pass from queue zero upward, and no new request is
/// admitted on any queue while replay work remains anywhere. The block layer
/// remains the owner of cross-queue overlap ordering because it assigns
/// requests to hardware queues; this composition neither reorders within a
/// queue nor invents a cross-queue order the device never provided.
public struct VirtioBlockMultiQueue: ~Copyable {
  public private(set) var plan: BlockMultiQueue
  private var lanes: [VirtioBlockReplayLane]
  /// Malformed device or ring evidence in any queue closes the whole device
  /// composition: the queues share one device epoch and one reset boundary.
  public private(set) var broken = false

  /// Build the per-queue owners. `queueSizes` is the validated transport
  /// queue size of each chosen queue in queue order; the sizes may differ
  /// because virtio exposes queue size per virtqueue. Nothing is enabled by
  /// construction: transport establishment still has to be recorded through
  /// `established(queue:)`.
  public init?(exposed: UInt32, chosen: UInt32, queueSizes: [Int]) {
    guard let plan = BlockMultiQueue(exposed: exposed, chosen: chosen),
      queueSizes.count == Int(chosen)
    else { return nil }
    var lanes: [VirtioBlockReplayLane] = []
    lanes.reserveCapacity(queueSizes.count)
    for size in queueSizes {
      guard let lane = VirtioBlockReplayLane(count: size) else { return nil }
      lanes.append(lane)
    }
    self.plan = plan
    self.lanes = lanes
  }

  /// Build equal-sized queues, the common virtio-blk composition.
  public init?(exposed: UInt32, chosen: UInt32, queueSize: Int) {
    guard BlockMultiQueue(exposed: exposed, chosen: chosen) != nil else { return nil }
    self.init(exposed: exposed, chosen: chosen, queueSizes: [Int](repeating: queueSize, count: Int(chosen)))
  }

  /// Build from the generation-consistent configuration snapshot.
  public init?(configuration: BlockConfiguration, chosen: UInt32, queueSizes: [Int]) {
    self.init(exposed: configuration.queueCount, chosen: chosen, queueSizes: queueSizes)
  }

  private func lane(_ queue: UInt32) -> VirtioBlockReplayLane? {
    queue < UInt32(lanes.count) ? lanes[Int(queue)] : nil
  }

  private var replayPending: Bool {
    lanes.contains { $0.owner.pendingReplayCount != 0 }
  }

  /// Record one queue's transport establishment. See `BlockMultiQueue`.
  @discardableResult
  public mutating func established(queue: UInt32) -> Bool {
    !broken && plan.established(queue: queue)
  }

  /// Permit submissions after every chosen queue has been established.
  @discardableResult
  public mutating func enable() -> Bool {
    !broken && plan.enable()
  }

  public func queueOpen(_ queue: UInt32) -> Bool { !broken && plan.queueOpen(queue) }

  /// Live requests of one chosen queue, nil for a queue outside the plan.
  public func liveCount(queue: UInt32) -> Int? {
    lane(queue)?.owner.liveCount
  }

  /// Replay work of one chosen queue, nil for a queue outside the plan.
  public func pendingReplayCount(queue: UInt32) -> Int? {
    lane(queue)?.owner.pendingReplayCount
  }

  /// Publish one validated request on its own hardware queue. A record for
  /// another queue, an unopened queue, duplicate cookie or full ring is
  /// refused. While any queue still has replay work, every queue refuses new
  /// work so replacement publication cannot be overtaken by younger work.
  @discardableResult
  public mutating func submit(
    queue: UInt32, _ request: PendingBlockIo,
    storeHeader: (UInt64, UInt32, UInt64) -> Void,
    storeRange: (UInt64, UInt64, UInt32, UInt32) -> Void,
    setStatus: (UInt64, UInt8) -> Void,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (Int, UInt16) -> Void,
    releaseAvailable: (UInt16) -> Void
  ) -> Bool {
    guard !broken, !replayPending, plan.queueOpen(queue), request.queue == queue,
      let lane = lane(queue)
    else { return false }
    let result = lane.owner.submit(
      request,
      storeHeader: storeHeader, storeRange: storeRange, setStatus: setStatus,
      descriptor: descriptor, putAvailable: putAvailable, releaseAvailable: releaseAvailable)
    if lane.owner.broken { broken = true }
    return result && !broken
  }

  /// Consume one used-ring entry of a chosen queue. Malformed evidence in
  /// that queue breaks the whole device composition, not just the lane.
  public mutating func poll(
    queue: UInt32,
    acquire: () -> UInt16, head: (Int) -> UInt32, written: (Int) -> UInt32,
    readStatus: (UInt64) -> UInt8
  ) -> BlockCompletion? {
    guard !broken, plan.queueOpen(queue), let lane = lane(queue) else { return nil }
    let completion = lane.owner.poll(
      acquire: acquire, head: head, written: written, readStatus: readStatus)
    if lane.owner.broken {
      broken = true
      return nil
    }
    return completion
  }

  /// Remove one exact completion after a service integration consumed the
  /// split ring itself. Unknown and stale cookies remain non-completions.
  public mutating func complete(
    queue: UInt32, cookie: UInt64, status: UInt8, written: UInt32
  ) -> BlockCompletion? {
    guard !broken, plan.queueOpen(queue), let lane = lane(queue) else { return nil }
    return lane.owner.complete(cookie: cookie, status: status, written: written)
  }

  /// Retire every old-epoch queue after the device has been reset and
  /// synchronously drained. Either every queue preserves its exact live
  /// publication order and the plan requires re-establishment, or the whole
  /// composition is broken; a partial restart is never admitted.
  @discardableResult
  public mutating func retireForRestart() -> Bool {
    guard !broken else { return false }
    for lane in lanes {
      guard lane.owner.retireForRestart() else {
        broken = true
        return false
      }
    }
    plan.retireForRestart()
    return true
  }

  /// Replay one queue on its replacement ring. Lower-numbered queues must
  /// already have drained their replay frontier, preserving the service's
  /// deterministic queue-order replacement pass; a failed publication is
  /// resumable because the lane itself advances only after success.
  @discardableResult
  public mutating func replay(
    queue: UInt32,
    storeHeader: (UInt64, UInt32, UInt64) -> Void,
    storeRange: (UInt64, UInt64, UInt32, UInt32) -> Void,
    setStatus: (UInt64, UInt8) -> Void,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (Int, UInt16) -> Void,
    releaseAvailable: (UInt16) -> Void
  ) -> Bool {
    guard !broken, plan.queueOpen(queue), let lane = lane(queue) else { return false }
    for lower in 0..<Int(queue) where lanes[lower].owner.pendingReplayCount != 0 {
      return false
    }
    let result = lane.owner.replay(
      storeHeader: storeHeader, storeRange: storeRange, setStatus: setStatus,
      descriptor: descriptor, putAvailable: putAvailable, releaseAvailable: releaseAvailable)
    if lane.owner.broken { broken = true }
    return result && !broken
  }

  /// Replay every chosen queue in queue order. The callbacks receive the
  /// hardware queue number as their first argument so the integration can
  /// write the correct replacement ring's memory and doorbell.
  @discardableResult
  public mutating func replayAll(
    storeHeader: (UInt32, UInt64, UInt32, UInt64) -> Void,
    storeRange: (UInt32, UInt64, UInt64, UInt32, UInt32) -> Void,
    setStatus: (UInt32, UInt64, UInt8) -> Void,
    descriptor: (UInt32, Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (UInt32, Int, UInt16) -> Void,
    releaseAvailable: (UInt32, UInt16) -> Void
  ) -> Bool {
    guard !broken, plan.enabled else { return false }
    for index in lanes.indices {
      let queue = UInt32(index)
      guard replay(
        queue: queue,
        storeHeader: { storeHeader(queue, $0, $1, $2) },
        storeRange: { storeRange(queue, $0, $1, $2, $3) },
        setStatus: { setStatus(queue, $0, $1) },
        descriptor: { descriptor(queue, $0, $1, $2, $3, $4) },
        putAvailable: { putAvailable(queue, $0, $1) },
        releaseAvailable: { releaseAvailable(queue, $0) })
      else { return false }
    }
    return true
  }
}
