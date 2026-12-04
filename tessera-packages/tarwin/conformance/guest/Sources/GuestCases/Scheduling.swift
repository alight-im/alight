import GuestSuite
import TarwinSched

// On-target cases of the §34.1 Scheduling suite that the kernel's scheduler
// package can answer on a machine with no threads of its own: each drives a
// processor's run queue (`SchedulerHeart`) through a clock the case advances,
// with a machine boundary that records every frame save, restore, idle entry
// and accounting edge the scheduler asks for. What is observed is what the
// scheduler decided: who ran, for how long, in which class and on whose
// account.
//
// The §12.9 critical-section bound is measured on the machine's own clock in
// `PreemptionBound.swift`. The §12.11 latency targets are measurements of a
// running kernel on reference devices and have no case here.

private let millisecond: UInt64 = 1_000_000
private let second: UInt64 = 1_000_000_000

/// The architecture boundary of one simulated processor. It keeps the
/// invariants a real one relies on, so a scheduler that saved a frame twice,
/// restored over a live frame or switched while kernel floating-point state
/// was live is caught by the machine rather than by a later symptom.
struct RecordingMachine: SchedulerMachine {
  var live: UInt64 = 0
  var consistent = true
  var switches = 0
  var idleEntries = 0
  var accountedExecuting: UInt64 = 0
  var accountedCharging: UInt64 = 0
  var floatingDepth = 0
  var floatingOrdered = true
  var floatingOwner: UInt64 = 0
  var savedWhileFloating = false

  mutating func save(thread: UInt64) {
    if live != thread { consistent = false }
    if floatingDepth != 0 { savedWhileFloating = true }
    live = 0
  }
  mutating func restore(thread: UInt64) {
    if live != 0 { consistent = false }
    live = thread
    switches &+= 1
  }
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    if depth != floatingDepth { floatingOrdered = false }
    if floatingDepth == 0 { floatingOwner = thread } else if floatingOwner != thread {
      floatingOrdered = false
    }
    floatingDepth &+= 1
  }
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    if depth != floatingDepth &- 1 || thread != floatingOwner { floatingOrdered = false }
    floatingDepth &-= 1
  }
  mutating func enterIdle() {
    if live != 0 { consistent = false }
    idleEntries &+= 1
  }
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    if accountedExecuting != executing || accountedCharging != charging { consistent = false }
    accountedExecuting = 0
    accountedCharging = 0
  }
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    if accountedExecuting != 0 { consistent = false }
    accountedExecuting = executing
    accountedCharging = charging
  }
}

private typealias Heart = SchedulerHeart<RecordingMachine>

/// What a run of the clock saw of each thread: the longest stretch it stayed
/// off the processor, its longest single stretch on it, and how long it ran
/// in the deadline class.
private struct RunLog {
  var lastOff = InlineArray<8, UInt64>(repeating: 0)
  var longestWait = InlineArray<8, UInt64>(repeating: 0)
  var longestRun = InlineArray<8, UInt64>(repeating: 0)
  var currentRun = InlineArray<8, UInt64>(repeating: 0)
  var deadlineClassTime = InlineArray<8, UInt64>(repeating: 0)
  var longestDeadlineStretch = InlineArray<8, UInt64>(repeating: 0)
  var deadlineStretch = InlineArray<8, UInt64>(repeating: 0)
  var idle: UInt64 = 0

  init(start: UInt64) {
    var index = 0
    while index < 8 {
      lastOff[index] = start
      index &+= 1
    }
  }

  mutating func ran(_ thread: UInt64, deadlineClass: Bool, from: UInt64, to: UInt64) {
    let span = to &- from
    if thread == 0 || thread >= 8 {
      idle &+= span
    }
    var index = 1
    while index < 8 {
      if UInt64(index) == thread {
        let waited = from &- lastOff[index]
        if waited > longestWait[index] { longestWait[index] = waited }
        lastOff[index] = to
        currentRun[index] &+= span
        if currentRun[index] > longestRun[index] { longestRun[index] = currentRun[index] }
        if deadlineClass {
          deadlineClassTime[index] &+= span
          deadlineStretch[index] &+= span
          if deadlineStretch[index] > longestDeadlineStretch[index] {
            longestDeadlineStretch[index] = deadlineStretch[index]
          }
        } else {
          deadlineStretch[index] = 0
        }
      } else {
        currentRun[index] = 0
        deadlineStretch[index] = 0
      }
      index &+= 1
    }
  }
}

/// Advances the clock to `end`, dispatching at every instant the run queue
/// names as the next one it needs the processor's one-shot timer for, as the
/// kernel's timer interrupt does. With nothing to wait for the clock goes
/// straight to `end`.
private func advance(_ heart: inout Heart, from start: UInt64, to end: UInt64, _ log: inout RunLog)
  -> UInt64
{
  var now = start
  while now < end {
    let running = heart.running
    let deadlineClass = heart.runningEffectiveClass(now: now) == SchedClass.deadline
    var next = end
    if let event = heart.nextSliceEnd(now: now), event < next {
      // An event already due still takes one clock unit to deliver.
      next = event > now ? event : now &+ 1
    }
    log.ran(running, deadlineClass: deadlineClass, from: now, to: next)
    now = next
    heart.dispatch(now: now)
  }
  return now
}

