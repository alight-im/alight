import FuzzCore
import Synchronization
import TarwinGPU
import TarwinObject
import TarwinSyscall

/// Malformed-input harness for the kernel's GPU fence validation (Tarwin.md
/// section 22.2 and the GPU row of section 34.1: fence export, wait, signal,
/// cancellation, removal and QoS donation).
///
/// An input is the shape of one fence's waiter storage (`FenceScript`) and a
/// script of what a driver and its client then ask for: waits and signals
/// invoked through handles of every rights pattern, kind and lifetime,
/// cancels of live and dead tickets, and disconnects. The oracle is written
/// from section 22.2: a fence is a 64-bit monotonically advancing timeline
/// with a wait queue keyed by value; waiting needs the Wait right, signaling
/// the Signal right; a waiter is woken when the value reaches its target,
/// exactly once, after the coherent word was written; cancellation wakes it
/// as cancelled, removal wakes every waiter as removed; donation is the
/// highest waiting priority and drops when the waiters drain. Tickets are
/// opaque outside the kernel (`FenceTicket` has no public constructor), so
/// the hostile inputs the cancel path can ever see are live and stale copies
/// of tickets the fence itself issued, which is what the script replays.
public enum GpuFenceFuzz: FuzzTarget {
  public static let name = "gpu-fences"
  public static let surface = "gpu-fence-validation"
  public static let maximumInputBytes = 1 + 8 * 36
  public static let failureVocabulary = [
    "wait-reply-differs", "signal-reply-differs", "cancel-differs",
    "park-event-missing", "park-event-unexpected", "ticket-differs",
    "ticket-sequence-reused", "wake-of-unparked", "wake-twice", "wake-reason-wrong",
    "wake-in-wait", "wake-value-insufficient", "wake-order-inverted",
    "waiter-not-woken", "word-differs", "word-not-initial",
    "donation-missing", "donation-differs", "donation-fence-wrong",
    "removed-wake-missing", "init-valid-refused", "init-invalid-accepted",
  ]

