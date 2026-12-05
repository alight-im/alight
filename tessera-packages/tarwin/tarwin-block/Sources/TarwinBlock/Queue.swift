import TarwinBlockWire
import TarwinIPC
import TarwinIoCompletion

public typealias BlockOp = TarwinBlockWire.BlockOp
public typealias IoQos = TarwinBlockWire.IoQos

public enum BlockState: Equatable {
  case pending
  case issued
}

public struct BlockCommand: Equatable {
  public let op: BlockOp
  public let lba: UInt64
  public let blocks: UInt64
  public let qos: IoQos
  public let queue: UInt32
  /// Zone operations are commands, not DMA shape. The scheduler owns this
  /// action so a driver restart replays exactly the operation first accepted;
  /// payload resolution supplies only the vector-list pins for data operations.
  public let zone: ZoneAction

  public init(
    op: BlockOp, lba: UInt64, blocks: UInt64, qos: IoQos, queue: UInt32,
    zone: ZoneAction = .none
  ) {
    self.op = op
    self.lba = lba
    self.blocks = blocks
    self.qos = qos
    self.queue = queue
    self.zone = zone
  }
}

public struct BlockTicket: Equatable {
  public let command: BlockCommand
  public let id: UInt64
  public internal(set) var state: BlockState
  public internal(set) var replay: Bool

  public init(command: BlockCommand, id: UInt64, state: BlockState, replay: Bool) {
    self.command = command
    self.id = id
    self.state = state
    self.replay = replay
  }
}

/// One fixed pending-operation slot. The scheduler fields and the port
/// completion binding share the slot because both describe the same live
/// operation; separating them would require a second fixed slab and an
/// additional lifecycle invariant. The caller owns initialized slots until
/// the device is removed and every terminal operation has been released.
/// ID zero is the only externally constructible empty state.
public struct BlockSlot: ~Copyable {
  var op: BlockOp = .read
  var lba: UInt64 = 0
  var blocks: UInt64 = 0
  var qos: IoQos = .background
  var queue: UInt32 = 0
  var zone: ZoneAction = .none
  var id: UInt64 = 0
  var state: BlockState = .pending
  var replay = false
  var scheduled = false

  var bytes: UInt64 = 0
  var reservation: BlockReservation?
  var terminal: BlockStatus?
  var cancelling = false
  /// Share accounting (section 20.2): the other side's arrival count when
  /// this operation was issued, and whether the other side had work then.
  var rivalMark: UInt64 = 0
  var rivalPresent = false

  // Scheduler index, kept in the same fixed slab so no operation scans it.
  /// Earlier scheduled operations whose block range conflicts with this one.
  var blockers: UInt32 = 0
  /// Later scheduled operations whose block range conflicts with this one.
  var waiters: UInt32 = 0
  /// Range tree links; for a flush, its neighbours in the barrier list.
  var span = BlockLinks()
  /// Ready tree links; for a pending replay, its neighbours in replay order.
  var turn = BlockLinks()
  /// Largest end LBA in this operation's range subtree.
  var reach: UInt64 = 0
  /// Neighbours in acceptance order across the whole device while scheduled;
  /// neighbours in terminal-release order once port-backed device work ends.
  var before: Int32 = -1
  var after: Int32 = -1
  /// Next slot with the same ID bucket, or the next empty slot.
  var chain: Int32 = -1

  // Storage addressed by position rather than by this slot's operation: the
  // ID bucket whose number is this index, and the hardware queue whose
  // number is this index. They survive every operation the slot carries.
  var bucket: Int32 = -1
  var laneActive: UInt32 = 0
  var laneLow: UInt32 = 0
  var laneBackground: UInt32 = 0
  /// `lastId` when a Utility or Background request last left this queue's
  /// device lanes: every operation accepted up to it has already had one
  /// lower-class request in flight ahead of it here.
  var laneLowMark: UInt64 = 0
  var ready0: Int32 = -1
  var ready1: Int32 = -1
  var ready2: Int32 = -1
  var ready3: Int32 = -1
  var ready4: Int32 = -1
  var ready5: Int32 = -1
  var ready6: Int32 = -1

  public init() {}

  var command: BlockCommand {
    BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: queue, zone: zone)
  }
}

func priority(_ qos: IoQos) -> Int {
  return switch qos {
  case .deadline: 5
  case .interactive: 4
  case .initiated: 3
  case .standard: 2
  case .utility: 1
  case .background: 0
  }
}

func barrier(_ cmd: BlockCommand) -> Bool {
  return cmd.op == .flush
}

