/// The kernel's memory-pressure thread (§13.10, §14.5): it signals pressure
/// levels to processes, reclaims, and is the only place jetsam runs. Sleepable
/// allocations wait on it. Decision MM-190.

import KCore

/// The level a process is told. Raw values are the wire values of LibTessera's
/// `MemoryPressureLevel` on the System channel event `memoryPressure`.
public enum MemoryPressureState: UInt8, Equatable, Sendable {
  case normal = 0
  case warning = 1
  case critical = 2
}

/// Free-memory boundaries of the pressure levels. A level is entered when
/// free memory is at or below its boundary and left only once free memory is
/// more than `relief` above it, so a system sitting on a boundary does not
/// signal every process on each step.
public struct MemoryPressureThresholds: Equatable, Sendable {
  public let warning: UInt64
  public let critical: UInt64
  public let relief: UInt64

  public init?(warning: UInt64, critical: UInt64, relief: UInt64) {
    guard critical < warning, warning <= UInt64.max - relief else { return nil }
    self.warning = warning
    self.critical = critical
    self.relief = relief
  }

  public func state(
    freeMemory: UInt64, previous: MemoryPressureState
  ) -> MemoryPressureState {
    if freeMemory <= critical { return .critical }
    if previous == .critical, freeMemory <= critical + relief { return .critical }
    if freeMemory <= warning { return .warning }
    if previous != .normal, freeMemory <= warning + relief { return .warning }
    return .normal
  }
}

/// What a thread waiting for reclamation is told.
public enum ReclamationWaitOutcome: Equatable, Sendable {
  /// Memory was freed after the caller's mark: allocate again.
  case freed
  /// The pressure thread ran for this request and had nothing to free, and
  /// free memory is above the critical threshold, so no jetsam follows.
  /// Waiting longer cannot help.
  case nothingToFree
  /// The waiting thread must stop waiting (it is being terminated).
  case interrupted
}

public struct ReclamationTicket: Equatable, Sendable {
  public let number: UInt64
  public let mark: UInt64
}

/// The counters that connect waiting allocations to the pressure thread. The
/// composition keeps one, guards it with the lock of its wait queue, and
/// implements the two machine protocols below over it. Requests are numbered;
/// the pressure thread answers all requests up to the number it read before
/// it started a step, so an answer never covers a request made after the
/// step looked for memory.
public struct ReclamationTickets: Sendable {
  public private(set) var requested: UInt64 = 0
  public private(set) var answered: UInt64 = 0
  public private(set) var freedGeneration: UInt64 = 0

  public init() {}

  /// Taken before an allocation attempt: memory freed after this point
  /// makes a retry worthwhile.
  public func mark() -> UInt64 { freedGeneration }

  /// A failed attempt asks for reclamation. The caller wakes the pressure
  /// thread after this.
  public mutating func request(since mark: UInt64) -> ReclamationTicket {
    requested &+= 1
    return ReclamationTicket(number: requested, mark: mark)
  }

  /// The pressure thread finished a step that began when `through` requests
  /// had been made. Returns whether any waiter can now have an outcome, in
  /// which case the caller wakes the waiters.
  public mutating func answer(through: UInt64, freed: Bool) -> Bool {
    var changed = false
    if freed {
      freedGeneration &+= 1
      changed = true
    }
    let covered = through <= requested ? through : requested
    if covered > answered {
      answered = covered
      changed = true
    }
    return changed
  }

  /// nil while the ticket's holder must keep waiting.
  public func outcome(_ ticket: ReclamationTicket) -> ReclamationWaitOutcome? {
    if freedGeneration != ticket.mark { return .freed }
    if answered >= ticket.number { return .nothingToFree }
    return nil
  }
}

/// What a Sleepable allocation needs from the kernel to wait (§14.5).
public protocol ReclamationWaitMachine: ~Copyable {
  /// `ReclamationTickets.mark()` under the wait-queue lock.
  mutating func reclamationMark() -> UInt64
  /// `ReclamationTickets.request(since:)` under the lock, then wake the
  /// pressure thread.
  mutating func requestReclamation(since mark: UInt64) -> ReclamationTicket
  /// Block the calling thread until `ReclamationTickets.outcome(ticket)` is
  /// not nil and return it, or return `.interrupted`.
  mutating func waitForReclamation(_ ticket: ReclamationTicket) -> ReclamationWaitOutcome
}

/// §14.5: "`Sleepable` allocations wait for reclamation." The allocator
/// entries are single attempts (MM-045); this is the wait around them. It
/// runs outside allocator ownership, so the pressure thread and other
/// threads can free memory while the caller sleeps. The attempt is repeated
/// whenever memory was freed since the attempt began, and the allocation
/// fails only when the pressure thread found nothing left to free (and is not
/// going to jetsam) or the thread is interrupted.
public func allocateWaitingForReclamation<Value: ~Copyable, Machine: ReclamationWaitMachine & ~Copyable>(
  machine: inout Machine, attempt: (inout Machine) -> Value?
) -> Value? {
  while true {
    let mark = machine.reclamationMark()
    if let value = attempt(&machine) { return value }
    let ticket = machine.requestReclamation(since: mark)
    switch machine.waitForReclamation(ticket) {
    case .freed: continue
    case .nothingToFree, .interrupted: return nil
    }
  }
}