private func service(_ heart: inout Heart, _ thread: UInt64, _ now: UInt64) -> UInt64 {
  heart.serviceTime(thread, now: now) ?? 0
}

private func spread(_ a: UInt64, _ b: UInt64) -> UInt64 { a > b ? a &- b : b &- a }

private func isSwitch(_ transition: SchedulerSwitch?, to thread: UInt64) -> Bool {
  switch transition {
  case .switched(_, let to): return to == thread
  case .leftIdle(let to): return to == thread
  default: return false
  }
}

// MARK: sched.fairness

private func fairness(_ checks: inout Observations, _ figures: inout Figures) {
  let start = millisecond
  // Equal threads of one class share the processor equally.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    var log = RunLog(start: start)
    var thread: UInt64 = 1
    while thread <= 4 {
      checks.expect(
        heart.create(id: thread, qos: SchedClass.normal), "a thread joins the run queue")
      checks.expect(heart.wake(thread, now: start) != nil, "a created thread wakes")
      thread &+= 1
    }
    let end = advance(&heart, from: start, to: start &+ 4 &* second, &log)
    var least = UInt64.max
    var most: UInt64 = 0
    var total: UInt64 = 0
    thread = 1
    while thread <= 4 {
      let ran = service(&heart, thread, end)
      if ran < least { least = ran }
      if ran > most { most = ran }
      total &+= ran
      thread &+= 1
    }
    figures.note("equal-threads least-service-ns", least)
    figures.note("equal-threads most-service-ns", most)
    checks.expect(least > 0, "every equal thread ran")
    // No thread is ever more than the largest slice a thread can request
    // ahead of another (§12.2.2: slices are 1 to 20 ms).
    checks.expect(most &- least <= 20 &* millisecond, "equal threads received equal service")
    checks.expect(total == end &- start, "the processor was never idle with runnable threads")
    checks.expect(log.idle == 0, "no idle time was observed with runnable threads")
    checks.expect(heart.machine.consistent, "every switch saved and restored one frame")
  }
  // A thread's relative priority sets its weight: more priority, more
  // service, and every thread still runs.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    var log = RunLog(start: start)
    checks.expect(
      heart.create(id: 1, qos: SchedClass.normal, priority: -8)
        && heart.create(id: 2, qos: SchedClass.normal, priority: 0)
        && heart.create(id: 3, qos: SchedClass.normal, priority: 8),
      "threads of three relative priorities join the run queue")
    _ = heart.wake(1, now: start)
    _ = heart.wake(2, now: start)
    _ = heart.wake(3, now: start)
    let end = advance(&heart, from: start, to: start &+ 4 &* second, &log)
    let low = service(&heart, 1, end)
    let middle = service(&heart, 2, end)
    let high = service(&heart, 3, end)
    figures.note("priority-minus-8 service-ns", low)
    figures.note("priority-0 service-ns", middle)
    figures.note("priority-plus-8 service-ns", high)
    checks.expect(low > 0, "the lowest-priority thread still ran")
    checks.expect(middle > low, "priority 0 received more service than priority -8")
    checks.expect(high > middle, "priority +8 received more service than priority 0")
    checks.expect(low &+ middle &+ high == end &- start, "weighted service accounts for all time")
    // Priorities outside −16…+15 are not priorities.
    checks.expect(
      !heart.create(id: 4, qos: SchedClass.normal, priority: 16)
        && !heart.create(id: 4, qos: SchedClass.normal, priority: -17),
      "a relative priority outside the range is refused")
  }
  // The requested slice sets a thread's virtual deadline, not its share: of
  // two eligible threads the one asking for less at a time goes first, and
  // over time each still receives half.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    var log = RunLog(start: start)
    checks.expect(
      heart.create(id: 1, qos: SchedClass.normal, slice: millisecond)
        && heart.create(id: 2, qos: SchedClass.normal, slice: 20 &* millisecond),
      "threads requesting the shortest and longest slices join the run queue")
    checks.expect(
      !heart.create(id: 3, qos: SchedClass.normal, slice: millisecond &- 1)
        && !heart.create(id: 3, qos: SchedClass.normal, slice: 20 &* millisecond &+ 1),
      "a slice outside the range is refused")
    checks.expect(isSwitch(heart.wake(2, now: start), to: 2), "the long-slice thread runs alone")
    checks.expect(
      isSwitch(heart.wake(1, now: start), to: 1),
      "a peer with the shorter slice has the earlier virtual deadline and runs first")
    let end = advance(&heart, from: start, to: start &+ 4 &* second, &log)
    let short = service(&heart, 1, end)
    let long = service(&heart, 2, end)
    figures.note("slice-1ms service-ns", short)
    figures.note("slice-20ms service-ns", long)
    checks.expect(spread(short, long) <= 20 &* millisecond, "the slice did not change the share")
    checks.expect(short &+ long == end &- start, "sliced service accounts for all time")
  }
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    checks.expect(
      heart.create(id: 1, qos: SchedClass.normal, slice: millisecond)
        && heart.create(id: 2, qos: SchedClass.normal, slice: 20 &* millisecond)
        && isSwitch(heart.wake(1, now: start), to: 1),
      "the short-slice thread runs alone")
    checks.expect(
      heart.wake(2, now: start) == .unchanged(thread: 1),
      "a peer with the longer slice does not take the processor from it")
  }
  checks.completeSegment(0)
}

