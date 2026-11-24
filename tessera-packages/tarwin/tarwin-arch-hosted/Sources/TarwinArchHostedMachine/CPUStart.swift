import KCore

// Bringing up CPUs (Tarwin.md sections 6.6 and 6.7). The kernel is entered
// on one CPU with every other one held by firmware, and starts each of them
// with a firmware call that names an entry point and a context word: PSCI
// `CPU_ON` on aarch64, SBI HSM `hart_start` on rv64, the multiprocessor
// wakeup mailbox on x64. This is that firmware on the hosted machine. A
// started CPU arrives at its entry some time after the call returns, in the
// state `enter(cpu:)` gives it (ordinary interrupts masked, no per-CPU
// base, no execution control enabled), so what the kernel does first there
// is what it does first on hardware.

/// The firmware that holds and starts the machine's CPUs.
public struct HostedCPUStartFirmware: Equatable, Sendable {
  /// Counter ticks between an accepted start and the CPU executing at its
  /// entry point.
  public var startLatency: UInt64

  public init(startLatency: UInt64 = 0) { self.startLatency = startLatency }
}

/// What firmware says of one CPU, in PSCI's `AFFINITY_INFO` terms (SBI's
/// started, stopped and start-pending).
public enum HostedCPUPowerState: Equatable, Sendable {
  /// A host thread executes for the CPU, stopped by another CPU or not.
  case on
  case off
  /// A start was accepted and the CPU has not reached its entry point.
  case onPending
}

/// Firmware's answer to a start request.
public enum HostedCPUStartStatus: Equatable, Sendable {
  /// The CPU will arrive at the entry point; it has not yet.
  case success
  /// The CPU is on, the caller's own included.
  case alreadyOn
  /// An earlier start of the CPU has not completed.
  case onPending
  /// The machine has no such CPU.
  case invalidParameters
  /// Nothing the kernel declared is at the entry address.
  case invalidAddress
  /// Firmware refuses: the caller executes for no CPU of the machine, the
  /// machine is over or is entering its next kernel, or the platform
  /// denies this CPU.
  case denied
  /// Firmware failed; nothing was started.
  case internalFailure
  /// The machine has no start firmware.
  case notSupported
}

/// What is wrong with one CPU's start, said by a test as the hardware.
public enum HostedCPUStartFault: Equatable, Sendable {
  /// Firmware answers `denied`.
  case denied
  /// Firmware answers `internalFailure`.
  case internalFailure
  /// Firmware accepts the start and the CPU never reaches its entry point:
  /// it stays `onPending` for the rest of the machine's life, which a
  /// kernel finds only by giving up waiting.
  case neverArrives
}

final class HostedCPUStartState: @unchecked Sendable {
  struct PerCPU {
    var pending = false
    var fault: HostedCPUStartFault?
    var arrivals: UInt64 = 0
    var failures: UInt64 = 0
    /// The host thread of the CPU's latest start.
    var thread: HostThreadHandle?
  }

  let monitor = HostMonitor()
  var firmware: HostedCPUStartFirmware?
  var entries: [UInt64: @Sendable (UInt64) -> Void] = [:]
  var cpus: [PerCPU] = []
  /// Whether firmware has accepted a start.
  var requested = false
  /// CPUs that are `onPending`.
  var pendingCount = 0
}

extension HostedMachine {
  /// Gives the machine its start firmware, or takes it away with nil. A
  /// test says this as the platform, before the kernel asks for anything:
  /// false, changing nothing, once a start has been accepted.
  @discardableResult
  public func installStartFirmware(_ firmware: HostedCPUStartFirmware?) -> Bool {
    cpuStart.monitor.lock()
    defer { cpuStart.monitor.unlock() }
    guard !cpuStart.requested else { return false }
    cpuStart.firmware = firmware
    if cpuStart.cpus.isEmpty {
      cpuStart.cpus = Array(repeating: HostedCPUStartState.PerCPU(), count: cpuCount)
    }
    return true
  }

