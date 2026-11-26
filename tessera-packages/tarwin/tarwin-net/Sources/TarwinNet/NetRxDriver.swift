import TarwinIPC
import TarwinNetWire

/// Driver-runtime RX composition (COMPOSITION.md): the glue between the
/// multi-queue receive bridge and the worker pass. Owns one pool of
/// fixed-size DMA frame buffers, statically partitioned across the hardware
/// queues; keeps each queue filled through the bridge; on a completion,
/// synchronizes the buffer, copies the wire bytes out, hands them to the
/// worker with the driver's offload report verbatim, and reposts the same
/// buffer automatically — the pin never leaves the pool.
///
/// Serialized with the worker: composition calls complete() from the same
/// task loop that runs the pass, one record per ring-completion pop. Copy
/// semantics are deliberate: the pool slot must be reusable immediately,
/// and the wire bytes are small against the copy cost of endpoint delivery
/// itself. Zero-copy handoff is the deeper composition the bridge's pin
/// ownership already anticipates.
public final class NetRxDriver {
  private let bridge: NetRxBridge
  /// The DMA frame pool. Exposed because the platform's DMA domain mapper
  /// needs the exact region to make device-visible; composition never
  /// reads or writes it except copying completed frames out.
  public let pool: UnsafeMutableRawBufferPointer
  /// slotsPerQueue frames per queue, laid out queue-major: slot s of queue
  /// q is q * slotsPerQueue + s. Static partition keeps per-queue fill
  /// independent — one queue's traffic can never starve another's buffers.
  private let frameBytes: Int
  private let iovaForSlot: (Int) -> UInt64
  /// Validated-but-undelivered completion identifiers in the allocation-free
  /// retry table (NET-091). A sync failure retains the completion inside the
  /// bridge, and the retried record must not be received again — the bridge
  /// rightfully rejects a second receive of the same id. The hosted driver
  /// owns the table's words; a kernel composition sizes and uses it directly.
  private var retryWords: [UInt64]
  public let queueCount: Int, slotsPerQueue: Int

  public init?(
    queueCount: Int, slotsPerQueue: Int, frameBytes: Int, iovaForSlot: @escaping (Int) -> UInt64
  ) {
    guard queueCount > 0, slotsPerQueue > 0, frameBytes >= 1514,
      let bridge = NetRxBridge(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue,
        maximumFrameBytes: UInt32(frameBytes))
    else { return nil }
    guard
      let retryWordCount = RxCompletionRetries.storageWords(
        queues: queueCount, slotsPerQueue: slotsPerQueue)
    else { return nil }
    var retryWords = [UInt64](repeating: 0, count: retryWordCount)
    let formatted = retryWords.withUnsafeMutableBufferPointer {
      RxCompletionRetries(
        formatting: $0, queues: queueCount, slotsPerQueue: slotsPerQueue) != nil
    }
    guard formatted else { return nil }
    self.bridge = bridge
    self.queueCount = queueCount
    self.slotsPerQueue = slotsPerQueue
    self.frameBytes = frameBytes
    self.iovaForSlot = iovaForSlot
    self.retryWords = retryWords
    pool = UnsafeMutableRawBufferPointer.allocate(
      byteCount: queueCount * slotsPerQueue * frameBytes, alignment: 4096)
  }

  deinit { pool.deallocate() }

  private func withRetries<R>(_ body: (RxCompletionRetries) -> R) -> R {
    retryWords.withUnsafeMutableBufferPointer { body(RxCompletionRetries(attaching: $0)!) }
  }

  /// Pin token for a pool slot: stable, nonzero, unique across queues.
  private func pin(forSlot slot: Int) -> UInt64 { UInt64(slot + 1) }

  /// Post every unposted buffer of one queue. Returns the count newly
  /// posted; ring backpressure stops the fill without losing ownership —
  /// the next fill retries the same buffers.
  @discardableResult
  public func fill(queue: Int, ring: inout RingEndpoint) -> Int {
    guard queue >= 0, queue < queueCount else { return 0 }
    var posted = 0
    for index in 0..<slotsPerQueue {
      let slot = queue * slotsPerQueue + index
      let step = bridge.post(
        queue: queue, pin: pin(forSlot: slot), iova: iovaForSlot(slot), ring: &ring)
      if case .transferred = step { posted += 1 }
    }
    return posted
  }

