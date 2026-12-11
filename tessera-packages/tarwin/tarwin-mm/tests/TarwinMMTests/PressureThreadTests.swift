import KCore
@testable import TarwinMM
import Testing

/// A scripted kernel around the pressure thread: free memory is a number the
/// test sets, reclamation and termination add to it.
private struct ScriptedMachine: MemoryPressureMachine, ReclamationWaitMachine {
  var free: UInt64
  /// Mechanisms the next reclaim calls return; exhausted once empty.
  var reclaimable: [ReclaimMechanism] = []
  var reclaimWired = true
  var reclaimProduces = true
  var bytesPerReclaim: UInt64 = 0
  var refuseDeliveryTo: UInt64 = 0
  var goneBeforeTermination: Set<UInt64> = []
  var tickets = ReclamationTickets()

  var delivered: [(koid: UInt64, state: MemoryPressureState)] = []
  var terminated: [UInt64] = []
  var reclaimCalls = 0
  var wakes = 0
  var parks = 0
  var pressureThreadWakes = 0
  /// What the test's "other threads" do while an allocation waits.
  var whileWaiting: ((inout ScriptedMachine) -> Void)? = nil
  var waits = 0

  init(free: UInt64) { self.free = free }

  mutating func freeMemory() -> UInt64 { free }
  mutating func reclaim() -> ReclaimMechanism? {
    reclaimCalls += 1
    guard reclaimWired else { return nil }
    guard !reclaimable.isEmpty else { return .exhausted }
    free += bytesPerReclaim
    return reclaimable.removeFirst()
  }
  mutating func reclaimProduced(_ mechanism: ReclaimMechanism) -> Bool { reclaimProduces }
  mutating func deliver(_ state: MemoryPressureState, to koid: UInt64) -> Bool {
    guard koid != refuseDeliveryTo else { return false }
    delivered.append((koid, state))
    return true
  }
  mutating func terminate(_ victim: PressureCandidate) -> Bool {
    guard !goneBeforeTermination.contains(victim.koid) else { return false }
    terminated.append(victim.koid)
    free += victim.bytes
    return true
  }
  mutating func reclamationRequests() -> UInt64 { tickets.requested }
  mutating func answerReclamation(through: UInt64, freed: Bool) {
    if tickets.answer(through: through, freed: freed) { wakes += 1 }
  }
  mutating func park() { parks += 1 }
  mutating func panicMisconfigured() -> Never { fatalError("misconfigured") }

  mutating func reclamationMark() -> UInt64 { tickets.mark() }
  mutating func requestReclamation(since mark: UInt64) -> ReclamationTicket {
    pressureThreadWakes += 1
    return tickets.request(since: mark)
  }
  mutating func waitForReclamation(_ ticket: ReclamationTicket) -> ReclamationWaitOutcome {
    waits += 1
    while true {
      if let outcome = tickets.outcome(ticket) { return outcome }
      guard let other = whileWaiting else { return .interrupted }
      other(&self)
    }
  }
}

private func withPressureState(
  processes: [(koid: UInt64, band: UInt8, bytes: UInt64)], eventCapacity: Int = 8,
  _ body: (inout PressureVictimIndex, inout JetsamEventLedger) -> Void
) {
  var slotStorage = [PressureVictimSlot](
    repeating: PressureVictimSlot(), count: processes.count + 1)
  var eventStorage = [JetsamEvent](repeating: JetsamEvent(), count: eventCapacity)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    eventStorage.withUnsafeMutableBufferPointer { eventBuffer in
      var index = PressureVictimIndex(slots: slots)
      for process in processes {
        let token = index.insert(koid: process.koid, band: process.band, bytes: process.bytes)
        // System-critical processes are outside the index: never signalled,
        // never victims.
        #expect((token != nil) == (process.band < 6))
      }
      var events = JetsamEventLedger(entries: eventBuffer)
      body(&index, &events)
    }
  }
}

private let thresholds = MemoryPressureThresholds(warning: 1000, critical: 200, relief: 100)!