  /// The start firmware the machine has, nil for none.
  public var startFirmware: HostedCPUStartFirmware? {
    cpuStart.monitor.withLock { cpuStart.firmware }
  }

  /// Says what is wrong with a CPU's start, nil for nothing. False for a
  /// CPU the machine does not have or a machine without start firmware. A
  /// start already accepted is not changed.
  @discardableResult
  public func setCPUStartFault(_ fault: HostedCPUStartFault?, cpu: Int) -> Bool {
    cpuStart.monitor.lock()
    defer { cpuStart.monitor.unlock() }
    guard cpuStart.firmware != nil, cpu >= 0, cpu < cpuCount else { return false }
    cpuStart.cpus[cpu].fault = fault
    return true
  }

  /// Declares the kernel code a started CPU can be sent to: `body` is what
  /// executes at `address`, with the context word of the start request. A
  /// CPU that returns from it goes off. False for an address that is not
  /// aligned for an instruction or that already has an entry.
  @discardableResult
  public func declareSecondaryEntry(
    at address: UInt64, _ body: @escaping @Sendable (_ context: UInt64) -> Void
  ) -> Bool {
    guard address & 3 == 0 else { return false }
    cpuStart.monitor.lock()
    defer { cpuStart.monitor.unlock() }
    guard cpuStart.entries[address] == nil else { return false }
    cpuStart.entries[address] = body
    return true
  }

  /// The firmware call that starts a CPU (section 6.7), made on a CPU of
  /// the machine. It does not wait: on `success` the target is
  /// `onPending`, and executes at `entry` with `context` one start latency
  /// later, on a host thread of its own. Every other answer started
  /// nothing.
  public func startCPU(_ target: Int, entry: UInt64, context: UInt64) -> HostedCPUStartStatus {
    guard current() != nil, resetState.loadSeqCst() == 0 else {
      return cpuStart.monitor.withLock { cpuStart.firmware } == nil ? .notSupported : .denied
    }
    let now = counter()
    cpuStart.monitor.lock()
    guard let firmware = cpuStart.firmware else {
      cpuStart.monitor.unlock()
      return .notSupported
    }
    // Under the monitor: a jump into the next kernel raises its flag and
    // then looks for pending starts here, so one of the two sees the other.
    guard kernelHandoff.loadSeqCst() == 0 else {
      cpuStart.monitor.unlock()
      return .denied
    }
    guard target >= 0, target < cpuCount else {
      cpuStart.monitor.unlock()
      return .invalidParameters
    }
    let cpu = cpus[target]
    if cpu.onlineFlag.loadSeqCst() != 0 {
      cpuStart.monitor.unlock()
      return .alreadyOn
    }
    if cpuStart.cpus[target].pending {
      cpuStart.monitor.unlock()
      return .onPending
    }
    guard let body = cpuStart.entries[entry] else {
      cpuStart.monitor.unlock()
      return .invalidAddress
    }
    switch cpuStart.cpus[target].fault {
    case .denied:
      cpuStart.monitor.unlock()
      return .denied
    case .internalFailure:
      cpuStart.monitor.unlock()
      return .internalFailure
    case .neverArrives:
      cpuStart.cpus[target].pending = true
      cpuStart.pendingCount += 1
      cpuStart.requested = true
      cpuStart.monitor.unlock()
      return .success
    case nil:
      break
    }
    let (due, overflow) = now.addingReportingOverflow(firmware.startLatency)
    let thread = HostThreadHandle(stack: nil) { [self] in
      arrive(cpu, at: overflow ? .max : due, body: body, context: context)
    }
    guard let thread else {
      // The host could not give the CPU a thread.
      cpuStart.monitor.unlock()
      return .internalFailure
    }
    // The thread of an earlier start has left the CPU, or the CPU would be
    // on; it is about to finish.
    let earlier = cpuStart.cpus[target].thread
    cpuStart.cpus[target].thread = thread
    cpuStart.cpus[target].pending = true
    cpuStart.pendingCount += 1
    cpuStart.requested = true
    cpuStart.monitor.unlock()
    earlier?.join()
    return .success
  }