// MARK: sched.precedence-starvation

private func precedence(_ checks: inout Observations, _ figures: inout Figures) {
  let start = millisecond
  var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
  var log = RunLog(start: start)
  // 1 interactive, 2 default, 3 utility, 4 background: all always runnable.
  checks.expect(
    heart.create(id: 1, qos: SchedClass.interactive)
      && heart.create(id: 2, qos: SchedClass.normal)
      && heart.create(id: 3, qos: SchedClass.utility)
      && heart.create(id: 4, qos: SchedClass.background),
    "one thread of each of four classes joins the run queue")
  // Woken lowest class first: each wake of a higher class takes the
  // processor from the lower one at once.
  checks.expect(isSwitch(heart.wake(4, now: start), to: 4), "the background thread runs alone")
  checks.expect(isSwitch(heart.wake(3, now: start), to: 3), "utility takes over from background")
  checks.expect(isSwitch(heart.wake(2, now: start), to: 2), "default takes over from utility")
  checks.expect(
    isSwitch(heart.wake(1, now: start), to: 1), "user-interactive takes over from default")
  let end = advance(&heart, from: start, to: start &+ 10 &* second, &log)
  let interactive = service(&heart, 1, end)
  let normal = service(&heart, 2, end)
  let utility = service(&heart, 3, end)
  let background = service(&heart, 4, end)
  figures.note("user-interactive service-ns", interactive)
  figures.note("default service-ns", normal)
  figures.note("utility service-ns", utility)
  figures.note("background service-ns", background)
  figures.note("default longest-wait-ns", log.longestWait[2])
  figures.note("utility longest-wait-ns", log.longestWait[3])
  figures.note("background longest-wait-ns", log.longestWait[4])
  figures.note("default longest-run-ns", log.longestRun[2])
  figures.note("utility longest-run-ns", log.longestRun[3])
  figures.note("background longest-run-ns", log.longestRun[4])
  checks.expect(
    interactive > normal && normal > utility && utility > background,
    "service followed class precedence")
  checks.expect(normal > 0 && utility > 0 && background > 0, "no class was starved outright")
  // §12.2.1: a lower-class thread waiting longer than its bound receives one
  // quantum. The bound is exceeded by at most the quanta of the threads
  // dispatched ahead of it at that instant.
  let quantum = 20 &* millisecond
  checks.expect(
    log.longestWait[2] > 0 && log.longestWait[2] <= 100 &* millisecond &+ 3 &* quantum,
    "default never waited past its 100 ms starvation bound")
  checks.expect(
    log.longestWait[3] > 100 &* millisecond && log.longestWait[3] <= 250 &* millisecond &+ 3 &* quantum,
    "utility never waited past its 250 ms starvation bound")
  checks.expect(
    log.longestWait[4] > 250 &* millisecond && log.longestWait[4] <= second &+ 3 &* quantum,
    "background never waited past its 1 s starvation bound")
  checks.expect(
    log.longestRun[2] <= quantum && log.longestRun[3] <= quantum && log.longestRun[4] <= quantum,
    "a starved thread received one quantum, not the processor")
  // With the higher classes asleep the next class down has the processor.
  checks.expect(heart.block(1, now: end) != nil, "the user-interactive thread blocks")
  checks.expect(heart.running == 2, "default runs once user-interactive sleeps")
  checks.expect(heart.block(2, now: end) != nil && heart.running == 3, "utility runs after default")
  checks.expect(
    heart.block(3, now: end) != nil && heart.running == 4, "background runs after utility")
  checks.expect(heart.block(4, now: end) == .enteredIdle(from: 4), "the processor idles last")
  checks.expect(heart.machine.consistent, "every switch saved and restored one frame")
  checks.completeSegment(0)
}

// MARK: sched.deadline-admission-budget