/// One allocation in the context its caller states (§14.5). `anyContext` is
/// exactly one attempt: it never sleeps and fails when no memory is
/// immediately available. `sleepable` waits for reclamation. `attempt` takes
/// the allocator's lock, calls one allocator entry with the same flags and
/// releases the lock, so nothing is held while the caller sleeps.
public func allocate<Value: ~Copyable, Machine: ReclamationWaitMachine & ~Copyable>(
  in context: KernelAllocationContext, machine: inout Machine,
  attempt: (inout Machine) -> Value?
) -> Value? {
  switch context {
  case .anyContext: return attempt(&machine)
  case .sleepable: return allocateWaitingForReclamation(machine: &machine, attempt: attempt)
  }
}

/// What the pressure thread needs from the rest of the kernel.
public protocol MemoryPressureMachine: ~Copyable {
  /// Free physical memory in bytes, as the thresholds count it.
  mutating func freeMemory() -> UInt64
  /// One bounded reclamation step in the §13.10 order (the memory
  /// composition's `reclaimStep`). nil: backing ownership is not wired.
  mutating func reclaim() -> ReclaimMechanism?
  /// Whether the non-exhausted mechanism returned by `reclaim` actually
  /// produced backing in this step. The memory composition's legacy step only
  /// returns a mechanism after production, so the default is true. A measured
  /// pressure pass can instead name a rung whose candidates are present but
  /// pinned, sealed or revocation-blocked; that is means evidence for a later
  /// retry, never proof that memory was freed.
  mutating func reclaimProduced(_ mechanism: ReclaimMechanism) -> Bool
  /// Send the System channel event `memoryPressure` with this level to the
  /// process (§13.10 rule 2). false when the event could not be queued.
  mutating func deliver(_ state: MemoryPressureState, to koid: UInt64) -> Bool
  /// Terminate the process and return once its memory has been released, so
  /// the next reading of `freeMemory` includes it. false: the process had
  /// already exited for another reason.
  mutating func terminate(_ victim: PressureCandidate) -> Bool
  /// `ReclamationTickets.requested` under the wait-queue lock.
  mutating func reclamationRequests() -> UInt64
  /// `ReclamationTickets.answer(through:freed:)` under the lock; wake every
  /// waiter when it returns true.
  mutating func answerReclamation(through: UInt64, freed: Bool)
  /// Block the pressure thread until free memory crosses a threshold
  /// boundary, a reclamation request arrives, a jetsam event is
  /// acknowledged, or the composition's period for a new reading elapses.
  mutating func park()
  /// §13.10 rule 5: only system-critical processes are left. Panics with
  /// the diagnostic; does not return.
  mutating func panicMisconfigured() -> Never
}

extension MemoryPressureMachine {
  /// Legacy reclamation ports report a non-exhausted mechanism only after
  /// that mechanism produced backing. Compositions with richer measured-pass
  /// evidence override this with the pass's exact production count.
  public mutating func reclaimProduced(_ mechanism: ReclaimMechanism) -> Bool { true }
}

/// What one step of the pressure thread did besides signalling.
public enum MemoryPressureWork: Equatable, Sendable {
  /// No pressure and no waiting allocation.
  case none
  case reclaimed(ReclaimMechanism)
  /// The named rung still has memory it can reclaim, but every candidate the
  /// bounded pass could select was pinned, sealed or revocation-blocked. No
  /// backing was produced: this is neither reclamation exhaustion nor freed
  /// memory. The thread may park because its parking contract includes the
  /// composition's period for a new reading; the next pass retries the rung
  /// rather than escalating past memory that still exists.
  case reclamationRetry(ReclaimMechanism)
  /// Jetsam terminated a process and recorded the event.
  case terminated(koid: UInt64, serial: UInt64)
  /// The selected victim had already exited; its memory is free.
  case victimAlreadyGone(UInt64)
  /// Reclamation has nothing left and free memory is above the critical
  /// threshold: no jetsam.
  case nothingToFree
  /// Backing ownership is not wired; never treated as exhaustion.
  case reclamationUnavailable
  /// Jetsam is due but the event ledger is full: no process is terminated
  /// until the reader acknowledges events.
  case eventLedgerFull(UInt64)
  /// §13.10 rule 5. The thread body panics on this.
  case misconfigured
}

public struct MemoryPressureStepReport: Equatable, Sendable {
  /// The level after this step.
  public let state: MemoryPressureState
  /// The signalling pass of this step, if one ran.
  public let signal: PressureSignalReport?
  public let work: MemoryPressureWork

