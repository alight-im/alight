import KCore

// Tarwin §30.1: "A panic stops other CPUs, writes the panic record (section
// 28.4), and reboots." This file is that sequence. It runs with interrupts
// masked on whatever stack the failure left, takes no lock, allocates
// nothing and sleeps nowhere, and every wait in it is bounded, because the
// kernel state it runs on is by definition no longer trustworthy.
//
// The reboot is a reset through firmware and `tarboot`, never a soft reboot:
// `tarboot` decrements the tries of an unconfirmed slot before every boot
// (§6.5), so repeated panics before `tessera.init` confirms the slot exhaust
// its tries and the other slot is booted.

/// How far a panic has progressed. Stages only move forward.
public enum PanicStage: UInt32, Sendable, Equatable, Comparable {
  case idle = 0
  case stopping = 1
  case recording = 2
  case dumping = 3
  case resetting = 4
  case halted = 5
  @_semantics("tarwin.context.any")
  public static func < (a: PanicStage, b: PanicStage) -> Bool { a.rawValue < b.rawValue }
}

/// Where the panic record went (§28.4).
public enum PanicRecordOutcome: Sendable, Equatable {
  /// No record could be written; the previous committed record is intact.
  case unavailable
  /// Written to the reserved RAM region preserved across warm reset.
  case ramOnly
  /// Written to the RAM region and the firmware's persistent error store.
  case ramAndFirmware
}

/// Bounds on stopping the other CPUs. A CPU that has not answered the
/// maskable stop interrupt within `interruptNanoseconds` is sent an NMI or
/// pseudo-NMI and given `forcedNanoseconds` more. `pollLimit` bounds each
/// wait by iterations as well, so a clock that has stopped cannot hold the
/// panic path.
public struct PanicStopBudget: Sendable, Equatable {
  public let interruptNanoseconds: UInt64
  public let forcedNanoseconds: UInt64
  public let pollLimit: UInt64

  @_semantics("tarwin.context.any")
  public init?(interruptNanoseconds: UInt64, forcedNanoseconds: UInt64, pollLimit: UInt64) {
    guard interruptNanoseconds > 0, forcedNanoseconds > 0, pollLimit > 0 else { return nil }
    self.interruptNanoseconds = interruptNanoseconds
    self.forcedNanoseconds = forcedNanoseconds
    self.pollLimit = pollLimit
  }

  /// The train's budget: one second per phase.
  @_semantics("tarwin.context.any")
  public static var standard: PanicStopBudget {
    PanicStopBudget(
      unchecked: 1_000_000_000, forced: 1_000_000_000, pollLimit: 1 << 32)
  }
  @_semantics("tarwin.context.any")
  private init(unchecked interrupt: UInt64, forced: UInt64, pollLimit: UInt64) {
    interruptNanoseconds = interrupt
    forcedNanoseconds = forced
    self.pollLimit = pollLimit
  }
}

/// What the kernel composition supplies to the panic sequence. Every method
/// is called with interrupts masked, may be called on any CPU and stack, and
/// must neither block nor allocate.
public protocol PanicPlatform: ~Copyable {
  /// Mask every maskable interrupt on the calling CPU.
  @_semantics("tarwin.context.any")
  mutating func maskInterrupts()
  /// Monotonic time read directly from the counter, without the time page.
  @_semantics("tarwin.context.any")
  mutating func monotonicNow() -> UInt64
  /// One CPU relax (`yield`, `pause`) between polls.
  @_semantics("tarwin.context.any")
  mutating func relax()
  /// Whether the CPU was online when the panic began.
  @_semantics("tarwin.context.any")
  func isOnline(_ cpu: UInt32) -> Bool
  /// Write the calling CPU's registers and backtrace into its claimed slot.
  @_semantics("tarwin.context.any")
  mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea)
  /// Give the hardware watchdog one last service, so that a panic path that
  /// hangs is still reset. The watchdog is never serviced again.
  @_semantics("tarwin.context.any")
  mutating func extendWatchdog()
  /// Log the cause under category `panic`, so it is in the log tail the
  /// record keeps.
  @_semantics("tarwin.context.any")
  mutating func publish(_ cause: PanicCause, time: UInt64)
  /// Send the maskable stop interrupt to every online CPU but `cpu`.
  @_semantics("tarwin.context.any")
  mutating func requestStop(excluding cpu: UInt32)
  /// Send an NMI or pseudo-NMI stop to one CPU.
  @_semantics("tarwin.context.any")
  mutating func forceStop(_ cpu: UInt32)
  /// Write the panic record of section 28.4 from the stopped machine.
  @_semantics("tarwin.context.any")
  mutating func writeRecord(_ cause: PanicCause, from area: borrowing PanicCaptureArea)
    -> PanicRecordOutcome
  /// Debug images: write the full kernel memory dump through the polled
  /// storage writer (§28.4). Never called on a release image.
  @_semantics("tarwin.context.any")
  mutating func writeKernelDump() -> Bool
  /// Reset the machine through firmware, preserving the panic record region.
  /// Returns only if the reset could not be performed.
  @_semantics("tarwin.context.any")
  mutating func reset()
}

