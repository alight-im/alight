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
  /// What every outstanding bridge pin token names, in the allocation-free
  /// table (NET-092). The hosted bridge owns its words; a kernel composition
  /// sizes and uses the table directly.
  private var pinWords: [UInt64]
  /// Release callbacks of referenced pins. The closure itself is hosted
  /// composition state; every identity and fast-path metadata fact is in
  /// `pinWords`.
  private var releases: [
    UInt64: (external: UInt64, released: (UInt64, TxDisposition) -> Void)
  ] = [:]
  /// Queue tokens are bridge-owned; caller pin identifiers occupy a
  /// separate namespace and may numerically match a pool token.
  private var nextPin: UInt64 = 0
  /// QoS/policy attribution for enqueued packets: composition maps the pump
  /// connection id (zero for datagrams) to the owning process koid.
  private let attribute: (UInt64) -> UInt64
  private let memoryId: UInt64 = 1

  public init?(
    slots: Int, slotBytes: Int, queuePackets: Int, queueFlows: Int,
    attribute: @escaping (UInt64) -> UInt64
  ) {
    guard slots > 0, slotBytes >= 128, queuePackets > 0, queueFlows > 0,
      let pinWordCount = TxPinTable.storageWords(capacity: queuePackets)
    else { return nil }
    var pinWords = [UInt64](repeating: 0, count: pinWordCount)
    let formatted = pinWords.withUnsafeMutableBufferPointer {
      TxPinTable(formatting: $0, capacity: queuePackets) != nil
    }
    guard formatted else { return nil }
    self.slotBytes = slotBytes
    slotCount = slots
    self.pinWords = pinWords
    pool = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * slotBytes, alignment: 4096)
    free = Array((0..<slots).reversed())
    packets = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: queuePackets)
    flows = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: queueFlows)
    packets.initialize(repeating: TxSlot())
    flows.initialize(repeating: TxFlow())
    box = QueueBox(InterfaceTxQueue(packets: packets, flows: flows))
    self.attribute = attribute
  }

  private func withPins<R>(_ body: (TxPinTable) -> R) -> R {
    pinWords.withUnsafeMutableBufferPointer { body(TxPinTable(attaching: $0)!) }
  }

  /// Complete one outstanding bridge pin: copy-pool memory returns to the
  /// free-slot stack; referenced memory reports back to its owner exactly
  /// once.
  private func completePin(_ pin: UInt64, disposition: TxDisposition) {
    guard let entry = withPins({ $0.remove(pin) }) else { return }
    if let slot = entry.poolSlot { free.append(slot) }
    if entry.kind == .referenced, let release = releases.removeValue(forKey: pin) {
      release.released(release.external, disposition)
    }
  }

  deinit {
    // Dispatch is synchronous, so no device mapping survives a drain call.
    // Withdraw queued packets before returning their pins to their owners.
    box.queue.stop()
    _ = box.queue.recover(removed: true, drainOldDomain: { true }) { _, _, _ in }
    let outstanding = Array(releases.values)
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
  public func publish(
    _ egress: NetEgress, offloads: UInt32 = 0, segmentSize: UInt32 = 0, vlanTag: UInt16 = 0
  ) -> Bool {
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
        costBytes: UInt32(min(wireCost ?? egress.bytes.count, Int(UInt32.max))),
        vlanTag: vlanTag),
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        guard nextPin < .max else { return 0 }
        nextPin += 1
        let pinToken = nextPin
        guard self.withPins({
          $0.insertPool(
            token: pinToken, slot: slot, flow: egress.flow,
            offloads: offloads, segmentSize: segmentSize, vlanTag: vlanTag)
        }) else { return 0 }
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
    guard pin != 0, !withPins({ $0.containsExternal(pin) }) else { return false }
    let key = box.queue.enqueue(
      packet,
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        guard nextPin < .max else { return 0 }
        nextPin += 1
        let token = nextPin
        guard self.withPins({
          $0.insertReferenced(
            token: token, external: pin, flow: packet.flow,
            scatterVectors: packet.scatterVectors,
            offloads: packet.offloads, segmentSize: packet.segmentSize,
            vlanTag: packet.vlanTag)
        }) else { return 0 }
        releases[token] = (pin, released)
        return token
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
    transmit: (UnsafeRawBufferPointer, UInt64, UInt32, UInt32, UInt16) -> Bool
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
        guard let entry = withPins({ $0.entry(pin) }) else { return false }
        if let slot = entry.poolSlot {
          bytes = UnsafeRawBufferPointer(
            rebasing: pool[slot * slotBytes..<slot * slotBytes + Int(n)])
        } else if entry.kind == .referenced, entry.scatterVectors == 0,
          let referenced = read?(entry.external), referenced.count == Int(n)
        {
          bytes = referenced
        } else { return false }
        guard transmit(bytes, entry.flow, entry.offloads, entry.segmentSize, entry.vlanTag)
        else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        self.completePin(pin, disposition: disposition)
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
        guard let entry = withPins({ $0.entry(pin) }) else { return false }
        if let slot = entry.poolSlot {
          bytes = UnsafeRawBufferPointer(
            rebasing: pool[slot * slotBytes..<slot * slotBytes + Int(n)])
        } else if entry.kind == .referenced, entry.scatterVectors == 0,
          let referenced = read?(entry.external), referenced.count == Int(n)
        {
          bytes = referenced
        } else { return false }
        switch link.output(
          Array(bytes), offloads: entry.offloads,
          segmentSize: entry.segmentSize, at: now, emit: emit)
        {
        case .backpressure:
          return false
        case .unreachable(let reason):
          unreachable(entry.flow, reason)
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
        self.completePin(pin, disposition: disposition)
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
    transmit: ([NetDmaVector], UInt64, UInt32, UInt32, UInt16) -> Bool
  ) -> Int {
    var sent = 0
    while true {
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      let dispatched = box.queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        guard let entry = withPins({ $0.entry(pin) }), entry.kind == .referenced,
          entry.scatterVectors != 0,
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
        guard valid, total == UInt64(n),
          transmit(vectors, entry.flow, entry.offloads, entry.segmentSize, entry.vlanTag)
        else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        self.completePin(pin, disposition: disposition)
      }
    }
    return sent
  }

  /// As `drainScatter` for an Ethernet interface. `readPacket` resolves the
  /// same caller pin to the contiguous IP header bytes the zero-copy
  /// publication already validated (only the fixed IP header is read); the
  /// link uses it for route and neighbor resolution, while payload memory
  /// remains referenced by the vector list. Resolution backpressure leaves
  /// the referenced packet queued rather than copying or dropping it. When
  /// the next hop is known, `emitScatter` receives the Ethernet header plus
  /// the original vectors and exact offload metadata for one synchronous
  /// transmit call. Control frames produced by neighbor resolution go to
  /// `emitFrame`, exactly as on the contiguous Ethernet drain.
  @discardableResult
  public func drainScatter(
    at now: UInt64, congested: Bool, link: EthernetLink,
    readVectors: (UInt64) -> [NetDmaVector]?,
    readPacket: (UInt64) -> [UInt8]?,
    unreachable: (UInt64, LinkUnreachable) -> Void = { _, _ in },
    emitFrame: (LinkFrame) -> Bool,
    emitScatter: (LinkScatterFrame, UInt64) -> Bool
  ) -> Int {
    var sent = 0
    while true {
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      let dispatched = box.queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        guard let entry = withPins({ $0.entry(pin) }), entry.kind == .referenced,
          entry.scatterVectors != 0,
          let vectors = readVectors(entry.external), vectors.count == Int(entry.scatterVectors),
          let packet = readPacket(entry.external)
        else { return false }
        var total: UInt64 = 0
        var valid = packet.count <= Int(n)
          && Int(vectors.first?.bytes ?? 0) >= packet.count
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
        let resolution = packet.withUnsafeBytes {
          link.header(forPacket: $0, at: now, emit: emitFrame)
        }
        switch resolution {
        case .waiting:
          return false
        case .malformed:
          break
        case .unreachable(let reason):
          unreachable(entry.flow, reason)
        case .header(let header, vlanTag: let tag, hardwareTag: let hardware):
          var offloads = entry.offloads
          if hardware { offloads |= netFrameOffloadVlan }
          let frame = LinkScatterFrame(
            header: header, vectors: vectors, offloads: offloads,
            segmentSize: entry.segmentSize, vlanTag: hardware ? tag : 0)
          guard emitScatter(frame, entry.flow) else { return false }
        }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, disposition in
        self.completePin(pin, disposition: disposition)
      }
    }
    return sent
  }

}
