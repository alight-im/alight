import GuestPlatform
import GuestSuite
import TarwinPower
import TarwinTime

// `power.wake`: the wake sources of §26.2 against the machine's own
// interrupt hardware. The kernel's suspend path runs as it does for the
// cycle case; what differs is what may end the idle. A wake-capable device,
// registered as a wake source, has its interrupt line enabled at the
// machine's interrupt controller for the sleep only; a timer flagged as a
// wake source decides the wake alarm, and one that is not flagged waits for
// the resume; a WakeLock keeps the machine from sleeping at all.
//
// The machines have no network device, so no packet can arrive: a network
// pattern's matching is exercised on the registration, and a pattern that
// cannot be armed in hardware refuses the sleep rather than being dropped.

/// The emulated machine as the suspend path's platform, with its wake-source
/// registry and the one wake-capable device it has.
private struct WakeMachine: SuspendPlatform, ~Copyable {
  let gate: UnsafePointer<WakeGate>
  let secondaries: Int
  /// The identifier the registry knows the wake-capable device by.
  let device: UInt64
  let scratch: UnsafeMutableBufferPointer<UInt64>
  var sources: WakeSourceRegistry
  /// The registration a timer wake is attributed to; zero when the admitted
  /// wake alarm is a `Power.scheduleWake` alarm, which needs none.
  var timerSource: UInt64 = 0
  var deviceSource: UInt64 = 0

  var serialDown = false
  var secondariesParked = false
  var memoryQuiet = false
  var orderViolations: UInt64 = 0
  var linesEnabled: UInt64 = 0
  var linesDisabled: UInt64 = 0
  var deviceInterrupts: UInt64 = 0
  var timerInterrupts: UInt64 = 0
  /// Interrupts taken from a source with no live, enabled registration.
  var unvalidated: UInt64 = 0
  var unexplainedReturns: UInt64 = 0
  var parksWithRunningSecondary: UInt64 = 0
  /// What the registry said about the interrupt that ended the last idle.
  var event: WakeEvent?
  /// Boot time at which the boot processor took that interrupt.
  var woke: UInt64 = 0

  mutating func bootNow() -> UInt64 { guestBootNanoseconds() }

  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    guestWakeAlarmCancel()
    event = nil
    var enabled: UInt64 = 0
    var disabled: UInt64 = 0
    let device = device
    let armed = sources.armForSleep(
      token: token, scratch: scratch,
      arm: { source, _ in
        switch source.kind {
        case .timer:
          // Carried by the wake alarm, programmed when the processor parks.
          return true
        case .interrupt:
          guard source.device == device else { return false }
          guestWakeDeviceLineEnable()
          enabled &+= 1
          return true
        case .networkPattern:
          // No device here can hold a pattern while the machine sleeps.
          return false
        }
      },
      disarm: { source, _ in
        guard source.kind == .interrupt else { return }
        guestWakeDeviceLineDisable()
        disabled &+= 1
      })
    linesEnabled &+= enabled
    linesDisabled &+= disabled
    return armed
  }

  mutating func suspendDevice(_ node: Int) -> Bool {
    if serialDown || secondariesParked { orderViolations &+= 1 }
    guestSerialDrain()
    serialDown = true
    return true
  }

  mutating func resumeDevice(_ node: Int) -> Bool {
    if !serialDown || secondariesParked || memoryQuiet { orderViolations &+= 1 }
    serialDown = false
    return true
  }

  mutating func disarmAndDrain(token: UInt64) -> Bool {
    guestWakeAlarmCancel()
    var disabled: UInt64 = 0
    let done = sources.disarmForSleep(token: token) { source, _ in
      if source.kind == .interrupt {
        guestWakeDeviceLineDisable()
        disabled &+= 1
      }
      return true
    }
    linesDisabled &+= disabled
    return done
  }

  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    if !serialDown { orderViolations &+= 1 }
    guard guestParkProcessors() else { return false }
    secondariesParked = true
    return true
  }

  mutating func prepareMemorySelfRefresh() -> Bool {
    guard secondariesParked, guestParkedProcessors() == secondaries else { return false }
    memoryQuiet = true
    return true
  }

  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
    if !secondariesParked || !memoryQuiet || !serialDown { orderViolations &+= 1 }
    switch wake {
    case .atBoot(let instant): guestWakeAlarmProgram(atBoot: instant)
    case .none, .unavailable:
      // Without a wake alarm only an armed interrupt line can end the idle.
      guard linesEnabled != linesDisabled else { return }
    }
    var unexplained = 0
    while gate.pointee.armed(token) {
      guestIdleWait()
      if guestParkedProcessors() != secondaries { parksWithRunningSecondary &+= 1 }
      let taken = guestWakeInterruptTake()
      let now = guestBootNanoseconds()
      switch taken {
      case .timer:
        timerInterrupts &+= 1
        if timerSource == 0 {
          // The admitted wake alarm itself: this processor is its controller.
          woke = now
          gate.pointee.signal(token, cause: .timer) {}
        } else if let validated = sources.activate(id: timerSource) {
          woke = now
          event = validated
          gate.pointee.signal(token, cause: validated.cause) {}
        } else {
          unvalidated &+= 1
        }
      case .device:
        deviceInterrupts &+= 1
        if let validated = sources.activate(id: deviceSource) {
          woke = now
          event = validated
          gate.pointee.signal(token, cause: validated.cause) {}
        } else {
          unvalidated &+= 1
        }
      case .none, .other:
        unexplainedReturns &+= 1
        unexplained &+= 1
        if unexplained == 64 { return }
      }
    }
  }

  mutating func finishMemorySelfRefresh() { memoryQuiet = false }

  mutating func resumeSecondaryCPUs() {
    if memoryQuiet { orderViolations &+= 1 }
    guestResumeProcessors()
    secondariesParked = false
  }
}

