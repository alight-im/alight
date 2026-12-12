import TarwinNetIPv6
import TarwinNetWire

/// Hosted owner of the allocation-free transmit bridge (`TxBridge`,
/// decision NET-093): the worker-facing object that supplies the queue,
/// copy-pool, free-slot and pin storage once at creation. Composition and
/// backpressure behavior are the kernel form's; this class adds only the
/// endpoint-attribution closure and the per-pin release callbacks the
/// hosted object API carries. Copy-mode publication is bounded by the pool
/// and zero-copy publication by the queue slots, exactly as before.
///
/// Serialized with the owning NetPump: composition calls publish from the
/// pump's emit path and drain on timers/writable notifications.
/// Hosted memory owner of the fixed pin-release callback table. Kernel
/// composition measures the table beside the transmit queue; this owner
/// merely retains the memory while the hosted bridge lives.
private final class TxPinReleaseStore {
  let objects: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: TxPinReleaseTable

  init?(capacity: Int) {
    guard let objectBytes = TxPinReleaseTable.objectBytes(capacity: capacity),
      let wordCount = TxPinReleaseTable.storageWords(capacity: capacity)
    else { return nil }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<TxPinReleaseTable.Release>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = TxPinReleaseTable(formatting: objects, words: words, capacity: capacity)
    else {
      words.deallocate()
      objects.deallocate()
      return nil
    }
    self.objects = objects
    self.words = words
    self.table = table
  }

  deinit {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }
}

public final class NetTxBridge {
  /// Largest Ethernet header a tagged or untagged resolution writes.
  private static let scatterHeaderBytes = 18

  private var bridge: TxBridge
  private let packets: UnsafeMutableBufferPointer<TxSlot>
  private let flows: UnsafeMutableBufferPointer<TxFlow>
  /// Frame pool: slotCount fixed-size frames in one allocation. memory is a
  /// stable nonzero identifier; offsets index into it.
  private let pool: UnsafeMutableRawBufferPointer
  private let freeSlots: UnsafeMutableBufferPointer<UInt32>
  private let pinStorage: UnsafeMutableBufferPointer<UInt64>
  /// One fixed Ethernet-header extent for synchronous scatter resolution.
  /// It is serialized with the bridge and never retained by an emitted view.
  private let scatterHeaderScratch: UnsafeMutableRawBufferPointer
  /// Release callbacks of referenced pins in fixed owner memory (decision
  /// NET-172), keyed by the caller's pin. Pin identity, ordering and
  /// offload metadata are the bridge's `TxPinTable`; this hosted adaptation
  /// retains only the closures it cannot store, in exactly the outstanding
  /// queue-pin geometry.
  private let releaseStore: TxPinReleaseStore
  private let releaseTable: TxPinReleaseTable
  /// QoS/policy attribution for enqueued packets: composition maps the pump
  /// connection id (zero for datagrams) to the owning process koid.
  private let attribute: (UInt64) -> UInt64

