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
public final class NetRxBridge {
  /// Class-boxed because InterfaceRxQueue is noncopyable. The box owns the
  /// slot storage for exactly the life of its queue.
  private final class QueueBox {
    var queue: InterfaceRxQueue
    private let slots: UnsafeMutableBufferPointer<RxSlot>

    init?(number: UInt32, maximum: UInt32, slotCount: Int) {
      guard slotCount > 0 else { return nil }
      let slots = UnsafeMutableBufferPointer<RxSlot>.allocate(capacity: slotCount)
      slots.initialize(repeating: RxSlot())
      guard let queue = InterfaceRxQueue(queue: number, maximum: maximum, slots: slots) else {
        slots.deinitialize()
        slots.deallocate()
        return nil
      }
      self.slots = slots
      self.queue = queue
    }

    deinit {
      slots.deinitialize()
      slots.deallocate()
    }
  }

  private let boxes: [QueueBox]
  /// Dense queue number owning each posted pin. Pin ownership is bridge-wide:
  /// the same writable DMA buffer may never be live on two hardware queues.
  private var pinOwners: [UInt64: Int] = [:]
  public let queueCount: Int
  public let slotsPerQueue: Int
  public let maximumFrameBytes: UInt32

  public init?(queueCount: Int, slotsPerQueue: Int, maximumFrameBytes: UInt32) {
    guard queueCount > 0, slotsPerQueue > 0, UInt64(queueCount) <= UInt64(UInt32.max)
    else { return nil }
    var boxes: [QueueBox] = []
    for index in 0..<queueCount {
      guard let box = QueueBox(
        number: UInt32(index), maximum: maximumFrameBytes, slotCount: slotsPerQueue)
      else { return nil }
      boxes.append(box)
    }
    self.boxes = boxes
    self.queueCount = queueCount
    self.slotsPerQueue = slotsPerQueue
    self.maximumFrameBytes = maximumFrameBytes
  }

  private func box(_ queue: Int) -> QueueBox? {
    guard queue >= 0, queue < boxes.count else { return nil }
    return boxes[queue]
  }

  /// Post one writable receive pin on a hardware queue. Nil means the queue
  /// is outside the registered interface shape; RingStep.wait/backpressure
  /// otherwise comes from the queue or ring exactly as the mechanism reports.
  @discardableResult
  public func post(
    queue: Int, pin: UInt64, iova: UInt64, ring: inout RingEndpoint
  ) -> RingStep? {
    guard let box = box(queue) else { return nil }
    guard pinOwners[pin] == nil else { return .wait }
    let step = box.queue.post(pin: pin, iova: iova, ring: &ring)
    if case .transferred = step { pinOwners[pin] = queue }
    return step
  }

  /// Route one completion record to the hardware queue it names. A stale,
  /// malformed or cross-queue completion is ignored by the underlying queue
  /// and returns nil here as well.
  public func receive(_ record: borrowing RingRecord) -> (queue: Int, id: UInt64)? {
    guard let done = NetFrameDone(record: record), done.direction == .receive else {
      return nil
    }
    let queue = Int(done.queue)
    guard let box = box(queue), let id = box.queue.receive(record) else { return nil }
    return (queue, id)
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
    deliver(queue: queue, id: id, sync: sync) { pin, iova, bytes, offloads, segmentSize, _ in
      consume(pin, iova, bytes, offloads, segmentSize)
    }
  }

  /// As `deliver(queue:id:sync:consume:)`, with the 802.1Q tag the driver
  /// reported removing as the last argument (zero without the VLAN bit).
  @discardableResult
  public func deliver(
    queue: Int, id: UInt64, sync: (UInt64) -> Bool,
    consumeTagged consume: (UInt64, UInt64, UInt32, UInt32, UInt32, UInt16) -> Void
  ) -> Bool {
    guard let box = box(queue) else { return false }
    return box.queue.deliver(
      id: id, sync: sync,
      consumeTagged: { pin, iova, bytes, offloads, segmentSize, vlanTag in
        pinOwners.removeValue(forKey: pin)
        consume(pin, iova, bytes, offloads, segmentSize, vlanTag)
      })
  }

  /// Stop every queue before driver teardown or restart.
  public func stop() {
    for box in boxes { box.queue.stop() }
  }

  /// Recover every queue as one epoch transition. Drain is evaluated once
  /// for the whole bridge, not once per queue; shape checks happen before
  /// mutation so recovery cannot half-advance a subset of hardware queues.
  /// Reclaimed pins are reported with their dense queue index.
  @discardableResult
  public func recover(
    removed: Bool, drainOldDomain: () -> Bool, reclaim: (Int, UInt64) -> Void
  ) -> Bool {
    guard boxes.allSatisfy({ $0.queue.phase == .stopped }),
      removed || boxes.allSatisfy({ $0.queue.epoch < .max }),
      drainOldDomain()
    else { return false }
    for (index, box) in boxes.enumerated() {
      guard box.queue.recover(removed: removed, drain: { true }, reclaim: { pin in
        pinOwners.removeValue(forKey: pin)
        reclaim(index, pin)
      }) else { return false }
    }
    return true
  }
}
