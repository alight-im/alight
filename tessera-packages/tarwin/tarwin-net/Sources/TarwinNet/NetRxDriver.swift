import TarwinNetIPv6
import TarwinIPC
import TarwinNetWire

/// Hosted driver-runtime RX composition (COMPOSITION.md): the allocating
/// owner of an allocation-free `RxDriver` and its lane, index, retry and
/// frame-pool storage. A kernel composition sizes that storage once and
/// uses `RxDriver` directly (decision NET-094).
///
/// Serialized with the worker: composition calls complete() from the same
/// task loop that runs the pass, one record per ring-completion pop. A
/// completed frame is a synchronous view of its pool slot. Ordinary packet
/// admission copies it once into fixed ingress staging, since the slot must
/// be reusable immediately; it no longer detours through a hosted array.
/// Pin ownership is the deeper zero-copy handoff this composition already
/// carries.
public final class NetRxDriver {
  private let laneBytes: UnsafeMutableRawBufferPointer
  private let slotStorage: UnsafeMutableBufferPointer<RxSlot>
  private let pinStorage: UnsafeMutableBufferPointer<UInt64>
  private let retryStorage: UnsafeMutableBufferPointer<UInt64>
  private let driver: RxDriver
  /// The DMA frame pool. Exposed because the platform's DMA domain mapper
  /// needs the exact region to make device-visible; composition otherwise
  /// touches a slot only through the synchronous completion view before
  /// refilling it.
  public let pool: UnsafeMutableRawBufferPointer
  private let iovaForSlot: (Int) -> UInt64
  public let queueCount: Int, slotsPerQueue: Int

  public init?(
    queueCount: Int, slotsPerQueue: Int, frameBytes: Int, iovaForSlot: @escaping (Int) -> UInt64
  ) {
    guard queueCount > 0, slotsPerQueue > 0, frameBytes >= 1514, frameBytes <= 65_553,
      let laneByteCount = NetRxLanes.storageBytes(queueCount: queueCount),
      let pinWordCount = NetRxLanes.pinStorageWords(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue),
      let retryWordCount = RxCompletionRetries.storageWords(
        queues: queueCount, slotsPerQueue: slotsPerQueue)
    else { return nil }
    let (slotCount, slotOverflow) = queueCount.multipliedReportingOverflow(by: slotsPerQueue)
    let (poolBytes, poolOverflow) = slotCount.multipliedReportingOverflow(by: frameBytes)
    guard !slotOverflow, !poolOverflow else { return nil }

    let laneBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: laneByteCount, alignment: NetRxLanes.laneAlignment)
    let slotStorage = UnsafeMutableBufferPointer<RxSlot>.allocate(
      capacity: slotCount)
    slotStorage.initialize(repeating: RxSlot())
    let pinStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: pinWordCount)
    pinStorage.initialize(repeating: 0)
    let retryStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: retryWordCount)
    retryStorage.initialize(repeating: 0)
    let pool = UnsafeMutableRawBufferPointer.allocate(
      byteCount: poolBytes, alignment: 4096)

    guard
      let driver = RxDriver(
        formattingLaneBytes: laneBytes, slots: slotStorage, pinWords: pinStorage,
        retryWords: retryStorage, pool: pool, queueCount: queueCount,
        slotsPerQueue: slotsPerQueue, frameBytes: frameBytes)
    else {
      pool.deallocate()
      retryStorage.deinitialize()
      retryStorage.deallocate()
      pinStorage.deinitialize()
      pinStorage.deallocate()
      slotStorage.deinitialize()
      slotStorage.deallocate()
      laneBytes.deallocate()
      return nil
    }

    self.laneBytes = laneBytes
    self.slotStorage = slotStorage
    self.pinStorage = pinStorage
    self.retryStorage = retryStorage
    self.driver = driver
    self.pool = pool
    self.iovaForSlot = iovaForSlot
    self.queueCount = queueCount
    self.slotsPerQueue = slotsPerQueue
  }

  deinit {
    driver.deinitialize()
    retryStorage.deinitialize()
    retryStorage.deallocate()
    pinStorage.deinitialize()
    pinStorage.deallocate()
    slotStorage.deinitialize()
    slotStorage.deallocate()
    pool.deallocate()
  }

  /// Post every unposted buffer of one queue. Returns the count newly
  /// posted; ring backpressure stops the fill without losing ownership —
  /// the next fill retries the same buffers.
  @discardableResult
  public func fill(queue: Int, ring: inout RingEndpoint) -> Int {
    driver.fill(queue: queue, ring: &ring, iovaForSlot: iovaForSlot)
  }

  /// What one completion became.
  public typealias Completion = RxDriverCompletion

  /// Consume one completion record end to end: validate against the
  /// lanes, synchronize, copy the frame bytes to the worker with the
  /// offload report, then refill the queue with the same buffer.
  @discardableResult
  public func complete(
    queue: Int, record: borrowing RingRecord, worker: NetWorker,
    sync: (UInt64) -> Bool, ring: inout RingEndpoint
  ) -> Completion {
    driver.complete(
      queue: queue, record: record, sync: sync, ring: &ring,
      iovaForSlot: iovaForSlot,
      consume: { bytes, offloads, segmentSize, _ in
        worker.deliver(
          PacketBytes(bytes), queue: queue, offloads: offloads, segmentSize: segmentSize)
      })
  }

  /// As `complete(queue:record:worker:sync:ring:)` for an Ethernet
  /// interface: the completed frame goes through the interface's link,
  /// which answers address resolution itself and gives the worker the IP
  /// packet with the tag and padding removed. `emitView` transmits the
  /// link's own frames where they lie; each view ends with its synchronous
  /// transmit call.
  @discardableResult
  public func complete(
    queue: Int, record: borrowing RingRecord, worker: NetWorker, link: EthernetLink,
    at now: UInt64, emitView: (EthernetTransmitView) -> Bool,
    sync: (UInt64) -> Bool, ring: inout RingEndpoint
  ) -> Completion {
    driver.complete(
      queue: queue, record: record, sync: sync, ring: &ring,
      iovaForSlot: iovaForSlot,
      consume: { bytes, offloads, segmentSize, tag in
        switch link.inputViews(
          PacketBytes(bytes), offloads: offloads, vlanTag: tag, at: now,
          emitView: emitView)
        {
        case .packet(let packet):
          // The tag is the link's business; the worker sees the other reports.
          // Admission copies the packet into fixed ingress staging before
          // this synchronous ring-buffer view is reused.
          return worker.deliver(
            packet, queue: queue, offloads: offloads & ~netFrameOffloadVlan,
            segmentSize: segmentSize)
        case .consumed:
          return true
        case .dropped:
          return false
        }
      })
  }

  /// Hosted array compatibility form of Ethernet completion. Each control
  /// frame the link emits is copied into the owned byte array the legacy
  /// ring contract carries.
  @discardableResult
  public func complete(
    queue: Int, record: borrowing RingRecord, worker: NetWorker, link: EthernetLink,
    at now: UInt64, emit: (LinkFrame) -> Bool,
    sync: (UInt64) -> Bool, ring: inout RingEndpoint
  ) -> Completion {
    complete(
      queue: queue, record: record, worker: worker, link: link, at: now,
      emitView: { emit(LinkFrame($0)) }, sync: sync, ring: &ring)
  }
}