/// Whether the operation mutates media through zoned sequential-write state.
/// Zone management already occupies its whole zone in the range ordering;
/// data operations need the explicit rule because their disjoint block
/// ranges still share the zone's one write pointer.
func usesZoneWriteOrdering(_ op: BlockOp) -> Bool {
  return switch op {
  case .write, .fua, .zero, .atomic: true
  default: false
  }
}

func conflicts(_ first: BlockCommand, _ second: BlockCommand, zoneBlocks: UInt64 = 0) -> Bool {
  if barrier(first) || barrier(second) { return true }
  if first.op == .read && second.op == .read { return false }
  if zoneBlocks != 0, usesZoneWriteOrdering(first.op), usesZoneWriteOrdering(second.op),
    first.lba / zoneBlocks == second.lba / zoneBlocks
  { return true }
  if first.lba <= second.lba { return second.lba - first.lba < first.blocks }
  return first.lba - second.lba < second.blocks
}

// One dispatch table per device, across all hardware queues. All operations
// run under its lock. IDs are never recycled, including after a restart.
// The pending slab is caller-pinned fixed storage; no operation allocates,
// scans completion history or scans the slab: see QueueIndex.swift.
public struct BlockQueue: ~Copyable {
  /// Immutable feature and geometry snapshot published at registration. The
  /// scheduler rejects unsupported operations before they can occupy ordered
  /// pending slots; drivers still revalidate complete wire requests and pins.
  public let limits: BlockLimits
  public var capacity: UInt64 { limits.capacity }
  public let queueCount: UInt32
  public let pendingLimit: Int
  public let depth: UInt32
  public internal(set) var epoch: UInt64 = 1
  public internal(set) var lastId: UInt64 = 0
  public internal(set) var offline: Bool = false
  public internal(set) var count: Int = 0
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  /// Scheduled operations at UserInitiated or above, device-wide.
  var foreground = 0
  /// Scheduled Background operations, device-wide.
  var background = 0
  /// Foreground and Background operations ever scheduled. An operation in
  /// flight compares the other side's count with the one it was issued at
  /// to learn whether that side had work while it held the device.
  var foregroundArrivals: UInt64 = 0
  var backgroundArrivals: UInt64 = 0
  var oldest: Int32 = -1
  var newest: Int32 = -1
  var vacantHead: Int32 = -1
  var readRoot: Int32 = -1
  var writeRoot: Int32 = -1
  var firstFlush: Int32 = -1
  var lastFlush: Int32 = -1
  var firstReplay: Int32 = -1
  var lastReplay: Int32 = -1
  /// Port-backed operations whose device work is terminal but whose pins or
  /// completion reservation are still held. These slots reuse the acceptance
  /// links they no longer occupy, oldest terminal first.
  var firstTerminal: Int32 = -1
  var lastTerminal: Int32 = -1
  /// §20.2 throttle accounting: the blocks each side completed while the
  /// other side had work on the device, over a window of recent work.
  /// Foreground is UserInitiated and above — the classes that bypass.
  /// Work a side did with the device to itself took nothing from the other
  /// and is not counted, so neither side is charged or credited for it.
  public internal(set) var bandwidthForeground: UInt64 = 0
  public internal(set) var bandwidthBackground: UInt64 = 0
  /// The window, in blocks. When the counted blocks reach it both sides
  /// are halved, which keeps their ratio and lets older work fade.
  public let shareWindow: UInt64

  /// Initialize a scheduler over exactly `pendingLimit` empty fixed slots.
  /// The caller keeps the slab pinned and exclusive for the device lifetime.
  /// Per-queue scheduling state lives in the slab, so the slab holds at
  /// least one slot per hardware queue.
  public init?(
    limits: BlockLimits, queueCount: UInt32, pendingLimit: Int, depth: UInt32,
    slots: UnsafeMutableBufferPointer<BlockSlot>
  ) {
    guard queueCount > 0, pendingLimit > 0, depth > 0, slots.count == pendingLimit,
      BlockQueue.indexable(slots: slots.count, queueCount: queueCount)
    else { return nil }
    for index in 0..<slots.count where slots[index].id != 0 { return nil }
    self.init(
      verifiedLimits: limits, queueCount: queueCount, pendingLimit: pendingLimit,
      depth: depth, slots: slots)
  }

  /// Same-module composition uses this after proving the public contract;
  /// splitting validation avoids optional conditional initialization of the
  /// move-only scheduler in a move-only completion queue.
  init(
    verifiedLimits limits: BlockLimits, queueCount: UInt32, pendingLimit: Int, depth: UInt32,
    slots: UnsafeMutableBufferPointer<BlockSlot>
  ) {
    self.limits = limits
    self.queueCount = queueCount
    self.pendingLimit = pendingLimit
    self.depth = depth
    self.slots = slots
    self.shareWindow = BlockQueue.shareWindow(blockBytes: limits.blockBytes)
    prepareIndex()
  }