/// §13.10 rule 2: Warning and Critical reach every process outside the
/// system-critical band, lowest band first, once per change of level; the
/// level returning to normal is announced the same way.
@Test func pressureThreadSignalsEachLevelChangeLowestBandFirst() {
  // Bands: 0 cached … 5 foreground, 6 system-critical.
  withPressureState(processes: [
    (koid: 50, band: 5, bytes: 10), (koid: 10, band: 0, bytes: 10),
    (koid: 30, band: 3, bytes: 10), (koid: 60, band: 6, bytes: 10),
    (koid: 20, band: 1, bytes: 10),
  ]) { victims, events in
    var service = MemoryPressureService(thresholds: thresholds)
    var machine = ScriptedMachine(free: 5000)

    let quiet = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(quiet.state == .normal)
    #expect(quiet.signal == nil)
    #expect(quiet.work == .none)
    #expect(quiet.rests)
    #expect(machine.delivered.isEmpty)
    #expect(machine.reclaimCalls == 0)

    machine.free = 900
    let warned = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(warned.state == .warning)
    #expect(warned.signal?.completed == true)
    #expect(machine.delivered.map(\.koid) == [10, 20, 30, 50])
    #expect(machine.delivered.allSatisfy { $0.state == .warning })
    // Nothing was reclaimable and memory is above critical: nobody dies.
    #expect(warned.work == .nothingToFree)
    #expect(machine.terminated.isEmpty)

    // The same level again is not signalled again.
    machine.delivered = []
    let still = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(still.signal == nil)
    #expect(machine.delivered.isEmpty)

    // Just above the boundary is still the same level: no flapping.
    machine.free = 1050
    let held = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(held.state == .warning)
    #expect(machine.delivered.isEmpty)

    machine.free = 150
    machine.reclaimable = [.compress]
    let critical = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(critical.state == .critical)
    #expect(machine.delivered.map(\.koid) == [10, 20, 30, 50])
    #expect(machine.delivered.allSatisfy { $0.state == .critical })
    #expect(critical.work == .reclaimed(.compress))

    machine.delivered = []
    machine.free = 5000
    let relieved = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(relieved.state == .normal)
    #expect(machine.delivered.map(\.koid) == [10, 20, 30, 50])
    #expect(machine.delivered.allSatisfy { $0.state == .normal })
    #expect(relieved.work == .none)
  }
}

/// A process that cannot take the event stops the pass, so no higher band
/// hears of the level before it; the pass is repeated on the next step.
@Test func pressureThreadRepeatsAnIncompleteSignallingPass() {
  withPressureState(processes: [
    (koid: 1, band: 0, bytes: 1), (koid: 2, band: 2, bytes: 1), (koid: 3, band: 4, bytes: 1),
  ]) { victims, events in
    var service = MemoryPressureService(thresholds: thresholds)
    var machine = ScriptedMachine(free: 900)
    machine.refuseDeliveryTo = 2
    let first = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(first.signal?.firstFailure == 2)
    #expect(machine.delivered.map(\.koid) == [1])
    #expect(service.signalIncomplete == true)

    machine.refuseDeliveryTo = 0
    machine.delivered = []
    let second = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(second.signal?.completed == true)
    #expect(machine.delivered.map(\.koid) == [1, 2, 3])
    #expect(service.signalIncomplete == false)
  }
}

