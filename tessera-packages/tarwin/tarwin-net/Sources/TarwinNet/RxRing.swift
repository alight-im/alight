import TarwinNetIPv6
import TarwinIPC
import TarwinNetWire

public struct RxSlot {
  fileprivate var id: UInt64 = 0, pin: UInt64 = 0, iova: UInt64 = 0, bytes: UInt32 = 0,
    received: UInt32 = 0, offloads: UInt32 = 0, segmentSize: UInt32 = 0, vlanTag: UInt16 = 0
  /// Two indexes kept in the slab itself: `idBucket` and `pinBucket` head
  /// the chains of posted slots whose frame id or pin hashes to this cell,
  /// `idChain` and `pinChain` link a slot to the next one in its chain. A
  /// released slot's `idChain` names the next released slot.
  fileprivate var idBucket: Int = -1, idChain: Int = -1, pinBucket: Int = -1, pinChain: Int = -1
  public init() {}
}
/// One queue per hardware RX ring. A caller transfers a distinct writable
/// pin only on successful publication; it retains ownership on backpressure.
///
/// Posting a buffer, matching a completion and delivering a frame each cost
/// the same whatever the number of buffers posted: released slots are
/// listed, and posted ones are found by frame id and by pin through the
/// indexes in the slab.
public struct InterfaceRxQueue: ~Copyable {
  public let queue: UInt32, maximum: UInt32
  public private(set) var epoch: UInt64 = 1, phase: InterfacePhase = .running
  private var last: UInt64 = 0
  private let slots: UnsafeMutableBufferPointer<RxSlot>
  /// Slots at and above the mark were never used; released ones are listed.
  private var mark = 0, free = -1
  public init?(queue: UInt32, maximum: UInt32, slots: UnsafeMutableBufferPointer<RxSlot>) {
    guard maximum >= 14, maximum <= 65553, !slots.isEmpty else { return nil }
    var i = 0
    while i < slots.count {
      guard slots[i].id == 0 else { return nil }
      slots[i] = RxSlot()
      i += 1
    }
    self.queue = queue
    self.maximum = maximum
    self.slots = slots
  }

  private func idCell(_ id: UInt64) -> Int { Int(id % UInt64(slots.count)) }
  private func pinCell(_ pin: UInt64) -> Int {
    let mixed = pin &* 0x9e37_79b9_7f4a_7c15
    return Int((mixed ^ (mixed >> 32)) % UInt64(slots.count))
  }
  private func slot(id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    var i = slots[idCell(id)].idBucket
    while i >= 0 {
      if slots[i].id == id { return i }
      i = slots[i].idChain
    }
    return nil
  }
  private func holds(pin: UInt64) -> Bool {
    var i = slots[pinCell(pin)].pinBucket
    while i >= 0 {
      if slots[i].pin == pin { return true }
      i = slots[i].pinChain
    }
    return false
  }
  private func unused() -> Int? {
    if free >= 0 { return free }
    return mark < slots.count ? mark : nil
  }
  /// Take `entry`, which `unused()` returned, and enter it in both indexes.
  private mutating func occupy(_ entry: Int, id: UInt64, pin: UInt64, iova: UInt64) {
    if entry == free { free = slots[entry].idChain } else { mark += 1 }
    slots[entry].id = id
    slots[entry].pin = pin
    slots[entry].iova = iova
    slots[entry].bytes = maximum
    slots[entry].received = 0
    let byId = idCell(id), byPin = pinCell(pin)
    slots[entry].idChain = slots[byId].idBucket
    slots[byId].idBucket = entry
    slots[entry].pinChain = slots[byPin].pinBucket
    slots[byPin].pinBucket = entry
  }
  /// Leave both indexes and join the released list. The cell's own bucket
  /// heads stay: they belong to the cell, not to the slot stored in it.
  private mutating func release(_ entry: Int) {
    let byId = idCell(slots[entry].id), byPin = pinCell(slots[entry].pin)
    if slots[byId].idBucket == entry {
      slots[byId].idBucket = slots[entry].idChain
    } else {
      var i = slots[byId].idBucket
      while i >= 0, slots[i].idChain != entry { i = slots[i].idChain }
      if i >= 0 { slots[i].idChain = slots[entry].idChain }
    }
    if slots[byPin].pinBucket == entry {
      slots[byPin].pinBucket = slots[entry].pinChain
    } else {
      var i = slots[byPin].pinBucket
      while i >= 0, slots[i].pinChain != entry { i = slots[i].pinChain }
      if i >= 0 { slots[i].pinChain = slots[entry].pinChain }
    }
    slots[entry].id = 0
    slots[entry].pin = 0
    slots[entry].received = 0
    slots[entry].pinChain = -1
    slots[entry].idChain = free
    free = entry
  }

