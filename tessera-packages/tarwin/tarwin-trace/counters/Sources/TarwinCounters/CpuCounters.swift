// §28.3. One CPU's counters and the sessions scheduled on them. Every
// method runs on that CPU with interrupts masked: the context switch, the
// timer tick, the unit's overflow interrupt, and the session calls of the
// thread running there.
//
// A thread or process session holds a counter only while its target runs
// on the CPU; a system session holds one on every CPU from the first
// switch or tick after it starts. Counts are folded into the session's
// total when its counter is taken away, when it overflows, at each tick
// for system sessions, and when the session is read on this CPU.

struct CounterSlot {
  /// Record index plus one; zero when the slot is free.
  var record: UInt64 = 0
  var key: UInt64 = 0
  var token: UInt64 = 0
  /// The value the counter last started from.
  var base: UInt64 = 0
  var period: UInt64 = 0
  var mask: UInt64 = 0
  /// A statistical profiling extension samples for the session, apart from
  /// the counter, which then only counts.
  var detached = false
}

public struct CpuCounters<Hardware: CounterHardware & ~Copyable>: ~Copyable {
  public var hardware: Hardware
  public let sessions: CounterSessions
  var slots: InlineArray<64, CounterSlot>
  /// Slots holding a session, and those of them holding a system session.
  var busy: UInt64 = 0
  var pinned: UInt64 = 0
  var seen: UInt64 = 0
  var thread: UInt64 = 0
  var process: UInt64 = 0
  /// The probe instruction meter (section 27.2 rule 2): the slot it holds,
  /// or 255 while the CPU has no meter. The slot is never in `busy` — it
  /// holds no session — and is passed over for sessions at every claim. A
  /// hardware counter narrower than 64 bits wraps; `meterLast` and
  /// `meterTotal` widen it, and only the difference of two readings inside
  /// one hit is ever compared, so a wrap the widening missed while no hit
  /// ran corrupts no measurement.
  var meterSlot: UInt8 = 255
  var meterWidth: UInt8 = 0
  var meterLast: UInt64 = 0
  var meterTotal: UInt64 = 0

  /// Slots owned for the life of the machine composition by another
  /// CPU-local consumer, one bit per hardware slot. The hard-lockup
  /// watchdog is such an owner where its source is a performance counter.
  /// The reservation is construction evidence, never session state: it is
  /// part of every hardware claim alongside the counters sessions and the
  /// probe instruction meter already hold, so neither path can program,
  /// stop or fold a counter whose ownership belongs elsewhere.
  public let externallyReservedSlots: UInt64

  /// The bit of the meter's slot in a claim's busy mask.
  var meterBit: UInt64 { meterSlot == 255 ? 0 : 1 << UInt64(meterSlot) }

  public init(
    hardware: consuming Hardware, sessions: CounterSessions,
    externallyReservedSlots: UInt64 = 0
  ) {
    let hardwareReservations = hardware.externallyReservedSlots
    self.hardware = hardware
    self.sessions = sessions
    self.externallyReservedSlots = externallyReservedSlots | hardwareReservations
    slots = InlineArray(repeating: CounterSlot())
  }

  /// Counters holding a session now.
  public var scheduledCount: UInt64 { UInt64(busy.nonzeroBitCount) }

  // The value a counter starts from. A sampling counter starts what is
  // left of its period below its wrap: the period minus what the session
  // has counted past its last whole period, so a period runs on across
  // context switches and a thread with short time slices is sampled as
  // often per event as any other. A counting one narrower than 64 bits
  // starts 2^31 below its wrap and is folded at each overflow, so the
  // difference from its start is right modulo its width; a 64-bit one
  // starts at zero and never wraps. Every start value is therefore zero or
  // at most 2^31 below the wrap, which a unit that sign-extends 32-bit
  // writes can load.
  func startValue(width: UInt8, period: UInt64, record: UInt64) -> UInt64 {
    let below =
      period != 0 ? period - sessions.counted(record) % period : CounterSelection.maximumPeriod
    if width >= 64 { return period != 0 ? 0 &- below : 0 }
    return (1 << UInt64(width)) - below
  }

  mutating func scheduleIn(_ held: CounterSessions.Held, key: UInt64, pin: Bool) {
    let selection = held.selection
    // The unit chooses by event; whether the counter it chose can hold this
    // session is decided here, and a counter that cannot is passed over
    // for the unit's next choice. Without an overflow interrupt nothing
    // samples, and a narrow counter would wrap unseen.
    var passed = busy | meterBit | externallyReservedSlots
    var chosen: (slot: UInt8, width: UInt8)?
    while chosen == nil, let slot = hardware.claim(selection, busy: passed) {
      guard slot < 64, slot < hardware.slots, passed & (1 << UInt64(slot)) == 0 else { break }
      let width = hardware.width(slot)
      if width >= 32 && width <= 64
        && (hardware.overflowInterrupt || (selection.period == 0 && width >= 64))
      {
        chosen = (slot, width)
      } else {
        hardware.release(slot)
        passed |= 1 << UInt64(slot)
      }
    }
    guard let (slot, width) = chosen else {
      sessions.missed(held.index)
      sessions.unhold(held.index)
      return
    }
    // §28.3: a statistical profiling extension samples where there is one.
    // The period it is given runs on from the session's count, as the
    // counter's would.
    let detached =
      selection.period != 0
      && hardware.detachSampling(
        slot, selection,
        remaining: selection.period - sessions.counted(held.index) % selection.period)
    let value = startValue(
      width: width, period: detached ? 0 : selection.period, record: held.index)
    slots[Int(slot)] = CounterSlot(
      record: held.index + 1, key: key, token: held.token, base: value,
      period: selection.period,
      mask: width >= 64 ? ~UInt64(0) : (1 << UInt64(width)) - 1, detached: detached)
    busy |= 1 << UInt64(slot)
    if pin { pinned |= 1 << UInt64(slot) }
    hardware.start(slot, value: value, interrupt: hardware.overflowInterrupt)
  }