/// §13.10 rule 3 and §14.5: the thread reclaims first; only when reclamation
/// is exhausted at or below the critical threshold does it terminate, lowest
/// band first and largest first within a band, one process per step, with an
/// event each, and it stops as soon as free memory is back above critical.
@Test func pressureThreadJetsamsOnlyAfterReclamationIsExhausted() {
  withPressureState(processes: [
    (koid: 7, band: 5, bytes: 4000), (koid: 8, band: 0, bytes: 60),
    (koid: 9, band: 0, bytes: 90), (koid: 11, band: 1, bytes: 500),
  ]) { victims, events in
    var service = MemoryPressureService(thresholds: thresholds)
    var machine = ScriptedMachine(free: 10)
    machine.reclaimable = [.purgeVolatile, .compress, .swap]
    machine.bytesPerReclaim = 5

    var works: [MemoryPressureWork] = []
    for _ in 0..<3 {
      works.append(service.step(machine: &machine, victims: &victims, events: &events).work)
    }
    #expect(works == [.reclaimed(.purgeVolatile), .reclaimed(.compress), .reclaimed(.swap)])
    #expect(machine.terminated.isEmpty)

    // Exhausted, free 25: cached band first, larger first.
    let firstKill = service.step(machine: &machine, victims: &victims, events: &events)
    let secondKill = service.step(machine: &machine, victims: &victims, events: &events)
    guard case .terminated(let firstKoid, let firstSerial) = firstKill.work,
      case .terminated(let secondKoid, let secondSerial) = secondKill.work
    else {
      Issue.record("expected two terminations")
      return
    }
    #expect(firstKoid == 9)
    #expect(secondKoid == 8)
    #expect(!firstKill.rests)
    let firstEvent = events.event(firstSerial)
    let secondEvent = events.event(secondSerial)
    #expect(firstEvent?.koid == 9)
    #expect(firstEvent?.reason == .memoryPressure)
    #expect(secondEvent?.koid == 8)
    // Free is 175, still critical: the next band.
    let thirdKill = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(thirdKill.work == .terminated(koid: 11, serial: secondSerial + 1))
    // 675 free: above critical. The foreground process survives.
    let after = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(after.work == .nothingToFree)
    #expect(after.rests)
    #expect(machine.terminated == [9, 8, 11])
    #expect(victims.liveCount() == 1)
  }
}

/// RC-013 means evidence is exact: a rung whose candidates were all blocked
/// is retried rather than escalated past, but it is not memory production.
/// The pressure thread neither jetsams nor wakes a sleeping allocation with
/// either a false freed retry or a false nothing-to-free failure. When the
/// same rung later produces, the original ticket receives the freed retry.
@Test func pressureThreadKeepsWaitingThroughBlockedReclaimUntilProduction() {
  withPressureState(processes: [(koid: 7, band: 0, bytes: 100)]) { victims, events in
    var service = MemoryPressureService(thresholds: thresholds)
    var machine = ScriptedMachine(free: 10)
    machine.reclaimable = [.compress]
    machine.reclaimProduces = false
    let mark = machine.tickets.mark()
    let ticket = machine.tickets.request(since: mark)

    let blocked = service.step(machine: &machine, victims: &victims, events: &events)

    #expect(blocked.work == .reclamationRetry(.compress))
    #expect(blocked.rests)
    #expect(machine.terminated.isEmpty)
    #expect(machine.tickets.outcome(ticket) == nil)
    #expect(machine.wakes == 0)

    machine.reclaimable = [.compress]
    machine.reclaimProduces = true
    machine.bytesPerReclaim = 20
    let produced = service.step(machine: &machine, victims: &victims, events: &events)

    #expect(produced.work == .reclaimed(.compress))
    #expect(machine.tickets.outcome(ticket) == .freed)
    #expect(machine.wakes == 1)
    #expect(machine.terminated.isEmpty)
  }
}

/// Missing backing ownership is not exhaustion, a victim that already exited
/// is not an event, a full ledger stops jetsam until events are acknowledged,
/// and only system-critical processes left is the misconfiguration of rule 5.
@Test func pressureThreadRefusesToJetsamWithoutEvidence() {
  withPressureState(
    processes: [(koid: 4, band: 2, bytes: 5), (koid: 5, band: 2, bytes: 3),
      (koid: 6, band: 6, bytes: 100)],
    eventCapacity: 1
  ) { victims, events in
    var service = MemoryPressureService(thresholds: thresholds)
    var machine = ScriptedMachine(free: 0)
    machine.reclaimWired = false
    let unwired = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(unwired.work == .reclamationUnavailable)
    #expect(unwired.rests)
    #expect(machine.terminated.isEmpty)

    machine.reclaimWired = true
    machine.goneBeforeTermination = [4]
    let gone = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(gone.work == .victimAlreadyGone(4))
    #expect(!gone.rests)
    #expect(events.count() == 0)

    // Fill the one-slot ledger with an unrelated event.
    let filler = events.record(koid: 99, band: 0, bytes: 1, reason: .footprintLimit)
    #expect(filler != nil)
    let full = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(full.work == .eventLedgerFull(5))
    #expect(full.rests)
    #expect(machine.terminated.isEmpty)
    #expect(victims.liveCount() == 1)

    let releasedFiller = events.acknowledge(through: filler!)
    #expect(releasedFiller == 1)
    let killed = service.step(machine: &machine, victims: &victims, events: &events)
    guard case .terminated(let koid, let serial) = killed.work else {
      Issue.record("expected a termination after acknowledgement")
      return
    }
    #expect(koid == 5)
    let recorded = events.event(serial)
    #expect(recorded?.koid == 5)
    #expect(events.event(filler!) == nil)

    // Free memory is 3: still critical, and nothing but system-critical is
    // left.
    _ = events.acknowledge(through: serial)
    let wrong = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(wrong.work == .misconfigured)
  }
}