private func deadlines(_ checks: inout Observations, _ figures: inout Figures) {
  let start = millisecond
  let budget = 3 &* millisecond
  let period = 10 &* millisecond
  func admit(_ heart: inout Heart, _ id: UInt64, budget: UInt64, entitled: Bool = true,
    jobLimit: UInt64 = 1_000_000_000
  ) -> Bool {
    heart.createDeadline(
      id: id, budget: budget, period: period, deadline: period, jobUsedPpb: 0,
      jobLimitPpb: jobLimit, entitled: entitled)
  }
  // Admission: three reservations of 30% are exactly the 90% a cluster
  // admits; anything more is refused and changes nothing.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    checks.expect(
      !admit(&heart, 1, budget: budget, entitled: false),
      "a reservation without the realtime entitlement is refused")
    checks.expect(
      !admit(&heart, 1, budget: budget, jobLimit: 200_000_000),
      "a reservation above the job's cap is refused")
    checks.expect(
      admit(&heart, 1, budget: budget) && admit(&heart, 2, budget: budget)
        && admit(&heart, 3, budget: budget),
      "reservations totalling 90% of the cluster are admitted")
    checks.expect(!admit(&heart, 4, budget: 1), "one nanosecond more is refused")
    checks.expect(heart.residence(of: 4) == .absent, "a refused reservation left no thread")
    checks.expect(heart.remove(3, now: start) != nil, "an admitted thread is removed")
    checks.expect(admit(&heart, 4, budget: budget), "its reservation is available again")
    checks.expect(!admit(&heart, 5, budget: 1), "and is again the last one")
  }
  // Execution: a deadline thread runs ahead of every QoS class for its
  // budget each period, then as user-interactive until the next period.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    var log = RunLog(start: start)
    checks.expect(
      admit(&heart, 1, budget: budget) && heart.create(id: 2, qos: SchedClass.interactive),
      "a deadline thread and a user-interactive thread join the run queue")
    checks.expect(isSwitch(heart.wake(2, now: start), to: 2), "the user-interactive thread runs")
    checks.expect(
      isSwitch(heart.wake(1, now: start), to: 1), "the deadline thread takes the processor")
    checks.expect(
      heart.runningEffectiveClass(now: start) == SchedClass.deadline,
      "it runs in the deadline class")
    let span = second
    let end = advance(&heart, from: start, to: start &+ span, &log)
    let periods = span / period
    figures.note("deadline-class time-ns", log.deadlineClassTime[1])
    figures.note("deadline-class longest-stretch-ns", log.longestDeadlineStretch[1])
    figures.note("deadline-thread service-ns", service(&heart, 1, end))
    figures.note("user-interactive service-ns", service(&heart, 2, end))
    checks.expect(
      log.longestDeadlineStretch[1] <= budget,
      "no more than the budget was consumed in the deadline class at a time")
    checks.expect(
      log.deadlineClassTime[1] <= (periods &+ 1) &* budget,
      "deadline-class time never exceeded one budget per period")
    checks.expect(
      log.deadlineClassTime[1] >= (periods &- 1) &* budget,
      "the budget was delivered in every period")
    checks.expect(
      service(&heart, 1, end) > log.deadlineClassTime[1],
      "after its budget the thread kept running in a QoS class")
    checks.expect(
      service(&heart, 2, end) > 0, "the user-interactive thread shared the rest of each period")
    checks.expect(
      service(&heart, 1, end) &+ service(&heart, 2, end) == span, "all time was accounted")
  }
  // Earliest deadline first among admitted threads.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    let admitted =
      heart.createDeadline(
        id: 1, budget: millisecond, period: 20 &* millisecond, deadline: 16 &* millisecond,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
      && heart.createDeadline(
        id: 2, budget: millisecond, period: 20 &* millisecond, deadline: 4 &* millisecond,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
    checks.expect(admitted, "two deadline threads with different relative deadlines are admitted")
    _ = heart.wake(1, now: start)
    checks.expect(
      isSwitch(heart.wake(2, now: start), to: 2), "the earlier deadline takes the processor")
    checks.expect(
      heart.blockRunning(now: start &+ millisecond / 2) != nil && heart.running == 1,
      "the later deadline runs when the earlier one blocks")
  }
  checks.completeSegment(0)
}

// MARK: sched.inheritance-donation

