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
// Every processor waits in the state the machine's idle table names for a
// suspend (§26.1 "CPUs in their deepest idle state"): a firmware retention
// state where the machine's firmware has one (PSCI `CPU_SUSPEND` standby on
// aarch64, SBI `hart_suspend` on rv64 from SBI 0.3), the processor's own
// wait otherwise. The capture says how many states the machine had and which
// one the suspend used.
//
// What an emulated machine cannot show stays unshown: there is no memory
// controller to put into self-refresh and no drain to measure, and the one
// device with state to quiesce is the serial port.

/// The machine as the kernel idle entry path's port (`IdleEntryPort`): the
/// boot processor waits in the architectural wait or in the firmware
/// retention state the machine offers. `refused` counts entries firmware
/// did not take, for the capture.
private struct GuestIdlePort: IdleEntryPort {
  let refused: UnsafeMutablePointer<UInt64>

  func admits(_ entry: IdleEntry) -> Bool {
    switch entry {
    case .architectural: return true
    case .firmwareCall: return guestFirmwareIdle() != nil
    case .monitorWait, .portRead: return false
    }
  }

  func enter(_ entry: IdleEntry) -> IdleStay {
    switch entry {
    case .architectural:
      guestIdleWait()
      return .stayed(contextLost: false)
    case .firmwareCall(let parameter):
      guard guestFirmwareIdleWait(parameter) else {
        refused.pointee &+= 1
        return .refused
      }
      // The suspend uses only states that keep processor context, so the
      // processor is exactly what it was.
      return .stayed(contextLost: false)
    case .monitorWait, .portRead:
      // The table of these machines never names one; the port does not
      // admit it, so the path withdraws it rather than entering it.
      return .rejected
    }
  }
}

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
  /// The boot processor's suspend state: its index in the machine's idle
  /// table, entered through the kernel's idle entry path.
  let bootState: Int
  /// How the other processors enter theirs.
  let secondaryEntry: IdleEntry
  let book: UnsafePointer<IdleResidencyBook>
  /// The machine's idle table and per-processor withdrawals, pinned for the
  /// whole run; the entry path reads them on every pass.
  let idleSet: UnsafePointer<CPUIdleStateSet>
  let withdrawals: UnsafePointer<IdleStateWithdrawals>
  /// Idle entries firmware refused, counted inside the port.
  let portRefusals: UnsafeMutablePointer<UInt64>
  /// Idle entries the residency book or the entry path refused.
  var refusedEntries: UInt64 = 0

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
    if case .firmwareCall(let parameter) = secondaryEntry {
      guestParkState(firmware: parameter)
    } else {
      guestParkState(firmware: nil)
    }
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
    let port = GuestIdlePort(refused: portRefusals)
    while gate.pointee.armed(token) {
      idleEntries &+= 1
      // The kernel's idle entry path: the deepest state at or below the
      // suspend state the machine still uses, residency accounted, a state
      // the firmware rejects withdrawn and the wait taken in the
      // architectural state instead.
      guard
        idleSet.pointee.enterIdle(
          cpu: 0, index: bootState, port: port, book: book.pointee,
          withdrawals: withdrawals.pointee, bootNow: guestBootNanoseconds)
          != nil
      else {
        refusedEntries &+= 1
        break
      }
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

/// The machine's idle table: every processor has its architectural wait and,
/// where the firmware offers one, a retention state. The emulated machines'
/// firmware tables carry no idle-state nodes, so the latencies are this
/// board's: an emulated processor enters and leaves either state at once.
private func machineIdleStates(processors: Int) -> (states: [CPUIdleState], ranges: [CPUIdleRange])? {
  var states = [CPUIdleState.architectural]
  if let firmware = guestFirmwareIdle() {
    #if arch(riscv64)
      let losesContext = sbiSuspendLosesContext(suspendType: firmware.parameter)
    #else
      let losesContext = psciSuspendLosesContext(
        powerState: firmware.parameter, extendedFormat: firmware.extendedFormat)
    #endif
    guard
      let state = CPUIdleState(
        deviceTree: .firmwareCall(firmware.parameter), entryLatencyUS: 1, exitLatencyUS: 1,
        minResidencyUS: 10, localTimerStops: false, losesContext: losesContext)
    else { return nil }
    states.append(state)
  }
  guard let range = CPUIdleRange(start: 0, count: states.count) else { return nil }
  return (states, [CPUIdleRange](repeating: range, count: processors))
}

/// Runs `cycles` suspend cycles through the kernel's suspend path on this
/// machine. The 10,000-cycle suspend-to-idle case leaves the counter record
/// the controller reads; the connected-standby case is the same machine
/// offered as a mobile platform, with a periodic maintenance wake.
private func suspendCycles(
  _ context: inout CaseContext, cycles: UInt64, mode: SleepMode, suiteEvidence: Bool
) {
  // The lab plan for an emulated machine on a shared host: an idle short
  // enough that the run fits the suite and long enough that the machine
  // usually gets from planning a cycle to its sleep before the wake is due
  // (a clock read is an exit to the emulator, which a busy host deschedules;
  // a cycle that still misses is planned again, PW-107), and a resume bound
  // wide enough that the same descheduling is not counted against the
  // kernel.
  guard
    let plan = SuspendCyclePlan(
      mode: mode, cycles: cycles, sleepInterval: 2_000_000, tolerance: 500_000,
      resumeBound: 2_000_000_000, recoveryAttempts: 3),
    let collection = identifierBytes(context.collection),
    guestLowPowerPrepare()
  else {
    context.fail("the machine has no Boot clock or wake alarm the suspend path can use")
    return
  }

  // The guest restores no processor context and has no timer but each
  // processor's own, so a suspend may only use states that keep both.
  let capabilities = IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: false)
  guard
    let table = machineIdleStates(processors: context.actors),
    let bookBytes = IdleResidencyBook.byteCount(
      cpuCount: context.actors, widestCount: table.states.count)
  else {
    context.fail("the machine's idle states do not form a table")
    return
  }
  let idleStates = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: table.states.count)
  _ = idleStates.initialize(from: table.states)
  let idleRanges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: table.ranges.count)
  _ = idleRanges.initialize(from: table.ranges)
  let bookMemory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: bookBytes, alignment: MemoryLayout<UInt64>.alignment)
  let book = UnsafeMutablePointer<IdleResidencyBook>.allocate(capacity: 1)
  defer {
    idleStates.deallocate()
    idleRanges.deallocate()
    bookMemory.deallocate()
    book.deallocate()
  }
  guard
    let idle = CPUIdleStateSet(
      states: UnsafeBufferPointer(idleStates), ranges: UnsafeBufferPointer(idleRanges)),
    let residencyBook = IdleResidencyBook(
      initializing: bookMemory, cpuCount: context.actors, widestCount: table.states.count),
    let withdrawalBytes = IdleStateWithdrawals.byteCount(cpuCount: context.actors)
  else {
    context.fail("the machine's idle table names no state a suspend can use")
    return
  }
  let withdrawalMemory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: withdrawalBytes, alignment: MemoryLayout<UInt64>.alignment)
  let withdrawalBook = UnsafeMutablePointer<IdleStateWithdrawals>.allocate(capacity: 1)
  let idleSetPin = UnsafeMutablePointer<CPUIdleStateSet>.allocate(capacity: 1)
  defer {
    withdrawalMemory.deallocate()
    withdrawalBook.deallocate()
    idleSetPin.deallocate()
  }
  let portRefusals = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  portRefusals.initialize(to: 0)
  defer {
    portRefusals.deinitialize(count: 1)
    portRefusals.deallocate()
  }
  guard let withdrawals = IdleStateWithdrawals(
    initializing: withdrawalMemory, cpuCount: context.actors)
  else {
    context.fail("the machine's processors do not fit the idle withdrawal table")
    return
  }
  withdrawalBook.initialize(to: withdrawals)
  idleSetPin.initialize(to: idle)
  defer {
    withdrawalBook.deinitialize(count: 1)
    idleSetPin.deinitialize(count: 1)
  }
  guard let bootState = idleSetPin.pointee.suspendState(cpu: 0, capabilities: capabilities)
  else {
    context.fail("the machine's idle table names no state a suspend can use")
    return
  }
  // The states the port cannot enter are withdrawn before the first cycle,
  // as at a kernel's boot: on these machines the firmware state is the one
  // the firmware itself reported, so nothing is expected to go.
  let withdrawnAtBoot = idleSetPin.pointee.withdrawUnenterable(
    cpu: 0, port: GuestIdlePort(refused: portRefusals), withdrawals: withdrawalBook.pointee)
  book.initialize(to: residencyBook)
  defer { book.deinitialize(count: 1) }
  // Every processor of the machine has the same states; one that named a
  // different suspend state would be a table the machine did not give.
  var secondaryEntry: IdleEntry? =
    idleSetPin.pointee.state(cpu: 0, index: bootState)?.entry
  var cpu = 1
  while cpu < context.actors {
    guard
      let index = idleSetPin.pointee.suspendState(cpu: cpu, capabilities: capabilities),
      let entry = idleSetPin.pointee.state(cpu: cpu, index: index)?.entry
    else {
      context.fail("a processor has no state a suspend can use")
      return
    }
    secondaryEntry = entry
    cpu &+= 1
  }
  guard let secondaryEntry else {
    context.fail("the boot processor has no state a suspend can use")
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
      gate: gate, connectedStandbySupported: mode == .connectedStandby),
    var alarms = WakeAlarms(slots: alarmSlots),
    var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets)
  else {
    context.fail("the suspend controller refused the machine's power plane")
    return
  }

  var platform = MachineSuspendPlatform(
    gate: gate, secondaries: context.actors &- 1, bootState: bootState,
    secondaryEntry: secondaryEntry, book: book, idleSet: idleSetPin,
    withdrawals: withdrawalBook, portRefusals: portRefusals)
  let began = guestBootNanoseconds()
  var state = SystemPowerStateMachine(
    bootNow: began,
    standby: mode == .connectedStandby
      ? StandbyPolicy(maintenanceBudget: 10_000_000, spuriousLimit: 4) : nil)
  var entries: UInt64 = 0
  var timerWakes: UInt64 = 0
  var standbyExits: UInt64 = 0
  var otherEvents: UInt64 = 0
  var eventsOutOfOrder: UInt64 = 0
  var lastEvent = began
  let tally = runSuspendCycles(
    plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state, platform: &platform,
    process: 1, port: 1
  ) { event in
    if event.boot < lastEvent { eventsOutOfOrder &+= 1 }
    lastEvent = event.boot
    switch mode {
    case .suspendToIdle:
      if event.from == .running, event.to == .suspendToIdle {
        entries &+= 1
      } else if event.from == .suspendToIdle, event.to == .running, event.cause == .wakeTimer {
        timerWakes &+= 1
      } else {
        otherEvents &+= 1
      }
    case .connectedStandby:
      if event.to == .connectedStandby, event.phase == .idle,
        event.cause == .request || event.cause == .maintenanceDone
      {
        entries &+= 1
      } else if event.from == .connectedStandby, event.to == .connectedStandby,
        event.phase == .maintenance, event.cause == .wakeTimer
      {
        timerWakes &+= 1
      } else if event.from == .connectedStandby, event.to == .running, event.cause == .request {
        standbyExits &+= 1
      } else {
        otherEvents &+= 1
      }
    }
  }
  let ended = guestBootNanoseconds()
  guestParkState(firmware: nil)
  platform.refusedEntries &+= portRefusals.pointee
  let idled = book.pointee.residency(cpu: 0, state: bootState)

  if suiteEvidence {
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
  }

  let residency = state.residency(at: ended)
  context.capture.note("cycles-planned", cycles)
  context.capture.note("sleep-interval-ns", plan.sleepInterval)
  context.capture.note("processors", UInt64(context.actors))
  context.capture.note("idle-entries", platform.idleEntries)
  context.capture.note("unexplained-idle-returns", platform.unexplainedReturns)
  context.capture.note("worst-resume-latency-ns", tally.worstResumeLatency)
  context.capture.note("elapsed-ns", ended &- began)
  context.capture.note("suspended-ns", residency?.suspendToIdle ?? 0)
  context.capture.note("standby-idle-ns", residency?.standbyIdle ?? 0)
  context.capture.note("standby-maintenance-ns", residency?.standbyMaintenance ?? 0)
  context.capture.note("maintenance-wakes", residency?.maintenanceWakes ?? 0)
  context.capture.note("trace-standby-exits", standbyExits)
  context.capture.note("processor-park-ns", platform.parkTime)
  context.capture.note("boot-processor-idle-ns", platform.idleTime)
  context.capture.note("processor-resume-ns", platform.resumeTime)
  context.capture.note("idle-states", UInt64(table.states.count))
  context.capture.note("suspend-idle-state", UInt64(bootState))
  context.capture.note("suspend-idle-state-ns", idled?.nanoseconds ?? 0)
  context.capture.note("suspend-idle-state-entries", idled?.entries ?? 0)
  context.capture.note("refused-idle-entries", platform.refusedEntries)
  context.capture.note("withdrawn-idle-states", UInt64(withdrawnAtBoot ?? 0))
  context.capture.note("refused-processor-parks", UInt64(guestParkRefusals()))
  context.capture.note("trace-sleep-entries", entries)
  context.capture.note("trace-timer-wakes", timerWakes)
  context.capture.note("replanned-cycles", tally.replanned)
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
    mode == .suspendToIdle || standbyExits == 1,
    "connected standby ends in exactly one exit to Running")
  context.expect(
    state.state == .running && residency?.sleepEntries == cycles && residency?.wakes == cycles,
    "the machine ended Running with one counted wake per entry")
  context.expect(
    bootState == table.states.count &- 1,
    "the suspend used the deepest idle state the machine can return from")
  context.expect(
    platform.refusedEntries == 0 && guestParkRefusals() == 0,
    "every processor entered the suspend's idle state each time")
  context.expect(
    withdrawnAtBoot == 0,
    "every idle state the machine offers is one its port enters")
  // The residency book and the Boot clock around the idle agree: every wait
  // is counted in the suspend state, and none of the idle time is outside
  // the boot processor's idle.
  context.expect(
    idled?.entries == platform.idleEntries && (idled?.nanoseconds ?? .max) <= platform.idleTime
      && (idled?.nanoseconds ?? 0) != 0,
    "the boot processor's idle-state residency accounts for every idle")
  // Idle time is real: the machine spent at least the planned intervals idle.
  let deepIdleResidency = mode == .suspendToIdle
    ? residency?.suspendToIdle : residency?.standbyIdle
  context.expect(
    (deepIdleResidency ?? 0) >= cycles &* plan.sleepInterval,
    "deep-idle residency covers every planned interval")
  context.expect(
    mode == .suspendToIdle || residency?.maintenanceWakes == cycles,
    "every connected-standby wake is counted as maintenance")
  context.completeBehavior()
}

func powerCases() -> [GuestCase] {
  [
    GuestCase("power.10000-cycles") { context in
      suspendCycles(&context, cycles: 10_000, mode: .suspendToIdle, suiteEvidence: true)
    },
    GuestCase("power.connected-standby") { context in
      measuredCaseBehavior(
        &context, rowKind: "power-behavior", health: "tarwin-power-health",
        behavior: "connected-standby"
      ) { context in
        suspendCycles(&context, cycles: 200, mode: .connectedStandby, suiteEvidence: false)
      }
    },
  ] + powerWakeCases() + powerThermalCases()
}
