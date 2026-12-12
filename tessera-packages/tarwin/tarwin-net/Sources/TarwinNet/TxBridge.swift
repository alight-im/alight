import TarwinNetIPv6
import TarwinNetWire

/// The allocation-free transmit bridge (decision NET-093): copy-mode frames
/// live in one owner-supplied pool, referenced frames keep their caller pin,
/// and every packet waits in the owner-supplied `InterfaceTxQueue`. The
/// bridge's pin identities are a `TxPinTable` in owner-supplied words. A
/// kernel composition sizes all four stores once; copies of this value are
/// forbidden because the queue is noncopyable.
///
/// The bridge owns no memory and has no automatic teardown. Before the
/// queue's storage is reused or the interface goes away, the owner stops the
/// bridge and succeeds `recover(removed:drainOldDomain:release:)`, which
/// reports every outstanding referenced pin exactly once.
public struct TxBridge: ~Copyable {
  private var queue: InterfaceTxQueue
  private let pool: UnsafeMutableRawBufferPointer
  private let freeSlots: UnsafeMutableBufferPointer<UInt32>
  private let slotBytes: Int
  private var freeCount: Int
  private let pins: TxPinTable
  private var nextPin: UInt64 = 0
  private let memoryId: UInt64

  /// Format a bridge over storage its owner supplies. `packets` and `flows`
  /// are the transmit queue's slabs; `pool` holds `slots` fixed-size frames;
  /// `freeSlotStorage` has room for `slots` entries; `pinStorage` has at
  /// least `TxPinTable.storageWords(capacity: packets.count)` words. Nil
  /// when the geometry is impossible or any store is short. The queue slabs
  /// must already be initialized to `TxSlot()` and `TxFlow()` values.
  public init?(
    packets: UnsafeMutableBufferPointer<TxSlot>,
    flows: UnsafeMutableBufferPointer<TxFlow>,
    pool: UnsafeMutableRawBufferPointer,
    slots: Int,
    slotBytes: Int,
    freeSlotStorage: UnsafeMutableBufferPointer<UInt32>,
    pinStorage: UnsafeMutableBufferPointer<UInt64>,
    memoryId: UInt64 = 1
  ) {
    guard packets.count > 0, flows.count > 0, slots > 0, slots <= Int(UInt32.max),
      slotBytes >= 128, slotBytes <= Int(UInt32.max), memoryId != 0,
      freeSlotStorage.count >= slots,
      slots <= Int.max / slotBytes, pool.count >= slots * slotBytes,
      let pinWords = TxPinTable.storageWords(capacity: packets.count),
      pinStorage.count >= pinWords,
      let pins = TxPinTable(formatting: pinStorage, capacity: packets.count)
    else { return nil }
    for index in 0..<slots {
      freeSlotStorage[index] = UInt32(slots - 1 - index)
    }
    self.pool = pool
    self.freeSlots = freeSlotStorage
    self.slotBytes = slotBytes
    freeCount = slots
    self.pins = pins
    self.memoryId = memoryId
    queue = InterfaceTxQueue(packets: packets, flows: flows)
  }

  /// Largest contiguous copy-mode frame this bridge can publish.
  public var maximumCopyFrameBytes: Int { slotBytes }

  /// Earliest departure time waiting in the interface queue.
  public func nextDeparture() -> UInt64? { queue.nextDeparture() }