/// The ledger keeps unacknowledged events and reuses acknowledged slots
/// indefinitely.
@Test func jetsamLedgerReusesAcknowledgedSlots() {
  var storage = [JetsamEvent](repeating: JetsamEvent(), count: 3)
  storage.withUnsafeMutableBufferPointer { buffer in
    var ledger = JetsamEventLedger(entries: buffer)
    var next: UInt64 = 1
    for round in 0..<50 {
      var serials: [UInt64] = []
      while ledger.canRecord(koid: next, band: 1) {
        guard let serial = ledger.record(koid: next, band: 1, bytes: next * 2, reason: .memoryPressure)
        else { break }
        serials.append(serial)
        next += 1
      }
      #expect(ledger.count() == 3)
      let refused = ledger.record(koid: 1000, band: 1, bytes: 1, reason: .memoryPressure)
      #expect(refused == nil)
      let oldest = ledger.oldestSerial()
      #expect(oldest != nil)
      for serial in serials {
        let event = ledger.event(serial)
        #expect(event?.serial == serial)
        #expect(event?.bytes == (event?.koid ?? 0) * 2)
      }
      // Acknowledge all but the newest on even rounds, everything on odd.
      let through = round % 2 == 0 ? serials[serials.count - 1] - 1 : UInt64.max
      let released = ledger.acknowledge(through: through)
      #expect(released == (round % 2 == 0 ? 2 : 3))
      let gone = ledger.event(oldest!)
      #expect(gone == nil)
      let again = ledger.acknowledge(through: through)
      #expect(again == 0)
    }
  }
}

/// §14.5: a Sleepable allocation waits for reclamation. The attempt is made
/// again after the pressure thread frees memory, and the allocation fails
/// only when the thread found nothing to free.
@Test func sleepableAllocationWaitsForThePressureThread() {
  withPressureState(processes: [(koid: 3, band: 0, bytes: 400)]) { victims, events in
    withUnsafeMutablePointer(to: &victims) { victimPointer in
      withUnsafeMutablePointer(to: &events) { eventPointer in
        var service = MemoryPressureService(thresholds: thresholds)
        withUnsafeMutablePointer(to: &service) { servicePointer in
          var machine = ScriptedMachine(free: 100)
          machine.reclaimable = [.compress, .compress]
          machine.bytesPerReclaim = 30
          // The pressure thread runs while the allocating thread sleeps.
          machine.whileWaiting = { machine in
            _ = servicePointer.pointee.step(
              machine: &machine, victims: &victimPointer.pointee, events: &eventPointer.pointee)
          }

          // Needs 150 bytes free: two compressions are not enough, the
          // jetsam of the cached process is.
          var attempts = 0
          let got: Int? = allocateWaitingForReclamation(machine: &machine) { machine in
            attempts += 1
            guard machine.free >= 550 else { return nil }
            machine.free -= 550
            return 42
          }
          #expect(got == 42)
          #expect(attempts == 4)
          #expect(machine.terminated == [3])
          #expect(machine.pressureThreadWakes == 3)
          #expect(machine.wakes >= 3)

          // Nothing left to free and memory above critical: the wait ends
          // and the allocation fails instead of sleeping forever.
          machine.free = 5000
          var hopeless = 0
          let none: Int? = allocateWaitingForReclamation(machine: &machine) { _ in
            hopeless += 1
            return nil
          }
          #expect(none == nil)
          #expect(hopeless == 1)
          #expect(machine.terminated == [3])

          // An AnyContext allocation is one attempt and never waits, even
          // though reclamation could free memory; the same failing attempt
          // in a Sleepable context reaches the pressure thread.
          machine.free = 100
          machine.reclaimable = [.compress]
          let waitsBefore = machine.waits
          var anyAttempts = 0
          let immediate: Int? = allocate(in: .anyContext, machine: &machine) { _ in
            anyAttempts += 1
            return nil
          }
          #expect(immediate == nil)
          #expect(anyAttempts == 1)
          #expect(machine.waits == waitsBefore)
          var sleepableAttempts = 0
          let waited: Int? = allocate(in: .sleepable, machine: &machine) { machine in
            sleepableAttempts += 1
            return sleepableAttempts == 2 ? 7 : nil
          }
          #expect(waited == 7)
          #expect(machine.waits == waitsBefore + 1)

          // An interrupted wait fails the allocation.
          machine.whileWaiting = nil
          let interrupted: Int? = allocateWaitingForReclamation(machine: &machine) { _ in nil }
          #expect(interrupted == nil)
        }
      }
    }
  }
}

