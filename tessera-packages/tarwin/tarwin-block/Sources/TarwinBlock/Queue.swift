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
  var reservation: IoReservation?
  var terminal: BlockStatus?
  var cancelling = false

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

func conflicts(_ first: BlockCommand, _ second: BlockCommand) -> Bool {
  if barrier(first) || barrier(second) { return true }
  if first.op == .read && second.op == .read { return false }
  if first.lba <= second.lba { return second.lba - first.lba < first.blocks }
  return first.lba - second.lba < second.blocks
}

// One dispatch table per device, across all hardware queues. All operations
// run under its lock. IDs are never recycled, including after a restart.
// The pending slab is caller-pinned fixed storage; no operation allocates or
// scans completion history.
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
  private let slots: UnsafeMutableBufferPointer<BlockSlot>
  /// §20.2 adaptive throttle accounting: decayed blocks completed per side.
  /// Foreground is UserInitiated and above — the classes that bypass.
  public internal(set) var bandwidthForeground: UInt64 = 0
  public internal(set) var bandwidthBackground: UInt64 = 0

  /// Initialize a scheduler over exactly `pendingLimit` empty fixed slots.
  /// The caller keeps the slab pinned and exclusive for the device lifetime.
  public init?(
    limits: BlockLimits, queueCount: UInt32, pendingLimit: Int, depth: UInt32,
    slots: UnsafeMutableBufferPointer<BlockSlot>
  ) {
    guard queueCount > 0, pendingLimit > 0, depth > 0, slots.count == pendingLimit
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
  }

  private func ticket(at index: Int) -> BlockTicket {
    BlockTicket(
      command: BlockCommand(
        op: slots[index].op, lba: slots[index].lba, blocks: slots[index].blocks,
        qos: slots[index].qos, queue: slots[index].queue, zone: slots[index].zone),
      id: slots[index].id, state: slots[index].state, replay: slots[index].replay)
  }

  private func index(of id: UInt64, scheduledOnly: Bool = true) -> Int? {
    for index in 0..<slots.count {
      if slots[index].id == id && (!scheduledOnly || slots[index].scheduled) { return index }
    }
    return nil
  }

  private mutating func unschedule(at index: Int) {
    guard slots[index].scheduled else { return }
    slots[index].scheduled = false
    count -= 1
  }

  /// Clear the scheduler identity of a slot whose completion has no client
  /// binding left in this structure. Port-backed slots keep the ID until
  /// DMA retirement and reservation release clear the whole slot.
  private mutating func clearSchedulerIdentity(at index: Int) {
    unschedule(at: index)
    slots[index].id = 0
    slots[index].state = .pending
    slots[index].replay = false
  }

  func accepts(_ cmd: BlockCommand) -> Bool {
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
    var free = -1
    for index in 0..<slots.count where slots[index].id == 0 {
      free = index
      break
    }
    guard free >= 0 else { return 0 }
    return enqueueAccepted(cmd, at: free)
  }

  /// Enqueue into the exact empty slot chosen by a serialized caller. Keeping
  /// this choice atomic with reservation setup prevents the client binding
  /// and scheduler command from ever naming different slots.
  mutating func enqueueAccepted(_ cmd: BlockCommand, at index: Int) -> UInt64 {
    guard index >= 0, index < slots.count, slots[index].id == 0 else { return 0 }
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
    slots[index].scheduled = true
    count += 1
    return lastId
  }

  /// Device-wide foreground presence: pending or issued work at UserInitiated
  /// or above on any hardware queue. Bandwidth belongs to the device, not to
  /// one queue.
  private func foregroundActive() -> Bool {
    for index in 0..<slots.count
      where slots[index].scheduled && priority(slots[index].qos) >= priority(.initiated) {
      return true
    }
    return false
  }

  /// §20.2: while foreground I/O exists, Background is throttled to a share
  /// of device bandwidth — a floor of one eighth of completed blocks. With
  /// no foreground the share rises unchecked; the decaying counters keep the
  /// measurement recent rather than lifetime-average.
  private func backgroundThrottled() -> Bool {
    guard foregroundActive() else { return false }
    guard bandwidthForeground != 0 || bandwidthBackground != 0 else { return false }
    // bg/(fg+bg) >= 1/8 is exactly 7*bg >= fg. Comparing against
    // ceil(fg/7) avoids overflowing the multiplication or the total.
    let threshold = bandwidthForeground / 7 + (bandwidthForeground % 7 == 0 ? 0 : 1)
    return bandwidthBackground >= threshold
  }

  /// A nonzero floor share is a guarantee, not only a cap: once foreground
  /// completions dominate the decaying window, Background must receive one
  /// hardware-queue lane even under saturated foreground queue depth.
  private func backgroundBelowFloor() -> Bool {
    guard foregroundActive(), bandwidthForeground != 0 || bandwidthBackground != 0 else {
      return false
    }
    let threshold = bandwidthForeground / 7 + (bandwidthForeground % 7 == 0 ? 0 : 1)
    return bandwidthBackground < threshold
  }

  private func next(_ queue: UInt32) -> Int? {
    if offline || queue >= queueCount { return nil }
    let throttled = backgroundThrottled()
    var active: UInt32 = 0
    var lowInFlight = false
    for index in 0..<slots.count {
      guard slots[index].scheduled, slots[index].queue == queue,
        slots[index].state == .issued
      else { continue }
      active += 1
      // Only the classes §20.2 names for bypass count against the one-low-
      // request latency target. UserInitiated must itself remain eligible to
      // bypass queued Utility/Background work even while one such request is
      // in flight; Default throughput is not a background throttling class.
      if slots[index].qos == .utility || slots[index].qos == .background {
        lowInFlight = true
      }
    }
    if active >= depth { return nil }

    var pendingBackground = false
    for index in 0..<slots.count
      where slots[index].scheduled && slots[index].queue == queue
        && slots[index].state == .pending && slots[index].qos == .background
    {
      pendingBackground = true
      break
    }
    let floorDeficit = pendingBackground && !lowInFlight && backgroundBelowFloor()
    // With depth above one, reserve the final lane for a deficit Background
    // request instead of letting saturation by higher classes consume every
    // lane forever. Depth one has no lane to reserve, so the deficit request
    // is ranked above ordinary foreground work below.
    let reserveBackgroundLane = floorDeficit && depth > 1

    var best: Int = -1
    var rank: Int = -1
    var bestId = UInt64.max
    for at in 0..<slots.count {
      guard slots[at].scheduled, slots[at].queue == queue, slots[at].state == .pending
      else { continue }
      let qos = priority(slots[at].qos)
      // Admit at most one bypassable low-class request to the hardware queue.
      // Crucially, this admission limit never blocks UserInitiated or higher:
      // those classes must bypass queued Utility and Background work rather
      // than queue-uselessly behind the one low request already in flight.
      if (slots[at].qos == .utility || slots[at].qos == .background) && lowInFlight {
        continue
      }
      if slots[at].qos == .background && throttled { continue }
      if reserveBackgroundLane && slots[at].qos != .background && active + 1 >= depth {
        continue
      }
      var blocked = false
      for earlier in 0..<slots.count
        where slots[earlier].scheduled && slots[earlier].id < slots[at].id {
        let before = BlockCommand(
          op: slots[earlier].op, lba: slots[earlier].lba, blocks: slots[earlier].blocks,
          qos: slots[earlier].qos, queue: slots[earlier].queue, zone: slots[earlier].zone)
        let current = BlockCommand(
          op: slots[at].op, lba: slots[at].lba, blocks: slots[at].blocks,
          qos: slots[at].qos, queue: slots[at].queue, zone: slots[at].zone)
        if conflicts(before, current)
          || (slots[at].replay && slots[earlier].replay && slots[earlier].state == .pending)
        {
          blocked = true
          break
        }
      }
      if blocked { continue }
      // Double the ordinary priority scale so the depth-one floor rescue can
      // sit strictly between UserInteractive and Deadline rather than tying
      // either class. Replay ordering remains above every QoS class.
      var score = slots[at].replay ? 11 : qos * 2
      // A single-deep hardware queue cannot hold a Background lane beside
      // foreground traffic. Time-multiplex that queue instead: a Background
      // request below its floor outranks ordinary foreground work, but still
      // sits behind deadline and replay ordering.
      if floorDeficit && depth == 1 && slots[at].qos == .background { score = 9 }
      if score > rank || (score == rank && slots[at].id < bestId) {
        best = Int(at)
        rank = score
        bestId = slots[at].id
      }
    }
    return best < 0 ? nil : best
  }

  public mutating func dispatch(_ queue: UInt32) -> UInt64 {
    guard let best = next(queue) else { return 0 }
    slots[best].state = .issued
    return slots[best].id
  }

  /// Under the queue lock: resolve the payload for this epoch, then publish.
  /// A full ring or failed mapping never converts a pending request to issued.
  public mutating func publish(
    queue: UInt32, payload: (UInt64, UInt64) -> BlockPayload?,
    ring: inout RingEndpoint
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
    if case .transferred = step { slots[i].state = .issued }
    return .ring(step)
  }

  public mutating func finish(
    queue: UInt32, record: borrowing RingRecord,
    reply: (UInt64, BlockStatus) -> Void
  ) -> Bool {
    guard let done = BlockCompletion(record: record), done.queue == queue,
      complete(queue, done.epoch, done.id)
    else { return false }
    reply(done.id, done.status)
    return true
  }

  func lookup(_ id: UInt64) -> BlockTicket? {
    guard let index = index(of: id) else { return nil }
    return ticket(at: index)
  }

  /// Remove an operation from scheduling without discarding its client-facing
  /// slot identity. Port-backed operations use this while terminal status,
  /// pinned buffers and the completion reservation are retired.
  mutating func forget(_ id: UInt64) {
    guard let index = index(of: id, scheduledOnly: false) else { return }
    unschedule(at: index)
  }

  /// Count a terminal device transfer in the adaptive bandwidth window.
  /// This is deliberately separate from removing the ticket: port-backed
  /// operations stay scheduler-visible until DMA retirement, while the
  /// device bandwidth was already consumed by the completion being accounted.
  mutating func accountCompletion(_ ticket: BlockTicket) {
    guard ticket.command.blocks > 0 else { return }
    func saturatingAdd(_ value: UInt64, _ amount: UInt64) -> UInt64 {
      let (sum, overflow) = value.addingReportingOverflow(amount)
      return overflow ? UInt64.max : sum
    }
    if ticket.command.qos == .background {
      bandwidthBackground = saturatingAdd(bandwidthBackground, ticket.command.blocks)
    } else if priority(ticket.command.qos) >= priority(.initiated) {
      bandwidthForeground = saturatingAdd(bandwidthForeground, ticket.command.blocks)
    }
    // Decaying window: halve both sides once either side reaches 2^32
    // blocks. A single very large request can need several halvings; the
    // 64-bit width makes this loop statically bounded and it cannot wrap.
    let window = UInt64(1) << 32
    while bandwidthForeground >= window || bandwidthBackground >= window {
      bandwidthForeground /= 2
      bandwidthBackground /= 2
    }
  }

  public mutating func complete(_ queue: UInt32, _ sourceEpoch: UInt64, _ id: UInt64) -> Bool {
    guard !offline, sourceEpoch == epoch, let index = index(of: id),
      slots[index].queue == queue, slots[index].state == .issued
    else { return false }
    accountCompletion(ticket(at: index))
    clearSchedulerIdentity(at: index)
    return true
  }

  // Only called once old queues and DMA have been quiesced and reset.
  public mutating func restart() -> Bool {
    if offline || epoch == 0xffff_ffff_ffff_ffff { return false }
    epoch += 1
    for index in 0..<slots.count where slots[index].scheduled {
      slots[index].state = .pending
      slots[index].replay = true
    }
    return true
  }

  public mutating func removeDevice(_ deviceRemoved: (UInt64) -> Void) {
    offline = true
    for index in 0..<slots.count where slots[index].scheduled {
      deviceRemoved(slots[index].id)
      clearSchedulerIdentity(at: index)
    }
    count = 0
  }
}

public enum BlockPublish: Equatable {
  case idle, invalid
  case ring(RingStep)
}
