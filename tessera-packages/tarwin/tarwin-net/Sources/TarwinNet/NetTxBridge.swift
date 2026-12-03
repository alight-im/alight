import TarwinNetWire

/// Copy-mode bridge from pump egress to the interface transmit queue
/// (COMPOSITION.md §4): the publication adapter that makes NetEgress real
/// on an InterfaceTxQueue. Each egress is copied into a bounded frame pool
/// and enqueued as a memory-referenced TxPacket; the queue's fair scheduler
/// then applies departure times, per-flow finish times and background
/// yielding exactly as §21.5 specifies. Zero-copy TX — endpoint writes
/// pinned at the source, never copied — is the deeper composition this
/// bridge's shape anticipates: the copy lives only in the pool fill, the
/// queue path is already reference-based.
///
/// Serialized with the owning NetPump: composition calls publish from the
/// pump's emit path and drain on timers/writable notifications.
public final class NetTxBridge {
  /// Class-boxed because InterfaceTxQueue is noncopyable.
  private final class QueueBox {
    var queue: InterfaceTxQueue
    init(_ queue: consuming InterfaceTxQueue) { self.queue = queue }
  }
  private let box: QueueBox
  private let packets: UnsafeMutableBufferPointer<TxSlot>
  private let flows: UnsafeMutableBufferPointer<TxFlow>
  /// Frame pool: slotCount fixed-size frames in one allocation. memory is a
  /// stable nonzero identifier; offsets index into it.
  private let pool: UnsafeMutableRawBufferPointer
  private let slotBytes: Int, slotCount: Int
  private var free: [Int]
  /// pool-slot index per outstanding pin token.
  private var slotOfPin: [UInt64: Int] = [:]
  /// flow identity per pin, for the transmit handoff.
  private var flowOfPin: [UInt64: UInt64] = [:]
  /// Offload request of pool packets that have one, for the link drain.
  private var requestOfPin: [UInt64: (offloads: UInt32, segmentSize: UInt32)] = [:]
  private struct ReferencedPin {
    let external: UInt64, flow: UInt64, scatterVectors: UInt32
    let released: (UInt64, TxDisposition) -> Void
  }
  /// Queue tokens are bridge-owned; caller pin identifiers occupy a
  /// separate namespace and may numerically match a pool token.
  private var pins: [UInt64: ReferencedPin] = [:]
  private var externalPins: Set<UInt64> = []
  private var nextPin: UInt64 = 0
  /// QoS/policy attribution for enqueued packets: composition maps the pump
  /// connection id (zero for datagrams) to the owning process koid.
  private let attribute: (UInt64) -> UInt64
  private let memoryId: UInt64 = 1