  public static func seeds() -> [[UInt8]] { FenceSeeds.all() }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    run(FenceScript(input))
  }

  /// The scheduler the kernel's hooks drive. It only records; the harness
  /// judges the record against its model after every operation, because a
  /// hook runs inside the fence lock and cannot reenter it.
  private struct ProbeScheduler: FenceScheduler {
    let word: UnsafeMutablePointer<Atomic<UInt64>>
    var parks: [(object: UInt64, sequence: UInt64)] = []
    var wakes: [(object: UInt64, sequence: UInt64, reason: FenceWake, word: UInt64)] = []
    var donations: [(fence: UInt64, priority: UInt32)] = []
    mutating func park(_ ticket: FenceTicket) {
      parks.append((ticket.object, ticket.sequence))
    }
    mutating func wake(_ ticket: FenceTicket, _ reason: FenceWake) {
      wakes.append(
        (ticket.object, ticket.sequence, reason, word.pointee.load(ordering: .acquiring)))
    }
    mutating func donate(fence: UInt64, priority: UInt32) {
      donations.append((fence, priority))
    }
  }

  private enum TicketState { case live, terminal }

  static func run(_ script: FenceScript) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "ran")
    let capacity = script.capacity
    let indexCount = script.shortIndex ? capacity : capacity * (script.wideIndex ? 4 : 2)
    let initial: UInt64 = script.largeInitial ? 0xffff_ffff_0000_0000 : 0

    let ids = KoidSource()
    func makeObject(_ kind: UInt32) -> UnsafeMutablePointer<ObjectHeader> {
      // A presence may not carry duplicate or transfer rights.
      let maximum: UInt64 = kind == TarwinKind.presence ? 128 : 255
      let h = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      h.initialize(to: ObjectHeader(source: ids, ownerJob: 2, kind: kind, maximumRights: maximum)!)
      return h
    }
    let header = makeObject(TarwinKind.fence)
    let otherFence = makeObject(TarwinKind.fence)
    let presence = makeObject(TarwinKind.presence)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let waits = UnsafeMutableBufferPointer<FenceWait>.allocate(capacity: capacity)
    waits.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
    let priorities = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
    priorities.initialize(repeating: 0)
    let waitIndex = UnsafeMutableBufferPointer<FenceWaitIndex>.allocate(capacity: indexCount)
    waitIndex.initialize(repeating: FenceWaitIndex())
    if script.dirtyIndex, indexCount > 0 {
      waitIndex[0].state = 1
    }
    let word = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
    word.initialize(to: Atomic(0))
    defer {
      for p in [header, otherFence, presence] {
        p.deinitialize(count: 1)
        p.deallocate()
      }
      cells.deallocate()
      waits.deinitialize()
      waits.deallocate()
      priorities.deinitialize()
      priorities.deallocate()
      waitIndex.deinitialize()
      waitIndex.deallocate()
      word.deinitialize(count: 1)
      word.deallocate()
    }

    let construction = FenceObject(
      header: header, word: word, waiters: waits, priorityWaiters: priorities,
      waiterIndex: waitIndex, initialValue: initial)
    let soundShape = !script.shortIndex && !script.dirtyIndex
    guard var fence = construction else {
      result.require(!soundShape, "init-valid-refused")
      result.edge(soundShape ? "init-refused-against-rule" : "init-refused")
      return result
    }
    result.require(soundShape, "init-invalid-accepted")
    result.edge("init-accepted")
    result.edge("capacity:\(capacity)")
    if script.wideIndex { result.edge("index:wide") }
    if script.largeInitial { result.edge("initial:large") }
    result.require(
      word.pointee.load(ordering: .acquiring) == initial, "word-not-initial")

    var table = HandleTable(storage: cells, salt: 17)!
    func installed(_ mutation: HandleMutation) -> UInt64 {
      guard case .installed(let name) = mutation else { return 0 }
      return name
    }
    let waitRight = TarwinRights.wait, signalRight = TarwinRights.signal
    let hFull = installed(table.install(header, rights: waitRight | signalRight | 3))
    let hWait = installed(table.install(header, rights: waitRight))
    let hSignal = installed(table.install(header, rights: signalRight))
    let hNeither = installed(table.install(header, rights: 2))
    let hOther = installed(table.install(otherFence, rights: 255))
    let hPresence = installed(table.install(presence, rights: 128))
    let hStale = installed(table.install(header, rights: 255))
    var retireCount = 0
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retireCount += 1 }
    _ = table.close(hStale, retire: retire)

    var scheduler = ProbeScheduler(word: word)
    let koid = header.pointee.koid

    // The oracle's state, written from section 22.2.
    var modelValue = initial
    var removed = false
    var nextSequence: UInt64 = 1
    var live: [(sequence: UInt64, target: UInt64, priority: UInt32)] = []
    var journal: [UInt64: (target: UInt64, priority: UInt32, state: TicketState)] = [:]
    var issuedSequences: Set<UInt64> = []
    var parkedTickets: [FenceTicket] = []
    var deadCause: [UInt64: String] = [:]

    func handleName(_ selector: UInt8, _ value: UInt32) -> UInt64 {
      switch selector % 8 {
      case 0: return hFull
      case 1: return hWait
      case 2: return hSignal
      case 3: return hNeither
      case 4: return hOther
      case 5: return hPresence
      case 6: return hStale
      default:
        // A salt byte the table never uses makes the name certainly unbound.
        return UInt64(17 ^ 0xff) << 56 | UInt64(value & 0xf_ffff)
      }
    }

    /// What the handle resolution of `name` must yield for this fence, or
    /// nil when the handle is a live one of this fence.
    func resolution(_ selector: UInt8) -> ModelReply? {
      switch selector % 8 {
      case 0, 1, 2, 3: return nil
      case 4: return .invalidHandle  // pins, but names another fence
      case 5: return .wrongType
      default: return .invalidHandle  // stale and never-bound names
      }
    }

    /// Validate the park and wake events of one operation, in order.
    /// `context` is 0 for wait, 1 for a signal advancing to `advanceTo` (or
    /// not advancing when nil), 2 for a cancel of `cancelTicket`, 3 for a
    /// disconnect.
    func checkEvents(
      context: UInt8, advanceTo: UInt64?, cancelTicket: (object: UInt64, sequence: UInt64)?,
      newParks: ArraySlice<(object: UInt64, sequence: UInt64)>,
      newWakes: ArraySlice<(object: UInt64, sequence: UInt64, reason: FenceWake, word: UInt64)>,
      expectPark: (object: UInt64, sequence: UInt64)?,
      result: inout FuzzEvaluation,
      journal: inout [UInt64: (target: UInt64, priority: UInt32, state: TicketState)]
    ) {
      if let expectPark {
        result.require(newParks.count == 1, "park-event-missing")
        if let park = newParks.first {
          result.require(
            park.object == expectPark.object && park.sequence == expectPark.sequence,
            "ticket-differs")
        }
      } else {
        result.require(newParks.isEmpty, "park-event-unexpected")
      }
      var lastOrder: (target: UInt64, sequence: UInt64)? = nil
      var cancelWakes = 0
      for wake in newWakes {
        result.require(wake.object == koid, "wake-of-unparked")
        guard let entry = journal[wake.sequence] else {
          result.fail("wake-of-unparked")
          continue
        }
        switch entry.state {
        case .terminal: result.fail("wake-twice")
        case .live: journal[wake.sequence]?.state = .terminal
        }
        if context == 0 { result.fail("wake-in-wait") }
        switch wake.reason {
        case .signaled:
          result.require(context == 1, "wake-reason-wrong")
          if let advanceTo {
            result.require(entry.target <= advanceTo, "wake-reason-wrong")
            result.require(wake.word >= entry.target, "wake-value-insufficient")
            result.require(wake.word == advanceTo, "word-differs")
          }
        case .cancelled:
          result.require(context == 2, "wake-reason-wrong")
          if let cancelTicket {
            result.require(
              wake.sequence == cancelTicket.sequence && wake.object == cancelTicket.object,
              "wake-reason-wrong")
          }
          cancelWakes += 1
        case .deviceRemoved:
          result.require(context == 3, "wake-reason-wrong")
        }
        if context == 1 || context == 3 {
          let order = (entry.target, wake.sequence)
          if let lastOrder, order < lastOrder {
            result.fail("wake-order-inverted")
          }
          lastOrder = order
        }
      }
      if context == 2 {
        result.require(cancelWakes <= 1, "wake-twice")
      }
    }

    for operation in script.operations {
      let parkCount = scheduler.parks.count
      let wakeCount = scheduler.wakes.count
      let donationCount = scheduler.donations.count
      var expectDonation = false
      switch operation {
      case .wait(let handleSelector, let valueSel, let value, let priorityByte):
        let target = FenceScript.decodeValue(sel: valueSel, value: value, current: modelValue)
        let priority = UInt32(priorityByte)
        let name = handleName(handleSelector, value)
        result.edge("wait-handle:\(handleSelector % 8)")
        result.edge(
          target < modelValue
            ? "wait-value:below" : target == modelValue ? "wait-value:equal" : "wait-value:above")
        if valueSel >= 0x80 { result.edge("wait-value:boundary") }
        let reply = fence.invoke(
          number: TarwinCall.fenceWait, name: name, value: target, priority: priority,
          table: table.reader, scheduler: &scheduler, retire: retire)
        // The verdict the rules of section 22.2 fix.
        var expected: ModelReply
        var ambiguous = false
        if let failure = resolution(handleSelector) {
          expected = failure
        } else if (handleSelector % 8) == 2 || (handleSelector % 8) == 3 {
          expected = .denied  // signal-only and neither-rights lack Wait
        } else if removed {
          expected = .deviceRemoved
          // The order of the removal and value checks is open.
          ambiguous = target <= modelValue
        } else if target <= modelValue {
          expected = .ready
        } else if live.count >= capacity {
          expected = .full
        } else {
          expected = .parked
        }
        let matches =
          replyMatchesModel(reply, expected, sequence: nextSequence, koid: koid)
          || (ambiguous && reply == .ready)
        result.require(matches, "wait-reply-differs")
        if case .parked(let ticket) = reply {
          result.edge("verdict:parked")
          result.edge(priority == 0 ? "park-priority:zero" : "park-priority:nonzero")
          result.require(ticket.object == koid, "ticket-differs")
          result.require(!issuedSequences.contains(ticket.sequence), "ticket-sequence-reused")
          issuedSequences.insert(ticket.sequence)
          parkedTickets.append(ticket)
          journal[ticket.sequence] = (target, priority, .live)
          live.append((ticket.sequence, target, priority))
          nextSequence = max(nextSequence, ticket.sequence &+ 1)
          expectDonation = true
          checkEvents(
            context: 0, advanceTo: nil, cancelTicket: nil,
            newParks: scheduler.parks[parkCount...],
            newWakes: scheduler.wakes[wakeCount...],
            expectPark: (ticket.object, ticket.sequence),
            result: &result, journal: &journal)
        } else {
          result.edge("verdict:\(verdictName(reply))")
          checkEvents(
            context: 0, advanceTo: nil, cancelTicket: nil,
            newParks: scheduler.parks[parkCount...],
            newWakes: scheduler.wakes[wakeCount...],
            expectPark: nil,
            result: &result, journal: &journal)
        }
        if case .full = reply { result.edge("capacity-full") }

      case .signal(let handleSelector, let valueSel, let value):
        let target = FenceScript.decodeValue(sel: valueSel, value: value, current: modelValue)
        let name = handleName(handleSelector, value)
        result.edge("signal-handle:\(handleSelector % 8)")
        result.edge(
          target < modelValue
            ? "signal-value:below"
            : target == modelValue ? "signal-value:equal" : "signal-value:above")
        let reply = fence.invoke(
          number: TarwinCall.fenceSignal, name: name, value: target, priority: 0,
          table: table.reader, scheduler: &scheduler, retire: retire)
        var expected: ModelReply
        var ambiguous = false
        if let failure = resolution(handleSelector) {
          expected = failure
        } else if (handleSelector % 8) == 1 || (handleSelector % 8) == 3 {
          expected = .denied  // wait-only and neither-rights lack Signal
        } else if removed {
          expected = .deviceRemoved
          ambiguous = target < modelValue  // removal vs monotonicity order is open
        } else if target < modelValue {
          expected = .invalidValue
        } else {
          expected = .ready
        }
        let matches =
          replyMatchesModel(reply, expected, sequence: nextSequence, koid: koid)
          || (ambiguous && reply == .invalidValue)
        result.require(matches, "signal-reply-differs")
        result.edge("verdict:\(verdictName(reply))")
        let advances =
          reply == .ready && expected == .ready && !ambiguous && target > modelValue
        if advances {
          modelValue = target
          expectDonation = true
          if valueSel >= 0x80 { result.edge("signal-boundary") }
        }
        checkEvents(
          context: 1, advanceTo: advances ? target : nil, cancelTicket: nil,
          newParks: scheduler.parks[parkCount...],
          newWakes: scheduler.wakes[wakeCount...],
          expectPark: nil,
          result: &result, journal: &journal)
        for wake in scheduler.wakes[wakeCount...] {
          live.removeAll { $0.sequence == wake.sequence }
          deadCause[wake.sequence] = "signaled"
        }
        // A signal that does not advance wakes nobody.
        if !advances {
          result.require(scheduler.wakes.count == wakeCount, "wake-reason-wrong")
        }

      case .cancel(let which, let sequence):
        // The hostile inputs this path can ever see are live and stale copies
        // of tickets the fence itself issued: tickets are opaque outside the
        // kernel, so nothing can fabricate one. Replay those.
        guard !parkedTickets.isEmpty else {
          result.edge("cancel-none-issued")
          continue
        }
        let ticket: FenceTicket
        switch which % 4 {
        case 3:
          ticket = parkedTickets.last!
        default:
          ticket = parkedTickets[Int(sequence) % parkedTickets.count]
        }
        let wasLive = journal[ticket.sequence]?.state == .live && ticket.object == koid
        if wasLive {
          result.edge("cancel-live")
        } else {
          result.edge("cancel-dead")
          result.edge("cancel-dead-after:\(deadCause[ticket.sequence] ?? "never-woken")")
        }
        let outcome = fence.cancel(ticket, scheduler: &scheduler, retire: retire)
        result.require(outcome == wasLive, "cancel-differs")
        if outcome { expectDonation = true }
        checkEvents(
          context: 2, advanceTo: nil, cancelTicket: (ticket.object, ticket.sequence),
          newParks: scheduler.parks[parkCount...],
          newWakes: scheduler.wakes[wakeCount...],
          expectPark: nil,
          result: &result, journal: &journal)
        for wake in scheduler.wakes[wakeCount...] {
          live.removeAll { $0.sequence == wake.sequence }
          deadCause[wake.sequence] = "cancelled"
        }

      case .disconnect:
        let hadLive = live.count
        result.edge(
          removed
            ? "disconnect-again"
            : (hadLive == 0 ? "disconnect-empty" : "disconnect-with-waiters"))
        fence.disconnect(scheduler: &scheduler, retire: retire)
        if !removed {
          expectDonation = true
          result.require(
            scheduler.wakes.count - wakeCount == hadLive, "removed-wake-missing")
        } else {
          result.require(scheduler.wakes.count == wakeCount, "wake-twice")
          result.require(scheduler.parks.count == parkCount, "park-event-unexpected")
        }
        checkEvents(
          context: 3, advanceTo: nil, cancelTicket: nil,
          newParks: scheduler.parks[parkCount...],
          newWakes: scheduler.wakes[wakeCount...],
          expectPark: nil,
          result: &result, journal: &journal)
        if !removed {
          removed = true
          for wake in scheduler.wakes[wakeCount...] {
            deadCause[wake.sequence] = "removed"
          }
          live.removeAll()
        }
      }

      // Invariants after every operation. The coherent word is the ground
      // truth of the timeline; if it diverged the failure is recorded and
      // the model follows the implementation, so one defect does not
      // cascade into noise that hides a second one.
      let newDonations = scheduler.donations[donationCount...]
      if expectDonation {
        result.require(!newDonations.isEmpty, "donation-missing")
      }
      for donation in newDonations {
        result.require(donation.fence == koid, "donation-fence-wrong")
      }
      if let last = newDonations.last {
        result.require(last.priority == (live.map(\.priority).max() ?? 0), "donation-differs")
      }
      let observed = word.pointee.load(ordering: .acquiring)
      if observed != modelValue {
        result.fail("word-differs")
        modelValue = observed
      }
      if !removed {
        for waiter in live where waiter.target <= modelValue {
          result.fail("waiter-not-woken")
          break
        }
      }
    }
    result.edge(live.isEmpty ? "end-empty" : "end-waiting")
    _ = retireCount
    return result
  }
}