/// A request made after a step began is not answered by that step, and
/// memory freed between the caller's mark and its request counts.
@Test func reclamationTicketsNeverAnswerALaterRequest() {
  var tickets = ReclamationTickets()
  let early = tickets.request(since: tickets.mark())
  let seen = tickets.requested
  let late = tickets.request(since: tickets.mark())
  #expect(tickets.outcome(early) == nil)
  let answeredEarly = tickets.answer(through: seen, freed: false)
  #expect(answeredEarly)
  #expect(tickets.outcome(early) == .nothingToFree)
  #expect(tickets.outcome(late) == nil)

  let mark = tickets.mark()
  let answeredFreed = tickets.answer(through: seen, freed: true)
  #expect(answeredFreed)
  let afterFree = tickets.request(since: mark)
  #expect(tickets.outcome(afterFree) == .freed)
  #expect(tickets.outcome(late) == .freed)
  // An answer for requests that were never made changes nothing.
  let current = tickets.requested
  let answeredAll = tickets.answer(through: current, freed: false)
  #expect(answeredAll)
  let beyond = tickets.answer(through: current + 10, freed: false)
  #expect(!beyond)
  #expect(tickets.answered == current)
}

/// Scale: a step that does not change the level costs the same however many
/// processes exist, and a signalling pass delivers once per process.
@Test func pressureThreadStepCostDoesNotFollowProcessCount() {
  let count = 20_000
  var processes: [(koid: UInt64, band: UInt8, bytes: UInt64)] = []
  for i in 0..<count {
    processes.append((koid: UInt64(i + 1), band: UInt8(i % 6), bytes: UInt64(i % 977 + 1)))
  }
  withPressureState(processes: processes) { victims, events in
    var service = MemoryPressureService(thresholds: thresholds)
    var machine = ScriptedMachine(free: 900)
    _ = service.step(machine: &machine, victims: &victims, events: &events)
    #expect(machine.delivered.count == count)
    var previousBand: UInt8 = 0
    var ordered = true
    for entry in machine.delivered {
      let band = UInt8((entry.koid - 1) % 6)
      if band < previousBand { ordered = false }
      previousBand = band
    }
    #expect(ordered)

    machine.delivered = []
    machine.reclaimable = Array(repeating: .compress, count: 2000)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for _ in 0..<2000 {
        _ = service.step(machine: &machine, victims: &victims, events: &events)
      }
    }
    #expect(machine.delivered.isEmpty)
    #expect(machine.reclaimCalls == 2001)
    // 2000 steps among 20,000 processes: a step that walked the processes
    // would take orders of magnitude longer than this bound.
    #expect(elapsed < .seconds(2))
  }
}
