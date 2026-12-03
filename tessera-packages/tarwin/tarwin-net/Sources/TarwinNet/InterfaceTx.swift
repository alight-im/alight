import TarwinIPC
import TarwinNetWire

public struct TxPacket {
  public let process: UInt64, flow: UInt64, memory: UInt64, offset: UInt64, bytes: UInt32
  public let notBefore: UInt64, background: Bool
  /// Hardware action requests (§21.4), carried into the ring descriptor at
  /// publish. Zero means software-always behavior, exactly as before
  /// offload metadata existed.
  public let offloads: UInt32, segmentSize: UInt32
  /// Byte cost used for fair-queue finish accounting. Zero means `bytes`.
  /// TSO uses the expanded on-wire cost because the stored superframe omits
  /// the headers hardware will replicate; the ring completion byte count
  /// remains `bytes`.
  public let costBytes: UInt32
  /// Zero is a contiguous frame at memory+offset. Nonzero means memory+offset
  /// names the pinned scatter-vector list instead; bytes remains the whole
  /// frame and the pin covers scatterVectors × 16 list bytes.
  public let scatterVectors: UInt32
  /// The 802.1Q tag the device inserts when `offloads` carries the VLAN
  /// bit (§21.4); zero otherwise.
  public let vlanTag: UInt16
  public init(
    process: UInt64, flow: UInt64, memory: UInt64, offset: UInt64, bytes: UInt32,
    notBefore: UInt64, background: Bool, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    costBytes: UInt32 = 0, scatterVectors: UInt32 = 0, vlanTag: UInt16 = 0
  ) {
    self.vlanTag = vlanTag
    self.process = process
    self.flow = flow
    self.memory = memory
    self.offset = offset
    self.bytes = bytes
    self.notBefore = notBefore
    self.background = background
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.costBytes = costBytes == 0 ? bytes : costBytes
    self.scatterVectors = scatterVectors
  }
}
public struct TxSlot {
  fileprivate var request: TxPacket?, key: UInt64 = 0, pin: UInt64 = 0, finish: UInt64 = 0
  fileprivate var wireQueue: UInt32?
  fileprivate var next: Int = -1, owner: Int = -1, published = false
  public init() {}
}
public struct TxFlow {
  fileprivate var process: UInt64 = 0, id: UInt64 = 0, finish: UInt64 = 0
  fileprivate var head: Int = -1, tail: Int = -1, retained = 0
  public init() {}
}
public enum TxDisposition { case transmitted, inFlightLost, deviceRemoved }
public enum InterfacePhase { case running, stopped, removed }

/// Serialized per interface. Both initialized slabs are exclusive to the
/// queue for its lifetime. Driver replacement preserves packet pins, not
/// device IOVAs, and never publishes into the old ring after stop().
public struct InterfaceTxQueue: ~Copyable {
  private let packets: UnsafeMutableBufferPointer<TxSlot>, flows: UnsafeMutableBufferPointer<TxFlow>
  public private(set) var epoch: UInt64 = 1, phase: InterfacePhase = .running
  private var issued: UInt64 = 0, virtualTime: UInt64 = 0
  /// Earliest notBefore among unpublished FIFO heads, maintained where the
  /// existing enqueue/dispatch scans already mutate those heads. Querying it
  /// is constant-time: a runtime wake-up question must not scan the flow slab
  /// once per pass in addition to the scheduler's per-packet work.
  private var earliestWaiting: UInt64?
  /// The link is congested (§21.5): the wire refused a packet that was due,
  /// and due packets have waited since. While it holds, a `Background`
  /// packet is sent only when no other packet is due. It clears when a
  /// dispatch finds nothing due.
  public private(set) var backlogged = false

  public init(
    packets: UnsafeMutableBufferPointer<TxSlot>, flows: UnsafeMutableBufferPointer<TxFlow>
  ) {
    self.packets = packets
    self.flows = flows
  }