/// The verdict class the oracle expects; `FenceTicket` is opaque outside the
/// kernel, so an expected parked reply is compared field by field instead of
/// as a constructed value.
private enum ModelReply {
  case ready, parked, invalidHandle, wrongType, denied, full, invalidValue, deviceRemoved,
    unsupported
}

private func replyMatchesModel(
  _ reply: FenceReply, _ model: ModelReply, sequence: UInt64, koid: UInt64
) -> Bool {
  switch (reply, model) {
  case (.ready, .ready), (.invalidHandle, .invalidHandle), (.wrongType, .wrongType),
    (.denied, .denied), (.full, .full), (.invalidValue, .invalidValue),
    (.deviceRemoved, .deviceRemoved), (.unsupported, .unsupported):
    return true
  case (.parked(let ticket), .parked):
    return ticket.object == koid && ticket.sequence == sequence
  default:
    return false
  }
}

private func verdictName(_ reply: FenceReply) -> String {
  switch reply {
  case .ready: return "ready"
  case .parked: return "parked"
  case .invalidHandle: return "invalid-handle"
  case .wrongType: return "wrong-type"
  case .denied: return "denied"
  case .full: return "full"
  case .invalidValue: return "invalid-value"
  case .deviceRemoved: return "device-removed"
  case .unsupported: return "unsupported"
  }
}
