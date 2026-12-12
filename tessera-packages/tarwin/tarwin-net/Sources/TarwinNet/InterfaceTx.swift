import TarwinNetIPv6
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
  /// Key index, kept in the slab itself: `bucket` heads the chain of live
  /// slots whose key hashes to this cell, `chain` links a slot to the next
  /// one in its chain (or, for a released slot, to the next free slot).
  fileprivate var bucket: Int = -1, chain: Int = -1
  public init() {}
}
public struct TxFlow {
  fileprivate var process: UInt64 = 0, id: UInt64 = 0, finish: UInt64 = 0
  fileprivate var head: Int = -1, tail: Int = -1, retained = 0
  /// The FIFO head's departure time and class, copied here so ordering the
  /// heads never follows a pointer into the packet slab.
  fileprivate var due: UInt64 = 0, headFinish: UInt64 = 0, headKey: UInt64 = 0, quiet = false
  /// Flow index, kept in the slab like the packet key index.
  fileprivate var bucket: Int = -1, chain: Int = -1
  /// Cell k of the three head heaps (not yet due, due, due `Background`).
  /// A cell belongs to the heap, not to the flow stored at the same index.
  fileprivate var waitingCell: Int = -1, dueCell: Int = -1, quietCell: Int = -1
  public init() {}
}
public enum TxDisposition { case transmitted, inFlightLost, deviceRemoved }
public enum InterfacePhase { case running, stopped, removed }

/// Serialized per interface. Both initialized slabs are exclusive to the
/// queue for its lifetime. Driver replacement preserves packet pins, not
/// device IOVAs, and never publishes into the old ring after stop().
///
/// Every per-packet operation costs at most the logarithm of the number of
/// flows with a packet waiting, whatever the slab sizes: free slots are
/// listed, flows and packet keys are indexed, and the FIFO heads sit in
/// heaps (by departure time until due, by fair-queue finish once due).
public struct InterfaceTxQueue: ~Copyable {
  private let packets: UnsafeMutableBufferPointer<TxSlot>, flows: UnsafeMutableBufferPointer<TxFlow>
  public private(set) var epoch: UInt64 = 1, phase: InterfacePhase = .running
  private var issued: UInt64 = 0, virtualTime: UInt64 = 0
  /// Slots at and above the mark were never used; released ones are listed.
  private var packetMark = 0, freePacket = -1, flowMark = 0, freeFlow = -1
  private var waitingCount = 0, dueCount = 0, quietCount = 0
  /// The time the due heaps were last filled for, and a time no later than
  /// the departure time of any head in them.
  private var dueAsOf: UInt64 = 0, dueFloor: UInt64 = .max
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

  // MARK: Indexes

