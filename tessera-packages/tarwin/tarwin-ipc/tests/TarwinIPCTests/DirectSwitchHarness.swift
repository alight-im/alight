import TarwinIPCChannels

/// A deterministic test implementation of the §16.4 scheduler boundary.
/// It models only the ordering facts IPC may depend on: one active scheduler
/// slot, a parked receiver, and exact donation ownership. It is intentionally
/// test code; TarwinSched supplies the production policy and accounting.
struct DirectSwitchHarness: DirectSwitchCPU {
  private enum State { case suspended, ready, running, sleeping, receiving, serving }

  private struct Slot {
    var id: UInt64 = 0
    var qos: UInt8 = 0
    var state: State = .suspended
    var executor: Int? = nil
    var receiveEpoch: UInt64 = 0
  }

  struct Receiver: DirectSwitchReceiver {
    let service: UInt64
    let thread: UInt64
    fileprivate let slot: Int
    fileprivate let epoch: UInt64
  }

  struct Donation: DirectSwitchDonation {
    let receiver: Receiver
    let caller: UInt64
    fileprivate let source: Int
  }

  enum End: Equatable { case resumed, deadline, cancelled }

  struct TerminalEvent: Equatable {
    let thread: UInt64
    let end: End
  }

  private var slots: [Slot] = []
  private var active: Int? = nil
  private var epoch: UInt64 = 0
  private(set) var waitedService: UInt64 = 0
  private(set) var terminalEvents: [TerminalEvent] = []

  init(now: UInt64, identity: UInt64) {
    precondition(identity != 0)
  }

  var running: UInt64 {
    mutating get {
      guard let active else { return 0 }
      if let executor = slots[active].executor { return slots[executor].id }
      return slots[active].id
    }
  }

  var charging: UInt64 {
    mutating get { active.map { slots[$0].id } ?? 0 }
  }

  private func index(of id: UInt64) -> Int? {
    slots.firstIndex { $0.id == id }
  }

  mutating func create(id: UInt64, qos: UInt8) -> Bool {
    guard id != 0, index(of: id) == nil else { return false }
    slots.append(Slot(id: id, qos: qos))
    return true
  }

  mutating func wake(_ id: UInt64, now: UInt64) -> Bool {
    guard let i = index(of: id), slots[i].state == .suspended || slots[i].state == .sleeping
    else { return false }
    slots[i].state = .ready
    return true
  }

  /// Select the highest-QoS ready thread. There is no fairness policy here:
  /// the tests use distinct classes when they need deterministic migration.
  @discardableResult
  mutating func select(now: UInt64) -> UInt64 {
    if let active, slots[active].state == .running {
      slots[active].state = .ready
      self.active = nil
    }
    var best: Int? = nil
    for i in slots.indices where slots[i].state == .ready {
      if best == nil || slots[i].qos > slots[best!].qos { best = i }
    }
    guard let best else { return 0 }
    slots[best].state = .running
    active = best
    return slots[best].id
  }

  mutating func sleepRunning(now: UInt64) -> Bool {
    guard let active else { return false }
    slots[active].state = .sleeping
    self.active = nil
    return true
  }

  mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver? {
    guard service != 0, epoch != .max, let active, slots[active].executor == nil else {
      return nil
    }
    let slot = active
    waitedService = service
    slots[slot].state = .receiving
    self.active = nil
    epoch += 1
    slots[slot].receiveEpoch = epoch
    return Receiver(service: service, thread: slots[slot].id, slot: slot, epoch: epoch)
  }

  private func matches(_ wait: Receiver, _ state: State) -> Bool {
    slots.indices.contains(wait.slot) && slots[wait.slot].id == wait.thread
      && slots[wait.slot].state == state && slots[wait.slot].receiveEpoch == wait.epoch
  }

  mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool {
    withdraw(wait, now: now, end: .resumed)
  }

  mutating func withdraw(_ wait: Receiver, now: UInt64, end: End) -> Bool {
    guard matches(wait, .receiving) else { return false }
    slots[wait.slot].state = .ready
    terminalEvents.append(TerminalEvent(thread: wait.thread, end: end))
    return true
  }

  mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> Donation? {
    guard let active, slots[active].executor == nil, service == waiting.service,
      matches(waiting, .receiving), deliver()
    else { return nil }
    slots[active].executor = waiting.slot
    slots[waiting.slot].state = .serving
    return Donation(receiver: waiting, caller: slots[active].id, source: active)
  }

  private func outstanding(_ loan: Donation) -> Bool {
    slots.indices.contains(loan.source) && matches(loan.receiver, .serving)
      && slots[loan.source].id == loan.caller
      && slots[loan.source].executor == loan.receiver.slot
  }

  private mutating func restore(_ loan: Donation) {
    slots[loan.source].executor = nil
    if slots[loan.source].state == .sleeping {
      slots[loan.receiver.slot].state = .sleeping
      slots[loan.source].state = .ready
    } else {
      slots[loan.receiver.slot].state = .ready
    }
  }

  mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool {
    guard active == loan.source, outstanding(loan), deliver() else { return false }
    restore(loan)
    return true
  }

  /// Whether the scheduler parks a replying server (`replyAndWait`); false
  /// models one that only replies.
  var parksOnReply = true

  mutating func replyAndWaitResult(_ loan: Donation, now: UInt64, deliver: () -> Bool)
    -> DirectSwitchReplyWait<Receiver>
  {
    guard parksOnReply, epoch != .max else {
      return reply(loan, now: now, deliver: deliver) ? .replied : .failed
    }
    guard active == loan.source, outstanding(loan), deliver() else { return .failed }
    let slot = loan.receiver.slot
    slots[loan.source].executor = nil
    slots[slot].state = .receiving
    epoch += 1
    slots[slot].receiveEpoch = epoch
    return .parked(
      Receiver(service: loan.receiver.service, thread: slots[slot].id, slot: slot, epoch: epoch))
  }

  mutating func revoke(_ loan: Donation, now: UInt64) -> Bool {
    revoke(loan, now: now, end: .resumed)
  }

  mutating func revoke(_ loan: Donation, now: UInt64, end: End) -> Bool {
    guard outstanding(loan) else { return false }
    restore(loan)
    terminalEvents.append(TerminalEvent(thread: loan.caller, end: end))
    return true
  }
}

extension DirectSwitchHarness: DirectSwitchEndingCPU {}