  /// What one completion became.
  public enum Completion: Equatable {
    /// Not a live completion of this bridge — stale or foreign record.
    case rejected
    /// Frame delivered to the worker, buffer reposted.
    case delivered(bytes: Int)
    /// Worker refused the frame (queue outside its RSS shape); the buffer
    /// is still reposted — a misdirected frame is loss, never a stall.
    case dropped
    /// DMA synchronization failed; the completion stays owned by the
    /// bridge for a later retry and nothing is reposted.
    case syncFailed
  }

  /// Consume one completion record end to end: validate against the
  /// bridge, synchronize, copy the frame bytes to the worker with the
  /// offload report, then refill the queue with the same buffer.
  @discardableResult
  public func complete(
    queue: Int, record: borrowing RingRecord, worker: NetWorker,
    sync: (UInt64) -> Bool, ring: inout RingEndpoint
  ) -> Completion {
    guard queue >= 0, queue < queueCount else { return .rejected }
    // A completion already validated but never delivered is a retry of
    // the same record: skip re-receive, which the bridge rejects by design.
    let id: UInt64
    if let recordId = NetFrameDone(record: record)?.id,
      withRetries({ $0.contains(queue, id: recordId) })
    {
      id = recordId
    } else {
      guard let found = bridge.receive(record), found.queue == queue else { return .rejected }
      id = found.id
    }
    var frame: (bytes: Int, offloads: UInt32, segmentSize: UInt32, pin: UInt64)?
    let delivered = bridge.deliver(queue: queue, id: id, sync: sync) {
      pin, _, bytes, offloads, segmentSize in
      frame = (Int(bytes), offloads, segmentSize, pin)
    }
    guard delivered, let frame else {
      if NetFrameDone(record: record)?.id == id { _ = withRetries { $0.insert(queue, id: id) } }
      return .syncFailed
    }
    _ = withRetries { $0.clear(queue, id: id) }
    defer {
      // Repost unconditionally once delivery succeeded: the pin is already
      // reclaimed from the queue, so the buffer must go back or leak out
      // of the pool. Ring-full backpressure is retried by the next fill.
      _ = fill(queue: queue, ring: &ring)
    }
    let slot = Int(frame.pin - 1)
    let start = slot * frameBytes
    let bytes = Array(pool[start..<start + frame.bytes])
    return worker.deliver(
      bytes, queue: queue, offloads: frame.offloads, segmentSize: frame.segmentSize)
      ? .delivered(bytes: frame.bytes) : .dropped
  }

  /// As `complete(queue:record:worker:sync:ring:)` for an Ethernet
  /// interface: the completed frame goes through the interface's link,
  /// which answers address resolution itself and gives the worker the IP
  /// packet with the tag and padding removed. `emit` transmits the link's
  /// own frames.
  @discardableResult
  public func complete(
    queue: Int, record: borrowing RingRecord, worker: NetWorker, link: EthernetLink,
    at now: UInt64, emit: (LinkFrame) -> Bool,
    sync: (UInt64) -> Bool, ring: inout RingEndpoint
  ) -> Completion {
    guard queue >= 0, queue < queueCount else { return .rejected }
    let id: UInt64
    if let recordId = NetFrameDone(record: record)?.id,
      withRetries({ $0.contains(queue, id: recordId) })
    {
      id = recordId
    } else {
      guard let found = bridge.receive(record), found.queue == queue else { return .rejected }
      id = found.id
    }
    var frame: (bytes: Int, offloads: UInt32, segmentSize: UInt32, pin: UInt64, tag: UInt16)?
    let delivered = bridge.deliver(
      queue: queue, id: id, sync: sync,
      consumeTagged: { pin, _, bytes, offloads, segmentSize, tag in
        frame = (Int(bytes), offloads, segmentSize, pin, tag)
      })
    guard delivered, let frame else {
      if NetFrameDone(record: record)?.id == id { _ = withRetries { $0.insert(queue, id: id) } }
      return .syncFailed
    }
    _ = withRetries { $0.clear(queue, id: id) }
    defer { _ = fill(queue: queue, ring: &ring) }
    let start = Int(frame.pin - 1) * frameBytes
    let bytes = Array(pool[start..<start + frame.bytes])
    switch link.input(bytes, offloads: frame.offloads, vlanTag: frame.tag, at: now, emit: emit) {
    case .packet(let packet):
      // The tag is the link's business; the worker sees the other reports.
      return worker.deliver(
        packet, queue: queue, offloads: frame.offloads & ~netFrameOffloadVlan,
        segmentSize: frame.segmentSize)
        ? .delivered(bytes: frame.bytes) : .dropped
    case .consumed:
      return .delivered(bytes: frame.bytes)
    case .dropped:
      return .dropped
    }
  }
}