  private func packetBucket(_ key: UInt64) -> Int { Int(key % UInt64(packets.count)) }
  private func flowBucket(_ process: UInt64, _ id: UInt64) -> Int {
    let mixed = ((process &* 0x9e37_79b9_7f4a_7c15) ^ id) &* 0xff51_afd7_ed55_8ccd
    return Int((mixed ^ (mixed >> 33)) % UInt64(flows.count))
  }
  private func slot(forKey key: UInt64) -> Int? {
    guard key != 0, packets.count > 0 else { return nil }
    var i = packets[packetBucket(key)].bucket
    while i >= 0 {
      if packets[i].key == key { return i }
      i = packets[i].chain
    }
    return nil
  }
  private func flow(_ process: UInt64, _ id: UInt64) -> Int? {
    guard flows.count > 0 else { return nil }
    var f = flows[flowBucket(process, id)].bucket
    while f >= 0 {
      if flows[f].process == process && flows[f].id == id { return f }
      f = flows[f].chain
    }
    return nil
  }
  private func unusedPacket() -> Int? {
    if freePacket >= 0 { return freePacket }
    return packetMark < packets.count ? packetMark : nil
  }
  private func unusedFlow() -> Int? {
    if freeFlow >= 0 { return freeFlow }
    return flowMark < flows.count ? flowMark : nil
  }
  private mutating func take(packet i: Int, key: UInt64) {
    if i == freePacket { freePacket = packets[i].chain } else { packetMark += 1 }
    let b = packetBucket(key)
    packets[i].chain = packets[b].bucket
    packets[b].bucket = i
  }
  private mutating func take(flow f: Int, process: UInt64, id: UInt64) {
    if f == freeFlow { freeFlow = flows[f].chain } else { flowMark += 1 }
    let b = flowBucket(process, id)
    flows[f].chain = flows[b].bucket
    flows[b].bucket = f
    flows[f].process = process
    flows[f].id = id
  }
  private mutating func release(packet i: Int) {
    let b = packetBucket(packets[i].key)
    if packets[b].bucket == i {
      packets[b].bucket = packets[i].chain
    } else {
      var at = packets[b].bucket
      while at >= 0, packets[at].chain != i { at = packets[at].chain }
      if at >= 0 { packets[at].chain = packets[i].chain }
    }
    packets[i].request = nil
    packets[i].key = 0
    packets[i].pin = 0
    packets[i].finish = 0
    packets[i].wireQueue = nil
    packets[i].next = -1
    packets[i].owner = -1
    packets[i].published = false
    packets[i].chain = freePacket
    freePacket = i
  }
  private mutating func release(flow f: Int) {
    let b = flowBucket(flows[f].process, flows[f].id)
    if flows[b].bucket == f {
      flows[b].bucket = flows[f].chain
    } else {
      var at = flows[b].bucket
      while at >= 0, flows[at].chain != f { at = flows[at].chain }
      if at >= 0 { flows[at].chain = flows[f].chain }
    }
    flows[f].process = 0
    flows[f].id = 0
    flows[f].finish = 0
    flows[f].head = -1
    flows[f].tail = -1
    flows[f].retained = 0
    flows[f].chain = freeFlow
    freeFlow = f
  }

  // MARK: Head heaps

  private enum Heap { case waiting, due, quiet }
  private func count(_ heap: Heap) -> Int {
    switch heap {
    case .waiting: return waitingCount
    case .due: return dueCount
    case .quiet: return quietCount
    }
  }
  private func cell(_ heap: Heap, _ k: Int) -> Int {
    switch heap {
    case .waiting: return flows[k].waitingCell
    case .due: return flows[k].dueCell
    case .quiet: return flows[k].quietCell
    }
  }
  private func set(_ heap: Heap, _ k: Int, _ f: Int) {
    switch heap {
    case .waiting: flows[k].waitingCell = f
    case .due: flows[k].dueCell = f
    case .quiet: flows[k].quietCell = f
    }
  }
  /// Fair-queue order between two due heads: the smaller finish tag, then
  /// the packet queued first.
  private func servedBefore(_ a: Int, _ b: Int) -> Bool {
    flows[a].headFinish < flows[b].headFinish
      || (flows[a].headFinish == flows[b].headFinish && flows[a].headKey < flows[b].headKey)
  }
  private func before(_ heap: Heap, _ a: Int, _ b: Int) -> Bool {
    if case .waiting = heap { return flows[a].due < flows[b].due }
    return servedBefore(a, b)
  }
  private mutating func push(_ heap: Heap, _ f: Int) {
    var k = count(heap)
    switch heap {
    case .waiting: waitingCount += 1
    case .due: dueCount += 1
    case .quiet: quietCount += 1
    }
    while k > 0 {
      let parent = (k - 1) / 2
      let above = cell(heap, parent)
      if !before(heap, f, above) { break }
      set(heap, k, above)
      k = parent
    }
    set(heap, k, f)
  }
  private mutating func pop(_ heap: Heap) {
    let n = count(heap) - 1
    switch heap {
    case .waiting: waitingCount = n
    case .due: dueCount = n
    case .quiet: quietCount = n
    }
    guard n > 0 else { return }
    let moved = cell(heap, n)
    var k = 0
    while true {
      var child = 2 * k + 1
      if child >= n { break }
      if child + 1 < n, before(heap, cell(heap, child + 1), cell(heap, child)) { child += 1 }
      let below = cell(heap, child)
      if !before(heap, below, moved) { break }
      set(heap, k, below)
      k = child
    }
    set(heap, k, moved)
  }
  /// The flow's FIFO head changed: note what orders it and queue it as not
  /// yet due. The next dispatch moves it on if its time has come.
  private mutating func headChanged(_ f: Int) {
    let i = flows[f].head
    guard i >= 0, let p = packets[i].request else { return }
    flows[f].due = p.notBefore
    flows[f].quiet = p.background
    flows[f].headFinish = packets[i].finish
    flows[f].headKey = packets[i].key
    push(.waiting, f)
  }
  /// A clock that went backwards: heads no longer due wait again.
  private mutating func rewind(to now: UInt64) {
    var kept = 0
    let due = dueCount
    dueCount = 0
    var k = 0
    while k < due {
      let f = flows[k].dueCell
      if flows[f].due > now { push(.waiting, f) } else {
        flows[kept].dueCell = f
        kept += 1
      }
      k += 1
    }
    k = 0
    while k < kept {
      // Re-pushing in slab order rebuilds the heap from the cells kept.
      push(.due, flows[k].dueCell)
      k += 1
    }
    kept = 0
    let quiet = quietCount
    quietCount = 0
    k = 0
    while k < quiet {
      let f = flows[k].quietCell
      if flows[f].due > now { push(.waiting, f) } else {
        flows[kept].quietCell = f
        kept += 1
      }
      k += 1
    }
    k = 0
    while k < kept {
      push(.quiet, flows[k].quietCell)
      k += 1
    }
    if dueCount + quietCount == 0 { dueFloor = .max }
  }

