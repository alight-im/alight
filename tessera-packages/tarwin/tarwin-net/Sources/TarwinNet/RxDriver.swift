import TarwinIPC
import TarwinNetWire

/// What one receive completion became in the driver composition.
public enum RxDriverCompletion: Equatable {
  /// Not a live completion of this driver — stale or foreign record.
  case rejected
  /// Frame accepted by its consumer, buffer reposted.
  case delivered(bytes: Int)
  /// The consumer refused the frame; the buffer is still reposted — a
  /// misdirected frame is loss, never a stall.
  case dropped
  /// DMA synchronization failed; the completion stays owned for a later
  /// retry and nothing is reposted.
  case syncFailed
}

/// Driver-runtime receive composition, allocation-free (decision NET-094):
/// one fixed-size DMA frame pool statically partitioned across the hardware
/// queues, one `NetRxLanes` in owner storage keeping every queue filled,
/// and one `RxCompletionRetries` table remembering validated completions
/// whose synchronization failed. Memory is owner-supplied throughout; copies
/// of this value name the same storage and serialization is the owner's.
///
/// The pool is exposed because the platform's DMA-domain mapper needs the
/// exact region to make device-visible. Slots are queue-major: slot `s` of
/// queue `q` is `q * slotsPerQueue + s`, and its pin token is that slot plus
/// one. A completed frame is valid for exactly the synchronous `consume`
/// call; the consumer copies or parses what it needs before returning.
public struct RxDriver {
  private let lanes: NetRxLanes
  private let retries: RxCompletionRetries
  /// The DMA frame pool. Composition never writes it except as the device
  /// completion it is consuming describes.
  public let pool: UnsafeMutableRawBufferPointer
  private let frameBytes: Int
  public let queueCount: Int
  public let slotsPerQueue: Int

  private static func totalSlots(queueCount: Int, slotsPerQueue: Int) -> Int? {
    guard queueCount > 0, slotsPerQueue > 0 else { return nil }
    let (total, overflow) = queueCount.multipliedReportingOverflow(by: slotsPerQueue)
    return overflow ? nil : total
  }

  private static func totalPoolBytes(queueCount: Int, slotsPerQueue: Int, frameBytes: Int) -> Int? {
    guard let slots = totalSlots(queueCount: queueCount, slotsPerQueue: slotsPerQueue),
      frameBytes > 0
    else { return nil }
    let (bytes, overflow) = slots.multipliedReportingOverflow(by: frameBytes)
    return overflow ? nil : bytes
  }

  /// Format a receive driver over storage its owner supplies. `laneBytes`,
  /// `slots` and `pinWords` have the shape `NetRxLanes` requires;
  /// `retryWords` has at least `RxCompletionRetries.storageWords` for the
  /// same queue geometry; `pool` holds `queueCount * slotsPerQueue` frames
  /// of `frameBytes`. Nil when the geometry or any storage is invalid.
  public init?(
    formattingLaneBytes laneBytes: UnsafeMutableRawBufferPointer,
    slots: UnsafeMutableBufferPointer<RxSlot>,
    pinWords: UnsafeMutableBufferPointer<UInt64>,
    retryWords: UnsafeMutableBufferPointer<UInt64>,
    pool: UnsafeMutableRawBufferPointer,
    queueCount: Int,
    slotsPerQueue: Int,
    frameBytes: Int
  ) {
    guard frameBytes >= 1514, frameBytes <= 65_553,
      let poolBytes = Self.totalPoolBytes(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue, frameBytes: frameBytes),
      pool.count >= poolBytes,
      let retryCount = RxCompletionRetries.storageWords(
        queues: queueCount, slotsPerQueue: slotsPerQueue),
      retryWords.count >= retryCount,
      let retries = RxCompletionRetries(
        formatting: retryWords, queues: queueCount, slotsPerQueue: slotsPerQueue),
      let lanes = NetRxLanes(
        formatting: laneBytes, slots: slots, pinWords: pinWords,
        queueCount: queueCount, slotsPerQueue: slotsPerQueue,
        maximumFrameBytes: UInt32(frameBytes))
    else { return nil }
    self.lanes = lanes
    self.retries = retries
    self.pool = pool
    self.frameBytes = frameBytes
    self.queueCount = queueCount
    self.slotsPerQueue = slotsPerQueue
  }

  /// End the lifetime of the lane objects in owner storage. Stop and
  /// recover first when pins remain outstanding; this does not free or
  /// reuse the owner's storage.
  public func deinitialize() { lanes.deinitialize() }