  private func ticket(at index: Int) -> BlockTicket {
    BlockTicket(
      command: BlockCommand(
        op: slots[index].op, lba: slots[index].lba, blocks: slots[index].blocks,
        qos: slots[index].qos, queue: slots[index].queue, zone: slots[index].zone),
      id: slots[index].id, state: slots[index].state, replay: slots[index].replay)
  }

  /// Whether `enqueue` would take `cmd` now: the device is online, a slot
  /// is empty and the device supports the operation's shape. A client that
  /// must grant DMA before it enqueues asks first, so that a refusal costs
  /// no grant.
  public func accepts(_ cmd: BlockCommand) -> Bool {
    if offline || cmd.queue >= queueCount || depth == 0 || count >= pendingLimit
      || lastId == 0xffff_ffff_ffff_ffff
    {
      return false
    }
    if cmd.op == .flush {
      if cmd.lba != 0 || cmd.blocks != 0 { return false }
    } else {
      if cmd.blocks == 0 { return false }
    }
    guard (cmd.op == .zone) == (cmd.zone != .none) else { return false }
    return limits.supportsShape(op: cmd.op, lba: cmd.lba, blocks: cmd.blocks, zone: cmd.zone)
  }

  public mutating func enqueue(_ cmd: BlockCommand) -> UInt64 {
    guard accepts(cmd) else { return 0 }
    return enqueueAccepted(cmd)
  }

  mutating func enqueueAccepted(_ cmd: BlockCommand) -> UInt64 {
    guard let free = vacant else { return 0 }
    return enqueueAccepted(cmd, at: free)
  }

  /// Enqueue into the empty slot `vacant` names. Keeping this choice atomic
  /// with reservation setup prevents the client binding and scheduler
  /// command from ever naming different slots.
  mutating func enqueueAccepted(_ cmd: BlockCommand, at index: Int) -> UInt64 {
    guard vacant == index, slots[index].id == 0 else { return 0 }
    lastId += 1
    slots[index].op = cmd.op
    slots[index].lba = cmd.lba
    slots[index].blocks = cmd.blocks
    slots[index].qos = cmd.qos
    slots[index].queue = cmd.queue
    slots[index].zone = cmd.zone
    slots[index].id = lastId
    slots[index].state = .pending
    slots[index].replay = false
    schedule(at: index)
    return lastId
  }

  /// The window of the share measurement for a device of this block size:
  /// 64 MiB of transfers. The scheduler has no clock, so "recent" is counted
  /// in work; a byte count gives devices of different block sizes the same
  /// memory.
  static func shareWindow(blockBytes: UInt32) -> UInt64 {
    max(64, (UInt64(64) << 20) / UInt64(max(blockBytes, 1)))
  }

  /// §20.2: while foreground I/O exists, Background is throttled to a share
  /// of device bandwidth — a floor of one eighth of the blocks completed
  /// under contention within the window. With no foreground the share rises
  /// unchecked, and what Background did then is not held against it when
  /// foreground work returns. Foreground presence is device-wide: pending or
  /// issued work at UserInitiated or above on any hardware queue, because
  /// bandwidth belongs to the device.
  private func backgroundThrottled() -> Bool {
    guard foreground > 0 else { return false }
    guard bandwidthForeground != 0 || bandwidthBackground != 0 else { return false }
    // bg/(fg+bg) >= 1/8 is exactly 7*bg >= fg. Comparing against
    // ceil(fg/7) avoids overflowing the multiplication or the total.
    let threshold = bandwidthForeground / 7 + (bandwidthForeground % 7 == 0 ? 0 : 1)
    return bandwidthBackground >= threshold
  }

  /// A nonzero floor share is a guarantee, not only a cap: once foreground
  /// completions dominate the window, Background must receive one
  /// hardware-queue lane even under saturated foreground queue depth.
  private func backgroundBelowFloor() -> Bool {
    guard foreground > 0, bandwidthForeground != 0 || bandwidthBackground != 0 else {
      return false
    }
    let threshold = bandwidthForeground / 7 + (bandwidthForeground % 7 == 0 ? 0 : 1)
    return bandwidthBackground < threshold
  }