/// What one pass through admission and the suspend path came to.
private struct Passage {
  var admission = SleepAdmission.busy
  var exit: SleepExit?
  var cause: PowerStateCause?
  /// Processes whose expired WakeLocks admission reported.
  var expiredHolders: UInt64 = 0
  var expiredProcess: UInt64 = 0
  var entered: UInt64 = 0
  var left: UInt64 = 0
}

private struct WakeBench: ~Copyable {
  var sleep: SystemSleep
  var locks: WakeLocks
  var alarms: WakeAlarms
  var state: SystemPowerStateMachine
  var machine: WakeMachine
  var traceFaults: UInt64 = 0

  /// Admits a suspend-to-idle sleep and, when admitted, runs it to its end.
  mutating func pass(timerWake: TimerWakePlan, timers: TimerSleepAdmission) -> Passage {
    var passage = Passage()
    var holders: UInt64 = 0
    var process: UInt64 = 0
    passage.entered = guestBootNanoseconds()
    passage.admission = sleep.admit(
      .suspendToIdle, locks: &locks, alarms: alarms, timerWake: timerWake,
      timerSleepAdmission: timers, now: passage.entered
    ) { holder in
      holders &+= 1
      process = holder.process
    }
    passage.expiredHolders = holders
    passage.expiredProcess = process
    guard case .admitted(let token) = passage.admission else { return passage }
    if state.beginSleep(.suspendToIdle, at: passage.entered) == nil { traceFaults &+= 1 }
    var result = sleep.suspend(token, on: &machine)
    var attempts = 0
    while result == .recovering, attempts < 8 {
      result = sleep.recover(on: &machine)
      attempts &+= 1
    }
    passage.left = guestBootNanoseconds()
    guard case .finished(let exit) = result else { return passage }
    passage.exit = exit
    if let finished = state.finishSleep(exit, at: passage.left) {
      passage.cause = finished.event.cause
      if finished.event.to != .running || finished.followUp != .resumed { traceFaults &+= 1 }
    } else {
      traceFaults &+= 1
    }
    return passage
  }
}

private func bytes(_ text: StaticString) -> [UInt8] {
  var bytes: [UInt8] = []
  var index = 0
  while index < text.utf8CodeUnitCount {
    bytes.append(text.utf8Start[index])
    index &+= 1
  }
  return bytes
}