  // MARK: Operations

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
      let i = unusedPacket()
    else { return 0 }
    let known = flow(p.process, p.flow)
    guard let f = known ?? unusedFlow() else { return 0 }
    let token = pin(p.process, p.memory, p.offset, UInt32(pinnedBytes))
    guard token != 0 else { return 0 }
    issued += 1
    if known == nil { take(flow: f, process: p.process, id: p.flow) }
    take(packet: i, key: issued)
    flows[f].finish = flowFinish(flows[f].finish, virtualTime, p.costBytes)
    packets[i].request = p
    packets[i].key = issued
    packets[i].pin = token
    packets[i].finish = flows[f].finish
    packets[i].owner = f
    let becomesHead = flows[f].head < 0
    if flows[f].tail >= 0 { packets[flows[f].tail].next = i } else { flows[f].head = i }
    flows[f].tail = i
    flows[f].retained += 1
    if becomesHead { headChanged(f) }
    return issued
  }

  /// When the queue next has something to send, or nil when nothing waits:
  /// the earliest departure time among unpublished per-flow heads while none
  /// is due yet, and a time no later than that once some are due (they were
  /// due at the last dispatch and still are). Only FIFO heads can become
  /// eligible. The runtime uses this as a wake deadline; a paced packet must
  /// never depend on unrelated traffic to leave the interface.
  public func nextDeparture() -> UInt64? {
    let waiting: UInt64? = waitingCount > 0 ? flows[flows[0].waitingCell].due : nil
    guard dueCount + quietCount > 0 else { return waiting }
    return waiting.map { $0 < dueFloor ? $0 : dueFloor } ?? dueFloor
  }

  /// publish maps this pin into the current domain and commits its descriptor
  /// atomically; false means nothing was published (including ring-full).
  /// The queue knows its own congestion from refused publications
  /// (`backlogged`); `congested` is for congestion the caller learned
  /// elsewhere, and either one makes `Background` packets yield.
  public mutating func dispatch(
    now: UInt64, congested: Bool,
    publish: (UInt64, UInt64, UInt64, UInt32) -> Bool
  ) -> Bool {
    let packets = self.packets
    let epoch = self.epoch
    return dispatch(wireQueue: nil, now: now, congested: congested) { i in
      publish(epoch, packets[i].key, packets[i].pin, packets[i].request?.bytes ?? 0)
    }
  }
  private mutating func dispatch(
    wireQueue: UInt32?, now: UInt64, congested: Bool, publish: (Int) -> Bool
  ) -> Bool {
    guard phase == .running else { return false }
    if now < dueAsOf && dueCount + quietCount > 0 { rewind(to: now) }
    dueAsOf = now
    while waitingCount > 0 {
      let f = flows[0].waitingCell
      guard flows[f].due <= now else { break }
      pop(.waiting)
      if flows[f].due < dueFloor { dueFloor = flows[f].due }
      push(flows[f].quiet ? .quiet : .due, f)
    }
    let foreground = dueCount > 0 ? flows[0].dueCell : -1
    let background = quietCount > 0 ? flows[0].quietCell : -1
    let f: Int
    if foreground < 0 {
      f = background
    } else if background < 0 || congested || backlogged {
      f = foreground
    } else {
      f = servedBefore(background, foreground) ? background : foreground
    }
    guard f >= 0 else {
      backlogged = false
      return false
    }
    let chosen = flows[f].head
    guard publish(chosen) else {
      backlogged = true
      return false
    }
    pop(f == foreground ? .due : .quiet)
    if dueCount + quietCount == 0 { dueFloor = .max }
    virtualTime = max(virtualTime, packets[chosen].finish)
    flows[f].head = packets[chosen].next
    if flows[f].head < 0 { flows[f].tail = -1 } else { headChanged(f) }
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
    let packets = self.packets
    let epoch = self.epoch
    _ = dispatch(wireQueue: queue, now: now, congested: congested) { i in
      guard let p = packets[i].request else { return false }
      let vectors = p.scatterVectors
      let mappedBytes = vectors == 0 ? p.bytes : UInt32(vectors * 16)
      guard let address = iova(epoch, packets[i].key, packets[i].pin, mappedBytes),
        let f = NetFrame(
          direction: .transmit, queue: queue, id: packets[i].key, epoch: epoch,
          iova: vectors == 0 ? address : 0, bytes: p.bytes,
          offloads: p.offloads, segmentSize: p.segmentSize,
          scatterList: vectors == 0 ? 0 : address, scatterVectors: vectors,
          vlanTag: p.vlanTag)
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
      let i = slot(forKey: d.id), packets[i].published,
      packets[i].wireQueue == queue, packets[i].request?.bytes == d.bytes,
      retireMapping(packets[i].pin)
    else { return false }
    finish(i, .transmitted, done)
    return true
  }
  private mutating func finish(
    _ i: Int, _ result: TxDisposition, _ retire: (UInt64, UInt64, TxDisposition) -> Void
  ) {
    let key = packets[i].key, pin = packets[i].pin, f = packets[i].owner
    release(packet: i)
    flows[f].retained -= 1
    if flows[f].retained == 0 { release(flow: f) }
    retire(key, pin, result)
  }

  public mutating func complete(
    epoch reported: UInt64, key: UInt64,
    retire: (UInt64, UInt64, TxDisposition) -> Void
  ) -> Bool {
    guard phase == .running, reported == epoch,
      let i = slot(forKey: key), packets[i].published, packets[i].wireQueue == nil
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
    if removed {
      // Every packet goes, so no flow keeps a head to order.
      waitingCount = 0
      dueCount = 0
      quietCount = 0
      dueFloor = .max
    }
    var i = 0
    while i < packetMark {
      if packets[i].key != 0 && (removed || packets[i].published) {
        finish(i, removed ? .deviceRemoved : .inFlightLost, retire)
      }
      i += 1
    }
    if removed {
      phase = .removed
    } else {
      epoch += 1
      phase = .running
    }
    return true
  }
}
