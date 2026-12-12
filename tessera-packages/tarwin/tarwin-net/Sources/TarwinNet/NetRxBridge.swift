import TarwinNetIPv6
import TarwinIPC
import TarwinNetWire

/// Multi-queue receive composition (Tarwin §21.4): owns one bounded
/// InterfaceRxQueue per hardware queue so RX posting, completion routing,
/// DMA synchronization and delivery share one serialized object. Memory
/// pins and IOVAs remain caller-owned facts — this object never invents
/// memory — but a completion can only retire through the queue named in its
/// ring record. Queue indices are dense `0..<queueCount`, matching the
/// interface registration's hardware queue numbering.
///
/// The bridge deliberately does not parse frame bytes. Once `deliver`
/// returns pinned bytes to the caller, composition reads them and supplies
/// the same queue number to `RssIngress`; RSS reclassification happens in
/// the input lane, while this object preserves hardware-queue provenance.
///
/// This is the hosted owning wrapper of `NetRxLanes` (decision NET-078):
/// the packet mechanism itself is allocation-free in the lanes' owner
/// storage; this class merely supplies that storage for the hosted worker.
public final class NetRxBridge {
  private let laneBytes: UnsafeMutableRawBufferPointer
  private let slotStorage: UnsafeMutableBufferPointer<RxSlot>
  private let pinStorage: UnsafeMutableBufferPointer<UInt64>
  private let lanes: NetRxLanes
  public let queueCount: Int
  public let slotsPerQueue: Int
  public let maximumFrameBytes: UInt32

  public init?(queueCount: Int, slotsPerQueue: Int, maximumFrameBytes: UInt32) {
    guard queueCount > 0, slotsPerQueue > 0,
      let laneByteCount = NetRxLanes.storageBytes(queueCount: queueCount),
      let pinWordCount = NetRxLanes.pinStorageWords(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue)
    else { return nil }

    let laneBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: laneByteCount, alignment: NetRxLanes.laneAlignment)
    let slotStorage = UnsafeMutableBufferPointer<RxSlot>.allocate(
      capacity: queueCount * slotsPerQueue)
    slotStorage.initialize(repeating: RxSlot())
    let pinStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: pinWordCount)
    pinStorage.initialize(repeating: 0)

    guard let lanes = NetRxLanes(
      formatting: laneBytes, slots: slotStorage, pinWords: pinStorage,
      queueCount: queueCount, slotsPerQueue: slotsPerQueue,
      maximumFrameBytes: maximumFrameBytes)
    else {
      slotStorage.deinitialize()
      slotStorage.deallocate()
      pinStorage.deinitialize()
      pinStorage.deallocate()
      laneBytes.deallocate()
      return nil
    }

    self.laneBytes = laneBytes
    self.slotStorage = slotStorage
    self.pinStorage = pinStorage
    self.lanes = lanes
    self.queueCount = queueCount
    self.slotsPerQueue = slotsPerQueue
    self.maximumFrameBytes = maximumFrameBytes
  }

  deinit {
    lanes.deinitialize()
    slotStorage.deinitialize()
    slotStorage.deallocate()
    pinStorage.deinitialize()
    pinStorage.deallocate()
    laneBytes.deallocate()
  }

  /// Post one writable receive pin on a hardware queue. Nil means the queue
  /// is outside the registered interface shape; RingStep.wait/backpressure
  /// otherwise comes from the queue or ring exactly as the mechanism reports.
  @discardableResult
  public func post(
    queue: Int, pin: UInt64, iova: UInt64, ring: inout RingEndpoint
  ) -> RingStep? {
    lanes.post(queue: queue, pin: pin, iova: iova, ring: &ring)
  }

  /// Route one completion record to the hardware queue it names. A stale,
  /// malformed or cross-queue completion is ignored by the underlying queue
  /// and returns nil here as well.
  public func receive(_ record: borrowing RingRecord) -> (queue: Int, id: UInt64)? {
    lanes.receive(record)
  }

  /// Synchronize and consume one completed buffer. The closure receives the
  /// pin, its original IOVA, received byte count and the driver's offload
  /// report; the caller resolves the pin into bytes, decides whether a
  /// coalesced train needs splitting from those flags, and can reuse the
  /// same facts when posting the buffer again. False leaves the completion
  /// owned by the queue for retry.
  @discardableResult
  public func deliver(
    queue: Int, id: UInt64, sync: (UInt64) -> Bool,
    consume: (UInt64, UInt64, UInt32, UInt32, UInt32) -> Void
  ) -> Bool {
    lanes.deliver(queue: queue, id: id, sync: sync, consume: consume)
  }

  /// As `deliver(queue:id:sync:consume:)`, with the 802.1Q tag the driver
  /// reported removing as the last argument (zero without the VLAN bit).
  @discardableResult
  public func deliver(
    queue: Int, id: UInt64, sync: (UInt64) -> Bool,
    consumeTagged consume: (UInt64, UInt64, UInt32, UInt32, UInt32, UInt16) -> Void
  ) -> Bool {
    lanes.deliver(queue: queue, id: id, sync: sync, consumeTagged: consume)
  }

  /// Stop every queue before driver teardown or restart.
  public func stop() { lanes.stop() }

  /// Recover every queue as one epoch transition. Drain is evaluated once
  /// for the whole bridge, not once per queue; shape checks happen before
  /// mutation so recovery cannot half-advance a subset of hardware queues.
  /// Reclaimed pins are reported with their dense queue index.
  @discardableResult
  public func recover(
    removed: Bool, drainOldDomain: () -> Bool, reclaim: (Int, UInt64) -> Void
  ) -> Bool {
    lanes.recover(removed: removed, drainOldDomain: drainOldDomain, reclaim: reclaim)
  }
}
