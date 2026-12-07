import TarwinTime

// The Time cases execute tarwin-time's production clock-page publication
// and deadline-timer queues on a hosted virtual CPU. The shared page is
// real pinned memory in the host process and the timer queue drains only
// through the same clock-domain samples native timer delivery uses. Hosted
// evidence remains development evidence under HS-017.

private func timeOutcome(
  _ behavior: String, _ passed: Bool, _ detail: String,
  machineFaults: UInt64
) -> HostedCaseOutcome {
  let outcome = passed && machineFaults == 0 ? "completed-passed" : "completed-failed"
  let rows = ["time-behavior\t\(behavior)\t\(outcome)"]
  if machineFaults != 0 {
    return .failed("machine-frame-faults:\(machineFaults)", rows: rows)
  }
  return passed
    ? .passed("every behavior held", rows: rows)
    : .failed(detail, rows: rows)
}

private func withTimePage<T>(
  _ body: (inout TimePageWriter, TimePageReader) -> T
) -> T? {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { page.deallocate() }
  guard var writer = TimePageWriter(freshPage: page),
    let reader = TimePageReader(page: UnsafeRawBufferPointer(page))
  else { return nil }
  return body(&writer, reader)
}

private func withTimerQueue<T>(
  capacity: Int, domain: TimerDomain, binding: TimerClockBinding = .system,
  wakesSystem: Bool = false, _ body: (inout OneShotTimers) -> T
) -> T? {
  let storage = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: capacity)
  storage.initialize(repeating: TimerSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var queue = OneShotTimers(
    storage: storage, identity: 1, domain: domain, wakesSystem: wakesSystem,
    clockBinding: binding)
  else { return nil }
  return body(&queue)
}

private func sample(_ monotonic: UInt64, thread: UInt64? = nil, process: UInt64? = nil) -> SystemTime {
  SystemTime(monotonic: monotonic, boot: monotonic, utc: nil, threadCpu: thread, processCpu: process)
}