  /// Copy one contiguous wire packet into the pool and enqueue it. False,
  /// changing nothing that is observable, when the packet is malformed, the
  /// pool or queue is full, or its offload shape cannot go on the wire. The
  /// caller supplies the endpoint-attributed process directly; composition
  /// policy does not belong in this storage form.
  public mutating func publishCopy(
    process: UInt64,
    flow: UInt64,
    bytes: PacketBytes,
    notBefore: UInt64,
    background: Bool,
    tcpSegmentSize: UInt32 = 0,
    offloads: UInt32 = 0,
    segmentSize: UInt32 = 0,
    vlanTag: UInt16 = 0
  ) -> Bool {
    guard process != 0, flow != 0, bytes.count > 0, bytes.count <= slotBytes,
      freeCount > 0
    else { return false }
    freeCount -= 1
    let slot = Int(freeSlots[freeCount])
    let offset = slot * slotBytes
    // Invariant: the initializer proved slots * slotBytes fits the pool and
    // the slot number came from the bounded free-slot stack.
    UnsafeMutableRawBufferPointer(rebasing: pool[offset..<offset + bytes.count])
      .copyMemory(from: bytes.base)
    let wireCost = tcpSegmentSize > 0
      ? tcpSegmentationWireBytes(bytes, segmentSize: Int(tcpSegmentSize)) : nil
    var next = nextPin
    var issuedPin: UInt64 = 0
    let pins = self.pins
    let key = queue.enqueue(
      TxPacket(
        process: process, flow: flow, memory: memoryId, offset: UInt64(offset),
        bytes: UInt32(bytes.count), notBefore: notBefore, background: background,
        offloads: offloads, segmentSize: segmentSize,
        costBytes: UInt32(min(wireCost ?? bytes.count, Int(UInt32.max))), vlanTag: vlanTag),
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        guard next < .max else { return 0 }
        next += 1
        let token = next
        guard pins.insertPool(
          token: token, slot: slot, flow: flow,
          offloads: offloads, segmentSize: segmentSize, vlanTag: vlanTag)
        else { return 0 }
        issuedPin = token
        return token
      })
    nextPin = next
    guard key != 0 else {
      freeSlots[freeCount] = UInt32(slot)
      freeCount += 1
      return false
    }
    precondition(issuedPin != 0)
    return true
  }

  /// Enqueue caller-pinned memory without copying it. `pin` is in the
  /// caller's namespace and may numerically equal a pool token. The caller
  /// keeps ownership on false; on true the pin is reported to `release`
  /// exactly once by a later completion or removal. No release closure is
  /// stored here, so the kernel form carries no allocation or reentrant
  /// ownership graph.
  public mutating func publishReferenced(_ packet: TxPacket, pin external: UInt64) -> Bool {
    guard external != 0, !pins.containsExternal(external) else { return false }
    var next = nextPin
    var issuedPin: UInt64 = 0
    let pins = self.pins
    let key = queue.enqueue(
      packet,
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        guard next < .max else { return 0 }
        next += 1
        let token = next
        guard pins.insertReferenced(
          token: token, external: external, flow: packet.flow,
          scatterVectors: packet.scatterVectors,
          offloads: packet.offloads, segmentSize: packet.segmentSize,
          vlanTag: packet.vlanTag)
        else { return 0 }
        issuedPin = token
        return token
      })
    nextPin = next
    guard key != 0 else { return false }
    precondition(issuedPin != 0)
    return true
  }

  private static func completePin(
    _ pin: UInt64,
    disposition: TxDisposition,
    pins: TxPinTable,
    freeSlots: UnsafeMutableBufferPointer<UInt32>,
    freeCount: inout Int,
    release: (UInt64, TxDisposition) -> Void
  ) {
    guard let entry = pins.remove(pin) else { return }
    if let slot = entry.poolSlot {
      precondition(freeCount < freeSlots.count)
      freeSlots[freeCount] = UInt32(slot)
      freeCount += 1
    }
    if entry.kind == .referenced { release(entry.external, disposition) }
  }

  /// Stop ordinary dispatch. Driver recovery is completed with `recover`.
  public mutating func stop() { queue.stop() }

  /// Recover or remove the interface epoch. Published packets are never
  /// replayed; unpublished packets survive a restart. Every pin the queue
  /// retires is completed exactly once: copy slots return to the pool and
  /// referenced pins are reported through `release` as `inFlightLost` or
  /// `deviceRemoved`.
  @discardableResult
  public mutating func recover(
    removed: Bool,
    drainOldDomain: () -> Bool,
    release: (UInt64, TxDisposition) -> Void
  ) -> Bool {
    let pins = self.pins
    let freeSlots = self.freeSlots
    var freeCount = self.freeCount
    let recovered = queue.recover(removed: removed, drainOldDomain: drainOldDomain) {
      _, pin, disposition in
      Self.completePin(
        pin, disposition: disposition, pins: pins, freeSlots: freeSlots,
        freeCount: &freeCount, release: release)
    }
    self.freeCount = freeCount
    return recovered
  }

  /// Transmit contiguous packets whose departure time has arrived. `read`
  /// resolves a referenced contiguous pin for exactly the synchronous
  /// transmit call; a missing or wrong-sized read leaves that packet queued.
  /// False transmission is ring backpressure and likewise leaves it queued.
  @discardableResult
  public mutating func drain(
    at now: UInt64,
    congested: Bool,
    read: ((UInt64) -> UnsafeRawBufferPointer?)? = nil,
    release: (UInt64, TxDisposition) -> Void = { _, _ in },
    transmit: (UnsafeRawBufferPointer, UInt64, UInt32, UInt32, UInt16) -> Bool
  ) -> Int {
    var sent = 0
    while true {
      let pins = self.pins
      let pool = self.pool
      let slotBytes = self.slotBytes
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      let dispatched = queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        let bytes: UnsafeRawBufferPointer
        guard let entry = pins.entry(pin) else { return false }
        if let slot = entry.poolSlot {
          let start = slot * slotBytes
          // Invariant: copy publication admitted at most slotBytes and the
          // pool geometry was proved in the initializer.
          bytes = UnsafeRawBufferPointer(rebasing: pool[start..<start + Int(n)])
        } else if entry.kind == .referenced, entry.scatterVectors == 0,
          let referenced = read?(entry.external), referenced.count == Int(n)
        {
          bytes = referenced
        } else {
          return false
        }
        guard transmit(bytes, entry.flow, entry.offloads, entry.segmentSize, entry.vlanTag)
        else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      let pinsAfter = self.pins
      let freeSlots = self.freeSlots
      var freeCount = self.freeCount
      _ = queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        Self.completePin(
          pin, disposition: disposition, pins: pinsAfter, freeSlots: freeSlots,
          freeCount: &freeCount, release: release)
      }
      self.freeCount = freeCount
    }
    return sent
  }

  /// Transmit referenced scatter/gather packets as DMA-vector lists.
  /// `withVectors` lends the vector list to its closure, so the memory's
  /// lifetime is explicit however the owner stores it. The vectors must
  /// name exactly the enqueued byte count; malformed lists remain queued
  /// rather than reaching a device.
  @discardableResult
  public mutating func drainScatter(
    at now: UInt64,
    congested: Bool,
    withVectors: (UInt64, (UnsafeBufferPointer<NetDmaVector>) -> Bool) -> Bool,
    release: (UInt64, TxDisposition) -> Void = { _, _ in },
    transmit: (UnsafeBufferPointer<NetDmaVector>, UInt64, UInt32, UInt32, UInt16) -> Bool
  ) -> Int {
    var sent = 0
    while true {
      let pins = self.pins
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      let dispatched = queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        guard let entry = pins.entry(pin), entry.kind == .referenced,
          entry.scatterVectors != 0
        else { return false }
        let transmitted = withoutActuallyEscaping(transmit) { transmit in
          withVectors(entry.external) { vectors in
            guard vectors.count == Int(entry.scatterVectors) else { return false }
            var total: UInt64 = 0
            var valid = true
            for vector in vectors {
              guard vector.bytes != 0, UInt64(vector.bytes) - 1 <= UInt64.max - vector.address else {
                valid = false
                break
              }
              total += UInt64(vector.bytes)
              guard total <= UInt64(n) else {
                valid = false
                break
              }
            }
            guard valid, total == UInt64(n) else { return false }
            return transmit(vectors, entry.flow, entry.offloads, entry.segmentSize, entry.vlanTag)
          }
        }
        guard transmitted else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      let pinsAfter = self.pins
      let freeSlots = self.freeSlots
      var freeCount = self.freeCount
      _ = queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        Self.completePin(
          pin, disposition: disposition, pins: pinsAfter, freeSlots: freeSlots,
          freeCount: &freeCount, release: release)
      }
      self.freeCount = freeCount
    }
    return sent
  }
}