private let millisecond: UInt64 = 1_000_000

private func wakeSources(_ context: inout CaseContext) {
  guard guestWakeDevicePrepare() else {
    context.fail("the machine has no wake alarm or no wake-capable device the case can use")
    return
  }
  // Boot time read straight from the machine: a counter in nanoseconds.
  guard let clock = SystemClocks(frequency: 1_000_000_000, counter: 0) else {
    context.fail("the Boot clock could not be described")
    return
  }

  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  let edges = UnsafeMutableBufferPointer<PowerEdge>.allocate(capacity: 0)
  let planeScratch = UnsafeMutableBufferPointer<Int>.allocate(
    capacity: suspendScratchCount(nodes: 1, edges: 0) ?? 0)
  planeScratch.initialize(repeating: 0)
  let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
  order.initialize(repeating: 0)
  let alarmSlots = UnsafeMutableBufferPointer<WakeAlarmSlot>.allocate(capacity: 4)
  alarmSlots.initialize(repeating: WakeAlarmSlot())
  let lockSlots = UnsafeMutableBufferPointer<WakeLockSlot>.allocate(capacity: 4)
  lockSlots.initialize(repeating: WakeLockSlot())
  let lockBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
  lockBuckets.initialize(repeating: -1)
  let sourceSlots = UnsafeMutableBufferPointer<WakeSourceSlot>.allocate(capacity: 8)
  sourceSlots.initialize(repeating: WakeSourceSlot())
  let sourceBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
  sourceBuckets.initialize(repeating: -1)
  let sourceDevices = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
  sourceDevices.initialize(repeating: -1)
  let sourceScratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  sourceScratch.initialize(repeating: 0)
  let timerSlots = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 4)
  timerSlots.initialize(repeating: TimerSlot())
  defer {
    guestWakeDeviceQuiet()
    gate.deinitialize(count: 1)
    gate.deallocate()
    edges.deallocate()
    planeScratch.deallocate()
    order.deallocate()
    alarmSlots.deinitialize()
    alarmSlots.deallocate()
    lockSlots.deinitialize()
    lockSlots.deallocate()
    lockBuckets.deallocate()
    sourceSlots.deinitialize()
    sourceSlots.deallocate()
    sourceBuckets.deallocate()
    sourceDevices.deallocate()
    sourceScratch.deallocate()
    timerSlots.deinitialize()
    timerSlots.deallocate()
  }

  guard
    let sleep = SystemSleep(
      nodes: 1, dependencies: UnsafeBufferPointer(edges), scratch: planeScratch, order: order,
      gate: gate),
    let alarms = WakeAlarms(slots: alarmSlots),
    let locks = WakeLocks(slots: lockSlots, deviceBuckets: lockBuckets),
    let sources = WakeSourceRegistry(
      slots: sourceSlots, ownerBuckets: sourceBuckets, deviceBuckets: sourceDevices),
    var timers = OneShotTimers(storage: timerSlots, identity: 1, domain: .boot, wakesSystem: true)
  else {
    context.fail("the suspend controller refused the machine's power plane")
    return
  }

  // The processes that hold the registrations, and the device as the
  // registry names it.
  let driver: UInt64 = 11
  let application: UInt64 = 12
  let service: UInt64 = 13
  let alarmDevice: UInt64 = 7
  let networkDevice: UInt64 = 9

  let began = guestBootNanoseconds()
  var bench = WakeBench(
    sleep: sleep, locks: locks, alarms: alarms, state: SystemPowerStateMachine(bootNow: began),
    machine: WakeMachine(
      gate: gate, secondaries: context.actors &- 1, device: alarmDevice, scratch: sourceScratch,
      sources: sources))
  var sleeps: UInt64 = 0
  var wakes: UInt64 = 0

  // 1. A timer flagged as a wake source wakes the machine; one that is not
  //    flagged, though due sooner, waits for the resume (§17, §26.2).
  bench.machine.timerSource = bench.machine.sources.register(
    owner: application, device: 0, kind: .timer, pattern: nil)
  context.expect(bench.machine.timerSource != 0, "a timer registers as a wake source with no device")
  var now = guestBootNanoseconds()
  let unflaggedDeadline = now &+ 10 &* millisecond
  let flaggedDeadline = now &+ 100 &* millisecond
  if let reading = clock.read(counter: now) {
    let unflagged = timers.arm(
      deadline: unflaggedDeadline, at: reading, tolerance: .strict, cookie: 1, wakeSource: false)
    let flagged = timers.arm(
      deadline: flaggedDeadline, at: reading, tolerance: .strict, cookie: 2, wakeSource: true)
    context.expect(unflagged != nil && flagged != nil, "both timers armed on the Boot clock")
  } else {
    context.fail("the Boot clock gave no reading")
  }
  let plan = timers.nextWake(clock: clock, counter: guestBootNanoseconds(), preparingSleep: true)
  context.expect(
    plan == .atBoot(flaggedDeadline), "the wake alarm is planned for the flagged timer alone")
  var passage = bench.pass(timerWake: plan, timers: timers.systemSleepAdmission)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(passage.exit == .wake(.timer), "the flagged timer woke the machine")
  context.expect(passage.cause == .wakeTimer, "the power trace names the wake timer")
  context.expect(
    bench.machine.woke >= flaggedDeadline,
    "the machine slept through the unflagged timer's deadline to the flagged one")
  context.expect(
    bench.machine.event?.owner == application && bench.machine.event?.source == bench.machine.timerSource,
    "the timer wake is attributed to its registration")
  context.expect(
    bench.machine.timerInterrupts == 1 && bench.machine.deviceInterrupts == 0,
    "one timer interrupt ended the idle")
  if passage.exit == .wake(.timer) { wakes &+= 1 }
  context.capture.note("timer-wake-late-ns", bench.machine.woke &- min(bench.machine.woke, flaggedDeadline))
  // Both are delivered after the resume, the deferred one first.
  var delivered: [UInt64] = []
  if let reading = clock.read(counter: guestBootNanoseconds()) {
    while let expiry = timers.takeExpiration(at: reading) { delivered.append(expiry.cookie) }
  }
  context.expect(delivered == [1, 2], "the unflagged timer was deferred to the resume, not lost")
  context.expect(
    bench.machine.sources.unregister(owner: application, id: bench.machine.timerSource),
    "the timer registration is removed by its owner")
  bench.machine.timerSource = 0

  // 2. A wake-capable device's interrupt wakes the machine (§26.2).
  bench.machine.deviceSource = bench.machine.sources.register(
    owner: driver, device: alarmDevice, kind: .interrupt, pattern: nil)
  context.expect(bench.machine.deviceSource != 0, "the device interrupt registers as a wake source")
  context.expect(
    bench.machine.sources.register(owner: driver, device: 0, kind: .interrupt, pattern: nil) == 0,
    "an interrupt wake source must name its device")
  var timerInterrupts = bench.machine.timerInterrupts
  var deviceInterrupts = bench.machine.deviceInterrupts
  now = guestBootNanoseconds()
  var raisedBy = guestWakeDeviceAlarm(after: 20 &* millisecond)
  var backstop = bench.alarms.schedule(
    process: service, port: 1, key: 1, deadline: raisedBy &+ 2_000 &* millisecond, tolerance: 0)
  passage = bench.pass(timerWake: .none, timers: .admissible)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(passage.exit == .wake(.interrupt), "the device's interrupt woke the machine")
  context.expect(passage.cause == .wakeInterrupt, "the power trace names the wake interrupt")
  context.expect(
    bench.machine.event?.owner == driver && bench.machine.event?.device == alarmDevice,
    "the wake is attributed to the device and the process that registered it")
  context.expect(
    bench.machine.woke >= now &+ 20 &* millisecond
      && bench.machine.woke < raisedBy &+ 2_000 &* millisecond,
    "the machine idled until the device raised its line, before the backstop alarm")
  context.expect(
    bench.machine.deviceInterrupts == deviceInterrupts &+ 1
      && bench.machine.timerInterrupts == timerInterrupts,
    "one device interrupt, and no timer, ended the idle")
  context.expect(
    bench.machine.linesEnabled == 1 && bench.machine.linesDisabled == 1,
    "the line was enabled for the sleep and disabled again on resume")
  if passage.exit == .wake(.interrupt) { wakes &+= 1 }
  context.capture.note("device-wake-after-ns", bench.machine.woke &- min(bench.machine.woke, now))
  context.expect(bench.alarms.cancel(backstop), "the unused backstop alarm is cancelled")

  // 3. A disabled registration wakes nothing: the device raises its line
  //    while the machine sleeps, and the machine sleeps on to its alarm.
  context.expect(
    bench.machine.sources.setEnabled(owner: application, id: bench.machine.deviceSource, enabled: false)
      == false,
    "another process cannot disable the registration")
  context.expect(
    bench.machine.sources.setEnabled(owner: driver, id: bench.machine.deviceSource, enabled: false),
    "its owner disables the registration")
  timerInterrupts = bench.machine.timerInterrupts
  deviceInterrupts = bench.machine.deviceInterrupts
  raisedBy = guestWakeDeviceAlarm(after: 20 &* millisecond)
  let disabledDeadline = raisedBy &+ 200 &* millisecond
  backstop = bench.alarms.schedule(
    process: service, port: 1, key: 2, deadline: disabledDeadline, tolerance: 0)
  passage = bench.pass(timerWake: .none, timers: .admissible)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(passage.exit == .wake(.timer), "with the source disabled the alarm woke the machine")
  context.expect(
    guestWakeDeviceRaised() && bench.machine.woke >= disabledDeadline,
    "the device raised its line during the sleep and the machine slept on")
  context.expect(
    bench.machine.deviceInterrupts == deviceInterrupts
      && bench.machine.timerInterrupts == timerInterrupts &+ 1
      && bench.machine.linesEnabled == 1,
    "the disabled source's line was never enabled and no device interrupt was taken")
  if passage.exit == .wake(.timer) { wakes &+= 1 }
  guestWakeDeviceQuiet()
  let due = bench.alarms.takeDue(now: guestBootNanoseconds())
  context.expect(
    due?.id == backstop && due?.process == service,
    "the alarm that woke the machine is due for the process that scheduled it")

  // 4. A line already raised when the sources are armed is not lost: the
  //    processor's first idle returns for it.
  context.expect(
    bench.machine.sources.setEnabled(owner: driver, id: bench.machine.deviceSource, enabled: true),
    "its owner enables the registration again")
  raisedBy = guestWakeDeviceAlarm(after: 0)
  while !guestWakeDeviceRaised(), guestBootNanoseconds() < raisedBy &+ 1_000 &* millisecond {
    guestRelax()
  }
  context.expect(guestWakeDeviceRaised(), "the device raised its line before the sleep was asked for")
  deviceInterrupts = bench.machine.deviceInterrupts
  now = guestBootNanoseconds()
  let pendingDeadline = now &+ 2_000 &* millisecond
  backstop = bench.alarms.schedule(
    process: service, port: 1, key: 3, deadline: pendingDeadline, tolerance: 0)
  passage = bench.pass(timerWake: .none, timers: .admissible)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(
    passage.exit == .wake(.interrupt) && bench.machine.deviceInterrupts == deviceInterrupts &+ 1
      && bench.machine.woke < pendingDeadline,
    "the already-raised line woke the machine as soon as it idled")
  if passage.exit == .wake(.interrupt) { wakes &+= 1 }
  context.capture.note("pending-wake-after-ns", bench.machine.woke &- min(bench.machine.woke, now))
  context.expect(bench.alarms.cancel(backstop), "the unused backstop alarm is cancelled")

  // 5. A WakeLock prevents the sleep and is attributed to its process; an
  //    expired one does not, and is reported for its holder.
  now = guestBootNanoseconds()
  let reason = bytes("upload")
  let held = bench.locks.acquire(
    application, .system, true, kind: .cpu, reason: WakeLockReason(reason) ?? WakeLockReason(),
    deadline: now &+ 60_000 &* millisecond)
  context.expect(held != 0, "an entitled process acquires a CPU WakeLock with a deadline")
  context.expect(
    bench.locks.acquire(application, .system, false, kind: .cpu, deadline: now &+ millisecond) == 0
      && bench.locks.acquire(application, .system, true, kind: .cpu, deadline: nil) == 0,
    "an unentitled acquire and a CPU lock without a deadline are refused")
  passage = bench.pass(timerWake: .none, timers: .admissible)
  context.expect(
    passage.admission == .blocked && passage.exit == nil, "a held WakeLock blocks the sleep")
  var holders: UInt64 = 0
  var attributed = false
  bench.locks.forEachHolder { holder in
    holders &+= 1
    attributed =
      holder.id == held && holder.process == application && holder.scope == .system
      && holder.kind == .cpu && holder.reason.count == reason.count
  }
  context.expect(holders == 1 && attributed, "the lock is listed with its process, kind and reason")
  context.expect(bench.locks.release(held), "the holder releases the lock")
  now = guestBootNanoseconds()
  let brief = bench.locks.acquire(
    service, .system, true, kind: .cpu, deadline: now &+ 5 &* millisecond)
  while guestBootNanoseconds() <= now &+ 5 &* millisecond { guestRelax() }
  let lockDeadline = guestBootNanoseconds() &+ 100 &* millisecond
  backstop = bench.alarms.schedule(
    process: service, port: 1, key: 4, deadline: lockDeadline, tolerance: 0)
  // Nothing may be left raised from the earlier parts.
  guestWakeDeviceQuiet()
  context.expect(
    bench.machine.sources.setEnabled(owner: driver, id: bench.machine.deviceSource, enabled: false),
    "the device source is disabled for the lock's sleep")
  passage = bench.pass(timerWake: .none, timers: .admissible)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(
    brief != 0 && passage.expiredHolders == 1 && passage.expiredProcess == service,
    "admission expired the overdue lock and reported its holder")
  context.expect(
    passage.exit == .wake(.timer) && bench.machine.woke >= lockDeadline,
    "with no lock held the machine slept to its alarm")
  if passage.exit == .wake(.timer) { wakes &+= 1 }
  _ = bench.alarms.takeDue(now: guestBootNanoseconds())

  // 6. A network pattern matches exactly the packets it describes. With no
  //    device to hold it through a sleep, arming refuses and the sleep is
  //    undone rather than entered without that source.
  let data: [UInt8] = [0x08, 0x00, 0x45, 0x00, 0xc0, 0xa8]
  let mask: [UInt8] = [0xff, 0xff, 0xf0, 0x00, 0xff, 0xff]
  var patternSource: UInt64 = 0
  if let pattern = WakePattern(offset: 12, data: data, mask: mask) {
    patternSource = bench.machine.sources.register(
      owner: service, device: networkDevice, kind: .networkPattern, pattern: pattern)
  }
  context.expect(patternSource != 0, "a network pattern registers against its device")
  context.expect(
    WakePattern(offset: 0, data: [1, 2], mask: [0, 0]) == nil
      && bench.machine.sources.register(
        owner: service, device: networkDevice, kind: .networkPattern, pattern: nil) == 0,
    "a pattern that matches everything, or no pattern, is refused")
  var packet = [UInt8](repeating: 0, count: 64)
  packet[12] = 0x08
  packet[14] = 0x4f  // the masked-out half differs
  packet[15] = 0x99  // not compared at all
  packet[16] = 0xc0
  packet[17] = 0xa8
  let matched = bench.machine.sources.activate(id: patternSource, packet: packet)
  context.expect(
    matched?.cause == .networkPattern && matched?.owner == service
      && matched?.device == networkDevice,
    "a matching packet is a wake attributed to the registration")
  packet[17] = 0xa9
  context.expect(
    bench.machine.sources.activate(id: patternSource, packet: packet) == nil
      && bench.machine.sources.activate(id: patternSource, packet: [0x08, 0x00]) == nil
      && bench.machine.sources.activate(id: patternSource) == nil,
    "a differing packet, a short packet and a bare interrupt do not match the pattern")
  context.expect(
    bench.machine.sources.setEnabled(owner: driver, id: bench.machine.deviceSource, enabled: true),
    "the device source is enabled beside the pattern")
  let linesEnabled = bench.machine.linesEnabled
  backstop = bench.alarms.schedule(
    process: service, port: 1, key: 5, deadline: guestBootNanoseconds() &+ 500 &* millisecond,
    tolerance: 0)
  passage = bench.pass(timerWake: .none, timers: .admissible)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(
    passage.exit == .armingFailed && passage.cause == .refused,
    "a source that cannot be armed refuses the sleep")
  context.expect(
    bench.machine.linesEnabled == linesEnabled &+ 1
      && bench.machine.linesEnabled == bench.machine.linesDisabled && !bench.machine.serialDown,
    "the line armed before the refusal was disarmed and no device was suspended")
  context.expect(bench.alarms.cancel(backstop), "the unused backstop alarm is cancelled")
  context.expect(
    bench.machine.sources.unregister(owner: service, id: patternSource),
    "the pattern is removed by its owner")

  // 7. A process that exits takes its wake sources with it.
  bench.machine.sources.dropProcess(driver)
  context.expect(
    bench.machine.sources.count == 0
      && bench.machine.sources.activate(id: bench.machine.deviceSource) == nil,
    "the exited process's registration is gone")
  deviceInterrupts = bench.machine.deviceInterrupts
  raisedBy = guestWakeDeviceAlarm(after: 20 &* millisecond)
  let exitedDeadline = raisedBy &+ 200 &* millisecond
  backstop = bench.alarms.schedule(
    process: service, port: 1, key: 6, deadline: exitedDeadline, tolerance: 0)
  passage = bench.pass(timerWake: .none, timers: .admissible)
  if passage.exit != nil { sleeps &+= 1 }
  context.expect(
    passage.exit == .wake(.timer) && guestWakeDeviceRaised()
      && bench.machine.deviceInterrupts == deviceInterrupts && bench.machine.woke >= exitedDeadline,
    "the device raised its line and, with no registration left, did not wake the machine")
  if passage.exit == .wake(.timer) { wakes &+= 1 }
  guestWakeDeviceQuiet()
  _ = bench.alarms.takeDue(now: guestBootNanoseconds())

  let ended = guestBootNanoseconds()
  let residency = bench.state.residency(at: ended)
  context.capture.note("processors", UInt64(context.actors))
  context.capture.note("sleeps", sleeps)
  context.capture.note("wakes", wakes)
  context.capture.note("timer-interrupts", bench.machine.timerInterrupts)
  context.capture.note("device-interrupts", bench.machine.deviceInterrupts)
  context.capture.note("unexplained-idle-returns", bench.machine.unexplainedReturns)
  context.capture.note("suspended-ns", residency?.suspendToIdle ?? 0)
  context.capture.note("elapsed-ns", ended &- began)
  context.capture.note("network-wake-devices", 0)

  context.expect(bench.machine.unvalidated == 0, "no interrupt came from an unregistered source")
  context.expect(
    bench.machine.orderViolations == 0 && bench.machine.parksWithRunningSecondary == 0,
    "devices, processors and memory kept their order and the others stayed parked")
  context.expect(
    bench.traceFaults == 0 && bench.state.state == .running && residency?.sleepEntries == sleeps
      && residency?.wakes == wakes && residency?.refusals == 1,
    "the machine ended Running with every sleep, wake and refusal counted")
  context.expect(guestParkedProcessors() == 0, "every parked processor is running again")
  context.completeBehavior()
}

func powerWakeCases() -> [GuestCase] {
  [GuestCase("power.wake") { context in
      measuredCaseBehavior(
        &context, rowKind: "power-behavior", health: "tarwin-power-health",
        behavior: "wake-sources", wakeSources)
    }]
}
