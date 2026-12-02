import TarwinBlockWire
import VirtioGuest

/// Kernel-transparent replay state for one virtio-blk hardware queue
/// (Tarwin.md section 19.6). The block layer owns request ordering and DMA
/// pin lifetimes; this owner remembers the exact driver-side submission
/// associated with each live cookie so a replacement queue can republish it
/// in original order. Writes and write-zeroes are idempotent at their logical
/// block addresses; reads and flushes may be repeated. A media/unsupported
/// completion the old driver already accepted is never replayed.
public struct VirtioBlockReplayQueue: ~Copyable {
  public private(set) var queue = SplitQueue()
  private var live: [UInt64: PendingBlockIo] = [:]
  private var replayOrder: [UInt64] = []
  private var replayIndex = 0
  public private(set) var broken = false

  public init?(count: Int) {
    guard queue.initialize(count) else { return nil }
  }

  /// Publish one validated request. A live cookie is exact request identity;
  /// duplicate publication is refused rather than making replay ambiguous.
  /// While replay work exists, new work is held behind it: admitting it here
  /// would put a younger request on the replacement ring before older writes.
  @discardableResult
  public mutating func submit(
    _ request: PendingBlockIo,
    storeHeader: (UInt64, UInt32, UInt64) -> Void,
    storeRange: (UInt64, UInt64, UInt32, UInt32) -> Void,
    setStatus: (UInt64, UInt8) -> Void, descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (Int, UInt16) -> Void, releaseAvailable: (UInt16) -> Void
  ) -> Bool {
    guard !broken, replayOrder.isEmpty, live[request.id] == nil else { return false }
    guard request.submit(
      &queue, storeHeader: storeHeader, storeRange: storeRange, setStatus: setStatus,
      descriptor: descriptor, putAvailable: putAvailable, releaseAvailable: releaseAvailable)
    else { return false }
    live[request.id] = request
    return true
  }

  /// Consume one used-ring entry and turn it into the exact logical block
  /// completion. The ring owns descriptor retirement; this owner removes the
  /// request only after the device status is valid, so a protocol violation
  /// cannot make its DMA pin or replay state disappear.
  @discardableResult
  public mutating func poll(
    acquire: () -> UInt16, head: (Int) -> UInt32, written: (Int) -> UInt32,
    readStatus: (UInt64) -> UInt8
  ) -> BlockCompletion? {
    guard !broken else { return nil }
    switch queue.consume(acquire, head, written) {
    case .empty:
      return nil
    case .broken:
      broken = true
      return nil
    case .completed(let used):
      guard let request = live[used.cookie],
        let completion = request.complete(
          cookie: used.cookie, status: readStatus(request.statusAddress), written: used.written)
      else {
        broken = true
        return nil
      }
      live.removeValue(forKey: used.cookie)
      return completion
    }
  }

  /// Remove one exact completion after its terminal status has been accepted
  /// and its DMA retirement has succeeded. This entry point is for service
  /// integrations that consume the split ring themselves; `poll` is the
  /// normal path. Unknown or stale cookies are not completions of this
  /// replacement generation.
  @discardableResult
  public mutating func complete(cookie: UInt64, status: UInt8, written: UInt32) -> BlockCompletion? {
    guard let request = live[cookie], let completion = request.complete(
      cookie: cookie, status: status, written: written)
    else { return nil }
    live.removeValue(forKey: cookie)
    return completion
  }

  /// The device has been reset and synchronously drained. Capture exact
  /// publication order from the old queue, discard its descriptor ownership,
  /// and rebuild an empty queue of the same size. A nil order means the old
  /// queue metadata was corrupt: replay must not proceed by guessing order.
  @discardableResult
  public mutating func retireForRestart() -> Bool {
    let oldSize = queue.size
    guard !broken, let order = queue.retireForRestart() else {
      broken = true
      return false
    }
    var replacement = SplitQueue()
    guard replacement.initialize(oldSize) else {
      broken = true
      return false
    }
    queue = replacement
    replayOrder = order.filter { live[$0] != nil }
    replayIndex = 0
    return true
  }

  /// Republish every still-uncompleted request in the exact original order.
  /// Publication is resumable rather than destructive: each cookie leaves the
  /// replay frontier only after its replacement-ring publication succeeds, so
  /// a false return can be retried without duplicating or reordering requests.
  /// The caller supplies fresh device/queue memory callbacks for the new
  /// driver instance; the requests' original DMA pins are unchanged.
  @discardableResult
  public mutating func replay(
    storeHeader: (UInt64, UInt32, UInt64) -> Void,
    storeRange: (UInt64, UInt64, UInt32, UInt32) -> Void,
    setStatus: (UInt64, UInt8) -> Void, descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    putAvailable: (Int, UInt16) -> Void, releaseAvailable: (UInt16) -> Void
  ) -> Bool {
    guard !broken else { return false }
    while replayIndex < replayOrder.count {
      let cookie = replayOrder[replayIndex]
      guard let request = live[cookie] else {
        // A request retired after teardown must never return to the replacement
        // ring. Skip only that exact cookie and continue with the next one.
        replayIndex += 1
        continue
      }
      guard request.submit(
        &queue, storeHeader: storeHeader, storeRange: storeRange, setStatus: setStatus,
        descriptor: descriptor, putAvailable: putAvailable, releaseAvailable: releaseAvailable)
      else { return false }
      // Advance only after publication succeeds. A failed or uncertain attempt
      // can therefore be retried without duplicating it, while cookies before
      // the frontier were published exactly once on this replacement queue.
      replayIndex += 1
    }
    replayOrder.removeAll(keepingCapacity: true)
    replayIndex = 0
    return true
  }

  public var liveCount: Int { live.count }
  public var pendingReplayCount: Int { replayOrder.count - replayIndex }
}