public enum PanicRole: Sendable, Equatable {
  /// This CPU owns the panic and ran the sequence from the start.
  case owner
  /// This CPU already owned the panic and failed again while in `stage`.
  case nested(during: PanicStage)
  /// Another CPU owns the panic; this one recorded itself and must halt.
  case parked(owner: UInt32)
}

/// What `PanicState.run` did. It returns only so that the caller can halt
/// the CPU: on `owner` and `nested` the reset did not take effect, and on
/// `parked` the owning CPU will reset the machine.
public struct PanicOutcome: Sendable, Equatable {
  public var role: PanicRole
  /// The cause the panic is recorded under: the first one.
  public var cause: PanicCause
  public var stoppedCPUs: UInt32 = 0
  public var unresponsiveCPUs: UInt32 = 0
  /// Nil when the recording stage did not run in this call.
  public var record: PanicRecordOutcome? = nil
  public var dumpWritten = false
  public var resetRequested = false
}

/// The machine's single panic state, in pinned kernel memory.
public struct PanicState: ~Copyable, Sendable {
  private let owner = KernelAtomicUInt32(0)
  private let stage = KernelAtomicUInt32(PanicStage.idle.rawValue)
  private let stopped = KernelAtomicUInt32(0)
  private let stopRetried = KernelAtomicUInt32(0)
  // The owning CPU's cause, kept so that a nested panic records the first
  // failure and not its own. Written before `stage` leaves idle and read
  // only by the owning CPU.
  private let cause0 = KernelAtomicUInt64(0)
  private let cause1 = KernelAtomicUInt64(0)
  private let cause2 = KernelAtomicUInt64(0)
  private let cause3 = KernelAtomicUInt64(0)
  private let cause4 = KernelAtomicUInt64(0)
  private let cause5 = KernelAtomicUInt64(0)
  private let cause6 = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// True once any CPU has panicked. Other subsystems use this to stop
  /// servicing the hardware watchdog and to refuse new work.
  @_semantics("tarwin.context.any")
  public var isPanicking: Bool { borrowing get { owner.loadAcquire() != 0 } }

  @_semantics("tarwin.context.any")
  public var currentStage: PanicStage {
    borrowing get { PanicStage(rawValue: stage.loadAcquire()) ?? .halted }
  }

  /// The CPU that owns the panic, if there is one.
  @_semantics("tarwin.context.any")
  public var owningCPU: UInt32? {
    borrowing get {
      let value = owner.loadAcquire()
      return value == 0 ? nil : value - 1
    }
  }

  /// Move to `target`. False when the panic is already past it, which only
  /// a pass that was itself interrupted by a nested panic can observe: the
  /// nested pass has finished the sequence, and this one has nothing to do.
  @_semantics("tarwin.context.any")
  private borrowing func enter(_ target: PanicStage) -> Bool {
    var current = stage.loadAcquire()
    while current <= target.rawValue {
      let result = stage.compareExchangeAcqRel(expected: current, desired: target.rawValue)
      if result.exchanged { return true }
      current = result.original
    }
    return false
  }

  @_semantics("tarwin.context.any")
  private borrowing func remember(_ cause: PanicCause, time: UInt64) {
    cause0.storeRelease(PanicCauseEncoding.word(cause, time, 0))
    cause1.storeRelease(PanicCauseEncoding.word(cause, time, 1))
    cause2.storeRelease(time)
    cause3.storeRelease(cause.pc)
    cause4.storeRelease(cause.address)
    cause5.storeRelease(cause.subject)
    cause6.storeRelease(cause.detail)
  }

  @_semantics("tarwin.context.any")
  private borrowing func remembered() -> PanicCause? {
    let head = cause0.loadAcquire()
    guard let reason = PanicReason(rawValue: UInt8(truncatingIfNeeded: head >> 40)),
      let code = PanicCode(rawValue: UInt16(truncatingIfNeeded: head >> 48))
    else { return nil }
    return PanicCause(code, reason, cpu: UInt32(truncatingIfNeeded: cause1.loadAcquire()),
      pc: cause3.loadAcquire(), address: cause4.loadAcquire(), subject: cause5.loadAcquire(),
      detail: cause6.loadAcquire())
  }

  @_semantics("tarwin.context.any")
  private borrowing func waitForStops<P: PanicPlatform & ~Copyable>(
    _ expected: UInt32, nanoseconds: UInt64, pollLimit: UInt64, _ platform: inout P
  ) {
    let start = platform.monotonicNow()
    var polls: UInt64 = 0
    while stopped.loadAcquire() < expected && polls < pollLimit {
      let now = platform.monotonicNow()
      // A clock that went backwards is as untrustworthy as one that stopped.
      if now < start || now - start >= nanoseconds { return }
      platform.relax()
      polls += 1
    }
  }