  public init?(
    slots: Int, slotBytes: Int, queuePackets: Int, queueFlows: Int,
    attribute: @escaping (UInt64) -> UInt64
  ) {
    guard slots > 0, slotBytes >= 128, queuePackets > 0, queueFlows > 0,
      slots <= Int.max / slotBytes,
      let pinWordCount = TxPinTable.storageWords(capacity: queuePackets)
    else { return nil }

    guard let releaseStore = TxPinReleaseStore(capacity: queuePackets) else { return nil }
    let pool = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * slotBytes, alignment: 4096)
    let freeSlots = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: slots)
    freeSlots.initialize(repeating: 0)
    let pinStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: pinWordCount)
    pinStorage.initialize(repeating: 0)
    let packets = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: queuePackets)
    let flows = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: queueFlows)
    packets.initialize(repeating: TxSlot())
    flows.initialize(repeating: TxFlow())

    guard
      let formatted = TxBridge(
        packets: packets, flows: flows, pool: pool, slots: slots, slotBytes: slotBytes,
        freeSlotStorage: freeSlots, pinStorage: pinStorage)
    else {
      packets.deinitialize()
      packets.deallocate()
      flows.deinitialize()
      flows.deallocate()
      pinStorage.deinitialize()
      pinStorage.deallocate()
      freeSlots.deinitialize()
      freeSlots.deallocate()
      pool.deallocate()
      return nil
    }

    let scatterHeaderScratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Self.scatterHeaderBytes, alignment: 1)
    bridge = consume formatted
    self.packets = packets
    self.flows = flows
    self.pool = pool
    self.freeSlots = freeSlots
    self.pinStorage = pinStorage
    self.scatterHeaderScratch = scatterHeaderScratch
    self.releaseStore = releaseStore
    releaseTable = releaseStore.table
    self.attribute = attribute
  }

  private func completeReferenced(_ pin: UInt64, disposition: TxDisposition) {
    guard let release = releaseTable.remove(pin) else { return }
    release(pin, disposition)
  }

  deinit {
    // Dispatch is synchronous, so no device mapping survives a drain call.
    // Withdraw queued packets before returning their pins to their owners.
    bridge.stop()
    _ = bridge.recover(removed: true, drainOldDomain: { true }) { pin, disposition in
      completeReferenced(pin, disposition: disposition)
    }
    // Recovery is atomic in the queue. This second pass is only the hosted
    // teardown guarantee if composition ever violated that invariant; under
    // the bridge contract every queue-held pin was already removed above.
    releaseTable.forEach { pin, release in release(pin, .deviceRemoved) }
    releaseTable.removeAll()
    packets.deinitialize()
    packets.deallocate()
    flows.deinitialize()
    flows.deallocate()
    pinStorage.deinitialize()
    pinStorage.deallocate()
    scatterHeaderScratch.deallocate()
    freeSlots.deinitialize()
    freeSlots.deallocate()
    pool.deallocate()
  }

  /// Largest contiguous copy-mode frame this bridge can publish. TSO
  /// composition reads this before enabling oversized TCP superframes;
  /// referenced zero-copy frames have their own pin contract and are not
  /// bounded by this copy pool geometry.
  public var maximumCopyFrameBytes: Int { bridge.maximumCopyFrameBytes }

  /// Earliest departure time waiting in the interface queue. Composition
  /// includes this in the network task's next wake: a paced packet cannot
  /// rely on unrelated ingress or timer work for its transmission pass.
  public func nextDeparture() -> UInt64? { bridge.nextDeparture() }

  /// Copy one egress into the pool and enqueue it. False when the packet is
  /// malformed for the queue or the pool/queue is full — the pump keeps its
  /// output retryable, so a full queue is backpressure, not loss.
  /// Offload metadata is a property of the interface capability decision,
  /// not of the pump egress: composition decides hardware segmentation at
  /// this seam and passes the request through, defaulting to software-always.
  public func publish(
    _ egress: NetEgress, offloads: UInt32 = 0, segmentSize: UInt32 = 0, vlanTag: UInt16 = 0
  ) -> Bool {
    let process = attribute(egress.connection)
    guard process != 0 else { return false }
    return egress.bytes.withPacketBytes { bytes in
      bridge.publishCopy(
        process: process, flow: egress.flow, bytes: bytes, notBefore: egress.notBefore,
        background: egress.background, tcpSegmentSize: egress.tcpSegmentSize,
        offloads: offloads, segmentSize: segmentSize, vlanTag: vlanTag)
    }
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
    guard pin != 0, !releaseTable.contains(pin), bridge.publishReferenced(packet, pin: pin)
    else { return false }
    // Queue geometry is exactly the release-table geometry, so a successful
    // queue insertion leaves exactly one callback slot for this new pin.
    precondition(releaseTable.insert(pin, release: released))
    return true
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
  ) -> Int {
    bridge.drain(
      at: now, congested: congested, read: read,
      release: { pin, disposition in completeReferenced(pin, disposition: disposition) },
      transmit: transmit)
  }

  /// As `drain` for an Ethernet interface: every due packet goes through
  /// the interface's link, which frames it for `emitView` or holds it while
  /// the next hop's address resolves. A packet the link holds or cannot
  /// route has left the queue, so one silent neighbor never stalls the
  /// flows behind it; only a full ring (the link reporting backpressure)
  /// leaves the packet queued. `unreachable` hears of packets the link
  /// refused for want of a route or an answering neighbor, by flow. Each
  /// frame view ends with `emitView`; a ring publishes or copies it
  /// synchronously, so no hosted array copy stands between fixed transmit
  /// memory and the device contract.
  @discardableResult
  public func drainViews(
    at now: UInt64, congested: Bool, link: EthernetLink,
    read: ((UInt64) -> UnsafeRawBufferPointer?)? = nil,
    unreachable: (UInt64, LinkUnreachable) -> Void = { _, _ in },
    emitView: (EthernetTransmitView) -> Bool
  ) -> Int {
    drain(at: now, congested: congested, read: read) { bytes, flow, offloads, segmentSize, _ in
      // The byte view ends with this synchronous transmit call. A held
      // packet is copied into the link's fixed resolution storage; a sent
      // one never copies into the hosted array form at all.
      switch link.outputViews(
        PacketBytes(bytes), offloads: offloads, segmentSize: segmentSize, at: now,
        emitView: emitView)
      {
      case .backpressure:
        return false
      case .unreachable(let reason):
        unreachable(flow, reason)
      case .sent, .queued, .malformed:
        break
      }
      return true
    }
  }

  /// Hosted array compatibility form of `drainViews`: each emitted frame is
  /// copied into the owned byte array the legacy ring contract carries.
  @discardableResult
  public func drain(
    at now: UInt64, congested: Bool, link: EthernetLink,
    read: ((UInt64) -> UnsafeRawBufferPointer?)? = nil,
    unreachable: (UInt64, LinkUnreachable) -> Void = { _, _ in },
    emit: (LinkFrame) -> Bool
  ) -> Int {
    drainViews(
      at: now, congested: congested, link: link, read: read, unreachable: unreachable,
      emitView: { emit(LinkFrame($0)) })
  }

  /// Drain scatter/gather referenced packets as DMA-vector views. The
  /// vector memory's owner lends it through `withVectors`; neither that
  /// memory nor payload memory is copied here. The vector view is valid
  /// only for the synchronous `transmit` call. False transmit is
  /// backpressure and leaves the packet queued.
  @discardableResult
  public func drainScatterViews(
    at now: UInt64, congested: Bool,
    withVectors: (UInt64, (UnsafeBufferPointer<NetDmaVector>) -> Bool) -> Bool,
    transmit: (UnsafeBufferPointer<NetDmaVector>, UInt64, UInt32, UInt32, UInt16) -> Bool
  ) -> Int {
    bridge.drainScatter(
      at: now, congested: congested,
      withVectors: withVectors,
      release: { pin, disposition in completeReferenced(pin, disposition: disposition) },
      transmit: transmit)
  }

  /// Drain scatter/gather referenced packets as DMA vectors. The vector
  /// list is the contract the ring carries; payload memory is never exposed
  /// to or copied by the bridge. `readVectors` resolves the caller pin to a
  /// snapshot of exactly the enqueued vector count. False transmit is
  /// backpressure and leaves the packet queued.
  @discardableResult
  public func drainScatter(
    at now: UInt64, congested: Bool,
    readVectors: (UInt64) -> [NetDmaVector]?,
    transmit: ([NetDmaVector], UInt64, UInt32, UInt32, UInt16) -> Bool
  ) -> Int {
    drainScatterViews(
      at: now, congested: congested,
      withVectors: { pin, use in
        withoutActuallyEscaping(use) { use in
          guard let vectors = readVectors(pin) else { return false }
          return vectors.withUnsafeBufferPointer { use($0) }
        }
      },
      transmit: { vectors, flow, offloads, segmentSize, vlanTag in
        transmit(Array(vectors), flow, offloads, segmentSize, vlanTag)
      })
  }

  /// As `drainScatterViews` for an Ethernet interface, with vector and
  /// packet memory lent where it lies. `readPacket` resolves the caller pin
  /// to the contiguous IP header bytes; that memory must remain valid while
  /// the pin is outstanding. `emitScatterView` receives the resolved Ethernet
  /// header and original vector list as synchronous views, so a capable ring
  /// publishes them without the hosted array copies. Control frames produced
  /// by neighbor resolution are likewise synchronous views for
  /// `emitFrameView`.
  @discardableResult
  public func drainScatterViews(
    at now: UInt64, congested: Bool, link: EthernetLink,
    withVectors: (UInt64, (UnsafeBufferPointer<NetDmaVector>) -> Bool) -> Bool,
    readPacket: (UInt64) -> UnsafeRawBufferPointer?,
    unreachable: (UInt64, LinkUnreachable) -> Void = { _, _ in },
    emitFrameView: (EthernetTransmitView) -> Bool,
    emitScatterView: (LinkScatterView, UInt64) -> Bool
  ) -> Int {
    var packet: UnsafeRawBufferPointer?
    return bridge.drainScatter(
      at: now, congested: congested,
      withVectors: { pin, use in
        guard let header = readPacket(pin) else { return false }
        packet = header
        return withoutActuallyEscaping(use) { use in withVectors(pin, use) }
      },
      release: { pin, disposition in completeReferenced(pin, disposition: disposition) },
      transmit: { vectors, flow, offloads, segmentSize, _ in
        guard let packet,
          packet.count <= vectors.reduce(0, { $0 + Int($1.bytes) }),
          Int(vectors.first?.bytes ?? 0) >= packet.count
        else { return false }
        var writer = PacketWriter(scatterHeaderScratch)
        let resolution = link.writeHeader(
          forPacket: packet, at: now, into: &writer, emitView: emitFrameView)
        switch resolution {
        case .waiting:
          return false
        case .malformed:
          break
        case .unreachable(let reason):
          unreachable(flow, reason)
        case .written(vlanTag: let tag, hardwareTag: let hardware):
          var wireOffloads = offloads
          if hardware { wireOffloads |= netFrameOffloadVlan }
          return emitScatterView(
            LinkScatterView(
              header: writer.written, vectors: vectors, offloads: wireOffloads,
              segmentSize: segmentSize, vlanTag: hardware ? tag : 0),
            flow)
        }
        return true
      })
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
    var packet: [UInt8]?
    return bridge.drainScatter(
      at: now, congested: congested,
      withVectors: { pin, use in
        guard let vectors = readVectors(pin), let header = readPacket(pin) else { return false }
        packet = header
        return vectors.withUnsafeBufferPointer { use($0) }
      },
      release: { pin, disposition in completeReferenced(pin, disposition: disposition) },
      transmit: { vectors, flow, offloads, segmentSize, _ in
        guard let packet,
          packet.count <= vectors.reduce(0, { $0 + Int($1.bytes) }),
          Int(vectors.first?.bytes ?? 0) >= packet.count
        else { return false }
        let resolution = packet.withUnsafeBytes {
          link.header(forPacket: $0, at: now, emit: emitFrame)
        }
        switch resolution {
        case .waiting:
          return false
        case .malformed:
          break
        case .unreachable(let reason):
          unreachable(flow, reason)
        case .header(let header, vlanTag: let tag, hardwareTag: let hardware):
          var wireOffloads = offloads
          if hardware { wireOffloads |= netFrameOffloadVlan }
          let frame = LinkScatterFrame(
            header: header, vectors: Array(vectors), offloads: wireOffloads,
            segmentSize: segmentSize, vlanTag: hardware ? tag : 0)
          guard emitScatter(frame, flow) else { return false }
        }
        return true
      })
  }
}
