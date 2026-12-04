import KCore

/// What the next kernel finds when it was entered without a reset (section
/// 29.3 step 3): the state of section 6.6 as the previous kernel left it.
public struct HostedKernelEntry: Equatable, Sendable {
  /// The boot information block's address, as the entry register holds it.
  public let blockAddress: UInt64
  /// The CPU that made the jump, on which the next kernel starts. Every
  /// other CPU is held until that kernel starts it.
  public let cpu: Int
  /// The machine counter at the jump. The counter is not reset by it: a
  /// host-counter machine goes on counting by itself, and a manual-counter
  /// machine for the next kernel is created starting here.
  public let counter: UInt64
  /// When the previous kernel began quiescing, on the same counter, which
  /// the services-running target of section 29.3 step 4 is measured from.
  public let quiesceStarted: UInt64
  /// CPUs the previous kernel had parked and that are held now.
  public let heldCPUs: Int
  /// Counter ticks the hardware watchdog had left at the jump; nil when it
  /// was not counting. It goes on counting through the jump.
  public let watchdogRemaining: UInt64?
  /// Which entry without a reset of this domain it was, counting from one.
  public let sequence: UInt64
}

/// Why the jump into the next kernel was not made.
public enum HostedKernelEntryRefusal: UInt8, Equatable, Sendable {
  /// The calling host thread executes for no CPU of the machine.
  case notOnCPU
  /// The machine has reset or has already entered a next kernel.
  case machineEnded
  /// Ordinary interrupts are not masked on the calling CPU.
  case interruptsUnmasked
  /// Another CPU is online and neither parked nor stopped, or firmware is
  /// still starting one.
  case secondaryRunning
  /// Memory is in self-refresh for a suspend.
  case memoryInSelfRefresh
}

/// An armed watchdog on its way from one kernel to the next.
struct HostedCarriedWatchdog {
  var hardware: HostedWatchdogHardware
  var timeout: UInt64
  var deadline: UInt64
}

extension HostedResetDomain {
  /// How many times a kernel on this domain entered the next one without a
  /// reset.
  public var kernelEntryCount: UInt64 { withState { $0.entries } }

  /// The entry that started the current boot, reported once, as the entry
  /// register is read once. Nil when the boot came through firmware: a
  /// first power-on or a reset, which `takeResetIndication` tells apart.
  public func takeKernelEntry() -> HostedKernelEntry? {
    withState {
      let entry = $0.entry
      $0.entry = nil
      return entry
    }
  }

  func takeCarriedWatchdog() -> HostedCarriedWatchdog? {
    withState {
      let carried = $0.carriedWatchdog
      $0.carriedWatchdog = nil
      return carried
    }
  }

  /// The domain's machine entered its next kernel. Memory, the reserved
  /// region included, is as it was, and there is no reset to indicate.
  func recordKernelEntry(
    blockAddress: UInt64, cpu: Int, counter: UInt64, quiesceStarted: UInt64, heldCPUs: Int,
    watchdog: HostedCarriedWatchdog?
  ) {
    withState {
      $0.entries &+= 1
      $0.entry = HostedKernelEntry(
        blockAddress: blockAddress, cpu: cpu, counter: counter, quiesceStarted: quiesceStarted,
        heldCPUs: heldCPUs,
        watchdogRemaining: watchdog.map { $0.deadline > counter ? $0.deadline - counter : 0 },
        sequence: $0.entries)
      $0.carriedWatchdog = watchdog
      $0.detachForKernelEntry(at: counter)
    }
  }
}

extension HostedMachine {
  /// True once this machine's kernel has jumped into the next one. Like a
  /// machine that has reset, it brings no CPU online any more.
  public var hasEnteredNextKernel: Bool {
    resetState.loadSeqCst() & Self.enteredNextKernel != 0
  }