  /// The operation `queue` issues next. Every input is a stored summary: the
  /// queue's in-flight counters, the oldest unblocked operation of each
  /// ready level, the oldest pending replay and the oldest flush barrier.
  private func next(_ queue: UInt32) -> Int? {
    if offline || queue >= queueCount { return nil }
    let lane = Int(queue)
    let active = slots[lane].laneActive
    if active >= depth { return nil }
    // Only the classes §20.2 names for bypass count against the one-low-
    // request latency target. UserInitiated must itself remain eligible to
    // bypass queued Utility/Background work even while one such request is
    // in flight; Default throughput is not a background throttling class.
    let lowInFlight = slots[lane].laneLow > 0
    let throttled = backgroundThrottled()
    let floorDeficit = slots[lane].laneBackground > 0 && !lowInFlight && backgroundBelowFloor()
    // With depth above one, reserve the final lane for a deficit Background
    // request instead of letting saturation by higher classes consume every
    // lane forever. Depth one has no lane to reserve, so the deficit request
    // is ranked above ordinary foreground work below.
    //
    // The floor never costs one foreground request a second lower-class
    // wait (§20.2: at most one in-flight request per queue behind lower
    // classes). A foreground request accepted before the last lower-class
    // request left this queue has had its one; while such a request is next
    // in its class, Background gets neither the reserved lane nor the
    // depth-one turn, and takes it once those requests are issued.
    var rescue = floorDeficit
    if rescue {
      let mark = slots[lane].laneLowMark
      for level in 0..<BlockQueue.readyLevels {
        let at = Int(first(readyRoot(lane, level), .turn))
        if at >= 0, !slots[at].replay, priority(slots[at].qos) >= priority(.initiated),
          slots[at].id <= mark, slots[at].blockers == 0, pastBarrier(at)
        {
          rescue = false
        }
      }
    }
    let reserveBackgroundLane = rescue && depth > 1

    var best = -1
    var rank = -1
    func consider(_ at: Int) {
      let qos = slots[at].qos
      guard slots[at].blockers == 0, pastBarrier(at) else { return }
      // A replay is work the device already admitted, resubmitted in its
      // original order (§19.6 rule 3); QoS admission does not hold it back,
      // or the replays queued behind it would never leave.
      if !slots[at].replay {
        // Admit at most one bypassable low-class request to the hardware
        // queue. Crucially, this admission limit never blocks UserInitiated
        // or higher: those classes must bypass queued Utility and Background
        // work rather than queue uselessly behind the one low request
        // already in flight.
        if (qos == .utility || qos == .background) && lowInFlight { return }
        // The throttle yields to ordering: Background work that later work
        // waits on is not held back, or foreground work behind it would
        // wait on the very thing its presence throttles.
        if qos == .background && throttled && !awaited(at) { return }
        if reserveBackgroundLane && qos != .background && active + 1 >= depth { return }
      }
      // Double the ordinary priority scale so the depth-one floor rescue can
      // sit strictly between UserInteractive and Deadline rather than tying
      // either class. Replay ordering remains above every QoS class.
      var score = slots[at].replay ? 11 : priority(qos) * 2
      // A single-deep hardware queue cannot hold a Background lane beside
      // foreground traffic. Time-multiplex that queue instead: a Background
      // request below its floor outranks ordinary foreground work, but still
      // sits behind deadline and replay ordering.
      if rescue && depth == 1 && qos == .background && !slots[at].replay { score = 9 }
      if score > rank || (score == rank && slots[at].id < slots[best].id) {
        best = at
        rank = score
      }
    }
    // Replays leave in acceptance order across the device, so only the
    // oldest pending one can be next, and only on its own queue.
    if firstReplay >= 0, slots[Int(firstReplay)].queue == queue { consider(Int(firstReplay)) }
    for level in 0..<BlockQueue.readyLevels {
      let oldestReady = first(readyRoot(lane, level), .turn)
      if oldestReady >= 0 { consider(Int(oldestReady)) }
    }
    return best < 0 ? nil : best
  }

  public mutating func dispatch(_ queue: UInt32) -> UInt64 {
    guard let best = next(queue) else { return 0 }
    issue(at: best)
    return slots[best].id
  }

  /// Under the queue lock: resolve the payload for this epoch, then publish.
  /// A full ring or failed mapping never converts a pending request to issued.
  public mutating func publish(
    queue: UInt32, payload: (UInt64, UInt64) -> BlockPayload?,
    ring: inout RingEndpoint, events: (BlockEvent) -> Void = { _ in }
  ) -> BlockPublish {
    guard let i = next(queue) else { return .idle }
    let ticket = ticket(at: i)
    let c = ticket.command
    guard let resolved = payload(ticket.id, epoch) else { return .invalid }
    // The action is scheduler state, not a freshly resolved driver payload.
    // Reinstalling it here makes restart replay byte-identical in this field
    // even if a payload resolver mistakes it for DMA-dependent state.
    let p = BlockPayload(list: resolved.list, vectors: resolved.vectors, zone: c.zone)
    guard let request = BlockRequest(
      id: ticket.id, epoch: epoch,
      lba: c.lba, blocks: c.blocks, queue: queue, op: c.op, qos: c.qos, payload: p)
    else { return .invalid }
    let step = ring.push(request.record())
    if case .transferred = step {
      issue(at: i)
      events(.request(ticket, queue: queue, epoch: epoch))
    }
    return .ring(step)
  }