/// `time.clock-page`: the user shared page occupies the architectural
/// address contract, rejects unsuitable frames, publishes consistent
/// seqlocked clock copies, never exposes a suspended clock, freezes
/// monotonic time across sleep while charging sleep to boot time, and
/// resumes from a new counter epoch without a step in monotonic time.
func makeClockPageCase() -> HostedCase {
  HostedCase(
    key: "time.clock-page", suite: "time",
    title: "published clock page consistency and sleep accounting"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      let addresses = TimePageReader.address47 == 0x0000_7ff0_0000_0000
        && TimePageReader.address56 == 0x00ff_fff0_0000_0000
        && TimePageReader.address(userRangeBits: 47) == TimePageReader.address47
        && TimePageReader.address(userRangeBits: 56) == TimePageReader.address56
        && TimePageReader.address(userRangeBits: 48) == nil
      if !addresses { failures.append("shared-page-address-contract") }

      let short = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048, alignment: 2048)
      defer { short.deallocate() }
      let suitable = TimePageWriter(freshPage: short) == nil
      if !suitable { failures.append("unsuitable-frame-refusal") }

      guard let publication: Bool = withTimePage({ writer, reader in
        guard var clock = SystemClocks(frequency: 24_000_000, counter: 100, utc: 5_000_000_000)
        else { return false }
        guard reader.read(counter: { 124 }) == nil else { return false }
        guard writer.publish(clock) else { return false }
        guard let initial = reader.read(counter: { 100 + 24_000_000 }) else { return false }
        guard initial.monotonic == 1_000_000_000, initial.boot == 1_000_000_000,
          initial.utc == 6_000_000_000
        else { return false }
        guard clock.suspend(counter: 100 + 24_000_000), writer.publish(clock),
          reader.read(counter: { 100 + 24_000_000 }) == nil
        else { return false }
        guard clock.resume(counter: 500, sleepNS: 2_000_000_000), writer.publish(clock),
          let resumed = reader.read(counter: { 500 + 12_000_000 })
        else { return false }
        guard resumed.monotonic == 1_500_000_000,
          resumed.boot == 3_500_000_000,
          resumed.utc == 8_500_000_000
        else { return false }
        guard writer.publish(clock),
          let repeated = reader.read(counter: { 500 + 12_000_000 }),
          repeated.monotonic == resumed.monotonic && repeated.boot == resumed.boot
        else { return false }
        return true
      })
      else { return .notVerified("the hosted time page frame was unavailable") }
      if !publication { failures.append("seqlocked-publication-and-resume") }

      return timeOutcome(
        "clock-page", failures.isEmpty, failures.joined(separator: ","),
        machineFaults: context.machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `time.timer-deadlines`: comparator conversion rounds upward, timer
/// queues drain in exact deadline order and never early, cancellation keys
/// are exact and generation-checked, fixed storage exerts capacity,
/// periodic expiration advances by whole missed periods without losing its
/// phase, CPU-time queues bind exactly one measured identity, and a
/// monotonic wake source refuses system sleep.
func makeTimerDeadlinesCase() -> HostedCase {
  HostedCase(
    key: "time.timer-deadlines", suite: "time",
    title: "timer deadline ordering, cancellation, periodic phase and wake admission"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      let conversion = deadlineTicks(1_000_000_000, frequency: 24_000_000) == 24_000_000
        && deadlineTicks(1, frequency: 24_000_000) == 1
        && deadlineTicks(41, frequency: 24_000_000) == 1
        && deadlineTicks(42, frequency: 24_000_000) == 2
        && deadlineTicks(1, frequency: 0) == nil
        && deadlineTicks(.max, frequency: .max) == nil
      if !conversion { failures.append("upward-comparator-conversion") }

      let slack = TimerTolerance.strict.limit(interval: 60_000_000_000) == 0
        && TimerTolerance.interactive.limit(interval: 1) == 1_000_000
        && TimerTolerance.standard.limit(interval: 1) == 5_000_000
        && TimerTolerance.background.limit(interval: 10_000_000_000) == 1_000_000_000
        && coalesceDeadline(1_000, slack: 100, programmed: 1_100) == 1_100
        && coalesceDeadline(1_000, slack: 100, programmed: 1_101) == 1_000
        && coalesceDeadline(1_000, slack: 100, programmed: 999) == 1_000
      if !slack { failures.append("slack-and-coalescing-window") }

      guard let ordering: Bool = withTimerQueue(capacity: 8, domain: .monotonic, { queue in
        guard let third = queue.arm(deadline: 300, at: sample(0), tolerance: .strict, cookie: 3),
          let first = queue.arm(deadline: 100, at: sample(0), tolerance: .strict, cookie: 1),
          let second = queue.arm(deadline: 200, at: sample(0), tolerance: .strict, cookie: 2)
        else { return false }
        guard queue.takeExpiration(at: sample(99)) == nil,
          queue.takeExpiration(at: sample(100))?.cookie == 1,
          queue.takeExpiration(at: sample(199)) == nil,
          queue.takeExpiration(at: sample(200))?.cookie == 2,
          queue.takeExpiration(at: sample(300))?.cookie == 3,
          queue.takeExpiration(at: sample(301)) == nil
        else { return false }
        _ = first
        _ = second
        _ = third
        return true
      })
      else { return .notVerified("the timer queue refused its storage") }
      if !ordering { failures.append("deadline-order-and-no-early-fire") }

      guard let cancellation: Bool = withTimerQueue(capacity: 1, domain: .monotonic, { queue in
        guard let old = queue.arm(deadline: 100, at: sample(0), tolerance: .strict, cookie: 7)
        else { return false }
        guard queue.arm(deadline: 200, at: sample(0), tolerance: .strict, cookie: 8) == nil,
          queue.cancel(old), !queue.cancel(old),
          let replacement = queue.arm(deadline: 100, at: sample(0), tolerance: .strict, cookie: 9)
        else { return false }
        guard !queue.cancel(old) else { return false }
        return queue.cancel(replacement) && queue.takeExpiration(at: sample(200)) == nil
      })
      else { return .notVerified("the timer queue refused its storage") }
      if !cancellation { failures.append("generation-checked-cancellation-and-capacity") }

      guard let periodic: Bool = withTimerQueue(capacity: 2, domain: .monotonic, { queue in
        guard let key = queue.armPeriodic(
          first: 100, period: 50, at: sample(0), tolerance: .strict, cookie: 11)
        else { return false }
        guard let missed = queue.takeExpiration(at: sample(259)),
          missed.cookie == 11 && missed.expirations == 4 && missed.more,
          queue.takeExpiration(at: sample(299)) == nil,
          let next = queue.takeExpiration(at: sample(300)),
          next.cookie == 11 && next.expirations == 1 && next.more
        else { return false }
        return queue.cancel(key)
      })
      else { return .notVerified("the timer queue refused its storage") }
      if !periodic { failures.append("periodic-phase-and-expiration-count") }

      func constructs(_ domain: TimerDomain, _ binding: TimerClockBinding) -> Bool {
        withTimerQueue(capacity: 1, domain: domain, binding: binding, { queue in
          queue.count == 0
        }) ?? false
      }
      let bindings = constructs(.monotonic, .system)
        && constructs(.threadCpu, .thread(11))
        && constructs(.processCpu, .process(12))
        && !constructs(.threadCpu, .system)
        && !constructs(.threadCpu, .thread(0))
        && !constructs(.processCpu, .thread(11))
        && !constructs(.utc, .process(12))
      if !bindings { failures.append("cpu-clock-identity-binding") }

      guard let wakeAdmission: Bool = withTimerQueue(
        capacity: 2, domain: .monotonic, wakesSystem: true, { queue in
          guard let key = queue.arm(
            deadline: 1_000, at: sample(0), tolerance: .strict, cookie: 1,
            wakeSource: false)
          else { return false }
          guard queue.systemSleepAdmission == .admissible,
            queue.setWakeSource(key, true),
            queue.systemSleepAdmission == .refuseMonotonicWakeSource,
            queue.cancel(key),
            queue.systemSleepAdmission == .admissible
          else { return false }
          return true
        })
      else { return .notVerified("the timer queue refused its storage") }
      if !wakeAdmission { failures.append("monotonic-wake-source-refuses-sleep") }

      return timeOutcome(
        "timer-deadlines", failures.isEmpty, failures.joined(separator: ","),
        machineFaults: context.machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

func timeCases() -> [HostedCase] {
  [
    makeClockPageCase(),
    makeTimerDeadlinesCase(),
    makeHostedTimeCalibrationCase(),
  ]
}