  /// Fold what `slot` counted since it last started; the counter keeps
  /// running from where it is.
  mutating func fold(_ slot: Int) {
    let now = hardware.read(UInt8(slot))
    let state = slots[slot]
    sessions.fold(state.record - 1, (now &- state.base) & state.mask)
    slots[slot].base = now
  }

  mutating func scheduleOut(_ slot: Int) {
    if slots[slot].detached { hardware.endSampling(UInt8(slot)) }
    hardware.stop(UInt8(slot))
    fold(slot)
    hardware.release(UInt8(slot))
    sessions.unhold(slots[slot].record - 1)
    slots[slot] = CounterSlot()
    busy &= ~(1 << UInt64(slot))
    pinned &= ~(1 << UInt64(slot))
  }

  func holds(_ index: UInt64) -> Bool {
    var remaining = busy
    while remaining != 0 {
      let slot = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      if slots[slot].record == index + 1 { return true }
    }
    return false
  }

  mutating func adopt(_ key: UInt64, pin: Bool) {
    // The visitor cannot mutate `self` while `sessions` is borrowed from
    // it, so the table handle is copied out first.
    let table = sessions
    var found: InlineArray<8, CounterSessions.Held?> = InlineArray(repeating: nil)
    var count = 0
    table.each(key) { held in
      found[count] = held
      count += 1
    }
    var index = 0
    while index < count {
      if let held = found[index] {
        if holds(held.index) { table.unhold(held.index) } else { scheduleIn(held, key: key, pin: pin) }
      }
      index += 1
    }
  }

  /// Let go of every counter whose session stopped or whose target is not
  /// the thread or process now on this CPU.
  mutating func dropStale() {
    var remaining = busy
    while remaining != 0 {
      let slot = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      let state = slots[slot]
      let scope = state.key >> 62
      let target = state.key & ((1 << 62) - 1)
      let wanted =
        scope == UInt64(CounterTargetScope.system.rawValue)
        || (scope == UInt64(CounterTargetScope.thread.rawValue) && target == thread)
        || (scope == UInt64(CounterTargetScope.process.rawValue) && target == process)
      if !wanted || !sessions.matches(state.record - 1, state.key) { scheduleOut(slot) }
    }
  }

  mutating func adoptCurrent() {
    if sessions.targeted != 0 {
      if thread != 0, let key = CounterSessions.key(.thread, thread) { adopt(key, pin: false) }
      if process != 0, let key = CounterSessions.key(.process, process) {
        adopt(key, pin: false)
      }
    }
    if let key = CounterSessions.key(.system, 0) { adopt(key, pin: true) }
  }

  /// The context switch: `thread` of `process` runs on this CPU from now
  /// on (zero and zero for the idle thread). With no session started and
  /// none scheduled here this is three compares.
  public mutating func switched(thread: UInt64, process: UInt64) {
    self.thread = thread
    self.process = process
    let change = sessions.change
    if busy == pinned && change == seen && sessions.targeted == 0 { return }
    seen = change
    dropStale()
    adoptCurrent()
  }

  /// The timer tick, and the remote call a stop sends to the CPUs still
  /// counting for a session: take up sessions started since the last look,
  /// let go of stopped ones, and fold the system sessions' counts so their
  /// totals are at most one tick behind.
  public mutating func reap() {
    let change = sessions.change
    if change != seen {
      seen = change
      dropStale()
      adoptCurrent()
    }
    var remaining = pinned
    while remaining != 0 {
      let slot = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      fold(slot)
    }
  }

