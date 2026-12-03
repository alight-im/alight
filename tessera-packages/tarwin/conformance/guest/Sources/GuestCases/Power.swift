import GuestPlatform
import GuestSuite
import TarwinPower
import TarwinTime

// On-target cases of the §34.1 Power suite. They run the kernel's own
// suspend path (admission, the dependency-ordered power plane, the wake gate,
// the power state machine and the cycle runner of `TarwinPower`) over a
// `SuspendPlatform` made of this machine's hardware: the other processors
// really park in their wait-for-interrupt state, the boot processor really
// idles there, and only the machine's wake timer interrupt ends the idle.
//
// What an emulated machine cannot show stays unshown: there is no memory
// controller to put into self-refresh and no drain to measure, and the one
// device with state to quiesce is the serial port.

/// The emulated machine as the suspend path's platform.
private struct MachineSuspendPlatform: SuspendPlatform, ~Copyable {
  let gate: UnsafePointer<WakeGate>
  /// Processors that must be parked while the boot processor idles.
  let secondaries: Int
  var serialDown = false
  var secondariesParked = false
  var memoryQuiet = false
  /// Steps that ran out of the order §26.1 and §26.3 require.
  var orderViolations: UInt64 = 0
  /// Returns from the low-power wait that the wake timer did not cause.
  var unexplainedReturns: UInt64 = 0
  var idleEntries: UInt64 = 0
  /// Parks during which some other processor was not in its low-power wait.
  var parksWithRunningSecondary: UInt64 = 0
  /// Boot time spent parking the other processors, idling, and resuming them.
  var parkTime: UInt64 = 0
  var idleTime: UInt64 = 0
  var resumeTime: UInt64 = 0

  mutating func bootNow() -> UInt64 { guestBootNanoseconds() }

  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    // The wake timer is the configured source; it is programmed when the
    // boot processor parks. Nothing may be left over from an earlier cycle.
    guestWakeAlarmCancel()
    return true
  }

  mutating func suspendDevice(_ node: Int) -> Bool {
    if serialDown || secondariesParked { orderViolations &+= 1 }
    // Nothing may be in flight on the port while the machine idles.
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
    return true
  }

  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    if !serialDown { orderViolations &+= 1 }
    let began = guestBootNanoseconds()
    guard guestParkProcessors() else { return false }
    parkTime &+= guestBootNanoseconds() &- began
    secondariesParked = true
    return true
  }

  mutating func prepareMemorySelfRefresh() -> Bool {
    // The machine has no memory controller to command. What the kernel's
    // side of self-refresh needs is that no other processor touches memory.
    guard secondariesParked, guestParkedProcessors() == secondaries else { return false }
    memoryQuiet = true
    return true
  }

  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
    if !secondariesParked || !memoryQuiet || !serialDown { orderViolations &+= 1 }
    // Admission never passes a cycle without a programmable wake; returning
    // here without a cause is reported by the suspend path as such.
    guard case .atBoot(let instant) = wake else { return }
    let began = guestBootNanoseconds()
    defer { idleTime &+= guestBootNanoseconds() &- began }
    guestWakeAlarmProgram(atBoot: instant)
    var unexplained = 0
    while gate.pointee.armed(token) {
      idleEntries &+= 1
      guestIdleWait()
      if guestParkedProcessors() != secondaries { parksWithRunningSecondary &+= 1 }
      if guestWakeAlarmTake() {
        // This processor took the wake timer's interrupt: it is the trusted
        // controller of that source.
        gate.pointee.signal(token, cause: .timer) {}
        break
      }
      unexplainedReturns &+= 1
      unexplained &+= 1
      // A machine that keeps returning for no reason is not idling.
      if unexplained == 64 { break }
    }
  }

  mutating func finishMemorySelfRefresh() { memoryQuiet = false }

  mutating func resumeSecondaryCPUs() {
    if memoryQuiet { orderViolations &+= 1 }
    let began = guestBootNanoseconds()
    guestResumeProcessors()
    resumeTime &+= guestBootNanoseconds() &- began
    secondariesParked = false
  }
}

private func hexValue(_ byte: UInt8) -> UInt8? {
  switch byte {
  case 48...57: byte &- 48
  case 65...70: byte &- 55
  case 97...102: byte &- 87
  default: nil
  }
}

/// The sixteen bytes of a collection identifier written as 8-4-4-4-12.
private func identifierBytes(_ text: [UInt8]) -> [UInt8]? {
  var bytes: [UInt8] = []
  var high: UInt8?
  for byte in text {
    if byte == 0x2d || byte == 10 { continue }
    guard let value = hexValue(byte) else { return nil }
    if let first = high {
      bytes.append(first << 4 | value)
      high = nil
    } else {
      high = value
    }
  }
  return high == nil && bytes.count == 16 ? bytes : nil
}

private func staticBytes(_ text: StaticString) -> [UInt8] {
  var bytes: [UInt8] = []
  var index = 0
  while index < text.utf8CodeUnitCount {
    bytes.append(text.utf8Start[index])
    index &+= 1
  }
  return bytes
}