  /// Jumps into the next kernel without returning to firmware (section
  /// 29.3 step 3), with the boot information block at `blockAddress`. The
  /// jump is made only from the state section 6.6 enters a kernel in:
  /// ordinary interrupts masked on the calling CPU and every other CPU
  /// parked (`parkSecondaryCPUs`), stopped or offline, none of them on its
  /// way to an entry point (`startCPU`). Otherwise it is refused and
  /// nothing changes.
  ///
  /// Nil when the jump was made. This machine is then over: no CPU comes
  /// online on it, its parked CPUs stay held (they halt where they are
  /// parked until `powerOff`), and the next kernel is a new `HostedMachine`
  /// on `resetDomain`, which reads the entry with `takeKernelEntry`. No
  /// memory is touched, no reset is indicated, the counter is not reset,
  /// and an armed watchdog goes on counting against the next machine with
  /// the time it had left. The interrupt controller is not carried over:
  /// the next kernel programs its own, and a device that was not quiesced
  /// keeps doing whatever it was doing to the memory it was given.
  ///
  /// As with `reset`, a host thread cannot be ended from here: the caller
  /// returns and must execute nothing more of the old kernel.
  public func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) -> HostedKernelEntryRefusal? {
    guard let me = current() else { return .notOnCPU }
    guard resetState.loadSeqCst() == 0 else { return .machineEnded }
    guard me.mask != 0 else { return .interruptsUnmasked }
    guard suspend.selfRefresh.loadSeqCst() == 0 else { return .memoryInSelfRefresh }
    // Flag first, then the look at the CPUs: one coming online sets its
    // own flag first and then reads this one, so one of the two sees the
    // other.
    guard kernelHandoff.compareExchangeSeqCst(expected: 0, desired: 1).exchanged else {
      return .machineEnded
    }
    // A CPU firmware is still starting would arrive in the old kernel.
    guard !hasPendingStart else {
      kernelHandoff.storeSeqCst(0)
      return .secondaryRunning
    }
    var held: [HostedCPU] = []
    var secondaryRunning = false
    onlineCPUSet.forEach { index in
      guard !secondaryRunning else { return }
      let cpu = cpus[index]
      guard cpu !== me, cpu.onlineFlag.loadSeqCst() != 0 else { return }
      cpu.monitor.lock()
      let running = cpu.online && !cpu.parked && !cpu.stopped
      if cpu.online, !running { held.append(cpu) }
      cpu.monitor.unlock()
      if running { secondaryRunning = true }
    }
    guard !secondaryRunning else {
      kernelHandoff.storeSeqCst(0)
      return .secondaryRunning
    }
    // The watchdog's monitor makes the jump and an expiry one or the other.
    watchdog.monitor.lock()
    let now = counter()
    settleWatchdog(at: now)
    guard
      resetState.compareExchangeSeqCst(expected: 0, desired: 1 | Self.enteredNextKernel).exchanged
    else {
      watchdog.monitor.unlock()
      kernelHandoff.storeSeqCst(0)
      return .machineEnded
    }
    var carried: HostedCarriedWatchdog?
    if watchdog.armed {
      // A watchdog standing still under a paused machine counts on from
      // where it stood.
      let held = watchdog.frozenAt.map { now > $0 ? now - $0 : 0 } ?? 0
      let (deadline, overflow) = watchdog.deadline.addingReportingOverflow(held)
      carried = HostedCarriedWatchdog(
        hardware: watchdog.hardware, timeout: watchdog.timeout, deadline: overflow ? .max : deadline)
      // It counts against the next machine from here.
      watchdog.armed = false
      watchdog.deadline = .max
    }
    watchdog.monitor.unlock()
    // The parked CPUs leave their park for a machine that is over and
    // halt. Only the CPUs found online can be: none came online since.
    for cpu in held {
      cpu.monitor.lock()
      if cpu.online, !cpu.stopped {
        cpu.nonMaskable.insert(Self.stopVector)
        cpu.raiseAttention()
        cpu.monitor.broadcast()
      }
      cpu.monitor.unlock()
    }
    resetDomain.recordKernelEntry(
      blockAddress: blockAddress, cpu: me.index, counter: now, quiesceStarted: quiesceStarted,
      heldCPUs: held.count, watchdog: carried)
    return nil
  }
}

/// The hardware half of a soft reboot (section 29.3 step 3) in the shapes
/// the soft-reboot sequence asks of its platform (`SoftRebootPlatform` in
/// tarwin-update): the members that need nothing but the machine. The
/// kernel composition adds the applications, the boot set, the measurement
/// and the devices around it.
public struct HostedSoftRebootHardware: Sendable {
  public let machine: HostedMachine
  /// Host nanoseconds the secondary CPUs get to park.
  public var parkBound: UInt64
  /// Why the last `enterKernel` did not jump; nil when it did or none was
  /// tried. The sequence itself has no use for it, a test does.
  public private(set) var refusal: HostedKernelEntryRefusal?

  public init(machine: HostedMachine, parkBound: UInt64 = 1_000_000_000) {
    self.machine = machine
    self.parkBound = parkBound
  }

  /// The machine counter, read directly.
  public func now() -> UInt64 { machine.counter() }

  /// Masks ordinary interrupts on the calling CPU for good.
  public mutating func maskInterrupts() { _ = machine.maskInterrupts() }

  public mutating func parkSecondaryCPUs() -> Bool {
    machine.parkSecondaryCPUs(withinHostNanos: parkBound)
  }

  /// See `HostedMachine.enterKernel` for why this returns on a host.
  public mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) {
    refusal = machine.enterKernel(blockAddress: blockAddress, quiesceStarted: quiesceStarted)
  }
}