  /// The unit's interrupts: a counter's overflow and a statistical
  /// profiling extension's. Each overflowed counter is folded and started
  /// again. For every sample of a session with a period, `sample` is called
  /// with its token while the interrupted context is still the one to
  /// record, and with what the extension recorded about the sampled
  /// operation when one sampled it (nil: the sample is the interrupted
  /// context itself).
  public mutating func overflow(_ sample: (UInt64, PreciseSample?) -> Void) {
    var recorded = hardware.sampled() & busy
    while recorded != 0 {
      let slot = recorded.trailingZeroBitCount
      recorded &= recorded - 1
      let state = slots[slot]
      guard state.detached else { continue }
      while let precise = hardware.takeSample(UInt8(slot)) {
        sessions.sampled(state.record - 1)
        sample(state.token, precise)
      }
    }
    var remaining = hardware.overflowed() & busy
    while remaining != 0 {
      let slot = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      hardware.stop(UInt8(slot))
      fold(slot)
      let state = slots[slot]
      let value = startValue(
        width: hardware.width(UInt8(slot)), period: state.detached ? 0 : state.period,
        record: state.record - 1)
      slots[slot].base = value
      if state.period != 0 && !state.detached {
        sessions.sampled(state.record - 1)
        sample(state.token, nil)
      }
      hardware.start(UInt8(slot), value: value, interrupt: true)
    }
  }

  /// Start a session and, when its target is what this CPU runs, count for
  /// it from now. Zero when the session cannot be started. `publishing`
  /// runs after the token exists but before its key becomes visible to any
  /// CPU's adoption scan, so a counter-overflow consumer can publish its
  /// reverse association before any CPU can deliver a sample for the token.
  public mutating func start(
    _ scope: CounterTargetScope, target: UInt64, _ selection: CounterSelection,
    publishing: (UInt64) -> Bool = { _ in true }
  ) -> UInt64 {
    let token = sessions.openUnpublished(scope, target: target, selection)
    if token == 0 { return 0 }
    guard publishing(token), sessions.publish(token, scope: scope, target: target) else {
      // No CPU's adoption scan can have seen the key yet: failed reverse
      // association is rolled back as an ordinary start failure, never as
      // an unsampleable live counter.
      _ = sessions.discardUnpublished(token)
      return 0
    }
    reap()
    return token
  }

  /// The session's count so far: its folded total, brought up to date for
  /// the part counted on this CPU.
  public mutating func read(_ token: UInt64) -> UInt64? {
    var remaining = busy
    while remaining != 0 {
      let slot = remaining.trailingZeroBitCount
      remaining &= remaining - 1
      if slots[slot].token == token { fold(slot) }
    }
    return sessions.total(token)
  }

  /// Stop a session. `elsewhere` is called when other CPUs still count for
  /// it and must make each of them run `reap` before it returns (a remote
  /// call to every online CPU). Nil when the token names no session, or
  /// when a CPU kept counting after `elsewhere`: the session then stays
  /// stopped and a later `stop` finishes it.
  public mutating func stop(_ token: UInt64, elsewhere: () -> Void) -> UInt64? {
    guard sessions.close(token) || sessions.isStopping(token) else { return nil }
    reap()
    if sessions.isScheduled(token) { elsewhere() }
    if case .finished(let total) = sessions.finish(token) { return total }
    return nil
  }

  // MARK: - The probe instruction meter (section 27.2 rule 2)

  /// Claim one counter for the probe instruction meter and start it
  /// counting retired kernel instructions, free-running, for the rest of
  /// the boot. The meter's slot is never given to a session again. False
  /// when the meter is already armed, when the unit cannot count
  /// instructions or when every counter is already a session's: the
  /// composition then has no run-time meter and a hit's bound is the
  /// verifier's alone, which section 27.2 rule 2 does not accept — a
  /// kernel without a meter does not attach probes.
  ///
  /// The meter counts kernel instructions only: no user code runs inside a
  /// hook hit, and what the hit is measured against is the work the CPU
  /// retires while the probe and its helpers run, interrupt handlers
  /// included.
  @discardableResult
  public mutating func armInstructionMeter() -> Bool {
    guard meterSlot == 255,
      let selection = CounterSelection(event: .instructions, user: false, kernel: true),
      let slot = hardware.claim(selection, busy: busy | externallyReservedSlots)
    else { return false }
    hardware.start(slot, value: 0, interrupt: false)
    meterSlot = slot
    meterWidth = hardware.width(slot)
    meterLast = 0
    meterTotal = 0
    return true
  }

  /// Whether this CPU's meter is armed.
  public var hasInstructionMeter: Bool { meterSlot != 255 }

  /// The CPU's retired-instruction total, widened past the hardware
  /// counter's width: what an observation platform's `retiredInstructions`
  /// reads before and after a probe hit. The two readings of one hit are at
  /// most the hit's bound apart — far inside half the width of even a
  /// 32-bit counter — so the wrapping difference is exact however long the
  /// counter ran between hits. Zero while the CPU has no meter, which the
  /// hit reads as a meter standing still: every hit then measures zero,
  /// never a false overrun, and the composition that arms no meter must
  /// not attach probes at all.
  ///
  /// Reads of one CPU are strictly sequential even when a hook hit
  /// interrupts another, so the widening needs no atomicity; the meter is
  /// never read for another CPU.
  public mutating func readInstructionMeter() -> UInt64 {
    guard meterSlot != 255 else { return 0 }
    let raw = hardware.read(meterSlot)
    let mask = meterWidth >= 64 ? ~UInt64(0) : (1 << UInt64(meterWidth)) - 1
    let delta = (raw &- meterLast) & mask
    meterLast = raw
    meterTotal &+= delta
    return meterTotal
  }
}