  public init?(
    slots: Int, slotBytes: Int, queuePackets: Int, queueFlows: Int,
    attribute: @escaping (UInt64) -> UInt64
  ) {
    guard slots > 0, slotBytes >= 128, queuePackets > 0, queueFlows > 0 else { return nil }
    self.slotBytes = slotBytes
    slotCount = slots
    pool = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * slotBytes, alignment: 4096)
    free = Array((0..<slots).reversed())
    packets = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: queuePackets)
    flows = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: queueFlows)
    packets.initialize(repeating: TxSlot())
    flows.initialize(repeating: TxFlow())
    box = QueueBox(InterfaceTxQueue(packets: packets, flows: flows))
    self.attribute = attribute
  }

  deinit {
    // Dispatch is synchronous, so no device mapping survives a drain call.
    // Withdraw queued packets before returning their pins to their owners.
    box.queue.stop()
    _ = box.queue.recover(removed: true, drainOldDomain: { true }) { _, _, _ in }
    let outstanding = Array(pins.values)
    packets.deinitialize()
    packets.deallocate()
    flows.deinitialize()
    flows.deallocate()
    pool.deallocate()
    for pin in outstanding { pin.released(pin.external, .deviceRemoved) }
  }

  /// Largest contiguous copy-mode frame this bridge can publish. TSO
  /// composition reads this before enabling oversized TCP superframes;
  /// referenced zero-copy frames have their own pin contract and are not
  /// bounded by this copy pool geometry.
  public var maximumCopyFrameBytes: Int { slotBytes }

  /// Earliest departure time waiting in the interface queue. Composition
  /// includes this in the network task's next wake: a paced packet cannot
  /// rely on unrelated ingress or timer work for its transmission pass.
  public func nextDeparture() -> UInt64? { box.queue.nextDeparture() }

  /// Copy one egress into the pool and enqueue it. False when the packet is
  /// malformed for the queue or the pool/queue is full — the pump keeps its
  /// output retryable, so a full queue is backpressure, not loss.
  /// Offload metadata is a property of the interface capability decision,
  /// not of the pump egress: composition decides hardware segmentation at
  /// this seam and passes the request through, defaulting to software-always.
  public func publish(_ egress: NetEgress, offloads: UInt32 = 0, segmentSize: UInt32 = 0) -> Bool {
    guard egress.bytes.count <= slotBytes, !free.isEmpty, let process = Optional(attribute(egress.connection)),
      process != 0
    else { return false }
    let slot = free.removeLast()
    let offset = slot * slotBytes
    egress.bytes.withUnsafeBytes { src in
      UnsafeMutableRawBufferPointer(rebasing: pool[offset..<offset + egress.bytes.count])
        .copyMemory(from: src)
    }
    let wireCost = egress.tcpSegmentSize > 0
      ? tcpSegmentationWireBytes(egress.bytes, segmentSize: Int(egress.tcpSegmentSize)) : nil
    let key = box.queue.enqueue(
      TxPacket(
        process: process, flow: egress.flow, memory: memoryId, offset: UInt64(offset),
        bytes: UInt32(egress.bytes.count), notBefore: egress.notBefore,
        background: egress.background, offloads: offloads, segmentSize: segmentSize,
        costBytes: UInt32(min(wireCost ?? egress.bytes.count, Int(UInt32.max)))),
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        guard nextPin < .max else { return 0 }
        nextPin += 1
        let pinToken = nextPin
        self.slotOfPin[pinToken] = slot
        self.flowOfPin[pinToken] = egress.flow
        if offloads != 0 { self.requestOfPin[pinToken] = (offloads, segmentSize) }
        return pinToken
      })
    if key == 0 {
      free.append(slot)
      return false
    }
    return true
  }

  /// Zero-copy publish: the caller owns pinned memory holding exactly the
  /// wire bytes and hands over a reference — nothing copies. `pin` is the
  /// caller's memory pin (endpoint write memory, granted and locked per the
  /// endpoint contract); the bridge never copies and never frees it — on
  /// completion the retire callback reports the pin back to the owner
  /// through `released`. Pool capacity is untouched: referenced packets
  /// consume only queue slots, which backpressure correctly bounds. Each
  /// outstanding caller pin must be distinct; on failure ownership remains
  /// with the caller. Destroying the bridge returns queued pins with
  /// `deviceRemoved`.
  /// This is the reference half of §21 zero-copy TX; the endpoint-side
  /// contract (writes pinned at the source) consumes it.
  public func publishReferenced(
    _ packet: TxPacket, pin: UInt64,
    released: @escaping (UInt64, TxDisposition) -> Void
  ) -> Bool {
    guard pin != 0, !externalPins.contains(pin) else { return false }
    let key = box.queue.enqueue(
      packet,
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        guard nextPin < .max else { return 0 }
        nextPin += 1
        pins[nextPin] = ReferencedPin(
          external: pin, flow: packet.flow, scatterVectors: packet.scatterVectors, released: released)
        externalPins.insert(pin)
        return nextPin
      })
    return key != 0
  }

  /// Transmit everything due: the fair scheduler picks in finish-time
  /// order, departure times gate eligibility, background yields under
  /// congestion. Synchronous completion model — a successful transmit
  /// completes immediately and returns its pool slot. `transmit` receives
  /// the wire bytes and flow identity; false means retry later (ring full).
  /// Returns the number of packets transmitted.
  ///
  /// The byte pointer is borrowed only for the synchronous `transmit` call.
  /// Copy-mode packets point into the frame pool; referenced packets point
  /// into the caller-pinned memory resolved by `read`. Neither path copies
  /// the frame here — copying a referenced packet at dispatch would defeat
  /// the pin contract. `read` must return exactly the enqueued byte count
  /// and memory that remains valid while its pin is outstanding. Contiguous
  /// referenced packets without a reader stay queued (the publish closure
  /// declines, preserving order); scatter packets never use this byte view and
  /// must drain through drainScatter instead.
  @discardableResult
  public func drain(
    at now: UInt64, congested: Bool,
    read: ((UInt64) -> UnsafeRawBufferPointer?)? = nil,
    transmit: (UnsafeRawBufferPointer, UInt64) -> Bool
  ) -> Int
  {
    var sent = 0
    while true {
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      // Transmit inside the publish closure: false there means nothing was
      // published, so ring backpressure leaves the packet queued for retry
      // rather than stuck in the published-but-incomplete state.
      let dispatched = box.queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        let bytes: UnsafeRawBufferPointer
        let flow: UInt64
        if let slot = slotOfPin[pin], let f = flowOfPin[pin] {
          bytes = UnsafeRawBufferPointer(
            rebasing: pool[slot * slotBytes..<slot * slotBytes + Int(n)])
          flow = f
        } else if let entry = pins[pin], entry.scatterVectors == 0,
          let referenced = read?(entry.external), referenced.count == Int(n)
        {
          bytes = referenced
          flow = entry.flow
        } else { return false }
        guard transmit(bytes, flow) else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        if let slot = self.slotOfPin.removeValue(forKey: pin) {
          self.free.append(slot)
        }
        self.flowOfPin.removeValue(forKey: pin)
        self.requestOfPin.removeValue(forKey: pin)
        if let entry = self.pins.removeValue(forKey: pin) {
          self.externalPins.remove(entry.external)
          entry.released(entry.external, disposition)
        }
      }
    }
    return sent
  }
  /// As `drain` for an Ethernet interface: every due packet goes through
  /// the interface's link, which frames it for `emit` or holds it while
  /// the next hop's address resolves. A packet the link holds or cannot
  /// route has left the queue, so one silent neighbor never stalls the
  /// flows behind it; only a full ring (the link reporting backpressure)
  /// leaves the packet queued. `unreachable` hears of packets the link
  /// refused for want of a route or an answering neighbor, by flow.
  @discardableResult
  public func drain(
    at now: UInt64, congested: Bool, link: EthernetLink,
    read: ((UInt64) -> UnsafeRawBufferPointer?)? = nil,
    unreachable: (UInt64, LinkUnreachable) -> Void = { _, _ in },
    emit: (LinkFrame) -> Bool
  ) -> Int {
    var sent = 0
    while true {
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      let dispatched = box.queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        let bytes: UnsafeRawBufferPointer
        let flow: UInt64
        if let slot = slotOfPin[pin], let f = flowOfPin[pin] {
          bytes = UnsafeRawBufferPointer(
            rebasing: pool[slot * slotBytes..<slot * slotBytes + Int(n)])
          flow = f
        } else if let entry = pins[pin], entry.scatterVectors == 0,
          let referenced = read?(entry.external), referenced.count == Int(n)
        {
          bytes = referenced
          flow = entry.flow
        } else { return false }
        let request = requestOfPin[pin]
        switch link.output(
          Array(bytes), offloads: request?.offloads ?? 0,
          segmentSize: request?.segmentSize ?? 0, at: now, emit: emit)
        {
        case .backpressure:
          return false
        case .unreachable(let reason):
          unreachable(flow, reason)
        case .sent, .queued, .malformed:
          break
        }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        if let slot = self.slotOfPin.removeValue(forKey: pin) {
          self.free.append(slot)
        }
        self.flowOfPin.removeValue(forKey: pin)
        self.requestOfPin.removeValue(forKey: pin)
        if let entry = self.pins.removeValue(forKey: pin) {
          self.externalPins.remove(entry.external)
          entry.released(entry.external, disposition)
        }
      }
    }
    return sent
  }

  /// Drain scatter/gather referenced packets as DMA vectors. The vector
  /// list is the contract the ring carries; payload memory is never exposed
  /// to or copied by the bridge. `readVectors` resolves the caller pin to a
  /// private snapshot of exactly the enqueued vector count. False transmit
  /// is backpressure and leaves the packet queued.
  @discardableResult
  public func drainScatter(
    at now: UInt64, congested: Bool,
    readVectors: (UInt64) -> [NetDmaVector]?,
    transmit: ([NetDmaVector], UInt64) -> Bool
  ) -> Int {
    var sent = 0
    while true {
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      let dispatched = box.queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        guard let entry = pins[pin], entry.scatterVectors != 0,
          let vectors = readVectors(entry.external), vectors.count == Int(entry.scatterVectors)
        else { return false }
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
        guard valid, total == UInt64(n), transmit(vectors, entry.flow) else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        if let slot = self.slotOfPin.removeValue(forKey: pin) {
          self.free.append(slot)
        }
        self.flowOfPin.removeValue(forKey: pin)
        self.requestOfPin.removeValue(forKey: pin)
        if let entry = self.pins.removeValue(forKey: pin) {
          self.externalPins.remove(entry.external)
          entry.released(entry.external, disposition)
        }
      }
    }
    return sent
  }

}