private func donation(_ checks: inout Observations, _ figures: inout Figures) {
  let start = millisecond
  // §12.5: a synchronous call runs the server on the caller's scheduling
  // context until it replies.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    // 1 background server, 2 user-interactive client, 3 default bystander.
    checks.expect(
      heart.create(id: 1, qos: SchedClass.background)
        && heart.create(id: 2, qos: SchedClass.interactive)
        && heart.create(id: 3, qos: SchedClass.normal),
      "a server, a client and a bystander join the run queue")
    checks.expect(isSwitch(heart.wake(1, now: start), to: 1), "the server runs")
    guard let parked = heart.waitForService(77, now: start) else {
      checks.fail("the server waits for a call")
      return
    }
    checks.expect(parked.transition == .enteredIdle(from: 1), "the waiting server left the processor")
    _ = heart.wake(3, now: start)
    checks.expect(isSwitch(heart.wake(2, now: start), to: 2), "the client runs ahead of the bystander")
    var now = start &+ millisecond
    heart.dispatch(now: now)
    let clientBefore = service(&heart, 2, now)
    let serverBefore = service(&heart, 1, now)
    var delivered = false
    guard let loan = heart.call(77, waiting: parked.receiver, now: now, deliver: {
      delivered = true
      return true
    }) else {
      checks.fail("the client calls the waiting server")
      return
    }
    checks.expect(delivered, "the call was delivered")
    checks.expect(heart.running == 1, "the server runs directly on the call")
    checks.expect(heart.machine.live == 1, "the server's frame is the live one")
    checks.expect(
      heart.machine.accountedExecuting == 1 && heart.machine.accountedCharging == 2,
      "the server executes on the client's account")
    checks.expect(
      heart.runningEffectiveClass(now: now) == SchedClass.interactive,
      "the server runs at the client's class")
    // A default-class bystander cannot take the processor from a background
    // server that is serving a user-interactive client.
    now &+= 2 &* millisecond
    heart.dispatch(now: now)
    checks.expect(heart.running == 1, "the bystander did not preempt the donated server")
    let clientDuring = service(&heart, 2, now)
    let serverDuring = service(&heart, 1, now)
    figures.note("client charged-during-call-ns", clientDuring &- clientBefore)
    figures.note("server charged-during-call-ns", serverDuring &- serverBefore)
    checks.expect(clientDuring &- clientBefore == 2 &* millisecond, "the call was charged to the client")
    checks.expect(serverDuring == serverBefore, "the call was not charged to the server")
    var replied = false
    checks.expect(
      heart.reply(loan, now: now, deliver: {
        replied = true
        return true
      }), "the server replies")
    checks.expect(replied && heart.running == 2, "the reply returned the processor to the client")
    checks.expect(
      heart.machine.accountedExecuting == 2 && heart.machine.accountedCharging == 2,
      "the client is on its own account again")
    checks.expect(
      !heart.reply(loan, now: now, deliver: { true }), "a loan cannot be replied to twice")
    checks.expect(heart.machine.consistent, "every switch saved and restored one frame")
  }
  // §12.2.3: a waiter raises the work it waits on to its own class until the
  // wait ends, through each kind of wait and across a chain of them.
  do {
    let slots = 8
    let edges = UnsafeMutableBufferPointer<WaitPropagationSlot>.allocate(capacity: slots)
    edges.initialize(repeating: WaitPropagationSlot())
    let waiters = UnsafeMutableBufferPointer<Int>.allocate(capacity: slots)
    waiters.initialize(repeating: -1)
    let owners = UnsafeMutableBufferPointer<Int>.allocate(capacity: slots)
    owners.initialize(repeating: -1)
    defer {
      edges.deinitialize()
      edges.deallocate()
      waiters.deallocate()
      owners.deallocate()
    }
    var graph = WaitPropagation(storage: edges, waiterIndex: waiters, ownerIndex: owners)
    var raisedAll = true
    var endedAll = true
    var kind = 0
    while kind < 4 {
      let channel: WaitPropagationChannel =
        kind == 0 ? .ipc : kind == 1 ? .mutex : kind == 2 ? .waitOnAddress : .portCompletion
      let raised = graph.begin(
        channel, waiter: 10, owner: 20, waiterClass: SchedClass.interactive,
        ownerClass: SchedClass.utility)
      if raised != SchedClass.interactive
        || graph.propagatedClass(for: 20, baseClass: SchedClass.utility) != SchedClass.interactive
      {
        raisedAll = false
      }
      if !graph.end(channel, waiter: 10, owner: 20)
        || graph.propagatedClass(for: 20, baseClass: SchedClass.utility) != SchedClass.utility
      {
        endedAll = false
      }
      kind &+= 1
    }
    checks.expect(
      raisedAll, "IPC, mutex, wait-on-address and port-completion waits each raise the owner")
    checks.expect(endedAll, "each raise ends with its wait")
    let unchanged = graph.begin(
      .mutex, waiter: 30, owner: 40, waiterClass: SchedClass.utility,
      ownerClass: SchedClass.interactive)
    checks.expect(
      unchanged == SchedClass.interactive && graph.end(.mutex, waiter: 30, owner: 40),
      "a lower-class waiter never lowers the owner")
    _ = graph.begin(
      .ipc, waiter: 1, owner: 2, waiterClass: SchedClass.interactive, ownerClass: SchedClass.normal)
    let chained = graph.begin(
      .mutex, waiter: 2, owner: 3, waiterClass: SchedClass.normal, ownerClass: SchedClass.background)
    checks.expect(
      chained == SchedClass.interactive, "the raise reaches the owner at the end of a chain")
    checks.expect(
      graph.end(.ipc, waiter: 1, owner: 2)
        && graph.propagatedClass(for: 3, baseClass: SchedClass.background) == SchedClass.normal,
      "ending the first wait leaves only the direct waiter's class")
    checks.expect(graph.end(.mutex, waiter: 2, owner: 3), "the chain is released")
  }
  // The run queue acts on a propagated class at once and drops it at once.
  do {
    var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
    checks.expect(
      heart.create(id: 1, qos: SchedClass.background) && heart.create(id: 2, qos: SchedClass.normal),
      "a background owner and a default thread join the run queue")
    _ = heart.wake(1, now: start)
    checks.expect(isSwitch(heart.wake(2, now: start), to: 2), "the default thread runs")
    checks.expect(
      heart.propagateQoS(1, to: SchedClass.interactive, now: start) && heart.running == 1,
      "the raised owner takes the processor")
    checks.expect(
      heart.propagateQoS(1, to: nil, now: start) && heart.running == 2,
      "the owner yields it when the wait ends")
  }
  checks.completeSegment(0)
}

// MARK: sched.work-interval