  public mutating func enqueue(
    _ p: TxPacket, allowed: (UInt64, UInt64) -> Bool,
    pin: (UInt64, UInt64, UInt64, UInt32) -> UInt64
  ) -> UInt64 {
    // An unsatisfiable offload shape must never occupy a queue slot: the
    // wire record could not encode it, so it would wedge its flow forever.
    let pinnedBytes = p.scatterVectors == 0 ? UInt64(p.bytes) : UInt64(p.scatterVectors) * 16
    let scatterValid =
      p.scatterVectors == 0
      || (p.scatterVectors <= 65_536 && p.offset % 8 == 0 && pinnedBytes - 1 <= .max - p.offset)
    guard phase != .removed, p.process != 0, p.flow != 0, p.memory != 0, p.bytes != 0,
      netFrameOffloadsValid(p.offloads, p.segmentSize), scatterValid,
      netFrameVlanValid(p.offloads, p.vlanTag),
      p.offset <= .max - UInt64(p.bytes - 1), issued < .max, allowed(p.process, p.flow),
      let i = packets.indices.first(where: { packets[$0].key == 0 }),
      let f = flows.indices.first(where: {
        flows[$0].process == p.process && flows[$0].id == p.flow
      })
        ?? flows.indices.first(where: { flows[$0].id == 0 })
    else { return 0 }
    let token = pin(p.process, p.memory, p.offset, UInt32(pinnedBytes))
    guard token != 0 else { return 0 }
    issued += 1
    flows[f].process = p.process
    flows[f].id = p.flow
    flows[f].finish = flowFinish(flows[f].finish, virtualTime, p.costBytes)
    packets[i].request = p
    packets[i].key = issued
    packets[i].pin = token
    packets[i].finish = flows[f].finish
    packets[i].owner = f
    let becomesHead = flows[f].head < 0
    if flows[f].tail >= 0 { packets[flows[f].tail].next = i } else { flows[f].head = i }
    if becomesHead {
      earliestWaiting = earliestWaiting.map { min($0, p.notBefore) } ?? p.notBefore
    }
    flows[f].tail = i
    flows[f].retained += 1
    return issued
  }

  /// Earliest departure time among unpublished per-flow heads, or nil when
  /// nothing waits. Only FIFO heads can become eligible, so later queued
  /// packets need no scan. The runtime uses this as a wake deadline; a paced
  /// packet must never depend on unrelated traffic to leave the interface.
  public func nextDeparture() -> UInt64? { earliestWaiting }

  /// publish maps this pin into the current domain and commits its descriptor
  /// atomically; false means nothing was published (including ring-full).
  /// The queue knows its own congestion from refused publications
  /// (`backlogged`); `congested` is for congestion the caller learned
  /// elsewhere, and either one makes `Background` packets yield.
  public mutating func dispatch(
    now: UInt64, congested: Bool,
    publish: (UInt64, UInt64, UInt64, UInt32) -> Bool
  ) -> Bool {
    dispatch(wireQueue: nil, now: now, congested: congested, publish: publish)
  }
  private mutating func dispatch(
    wireQueue: UInt32?, now: UInt64, congested: Bool,
    publish: (UInt64, UInt64, UInt64, UInt32) -> Bool
  ) -> Bool {
    guard phase == .running else { return false }
    let congested = congested || backlogged
    var chosen = -1
    var waiting: UInt64?
    var waitingCount = 0
    var nextWaitingAfterMinimum: UInt64?
    for f in flows {
      let i = f.head
      guard i >= 0, let p = packets[i].request else { continue }
      if let minimum = waiting {
        if p.notBefore < minimum {
          nextWaitingAfterMinimum = minimum
          waiting = p.notBefore
          waitingCount = 1
        } else if p.notBefore == minimum {
          waitingCount += 1
        } else {
          nextWaitingAfterMinimum = nextWaitingAfterMinimum.map { min($0, p.notBefore) } ?? p.notBefore
        }
      } else {
        waiting = p.notBefore
        waitingCount = 1
      }
      guard p.notBefore <= now else { continue }
      if chosen >= 0, let old = packets[chosen].request {
        if congested && old.background != p.background {
          if p.background { continue }
        } else if packets[i].finish > packets[chosen].finish
          || (packets[i].finish == packets[chosen].finish && packets[i].key > packets[chosen].key)
        {
          continue
        }
      }
      chosen = i
    }
    // This scan already visits every head to choose the next packet. Keep
    // the wake cache exact here rather than adding a second slab walk when
    // composition asks when it must run again.
    earliestWaiting = waiting
    guard chosen >= 0, let p = packets[chosen].request else {
      backlogged = false
      return false
    }
    guard publish(epoch, packets[chosen].key, packets[chosen].pin, p.bytes) else {
      backlogged = true
      return false
    }
    let f = packets[chosen].owner
    virtualTime = max(virtualTime, packets[chosen].finish)
    flows[f].head = packets[chosen].next
    if flows[f].head < 0 { flows[f].tail = -1 }
    // The pre-dispatch scan included the packet just published. Remove its
    // head key and install the next FIFO head's key, using the scan's second
    // minimum when it was the sole earliest head. Thus nextDeparture stays
    // exact even for a caller that dispatches once instead of draining to
    // an empty/failed scan.
    var remainingWaiting: UInt64?
    if p.notBefore == waiting && waitingCount == 1 {
      remainingWaiting = nextWaitingAfterMinimum
    } else {
      remainingWaiting = waiting
    }
    if flows[f].head >= 0, let next = packets[flows[f].head].request {
      remainingWaiting = remainingWaiting.map { min($0, next.notBefore) } ?? next.notBefore
    }
    earliestWaiting = remainingWaiting
    packets[chosen].wireQueue = wireQueue
    packets[chosen].published = true
    packets[chosen].next = -1
    return true
  }