  /// A CPU's stop handler: the maskable stop interrupt or the NMI. Records
  /// the CPU and returns true when a panic is in progress, after which the
  /// caller must halt the CPU for good; returns false for a stop request
  /// with no panic behind it, which is ignored.
  @_semantics("tarwin.context.any")
  public borrowing func handleStop<P: PanicPlatform & ~Copyable>(
    cpu: UInt32, source: PanicStopSource, area: borrowing PanicCaptureArea, platform: inout P
  ) -> Bool {
    let current = owner.loadAcquire()
    guard current != 0 else { return false }
    // The owner records itself; an NMI that lands on it must not park it.
    guard current != cpu &+ 1 else { return false }
    platform.maskInterrupts()
    if area.begin(cpu: cpu) {
      platform.capture(cpu: cpu, into: area)
      if area.finish(cpu: cpu, source: source) { _ = stopped.wrappingAddRelease(1) }
    }
    return true
  }

  /// Panic. Call from the point of failure on the failing CPU. See
  /// `PanicOutcome` for what a return means; the caller halts the CPU.
  @_semantics("tarwin.context.any")
  public borrowing func run<P: PanicPlatform & ~Copyable>(
    _ cause: PanicCause, cpu: UInt32, image: KernelImageKind,
    area: borrowing PanicCaptureArea, budget: PanicStopBudget = .standard, platform: inout P
  ) -> PanicOutcome {
    platform.maskInterrupts()
    let claim = owner.compareExchangeAcqRel(expected: 0, desired: cpu &+ 1)
    var outcome = PanicOutcome(role: .owner, cause: cause)
    var next = PanicStage.stopping

    if !claim.exchanged {
      if claim.original != cpu &+ 1 {
        // Another CPU panicked first. Its cause is the record's; this CPU
        // contributes its registers and stops, without waiting for the
        // owner's stop interrupt.
        if area.begin(cpu: cpu) { platform.capture(cpu: cpu, into: area) }
        if area.finish(cpu: cpu, source: .concurrentPanic) { _ = stopped.wrappingAddRelease(1) }
        outcome.role = .parked(owner: claim.original - 1)
        return outcome
      }
      // This CPU failed again inside the panic path. The stage that was
      // running is not retried: continue with the one after it, under the
      // first cause. The one exception is stopping the other CPUs, which a
      // failure while capturing or logging must not prevent: that stage is
      // run once more, without the steps that come before the stop request.
      let during = currentStage
      outcome.role = .nested(during: during)
      if let first = remembered() { outcome.cause = first }
      guard during < .resetting else { return outcome }
      if during == .stopping && stopRetried.exchangeRelease(1) == 0 {
        next = .stopping
      } else {
        next = PanicStage(rawValue: during.rawValue + 1) ?? .resetting
      }
    }
    let recorded = outcome.cause
    let nested = outcome.role != .owner

    if next <= .stopping {
      guard enter(.stopping) else { return outcome }
      if !nested {
        let time = platform.monotonicNow()
        remember(recorded, time: time)
        platform.extendWatchdog()
        if area.begin(cpu: cpu) { platform.capture(cpu: cpu, into: area) }
        _ = area.finish(cpu: cpu, source: .panicking)
        // A pass that a nested panic interrupted finds the sequence already
        // finished by the nested pass, and must not repeat any of it.
        guard currentStage == .stopping else { return outcome }
        platform.publish(recorded, time: time)
        guard currentStage == .stopping else { return outcome }
      }

      var others: UInt32 = 0
      var index: UInt32 = 0
      while index < area.cpuCount {
        if index != cpu && platform.isOnline(index) { others += 1 }
        index += 1
      }
      if others > 0 {
        platform.requestStop(excluding: cpu)
        guard currentStage == .stopping else { return outcome }
        waitForStops(
          others, nanoseconds: budget.interruptNanoseconds, pollLimit: budget.pollLimit, &platform)
        if stopped.loadAcquire() < others {
          // Whoever has not answered is running with interrupts masked.
          index = 0
          while index < area.cpuCount {
            if index != cpu && platform.isOnline(index) && !area.isCaptured(cpu: index) {
              platform.forceStop(index)
            }
            index += 1
          }
          waitForStops(
            others, nanoseconds: budget.forcedNanoseconds, pollLimit: budget.pollLimit, &platform)
        }
      }
    }

    if next <= .recording {
      guard enter(.recording) else { return outcome }
      // Fix what the record will say about every CPU before reading any of
      // it: a CPU that answers from here on is too late.
      // After a nested panic the owner's own slot may still be claimed;
      // publish what it holds.
      _ = area.finish(cpu: cpu, source: .panicking)
      var index: UInt32 = 0
      while index < area.cpuCount {
        if index != cpu {
          switch area.seal(cpu: index, online: platform.isOnline(index)) {
          case .captured: outcome.stoppedCPUs += 1
          case .unresponsive: outcome.unresponsiveCPUs += 1
          case .offline: break
          }
        }
        index += 1
      }
      outcome.record = platform.writeRecord(recorded, from: area)
    }

    if next <= .dumping && image == .debug {
      guard enter(.dumping) else { return outcome }
      outcome.dumpWritten = platform.writeKernelDump()
    }

    guard enter(.resetting) else { return outcome }
    outcome.resetRequested = true
    platform.reset()
    // The reset did not take effect. The hardware watchdog, which nothing
    // services any more, is what resets the machine now.
    _ = enter(.halted)
    return outcome
  }
}