  public mutating func finish(
    queue: UInt32, record: borrowing RingRecord, events: (BlockEvent) -> Void = { _ in },
    reply: (UInt64, BlockStatus) -> Void
  ) -> Bool {
    guard let done = BlockCompletion(record: record), done.queue == queue,
      let ticket = lookup(done.id), complete(queue, done.epoch, done.id)
    else { return false }
    events(.completion(ticket, queue: queue, epoch: done.epoch, status: done.status))
    reply(done.id, done.status)
    return true
  }

  func lookup(_ id: UInt64) -> BlockTicket? {
    guard let index = index(of: id), slots[index].scheduled else { return nil }
    return ticket(at: index)
  }

  /// Count a terminal device transfer in the share window. This is
  /// deliberately separate from removing the operation: port-backed
  /// operations leave scheduling here but keep their slots for DMA
  /// retirement, while the device bandwidth was already consumed by the
  /// completion being accounted.
  ///
  /// A transfer counts only if the other side had work on the device at
  /// some time while it was in flight: present when it was issued, arrived
  /// since, or present now.
  mutating func accountCompletion(at index: Int) {
    let blocks = slots[index].blocks
    guard blocks > 0 else { return }
    func saturatingAdd(_ value: UInt64, _ amount: UInt64) -> UInt64 {
      let (sum, overflow) = value.addingReportingOverflow(amount)
      return overflow ? UInt64.max : sum
    }
    if slots[index].qos == .background {
      guard slots[index].rivalPresent || foreground > 0
        || slots[index].rivalMark != foregroundArrivals
      else { return }
      bandwidthBackground = saturatingAdd(bandwidthBackground, blocks)
    } else if priority(slots[index].qos) >= priority(.initiated) {
      guard slots[index].rivalPresent || background > 0
        || slots[index].rivalMark != backgroundArrivals
      else { return }
      bandwidthForeground = saturatingAdd(bandwidthForeground, blocks)
    } else {
      return
    }
    // Halve both sides while the counted blocks reach the window. One very
    // large request can need several halvings; 64 bits bound the loop.
    while bandwidthForeground >= shareWindow || bandwidthBackground >= shareWindow
      || bandwidthForeground + bandwidthBackground >= shareWindow
    {
      bandwidthForeground /= 2
      bandwidthBackground /= 2
    }
  }

  public mutating func complete(_ queue: UInt32, _ sourceEpoch: UInt64, _ id: UInt64) -> Bool {
    guard !offline, sourceEpoch == epoch, let index = index(of: id), slots[index].scheduled,
      slots[index].queue == queue, slots[index].state == .issued
    else { return false }
    accountCompletion(at: index)
    clearSchedulerIdentity(at: index)
    return true
  }

  // Only called once old queues and DMA have been quiesced and reset.
  public mutating func restart() -> Bool {
    if offline || epoch == 0xffff_ffff_ffff_ffff { return false }
    epoch += 1
    replayAll()
    return true
  }

  public mutating func removeDevice(_ deviceRemoved: (UInt64) -> Void) {
    offline = true
    while oldest >= 0 {
      let index = Int(oldest)
      deviceRemoved(slots[index].id)
      clearSchedulerIdentity(at: index)
    }
  }
}

/// The block events of section 27.3, "Requests and completions". A request
/// is reported when its record has reached the driver's ring, a replay
/// included; a completion when the driver's reply has been accepted for an
/// issued request of the current epoch. Refused publications and rejected
/// replies report nothing.
///
/// This is the hook site, not the consumer: attached probes and the trace
/// rings are composed behind the `events` argument of the calls that raise
/// these, so the block layer carries no dependency on either and an
/// unobserved event costs one statically dispatched empty call.
public enum BlockEvent: Equatable {
  case request(BlockTicket, queue: UInt32, epoch: UInt64)
  case completion(BlockTicket, queue: UInt32, epoch: UInt64, status: BlockStatus)
}

public enum BlockPublish: Equatable {
  case idle, invalid
  case ring(RingStep)
}
