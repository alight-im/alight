import TarwinIPC
import TarwinNetWire

/// The receive lanes of one multi-queue interface, allocation-free
/// (decision NET-078): one `InterfaceRxQueue` per hardware queue, placed by
/// the owner in contiguous lane storage, plus the bridge-wide index that
/// keeps one writable DMA pin from being live on two queues. The lane
/// objects and every index live in memory the owner supplies; a copy of
/// this value names the same storage. Serialization is the owner's, as with
/// the queues themselves.
///
/// Lane storage is raw memory aligned for `InterfaceRxQueue` and holding
/// `queueCount` lanes at `MemoryLayout<InterfaceRxQueue>.stride`. The pin
/// index is a `WordMap` with room for every slot of every queue — the exact
/// bound of live receive pins — whose value word is the owning queue plus
/// one.
public struct NetRxLanes {
  private let laneBytes: UnsafeMutableRawBufferPointer
  private let pins: WordMap
  public let queueCount: Int
  public let slotsPerQueue: Int
  public let maximumFrameBytes: UInt32

  private static var laneStride: Int { MemoryLayout<InterfaceRxQueue>.stride }
  public static var laneAlignment: Int { MemoryLayout<InterfaceRxQueue>.alignment }

  /// Bytes of lane storage `queueCount` hardware queues need; nil when the
  /// count is zero, exceeds the ring record's queue number, or the size
  /// overflows.
  public static func storageBytes(queueCount: Int) -> Int? {
    guard queueCount > 0, UInt64(queueCount) <= UInt64(UInt32.max) + 1 else { return nil }
    let (bytes, overflow) = queueCount.multipliedReportingOverflow(by: laneStride)
    return overflow ? nil : bytes
  }

  /// Words of pin-index storage the shape needs; nil when the shape is
  /// invalid or beyond the index's bound.
  public static func pinStorageWords(queueCount: Int, slotsPerQueue: Int) -> Int? {
    guard queueCount > 0, slotsPerQueue > 0 else { return nil }
    let (total, overflow) = queueCount.multipliedReportingOverflow(by: slotsPerQueue)
    guard !overflow else { return nil }
    return WordMap.storageWords(capacity: total, valueWords: 1)
  }

  private func lane(_ queue: Int) -> UnsafeMutablePointer<InterfaceRxQueue>? {
    guard queue >= 0, queue < queueCount, let base = laneBytes.baseAddress else { return nil }
    // Invariant: initialization checked the alignment and byte length, then
    // initialized exactly `queueCount` lanes contiguously at `laneStride`.
    return base.advanced(by: queue * Self.laneStride).assumingMemoryBound(to: InterfaceRxQueue.self)
  }

  /// Format owner storage as receive lanes. `slots` is the contiguous slab
  /// of `slotsPerQueue` records for each queue, in queue order; `pinWords`
  /// is `pinStorageWords` long. Nil when the shape or storage is invalid.
  /// The queue memory is uninitialized afterwards only through
  /// `deinitialize`; the owner decides when the storage itself ends.
  public init?(
    formatting laneBytes: UnsafeMutableRawBufferPointer,
    slots: UnsafeMutableBufferPointer<RxSlot>,
    pinWords: UnsafeMutableBufferPointer<UInt64>,
    queueCount: Int, slotsPerQueue: Int, maximumFrameBytes: UInt32
  ) {
    guard maximumFrameBytes >= 14, maximumFrameBytes <= 65_553,
      let byteCount = Self.storageBytes(queueCount: queueCount),
      let pinWordCount = Self.pinStorageWords(
        queueCount: queueCount, slotsPerQueue: slotsPerQueue),
      laneBytes.count >= byteCount, pinWords.count >= pinWordCount,
      slotsPerQueue > 0, slots.count >= queueCount * slotsPerQueue,
      let base = laneBytes.baseAddress,
      UInt(bitPattern: base) % UInt(Self.laneAlignment) == 0,
      let pins = WordMap(formatting: pinWords, capacity: queueCount * slotsPerQueue, valueWords: 1)
    else { return nil }

    let lanes = base.bindMemory(to: InterfaceRxQueue.self, capacity: queueCount)
    var index = 0
    while index < queueCount {
      let first = index * slotsPerQueue
      let laneSlots = UnsafeMutableBufferPointer(rebasing: slots[first..<first + slotsPerQueue])
      guard let queue = InterfaceRxQueue(
        queue: UInt32(index), maximum: maximumFrameBytes, slots: laneSlots)
      else {
        // The checks above cover every failure of the queue initializer, so
        // this is only defensive cleanup if its contract ever grows.
        var initialized = 0
        while initialized < index {
          lanes.advanced(by: initialized).deinitialize(count: 1)
          initialized += 1
        }
        return nil
      }
      lanes.advanced(by: index).initialize(to: queue)
      index += 1
    }

    self.laneBytes = laneBytes
    self.pins = pins
    self.queueCount = queueCount
    self.slotsPerQueue = slotsPerQueue
    self.maximumFrameBytes = maximumFrameBytes
  }