  /// The mapping for (epoch, key) is stable until completion or old-domain drain,
  /// including retries on ring backpressure. Never expose a pin token on the wire.
  public mutating func publish(
    queue: UInt32, now: UInt64, congested: Bool,
    iova: (UInt64, UInt64, UInt64, UInt32) -> UInt64?, ring: inout RingEndpoint
  ) -> RingStep? {
    var step: RingStep?
    // The slot still owns its request while publish runs: dispatch only
    // unlinks after a successful transfer. Read through a copied buffer
    // pointer so the closure does not overlap the mutating self access.
    let slotBuffer = packets
    _ = dispatch(wireQueue: queue, now: now, congested: congested) { e, key, pin, n in
      let slot = slotBuffer.indices.first { slotBuffer[$0].key == key }
      let vectors = slot.map { slotBuffer[$0].request?.scatterVectors ?? 0 } ?? 0
      let mappedBytes = vectors == 0 ? n : UInt32(vectors * 16)
      guard let address = iova(e, key, pin, mappedBytes),
        let f = NetFrame(
          direction: .transmit, queue: queue, id: key, epoch: e,
          iova: vectors == 0 ? address : 0, bytes: n,
          offloads: slot.map { slotBuffer[$0].request?.offloads ?? 0 } ?? 0,
          segmentSize: slot.map { slotBuffer[$0].request?.segmentSize ?? 0 } ?? 0,
          scatterList: vectors == 0 ? 0 : address, scatterVectors: vectors,
          vlanTag: slot.map { slotBuffer[$0].request?.vlanTag ?? 0 } ?? 0)
      else { return false }
      let result = ring.push(f.record())
      step = result
      if case .transferred = result { return true }
      return false
    }
    return step
  }
  public mutating func finish(
    queue: UInt32, record: borrowing RingRecord,
    retireMapping: (UInt64) -> Bool, done: (UInt64, UInt64, TxDisposition) -> Void
  ) -> Bool {
    guard phase == .running, let d = NetFrameDone(record: record), d.epoch == epoch,
      d.direction == .transmit, d.queue == queue,
      let i = packets.indices.first(where: { packets[$0].key == d.id && packets[$0].published }),
      packets[i].wireQueue == queue, packets[i].request?.bytes == d.bytes,
      retireMapping(packets[i].pin)
    else { return false }
    finish(i, .transmitted, done)
    return true
  }
  private func finish(
    _ i: Int, _ result: TxDisposition, _ retire: (UInt64, UInt64, TxDisposition) -> Void
  ) {
    let slot = packets[i]
    let f = slot.owner
    packets[i] = TxSlot()
    flows[f].retained -= 1
    if flows[f].retained == 0 { flows[f] = TxFlow() }
    retire(slot.key, slot.pin, result)
  }

  public mutating func complete(
    epoch reported: UInt64, key: UInt64,
    retire: (UInt64, UInt64, TxDisposition) -> Void
  ) -> Bool {
    guard phase == .running, reported == epoch, key != 0,
      let i = packets.indices.first(where: {
        packets[$0].key == key && packets[$0].published && packets[$0].wireQueue == nil
      })
    else { return false }
    finish(i, .transmitted, retire)
    return true
  }
  public mutating func stop() { if phase == .running { phase = .stopped } }

  /// Never replay an already published datagram; TCP recovers in-flight loss
  /// in its own sequence space. Not-yet-published packets survive in FIFO order.
  public mutating func recover(
    removed: Bool, drainOldDomain: () -> Bool,
    retire: (UInt64, UInt64, TxDisposition) -> Void
  ) -> Bool {
    guard phase == .stopped, removed || epoch < .max, drainOldDomain() else { return false }
    for i in packets.indices where packets[i].key != 0 && (removed || packets[i].published) {
      finish(i, removed ? .deviceRemoved : .inFlightLost, retire)
    }
    if removed {
      earliestWaiting = nil
      phase = .removed
    } else {
      epoch += 1
      phase = .running
    }
    return true
  }
}