  /// Pin token for a pool slot: stable, nonzero, unique across queues.
  private func pin(forSlot slot: Int) -> UInt64 { UInt64(slot + 1) }

  private func slot(forPin pin: UInt64) -> Int? {
    guard pin != 0 else { return nil }
    let slot = pin - 1
    guard let total = Self.totalSlots(queueCount: queueCount, slotsPerQueue: slotsPerQueue),
      slot < UInt64(total)
    else { return nil }
    return Int(slot)
  }

  /// Post every unposted buffer of one queue. Returns the count newly
  /// posted; ring backpressure stops the fill without losing ownership —
  /// the next fill retries the same buffers. `iovaForSlot` resolves the
  /// queue-major pool slot for the DMA domain of this driver epoch.
  @discardableResult
  public func fill(
    queue: Int, ring: inout RingEndpoint, iovaForSlot: (Int) -> UInt64
  ) -> Int {
    guard queue >= 0, queue < queueCount else { return 0 }
    var posted = 0
    for index in 0..<slotsPerQueue {
      let slot = queue * slotsPerQueue + index
      let step = lanes.post(
        queue: queue, pin: pin(forSlot: slot), iova: iovaForSlot(slot), ring: &ring)
      if case .transferred = step { posted += 1 }
    }
    return posted
  }

  /// Consume one completion record end to end: validate it against the
  /// lanes, synchronize the buffer, give its exact wire bytes to `consume`
  /// with the driver's offload report, then refill the queue with the same
  /// buffer. `consume` returns false when its upper layer refuses the
  /// frame; that is a drop, not a stall, so the buffer still returns.
  @discardableResult
  public func complete(
    queue: Int,
    record: borrowing RingRecord,
    sync: (UInt64) -> Bool,
    ring: inout RingEndpoint,
    iovaForSlot: (Int) -> UInt64,
    consume: (UnsafeRawBufferPointer, UInt32, UInt32, UInt16) -> Bool
  ) -> RxDriverCompletion {
    guard queue >= 0, queue < queueCount else { return .rejected }
    // A completion already validated but never delivered is a retry of
    // the same record: skip re-receive, which the lane rejects by design.
    let id: UInt64
    if let recordId = NetFrameDone(record: record)?.id,
      retries.contains(queue, id: recordId)
    {
      id = recordId
    } else {
      guard let found = lanes.receive(record), found.queue == queue else { return .rejected }
      id = found.id
    }

    var accepted = false
    var byteCount = 0
    let delivered = lanes.deliver(
      queue: queue, id: id, sync: sync,
      consumeTagged: { pin, _, bytes, offloads, segmentSize, vlanTag in
        guard let slot = slot(forPin: pin) else {
          preconditionFailure("receive lane returned a pin outside its driver pool")
        }
        let start = slot * frameBytes
        let end = start + Int(bytes)
        guard end >= start, end <= pool.count else {
          preconditionFailure("receive completion exceeds its driver pool slot")
        }
        let frame = UnsafeRawBufferPointer(rebasing: pool[start..<end])
        byteCount = frame.count
        accepted = consume(frame, offloads, segmentSize, vlanTag)
      })
    guard delivered else {
      if NetFrameDone(record: record)?.id == id { _ = retries.insert(queue, id: id) }
      return .syncFailed
    }
    _ = retries.clear(queue, id: id)
    // Repost unconditionally once delivery succeeded: the pin is already
    // reclaimed from the queue, so the buffer must go back or leak out of
    // the pool. Ring-full backpressure is retried by the next fill.
    _ = fill(queue: queue, ring: &ring, iovaForSlot: iovaForSlot)
    return accepted ? .delivered(bytes: byteCount) : .dropped
  }

  /// Stop every queue before driver teardown or restart.
  public func stop() { lanes.stop() }

  /// Recover every queue as one epoch transition. Outstanding receive
  /// retries belong to the old epoch, so a successful recovery forgets
  /// them; the revalidated completion identifiers of the new epoch are in
  /// the same numeric namespace.
  @discardableResult
  public func recover(
    removed: Bool, drainOldDomain: () -> Bool, reclaim: (Int, UInt64) -> Void
  ) -> Bool {
    guard lanes.recover(removed: removed, drainOldDomain: drainOldDomain, reclaim: reclaim)
    else { return false }
    retries.removeAll()
    return true
  }
}