private func workIntervals(_ checks: inout Observations, _ figures: inout Figures) {
  let members = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  members.initialize(repeating: 0)
  defer { members.deallocate() }
  guard var interval = WorkInterval(owner: 1, referenceCapacity: 100, members: members) else {
    checks.fail("a work interval is created")
    return
  }
  checks.expect(interval.join(2, by: 1), "the owner adds a member")
  checks.expect(!interval.join(2, by: 1), "a member joins once")
  checks.expect(!interval.join(3, by: 99), "only the owner adds members")
  checks.expect(interval.join(3, by: 1) && !interval.join(4, by: 1), "membership is bounded")
  checks.expect(interval.begin(by: 99, start: 1000, deadline: 2000) == nil, "only the owner starts an interval")
  checks.expect(
    interval.begin(by: 1, start: 1000, deadline: 1000) == nil, "a deadline must follow its start")
  guard let first = interval.begin(by: 1, start: 1000, deadline: 2000) else {
    checks.fail("the owner starts an interval")
    return
  }
  checks.expect(
    interval.begin(by: 1, start: 1500, deadline: 2500) == nil,
    "an interval cannot start while one is active")
  checks.expect(!interval.boostNeeded(2, now: 1999), "with no history nothing is boosted")
  checks.expect(
    !interval.charge(99, epoch: first, from: 1000, to: 1100, capacity: 100),
    "work by a non-member is not the interval's")
  checks.expect(
    !interval.charge(2, epoch: first &+ 1, from: 1000, to: 1100, capacity: 100),
    "work is charged to the active interval only")
  checks.expect(
    interval.charge(2, epoch: first, from: 1000, to: 1100, capacity: 100), "a member's work is charged")
  checks.expect(!interval.complete(by: 99, epoch: first, now: 1100), "only the owner completes")
  checks.expect(interval.complete(by: 1, epoch: first, now: 1100), "the owner marks completion")
  checks.expect(!interval.complete(by: 1, epoch: first, now: 1100), "an interval completes once")
  // The history is now one interval of 100 units of work. The next interval
  // is boosted only when the time left no longer covers that work.
  guard let second = interval.begin(by: 1, start: 2000, deadline: 3000) else {
    checks.fail("the owner starts the next interval")
    return
  }
  checks.expect(second != first, "each interval has its own epoch")
  var boostAt: UInt64 = 0
  var now: UInt64 = 2000
  while now <= 3000 {
    if interval.boostNeeded(2, now: now) {
      boostAt = now
      break
    }
    now &+= 1
  }
  figures.note("boost-began-at", boostAt)
  checks.expect(!interval.boostNeeded(2, now: 2000), "an interval with ample time is not boosted")
  checks.expect(
    boostAt > 2000 && boostAt <= 2900,
    "the group is boosted no later than when the remaining time equals the remaining work")
  checks.expect(interval.boostNeeded(2, now: 2999), "the boost holds up to the deadline")
  checks.expect(interval.boostNeeded(2, now: 3100), "a missed interval stays boosted")
  checks.expect(!interval.boostNeeded(99, now: 2999), "a non-member is never boosted")
  checks.expect(
    interval.charge(2, epoch: second, from: 2000, to: 2100, capacity: 100)
      && !interval.boostNeeded(2, now: 2999),
    "the boost ends once the expected work is done")
  checks.expect(interval.complete(by: 1, epoch: second, now: 2100), "the second interval completes")
  checks.expect(interval.leave(3) && !interval.leave(3), "a member leaves once")
  // The run queue acts on a boost at once.
  var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
  let start = millisecond
  checks.expect(
    heart.create(id: 2, qos: SchedClass.background) && heart.create(id: 5, qos: SchedClass.utility),
    "a member thread and a higher-class bystander join the run queue")
  _ = heart.wake(2, now: start)
  checks.expect(isSwitch(heart.wake(5, now: start), to: 5), "the bystander runs")
  checks.expect(
    heart.propagateWorkIntervalBoost(2, enabled: true, now: start) && heart.running == 2,
    "the boosted member takes the processor")
  checks.expect(
    heart.propagateWorkIntervalBoost(2, enabled: false, now: start) && heart.running == 5,
    "the member yields it when the boost ends")
  checks.completeSegment(0)
}

// MARK: sched.heterogeneous-placement

private func offer(
  online: Bool = true, features: UInt64 = 0b1111, capacity: UInt32 = 1000, energy: UInt32 = 100,
  load: UInt32 = 0, efficiency: Bool = false, idle: Bool = false, thermalHeadroom: Bool = true
) -> CpuOffer {
  CpuOffer(
    online: online, features: features, capacity: capacity, energy: energy, load: load,
    efficiency: efficiency, idle: idle, thermalHeadroom: thermalHeadroom, runningSiblingJob: 0,
    isolatedSiblings: false)
}