/// Runs `cycles` suspend-to-idle cycles through the kernel's suspend path on
/// this machine and leaves the counter record the controller reads.
private func suspendCycles(_ context: inout CaseContext, cycles: UInt64) {
  // The lab plan for an emulated machine on a shared host: a short idle so
  // the run fits the suite, and a resume bound wide enough that the host
  // descheduling the emulator is not counted against the kernel.
  guard
    let plan = SuspendCyclePlan(
      mode: .suspendToIdle, cycles: cycles, sleepInterval: 200_000, tolerance: 50_000,
      resumeBound: 2_000_000_000, recoveryAttempts: 3),
    let collection = identifierBytes(context.collection),
    guestLowPowerPrepare()
  else {
    context.fail("the machine has no Boot clock or wake alarm the suspend path can use")
    return
  }

  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  let edges = UnsafeMutableBufferPointer<PowerEdge>.allocate(capacity: 0)
  let nodes = 1
  let scratch = UnsafeMutableBufferPointer<Int>.allocate(
    capacity: suspendScratchCount(nodes: nodes, edges: 0) ?? 0)
  scratch.initialize(repeating: 0)
  let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: nodes)
  order.initialize(repeating: 0)
  let alarmSlots = UnsafeMutableBufferPointer<WakeAlarmSlot>.allocate(capacity: 4)
  alarmSlots.initialize(repeating: WakeAlarmSlot())
  let lockSlots = UnsafeMutableBufferPointer<WakeLockSlot>.allocate(capacity: 4)
  lockSlots.initialize(repeating: WakeLockSlot())
  let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
  buckets.initialize(repeating: -1)
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
    edges.deallocate()
    scratch.deallocate()
    order.deallocate()
    alarmSlots.deinitialize()
    alarmSlots.deallocate()
    lockSlots.deinitialize()
    lockSlots.deallocate()
    buckets.deallocate()
  }

  guard
    var sleep = SystemSleep(
      nodes: nodes, dependencies: UnsafeBufferPointer(edges), scratch: scratch, order: order,
      gate: gate),
    var alarms = WakeAlarms(slots: alarmSlots),
    var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets)
  else {
    context.fail("the suspend controller refused the machine's power plane")
    return
  }

  var platform = MachineSuspendPlatform(gate: gate, secondaries: context.actors &- 1)
  let began = guestBootNanoseconds()
  var state = SystemPowerStateMachine(bootNow: began)
  var entries: UInt64 = 0
  var timerWakes: UInt64 = 0
  var otherEvents: UInt64 = 0
  var eventsOutOfOrder: UInt64 = 0
  var lastEvent = began
  let tally = runSuspendCycles(
    plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state, platform: &platform,
    process: 1, port: 1
  ) { event in
    if event.boot < lastEvent { eventsOutOfOrder &+= 1 }
    lastEvent = event.boot
    if event.from == .running, event.to == .suspendToIdle {
      entries &+= 1
    } else if event.from == .suspendToIdle, event.to == .running, event.cause == .wakeTimer {
      timerWakes &+= 1
    } else {
      otherEvents &+= 1
    }
  }
  let ended = guestBootNanoseconds()

  let record = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 512)
  record.initialize(repeating: 0)
  defer { record.deallocate() }
  let architecture = staticBytes(context.architecture)
  let build = staticBytes(context.build)
  let release = staticBytes("26.11.1")
  let written = release.withUnsafeBufferPointer { release in
    collection.withUnsafeBufferPointer { collection in
      architecture.withUnsafeBufferPointer { architecture in
        build.withUnsafeBufferPointer { build in
          tally.writeEvidence(
            into: record, release: release, collection: collection, arch: architecture,
            build: build)
        }
      }
    }
  }
  guard let written else {
    context.fail("the cycle record could not be written")
    return
  }
  // The counter record leads the capture; observations follow its terminator.
  context.capture.text(Array(record[0..<written]))

  let residency = state.residency(at: ended)
  context.capture.note("cycles-planned", cycles)
  context.capture.note("sleep-interval-ns", plan.sleepInterval)
  context.capture.note("processors", UInt64(context.actors))
  context.capture.note("idle-entries", platform.idleEntries)
  context.capture.note("unexplained-idle-returns", platform.unexplainedReturns)
  context.capture.note("worst-resume-latency-ns", tally.worstResumeLatency)
  context.capture.note("elapsed-ns", ended &- began)
  context.capture.note("suspended-ns", residency?.suspendToIdle ?? 0)
  context.capture.note("processor-park-ns", platform.parkTime)
  context.capture.note("boot-processor-idle-ns", platform.idleTime)
  context.capture.note("processor-resume-ns", platform.resumeTime)
  context.capture.note("trace-sleep-entries", entries)
  context.capture.note("trace-timer-wakes", timerWakes)
  if let failure = tally.firstFailure {
    context.capture.note("first-failure", UInt64(failure.rawValue))
    context.capture.note("first-failed-cycle", tally.firstFailedCycle)
  }

  context.expect(!tally.aborted, "every recovery finished")
  context.expect(tally.failed == 0, "no cycle failed")
  context.expect(tally.successful == cycles, "every planned cycle resumed by its wake timer")
  context.expect(platform.orderViolations == 0, "devices, processors and memory kept their order")
  context.expect(
    platform.parksWithRunningSecondary == 0, "every other processor stayed parked during each idle")
  context.expect(!platform.serialDown, "every suspended device was resumed")
  context.expect(guestParkedProcessors() == 0, "every parked processor is running again")
  context.expect(
    entries == cycles && timerWakes == cycles && otherEvents == 0 && eventsOutOfOrder == 0,
    "the trace holds one entry and one timer wake per cycle, in Boot-time order")
  context.expect(
    state.state == .running && residency?.sleepEntries == cycles && residency?.wakes == cycles,
    "the machine ended Running with one counted wake per entry")
  // Idle time is real: the machine spent at least the planned intervals idle.
  context.expect(
    (residency?.suspendToIdle ?? 0) >= cycles &* plan.sleepInterval,
    "suspend-to-idle residency covers every planned interval")
}

func powerCases() -> [GuestCase] {
  [GuestCase("power.10000-cycles") { context in suspendCycles(&context, cycles: 10_000) }]
    + powerWakeCases() + powerThermalCases()
}
