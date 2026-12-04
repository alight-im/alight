import TarwinNetWire
import VirtioGuest

/// Kernel-transparent restart state for one virtio-net hardware queue
/// (Tarwin.md section 19.6). This owner deliberately does **not** replay
/// frames already published to the old device. Tarwin's network interface
/// keeps not-yet-published transmit work inside the kernel queue, completes
/// already published transmit work as in-flight loss after the old domain is
/// drained (TCP and ordinary network recovery handle that loss), reclaims
/// receive postings, and resumes both directions under a newer epoch.
/// Replaying those old driver submissions would reuse pins whose ownership
/// the network stack has already recovered.
///
/// The driver-side owner's job is narrower and mandatory: bind submissions
/// and completions to one direction and epoch, preserve exact publication
/// order as drain evidence, fail closed on malformed device evidence, and
/// replace the ring only after the kernel/network recovery path has consumed
/// that inventory. The owner is serialized by its caller.
public struct VirtioNetRestartQueue: ~Copyable {
  public private(set) var queue = SplitQueue()
  public let direction: NetDirection
  public private(set) var epoch: UInt64
  private var live: [UInt64: PendingNetFrame] = [:]
  private var stopping = false
  private var reconciledOrder: [UInt64]?
  public private(set) var broken = false

  public init?(count: Int, direction: NetDirection, epoch: UInt64) {
    guard epoch != 0, queue.initialize(count) else { return nil }
    self.direction = direction
    self.epoch = epoch
  }

  /// Publish one validated frame or receive posting for the current driver
  /// epoch. A live cookie is exact request identity; duplicate publication
  /// is refused rather than making restart inventory ambiguous. Once restart
  /// begins, no late old-epoch submission can enter the ring.
  @discardableResult
  public mutating func submit(
    _ frame: PendingNetFrame, maximumFrame: UInt32,
    writeHeader: (UInt64, [UInt8]) -> Void,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (Int, UInt16) -> Void, releaseAvailable: (UInt16) -> Void
  ) -> Bool {
    guard !broken, !stopping, frame.request.direction == direction,
      frame.request.epoch == epoch, live[frame.request.id] == nil
    else { return false }
    guard submitFrame(
      &queue, frame.request.id, frame.packet, direction == .receive, maximumFrame,
      writeHeader, descriptor, putAvailable, releaseAvailable)
    else { return false }
    live[frame.request.id] = frame
    return true
  }

  /// Consume one used-ring entry and turn it into the exact logical network
  /// completion. The ring owns descriptor retirement; this owner removes the
  /// frame only after its virtio report is valid, so a protocol violation
  /// cannot make its DMA pin or restart inventory disappear. Receive flags
  /// and the GSO byte come from the exact pinned virtio header for that
  /// completion. The callback returns the modern base header directly; the hot
  /// completion path does not allocate a header copy.
  @discardableResult
  public mutating func poll(
    acquire: () -> UInt16, head: (Int) -> UInt32, written: (Int) -> UInt32,
    readHeader: (UInt64) -> NetReceiveHeader?,
    readFrameByte: ((UInt64) -> UInt8?)? = nil
  ) -> NetFrameDone? {
    guard !broken else { return nil }
    switch queue.consume(acquire, head, written) {
    case .empty:
      return nil
    case .broken:
      broken = true
      return nil
    case .completed(let used):
      guard let frame = live[used.cookie] else {
        broken = true
        return nil
      }
      let completion: NetFrameDone?
      if direction == .receive {
        guard let header = readHeader(frame.packet.header) else {
          broken = true
          return nil
        }
        let frameByteAt: ((Int) -> UInt8?)? = readFrameByte.map { read in
          { offset in
            guard offset >= 0, UInt64(offset) <= UInt64.max - frame.packet.frame else { return nil }
            return read(frame.packet.frame + UInt64(offset))
          }
        }
        completion = frame.complete(
          cookie: used.cookie, written: used.written, receiveHeader: header,
          receiveFrameByteAt: frameByteAt)
      } else {
        completion = frame.complete(cookie: used.cookie, written: used.written, flags: 0, gso: 0)
      }
      guard let completion
      else {
        broken = true
        return nil
      }
      live.removeValue(forKey: used.cookie)
      return completion
    }
  }

  /// Remove one exact completion after its virtio report has been accepted
  /// and its DMA retirement has succeeded. This entry point is for service
  /// integrations that consume the split ring themselves; `poll` is the
  /// normal path. Unknown or stale cookies are not completions of this
  /// driver epoch.
  @discardableResult
  public mutating func complete(
    cookie: UInt64, written: UInt32, flags: UInt8 = 0, gso: UInt8 = 0,
    receiveFrameByteAt: ((Int) -> UInt8?)? = nil
  ) -> NetFrameDone? {
    guard !broken, let frame = live[cookie], let completion = frame.complete(
      cookie: cookie, written: written, flags: flags, gso: gso,
      receiveFrameByteAt: receiveFrameByteAt)
    else { return nil }
    live.removeValue(forKey: cookie)
    return completion
  }

  /// Stop admission before the kernel teardown begins. Existing device
  /// completions may still be consumed while the platform quiesces and
  /// drains the old device, but no new old-epoch work can be published.
  public mutating func stopForRestart() {
    if !broken { stopping = true }
  }

  /// The exact still-live frames in original publication order. The network
  /// stack uses this inventory to reconcile its independent pin recovery and
  /// old-domain drain. The operation is nondestructive: if reconciliation or
  /// reset fails, the same inventory remains available for retry instead of
  /// being forgotten or partially replayed.
  public func restartInventory() -> [PendingNetFrame]? {
    guard stopping, !broken,
      let order = queue.liveCookiesInPublicationOrder(), order.count == live.count
    else { return nil }
    var frames: [PendingNetFrame] = []
    frames.reserveCapacity(order.count)
    for cookie in order {
      guard let frame = live[cookie] else { return nil }
      frames.append(frame)
    }
    return frames
  }

  /// Mark that the caller has reconciled every frame in `restartInventory`
  /// with the network stack's pin recovery and the platform's old-domain
  /// drain. This is separate from taking the snapshot so a failed
  /// reconciliation can retry with unchanged driver state.
  public mutating func reconciledRestartInventory() -> Bool {
    guard let frames = restartInventory() else { return false }
    reconciledOrder = frames.map { $0.request.id }
    return true
  }

  /// Install the replacement queue only after the kernel/network recovery
  /// path has drained the old domain and reconciled every inventoried pin.
  /// The inventory must be unchanged since reconciliation: a late completion
  /// makes the prior drain evidence stale and requires a fresh reconciliation.
  /// Nothing from the old generation is republished. `newEpoch` must be
  /// strictly newer than the stopped epoch, matching the network interface's
  /// epoch advance; stale requests and completions therefore remain outside
  /// the replacement.
  @discardableResult
  public mutating func completeRestart(newEpoch: UInt64) -> Bool {
    let oldSize = queue.size
    guard !broken, stopping, let reconciled = reconciledOrder, newEpoch != 0, newEpoch > epoch,
      let current = queue.liveCookiesInPublicationOrder(), current.count == live.count,
      current == reconciled
    else { return false }
    var replacement = SplitQueue()
    guard replacement.initialize(oldSize) else {
      broken = true
      return false
    }
    queue = replacement
    live.removeAll(keepingCapacity: true)
    epoch = newEpoch
    stopping = false
    reconciledOrder = nil
    return true
  }

  public var liveCount: Int { live.count }
  public var isStoppedForRestart: Bool { stopping }
}