  /// End the lifetime of every lane object. This does not free or reuse the
  /// owner's storage and does not itself reclaim posted pins; stop and
  /// recover first when pins remain outstanding.
  public func deinitialize() {
    var index = 0
    while index < queueCount {
      // Invariant: every lane below `queueCount` was initialized exactly
      // once by initialization and has not been deinitialized before.
      lane(index)?.deinitialize(count: 1)
      index += 1
    }
  }

  /// Post one writable receive pin on a hardware queue. Nil means the queue
  /// is outside the registered interface shape; `.wait` means the queue is
  /// full or the same pin is already live on a queue.
  @discardableResult
  public func post(
    queue: Int, pin: UInt64, iova: UInt64, ring: inout RingEndpoint
  ) -> RingStep? {
    guard let lane = lane(queue) else { return nil }
    guard pins.position(of: pin) == nil else { return .wait }
    let step = lane.pointee.post(pin: pin, iova: iova, ring: &ring)
    if case .transferred = step {
      // Invariant: live pins are the occupied slots of all lanes, so their
      // count is below the map's exact total-slot capacity whenever a lane
      // has just accepted one more.
      let position = pins.insert(pin)
      precondition(position != nil, "receive pin index smaller than the lanes it indexes")
      pins[position!, 0] = UInt64(queue + 1)
    }
    return step
  }

  /// Route one completion record to the hardware queue it names. A stale,
  /// malformed or cross-queue completion returns nil exactly as the
  /// underlying queue reports it.
  public func receive(_ record: borrowing RingRecord) -> (queue: Int, id: UInt64)? {
    guard let done = NetFrameDone(record: record), done.direction == .receive else {
      return nil
    }
    let queue = Int(done.queue)
    guard let lane = lane(queue), let id = lane.pointee.receive(record) else { return nil }
    return (queue, id)
  }

  /// Synchronize and consume one completed buffer. False leaves the
  /// completion owned by its queue for retry.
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
    guard let lane = lane(queue) else { return false }
    return lane.pointee.deliver(
      id: id, sync: sync,
      consumeTagged: { pin, iova, bytes, offloads, segmentSize, vlanTag in
        _ = pins.remove(pin)
        consume(pin, iova, bytes, offloads, segmentSize, vlanTag)
      })
  }

  /// Stop every queue before driver teardown or restart.
  public func stop() {
    var index = 0
    while index < queueCount {
      lane(index)?.pointee.stop()
      index += 1
    }
  }

  /// Recover every queue as one epoch transition. The old DMA domain is
  /// drained once for the whole interface after every lane is known stopped
  /// and before the first lane advances. Reclaimed pins are reported with
  /// their dense queue index.
  @discardableResult
  public func recover(
    removed: Bool, drainOldDomain: () -> Bool, reclaim: (Int, UInt64) -> Void
  ) -> Bool {
    var index = 0
    while index < queueCount {
      guard let lane = lane(index), lane.pointee.phase == .stopped,
        removed || lane.pointee.epoch < .max
      else { return false }
      index += 1
    }
    guard drainOldDomain() else { return false }
    index = 0
    while index < queueCount {
      guard let lane = lane(index) else { return false }
      // The shape checks above leave no failing case of the lane's own
      // recover contract: it is stopped, its epoch can advance unless the
      // queue is removed, and its drain closure always succeeds.
      let recovered = lane.pointee.recover(removed: removed, drain: { true }) { pin in
        _ = pins.remove(pin)
        reclaim(index, pin)
      }
      guard recovered else { return false }
      index += 1
    }
    return true
  }
}