private func placement(_ checks: inout Observations, _ figures: inout Figures) {
  // A machine of two performance cores (0, 1) and two efficiency cores
  // (2, 3); core 1 lacks an optional ISA feature.
  let cores = UnsafeMutableBufferPointer<CpuOffer>.allocate(capacity: 4)
  defer { cores.deallocate() }
  func machine(performanceIdle: Bool, headroom: Bool) {
    cores.initialize(repeating: offer())
    cores[0] = offer(capacity: 1000, energy: 400, idle: performanceIdle, thermalHeadroom: headroom)
    cores[1] = offer(
      features: 0b0111, capacity: 1000, energy: 300, idle: performanceIdle,
      thermalHeadroom: headroom)
    cores[2] = offer(capacity: 400, energy: 100, efficiency: true)
    cores[3] = offer(capacity: 400, energy: 120, load: 5, efficiency: true)
  }
  func place(_ qos: UInt8, demand: UInt32, required: UInt64 = 0) -> Int? {
    selectWakeCPU(
      UnsafeBufferPointer(cores), required: required, job: 1, qos: qos, demand: demand,
      haveEfficiency: true)
  }
  func isEfficiency(_ cpu: Int?) -> Bool { cpu == 2 || cpu == 3 }

  machine(performanceIdle: false, headroom: true)
  var qos = SchedClass.background
  var heavy = InlineArray<8, Int>(repeating: -1)
  while qos <= SchedClass.deadline {
    heavy[Int(qos)] = place(qos, demand: 800) ?? -1
    qos &+= 1
  }
  checks.expect(
    isEfficiency(place(SchedClass.background, demand: 100))
      && isEfficiency(heavy[Int(SchedClass.background)]),
    "background work runs only on efficiency cores, whatever its demand")
  checks.expect(
    isEfficiency(place(SchedClass.utility, demand: 800)),
    "utility work stays on efficiency cores while performance cores are busy")
  checks.expect(
    heavy[Int(SchedClass.interactive)] == 1 && heavy[Int(SchedClass.initiated)] == 1
      && heavy[Int(SchedClass.deadline)] == 1,
    "demanding foreground work goes to the performance core that costs least")
  checks.expect(
    place(SchedClass.interactive, demand: 100) == 2,
    "light foreground work goes to the cheapest core that meets its demand")
  checks.expect(
    place(SchedClass.interactive, demand: 800, required: 0b1000) == 0,
    "a thread runs only on cores with every ISA feature its images need")
  checks.expect(
    place(SchedClass.background, demand: 100, required: 0b1_0000) == nil,
    "a feature no core has places nowhere")
  machine(performanceIdle: true, headroom: true)
  let idleUtility = place(SchedClass.utility, demand: 800)
  checks.expect(
    idleUtility == 0 || idleUtility == 1,
    "utility work may use an idle performance core with thermal headroom")
  checks.expect(
    isEfficiency(place(SchedClass.background, demand: 800)),
    "background work does not, even then")
  machine(performanceIdle: true, headroom: false)
  checks.expect(
    isEfficiency(place(SchedClass.utility, demand: 800)),
    "utility work stays off performance cores without thermal headroom")
  // A machine with no efficiency cores confines nothing.
  cores[2] = offer(online: false)
  cores[3] = offer(online: false)
  let only = selectWakeCPU(
    UnsafeBufferPointer(cores), required: 0, job: 1, qos: SchedClass.background, demand: 100,
    haveEfficiency: false)
  checks.expect(only == 0 || only == 1, "without efficiency cores background work runs anywhere")
  let chosen = heavy[Int(SchedClass.interactive)]
  if chosen >= 0 { figures.note("demanding user-interactive core", UInt64(chosen)) }
  checks.completeSegment(0)
}

// MARK: sched.kernel-floating-point

private func kernelFloatingPoint(_ checks: inout Observations, _ figures: inout Figures) {
  let start = millisecond
  var heart = Heart(now: 0, identity: 1, machine: RecordingMachine())
  checks.expect(
    heart.create(id: 1, qos: SchedClass.normal) && heart.create(id: 2, qos: SchedClass.interactive),
    "a default thread and a user-interactive thread join the run queue")
  checks.expect(isSwitch(heart.wake(1, now: start), to: 1), "the default thread runs")
  checks.expect(heart.leaveKernelFloatingPoint(now: start) == nil, "a bracket cannot be left unentered")
  var depth = 0
  while heart.enterKernelFloatingPoint() { depth &+= 1 }
  figures.note("bracket nesting-depth", UInt64(depth))
  checks.expect(depth > 1, "brackets nest")
  checks.expect(heart.kernelFloatingPointDepth == depth, "the depth is that of the open brackets")
  checks.expect(heart.machine.floatingDepth == depth, "each entry saved the state it interrupted")
  checks.expect(!heart.enterKernelFloatingPoint(), "past the last frame an entry is refused")
  checks.expect(heart.machine.floatingDepth == depth, "a refused entry saved nothing")
  // A wake that would preempt, inside the bracket: the user-interactive
  // thread must wait until the user state is live again.
  let woken = heart.wake(2, now: start)
  checks.expect(woken == .unchanged(thread: 1), "a wake inside the bracket does not switch")
  checks.expect(heart.blockRunning(now: start) == nil, "the thread cannot block inside the bracket")
  checks.expect(heart.machine.live == 1, "the bracket's thread still owns the processor")
  var nestedInOrder = true
  var left = depth
  while left > 1 {
    left &-= 1
    if heart.leaveKernelFloatingPoint(now: start) != .nested(depth: left) { nestedInOrder = false }
  }
  checks.expect(nestedInOrder, "inner brackets unwind one frame at a time")
  checks.expect(heart.machine.live == 1, "no switch happened while a bracket stayed open")
  checks.expect(
    heart.leaveKernelFloatingPoint(now: start) == .completed(.switched(from: 1, to: 2)),
    "the deferred switch happens when the outermost bracket closes")
  checks.expect(heart.machine.floatingOrdered, "frames were saved and restored last-in first-out")
  checks.expect(heart.machine.floatingDepth == 0, "every saved state was restored")
  checks.expect(
    !heart.machine.savedWhileFloating, "no user frame was saved while kernel state was live")
  checks.expect(heart.machine.consistent, "every switch saved and restored one frame")
  // The idle context brackets too, and owes no switch when nothing woke.
  var idle = Heart(now: 0, identity: 2, machine: RecordingMachine())
  checks.expect(idle.enterKernelFloatingPoint(), "the idle context enters a bracket")
  checks.expect(
    idle.leaveKernelFloatingPoint(now: start) == .completed(.remainedIdle),
    "and leaves it without a switch")
  checks.completeSegment(0)
}