  public mutating func post(pin: UInt64, iova: UInt64, ring: inout RingEndpoint) -> RingStep {
    guard phase == .running, pin != 0, last < .max, !holds(pin: pin), let entry = unused(),
      let f = NetFrame(
        direction: .receive, queue: queue, id: last + 1, epoch: epoch, iova: iova, bytes: maximum)
    else { return .wait }
    let step = ring.push(f.record())
    if case .transferred = step {
      last += 1
      occupy(entry, id: last, pin: pin, iova: iova)
    }
    return step
  }
  public mutating func receive(_ r: borrowing RingRecord) -> UInt64? {
    guard phase == .running, let d = NetFrameDone(record: r), d.direction == .receive,
      d.queue == queue, d.epoch == epoch,
      let i = slot(id: d.id), slots[i].received == 0,
      d.bytes <= slots[i].bytes
    else { return nil }
    slots[i].received = d.bytes
    slots[i].offloads = d.offloads
    slots[i].segmentSize = d.segmentSize
    slots[i].vlanTag = d.vlanTag
    return d.id
  }
  /// sync removes device write access and performs cache maintenance. On
  /// failure nothing is delivered and the buffer stays pinned for retry.
  /// The consume closure receives the pin, its posted IOVA, the received
  /// byte count and the driver's completion offload report verbatim —
  /// checksum validation, coalescing and the coalesced segment size —
  /// so the composition layer never has to re-derive what the ring
  /// completion already proved.
  public mutating func deliver(
    id: UInt64, sync: (UInt64) -> Bool,
    consume: (UInt64, UInt64, UInt32, UInt32, UInt32) -> Void
  ) -> Bool {
    deliver(id: id, sync: sync) { pin, iova, received, offloads, segmentSize, _ in
      consume(pin, iova, received, offloads, segmentSize)
    }
  }
  /// As `deliver(id:sync:consume:)`, with the 802.1Q tag the driver
  /// reported removing as the last argument (zero without the VLAN bit).
  public mutating func deliver(
    id: UInt64, sync: (UInt64) -> Bool,
    consumeTagged consume: (UInt64, UInt64, UInt32, UInt32, UInt32, UInt16) -> Void
  ) -> Bool {
    guard phase == .running, let i = slot(id: id), slots[i].received > 0, sync(slots[i].pin)
    else { return false }
    let slot = slots[i]
    release(i)
    consume(slot.pin, slot.iova, slot.received, slot.offloads, slot.segmentSize, slot.vlanTag)
    return true
  }
  public mutating func stop() { if phase == .running { phase = .stopped } }
  public mutating func recover(removed: Bool, drain: () -> Bool, reclaim: (UInt64) -> Void) -> Bool
  {
    guard phase == .stopped, removed || epoch < .max, drain() else { return false }
    // Every buffer goes back at once, so the slab starts over: one pass
    // over it for the whole recovery, clearing the index heads as well.
    var i = 0
    while i < slots.count {
      let pin = slots[i].id != 0 ? slots[i].pin : 0
      slots[i] = RxSlot()
      if pin != 0 { reclaim(pin) }
      i += 1
    }
    mark = 0
    free = -1
    if removed {
      phase = .removed
    } else {
      epoch += 1
      phase = .running
    }
    return true
  }
}