  /// A started CPU's host thread: the start latency, then the entry point.
  private func arrive(
    _ cpu: HostedCPU, at due: UInt64, body: @Sendable (UInt64) -> Void, context: UInt64
  ) {
    cpu.monitor.lock()
    while resetState.loadSeqCst() == 0, clock.now() < due {
      if manual { cpu.monitor.wait() } else { cpu.monitor.wait(untilHostNanos: due) }
    }
    cpu.monitor.unlock()
    // Refused when the machine is over, memory is in self-refresh, or the
    // CPU was brought online some other way meanwhile.
    let entered = enter(cpu: cpu.index)
    // The start request is waiting on nothing from here; its caller, who
    // may be reading the CPU's state, is told once the CPU is online.
    cpuStart.monitor.lock()
    cpuStart.cpus[cpu.index].pending = false
    cpuStart.pendingCount -= 1
    if entered {
      cpuStart.cpus[cpu.index].arrivals &+= 1
    } else {
      cpuStart.cpus[cpu.index].failures &+= 1
    }
    cpuStart.monitor.broadcast()
    cpuStart.monitor.unlock()
    guard entered else { return }
    body(context)
    leave()
  }

  /// What firmware says of a CPU; nil for one the machine does not have.
  /// It is the machine's fact, with or without start firmware.
  public func cpuPowerState(_ cpu: Int) -> HostedCPUPowerState? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    if cpus[cpu].onlineFlag.loadSeqCst() != 0 { return .on }
    cpuStart.monitor.lock()
    let pending = !cpuStart.cpus.isEmpty && cpuStart.cpus[cpu].pending
    cpuStart.monitor.unlock()
    if pending { return .onPending }
    // It may have arrived between the two looks.
    return cpus[cpu].onlineFlag.loadSeqCst() != 0 ? .on : .off
  }

  /// How many times firmware has put the CPU at an entry point.
  public func cpuStartCount(cpu: Int) -> UInt64 {
    cpuStart.monitor.withLock {
      cpu >= 0 && cpu < cpuStart.cpus.count ? cpuStart.cpus[cpu].arrivals : 0
    }
  }

  /// How many accepted starts of the CPU ended without it reaching its
  /// entry point: the machine was over by then, memory was in self-refresh
  /// (section 26.1), or the CPU had been brought online another way.
  public func cpuStartFailureCount(cpu: Int) -> UInt64 {
    cpuStart.monitor.withLock {
      cpu >= 0 && cpu < cpuStart.cpus.count ? cpuStart.cpus[cpu].failures : 0
    }
  }

  /// Waits until no start firmware accepted is still on its way, other
  /// than those that never arrive, and every CPU it started has gone off
  /// again, then gives their host threads back. This is the host test's
  /// teardown, not a kernel operation, and must not be called on a thread
  /// that executes for a CPU firmware started.
  public func joinStartedCPUs() {
    var threads: [HostThreadHandle] = []
    cpuStart.monitor.lock()
    for index in cpuStart.cpus.indices {
      if let thread = cpuStart.cpus[index].thread, !thread.isCallingThread {
        threads.append(thread)
        cpuStart.cpus[index].thread = nil
      }
    }
    cpuStart.monitor.unlock()
    for thread in threads { thread.join() }
  }

  /// Whether any CPU is on its way to an entry point of this kernel.
  var hasPendingStart: Bool { cpuStart.monitor.withLock { cpuStart.pendingCount != 0 } }

  /// Wakes the starts that are still waiting out their latency. Called
  /// once the machine is over, so that none outlives it.
  func abandonPendingStarts() {
    for cpu in cpus {
      cpu.monitor.lock()
      cpu.monitor.broadcast()
      cpu.monitor.unlock()
    }
  }
}