// MARK: sched.lazy-extended-vector

private func lazyVector(_ checks: inout Observations, _ figures: inout Figures) {
  let start = millisecond
  var source = Heart(now: 0, identity: 1, machine: RecordingMachine())
  var destination = Heart(now: 0, identity: 2, machine: RecordingMachine())
  checks.expect(
    source.create(id: 1, qos: SchedClass.normal) && source.create(id: 2, qos: SchedClass.normal),
    "two threads join the run queue")
  checks.expect(isSwitch(source.wake(1, now: start), to: 1), "the first thread runs")
  checks.expect(source.extendedVectorSaveMask(of: 1) == 0, "a new thread's switch mask is empty")
  checks.expect(
    source.noteExtendedVectorFirstUse(.sve, thread: 1, now: start) == true,
    "the first use of a unit traps")
  checks.expect(
    source.noteExtendedVectorFirstUse(.sve, thread: 1, now: start) == false,
    "a second use of it does not")
  checks.expect(
    source.noteExtendedVectorFirstUse(.amx, thread: 1, now: start) == true,
    "each unit traps on its own first use")
  checks.expect(
    source.noteExtendedVectorFirstUse(.sve, thread: 2, now: start) == nil,
    "only the thread on the processor can trap")
  let mask = source.extendedVectorSaveMask(of: 1) ?? 0
  figures.note("switch-mask", UInt64(mask))
  checks.expect(
    mask == ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.amx.bit,
    "the switch mask holds exactly the units the thread used")
  checks.expect(source.extendedVectorSaveMask(of: 2) == 0, "another thread's mask is its own")
  // Migration preserves the mask: thread 1 leaves the processor and moves.
  _ = source.wake(2, now: start)
  checks.expect(source.block(1, now: start) != nil, "the thread leaves the processor")
  guard let migration = source.migrationSnapshot(1, now: start) else {
    checks.fail("a quiesced thread can migrate")
    return
  }
  checks.expect(
    destination.canImportMigration(
      migration, now: start, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false)
      && source.exportMigration(migration, now: start),
    "the thread leaves its run queue")
  checks.expect(source.extendedVectorSaveMask(of: 1) == nil, "it is no longer on the source")
  checks.expect(
    destination.importMigration(
      migration, now: start, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: false,
      arrivingFrom: 1) != nil, "it arrives on the destination")
  checks.expect(
    destination.extendedVectorSaveMask(of: 1) == mask, "migration preserved the switch mask")
  checks.expect(isSwitch(destination.wake(1, now: start), to: 1), "the thread runs there")
  checks.expect(
    destination.noteExtendedVectorFirstUse(.sve, thread: 1, now: start) == false,
    "a unit already used does not trap again after migration")
  checks.expect(
    destination.noteExtendedVectorFirstUse(.sme, thread: 1, now: start) == true,
    "an unused unit still traps once")
  checks.completeSegment(0)
}

func schedulingCases() -> [GuestCase] {
  [
    GuestCase("sched.fairness") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "fairness-within-classes", fairness)
    },
    GuestCase("sched.precedence-starvation") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "precedence-and-starvation-bounds", precedence)
    },
    GuestCase("sched.deadline-admission-budget") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "deadline-admission-and-budgets", deadlines)
    },
    GuestCase("sched.inheritance-donation") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "priority-inheritance-and-donation", donation)
    },
    GuestCase("sched.work-interval") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "work-intervals", workIntervals)
    },
    GuestCase("sched.heterogeneous-placement") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "heterogeneous-cpu-placement", placement)
    },
    GuestCase("sched.kernel-floating-point") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "kernel-floating-point-brackets", kernelFloatingPoint)
    },
    GuestCase("sched.lazy-extended-vector") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "scheduling-behavior", health: "tarwin-scheduling-health",
        behavior: "lazy-extended-vector-state", lazyVector)
    },
  ] + preemptionBoundCases()
}