  /// Whether the step freed memory or may have (a victim that was already
  /// gone has freed its memory too).
  public var freed: Bool {
    switch work {
    case .reclaimed, .terminated, .victimAlreadyGone: return true
    case .none, .reclamationRetry, .nothingToFree, .reclamationUnavailable, .eventLedgerFull,
      .misconfigured:
      return false
    }
  }

  /// Whether the thread has nothing to do until it is woken.
  public var rests: Bool { !freed }
}

/// The state of the pressure thread. One exists per kernel; `run` is the
/// thread's body and `step` one bounded iteration of it.
public struct MemoryPressureService: ~Copyable {
  public let thresholds: MemoryPressureThresholds
  /// The level processes were last told (or are being told).
  public private(set) var state: MemoryPressureState = .normal
  /// A signalling pass stopped at a process that could not take the event;
  /// the pass is repeated from the lowest band on the next step.
  public private(set) var signalIncomplete = false
  /// Reclamation requests answered so far.
  public private(set) var answeredRequests: UInt64 = 0

  public init(thresholds: MemoryPressureThresholds) {
    self.thresholds = thresholds
  }

  /// One iteration: read free memory, signal a changed level lowest band
  /// first, then do at most one reclamation step or one jetsam termination,
  /// and answer the allocations that were waiting when the step began.
  ///
  /// Reclamation runs whenever the level is not normal or an allocation is
  /// waiting. Jetsam runs only when reclamation is exhausted and free memory
  /// is at or below the critical threshold. The cost of a step that does not
  /// signal is independent of the number of processes.
  public mutating func step<Machine: MemoryPressureMachine & ~Copyable>(
    machine: inout Machine,
    victims: inout PressureVictimIndex,
    events: inout JetsamEventLedger
  ) -> MemoryPressureStepReport {
    let requests = machine.reclamationRequests()
    let free = machine.freeMemory()
    let level = thresholds.state(freeMemory: free, previous: state)

    var signal: PressureSignalReport? = nil
    if level != state || signalIncomplete {
      state = level
      var firstFailure: UInt64 = 0
      let presented = victims.visitPressureOrder { candidate in
        if machine.deliver(level, to: candidate.koid) { return true }
        firstFailure = candidate.koid
        return false
      }
      let report = PressureSignalReport(presented: presented, firstFailure: firstFailure)
      signalIncomplete = !report.completed
      signal = report
    }

    let waiting = requests > answeredRequests
    var work = MemoryPressureWork.none
    if level != .normal || waiting {
      if let mechanism = machine.reclaim() {
        if mechanism != .exhausted {
          work = machine.reclaimProduced(mechanism)
            ? .reclaimed(mechanism) : .reclamationRetry(mechanism)
        } else if free > thresholds.critical {
          work = .nothingToFree
        } else {
          let outcome = criticalPressureAction(
            freeMemory: free, criticalThreshold: thresholds.critical,
            victims: &victims, events: &events
          ) { victim in machine.terminate(victim) }
          switch outcome {
          case .aboveCritical: work = .nothingToFree
          case .terminated(let koid, let serial): work = .terminated(koid: koid, serial: serial)
          case .terminationDidNotApply(let koid): work = .victimAlreadyGone(koid)
          case .eventRecordingFailed(let koid): work = .eventLedgerFull(koid)
          case .panicMisconfigured: work = .misconfigured
          }
        }
      } else {
        work = .reclamationUnavailable
      }
    }

    let report = MemoryPressureStepReport(state: level, signal: signal, work: work)
    // A blocked rung has no terminal answer for its waiters: calling it
    // freed would retry against memory that was never produced, while
    // answering nothing-to-free would fail a Sleepable allocation even
    // though reclaimable memory still exists. The ticket remains open and a
    // later periodic or state-change wake retries the rung. Every other
    // step outcome is terminal evidence for the requests that began before
    // it, exactly as the ticket protocol requires.
    var blockedRetry = false
    if case .reclamationRetry = work { blockedRetry = true }
    if (waiting && !blockedRetry) || report.freed {
      machine.answerReclamation(through: requests, freed: report.freed)
      if requests > answeredRequests { answeredRequests = requests }
    }
    return report
  }

  /// The body of the pressure thread (§14.5: "jetsam … runs in its own
  /// kernel thread"). It never returns. Each iteration is one bounded step;
  /// the thread parks when a step had nothing to free.
  public mutating func run<Machine: MemoryPressureMachine & ~Copyable>(
    machine: inout Machine,
    victims: inout PressureVictimIndex,
    events: inout JetsamEventLedger
  ) -> Never {
    while true {
      let report = step(machine: &machine, victims: &victims, events: &events)
      if report.work == .misconfigured { machine.panicMisconfigured() }
      if report.rests { machine.park() }
    }
  }
}
