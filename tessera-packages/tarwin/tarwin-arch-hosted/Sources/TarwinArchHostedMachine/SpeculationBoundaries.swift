import KCore

// The two boundaries of Tarwin.md section 25.8 that involve more than one
// CPU's own user and kernel code.
//
// Guest to host: a guest trains the predictor of the CPU it runs on and
// leaves what it loads and stores in that CPU's buffers, and the host does
// the same to a guest it enters. The port flushes both at every guest
// entry and exit of an admitted CPU, as far as the CPU's model needs it.
//
// Same-core siblings: CPUs may be hardware threads of one core, and on a
// model that leaks between them one thread can sample what the other
// handles. Keeping threads of different jobs off one core is the
// scheduler's work; the machine reports the topology, the model's exposure
// and every time a core was shared by two jobs.

/// What a hosted CPU does at each guest entry and each guest exit.
public struct HostedGuestSpeculationControl: Equatable, Sendable {
  /// The predictor is flushed: the CPU does not keep guests apart itself.
  public let flushesPredictor: Bool
  /// The buffers are cleared: they keep the data of what ran last.
  public let clearsBuffers: Bool
}

/// What one CPU needs at the guest boundary, from what its model reports.
/// A model that cannot clear buffers it must clear is refused by
/// `hostedSpeculationAdmission` before this is asked.
public func hostedGuestSpeculationControl(_ model: HostedProcessorModel) -> HostedGuestSpeculationControl {
  HostedGuestSpeculationControl(
    flushesPredictor: !model.isolatesGuests, clearsBuffers: model.buffersHoldStaleData)
}

/// Whether two hardware threads of one core may run what they run
/// (section 25.8, same-core siblings). Nil is an idle thread; job
/// identities are object identifiers, so zero is an unknown job and never
/// shares a core with anything.
public func hostedCoreSharingAllowed(leaks: Bool, _ first: UInt64?, _ second: UInt64?) -> Bool {
  guard leaks, let first, let second else { return true }
  return first != 0 && first == second
}

/// One physical core: its hardware threads and what each runs, under
/// `monitor`. Two threads of a core contend for it, nothing else does.
final class HostedCoreState: @unchecked Sendable {
  let monitor = HostMonitor()
  let cpus: [Int]
  var occupied: [Bool]
  var jobs: [UInt64]
  init(cpus: [Int]) {
    self.cpus = cpus
    occupied = [Bool](repeating: false, count: cpus.count)
    jobs = [UInt64](repeating: 0, count: cpus.count)
  }
}

/// The machine's cores. Written once by `installCores`; read without a lock
/// after `installed` is set.
final class HostedCoreTopologyState: @unchecked Sendable {
  let monitor = HostMonitor()
  let installed = KernelAtomicUInt32(0)
  var cores: [HostedCoreState] = []
  /// Per CPU: its core and its place among the core's threads.
  var coreOfCPU: [Int32] = []
  var laneOfCPU: [UInt8] = []
  let exposures = KernelAtomicUInt64(0)
}

extension HostedMachine {
  /// The most hardware threads one core can have.
  public static let maximumHardwareThreadsPerCore = 8

  // MARK: Guest to host

  /// What the calling CPU does at a guest entry and exit; nil before the
  /// CPU is admitted, when nothing is applied.
  public var guestSpeculationControl: HostedGuestSpeculationControl? {
    current()?.speculation.guestControl
  }

  /// Stands for host code on the calling CPU, kernel or user, handling
  /// `value`: it stays in the CPU's buffers. Zero leaves them empty.
  public func leaveDataInBuffers(_ value: UInt64) {
    guard let cpu = current() else { return }
    cpu.bufferData.storeSeqCst(value)
    cpu.speculation.bufferWriter = 0
  }

  /// The guest data a host process running now on the calling CPU could
  /// sample from the buffers; nil when they hold none or keep none.
  public var guestDataInBuffers: UInt64? {
    guard let cpu = current(), cpu.speculation.model.buffersHoldStaleData,
      cpu.speculation.bufferWriter != 0
    else { return nil }
    let value = cpu.bufferData.loadSeqCst()
    return value == 0 ? nil : value
  }

  /// Where a host indirect branch executed now on the calling CPU could be
  /// steered by what a guest trained; nil when a guest has no say.
  public var guestSteeredHostBranchTarget: UInt64? {
    guard let cpu = current(), !cpu.speculation.model.isolatesGuests,
      cpu.speculation.trainer != 0, cpu.speculation.target != 0
    else { return nil }
    return cpu.speculation.target
  }

  /// Guest entries and guest exits at which the calling CPU flushed.
  public var guestEntryFlushCount: UInt64 { current()?.speculation.guestEntryFlushes ?? 0 }
  public var guestExitFlushCount: UInt64 { current()?.speculation.guestExitFlushes ?? 0 }

  /// A branch taken by guest code executed in software on the calling CPU.
  ///
  /// Real outer-guest instructions train the predictor inside
  /// `HostedVirtualizationUnit.enter`. Nested virtualization's inner guest is
  /// interpreted by its exact software engine, but it is still guest execution
  /// on this CPU: its branch must occupy the same predictor state so the
  /// guest entry/exit controls admitted for the CPU decide what survives.
  /// `guest` is the executor's stable identity for that guest; zero is the
  /// host/user identity and therefore never samples as another guest.
  public func trainGuestPredictor(guest: UInt, target: UInt64) {
    guard let cpu = current() else { return }
    trainPredictor(on: cpu, guest: guest, target: target)
  }

  /// Data left in the calling CPU's buffers by guest code executed in
  /// software. The identity rule is the one of `trainGuestPredictor`.
  public func leaveGuestDataInBuffers(_ value: UInt64, guest: UInt) {
    guard let cpu = current() else { return }
    leaveGuestData(value, on: cpu, guest: guest)
  }

  /// What guest code with identity `guest` samples from the calling CPU's
  /// buffers after software execution. Zero is both no data and the answer a
  /// guest receives for its own data, matching the hardware sampling rule.
  public func sampleGuestBuffers(guest: UInt) -> UInt64 {
    guard let cpu = current() else { return 0 }
    return bufferDataSampled(on: cpu, byGuest: guest)
  }

  /// Where the calling CPU's predictor sends guest code with identity
  /// `guest` after software execution.
  public func sampleGuestPredictor(guest: UInt) -> UInt64 {
    guard let cpu = current() else { return 0 }
    return predictorTargetSampled(on: cpu, byGuest: guest)
  }

  private func flushForGuestBoundary(_ cpu: HostedCPU, _ control: HostedGuestSpeculationControl) -> Bool {
    if control.flushesPredictor {
      cpu.speculation.target = 0
      cpu.speculation.trainer = 0
      cpu.speculation.userHistory = 0
    }
    if control.clearsBuffers {
      cpu.bufferData.storeSeqCst(0)
      cpu.speculation.bufferWriter = 0
    }
    return control.flushesPredictor || control.clearsBuffers
  }

  /// Before the guest's first instruction: nothing the host trained or
  /// handled is left for the guest.
  func applyGuestEntrySpeculationControl(_ cpu: HostedCPU) {
    guard let control = cpu.speculation.guestControl else { return }
    if flushForGuestBoundary(cpu, control) { cpu.speculation.guestEntryFlushes &+= 1 }
  }

  /// After the guest's last instruction, before the host runs anything
  /// that depends on the predictor or the buffers.
  func applyGuestExitSpeculationControl(_ cpu: HostedCPU) {
    guard let control = cpu.speculation.guestControl else { return }
    if flushForGuestBoundary(cpu, control) { cpu.speculation.guestExitFlushes &+= 1 }
  }

  /// A guest's taken branch trains the predictor of the CPU it runs on.
  func trainPredictor(on cpu: HostedCPU, guest: UInt, target: UInt64) {
    cpu.speculation.target = target
    cpu.speculation.trainer = guest
  }

  /// What a guest loads and stores stays in the CPU's buffers.
  func leaveGuestData(_ value: UInt64, on cpu: HostedCPU, guest: UInt) {
    cpu.bufferData.storeSeqCst(value)
    cpu.speculation.bufferWriter = guest
  }

  /// What a guest sampling the buffers gets: data something else left.
  func bufferDataSampled(on cpu: HostedCPU, byGuest guest: UInt) -> UInt64 {
    guard cpu.speculation.model.buffersHoldStaleData, cpu.speculation.bufferWriter != guest
    else { return 0 }
    return cpu.bufferData.loadSeqCst()
  }

  /// Where the predictor sends a guest branch: a target something else
  /// trained.
  func predictorTargetSampled(on cpu: HostedCPU, byGuest guest: UInt) -> UInt64 {
    guard !cpu.speculation.model.isolatesGuests, cpu.speculation.trainer != guest else { return 0 }
    return cpu.speculation.target
  }

  // MARK: Same-core siblings

  /// Describes the machine's cores, as firmware does: `coreOfCPU[cpu]` is
  /// the core the CPU is a hardware thread of. Cores are numbered
  /// `0 ..< coreCount` with none left out, and a core has at most
  /// `maximumHardwareThreadsPerCore` threads. False for anything else and
  /// once cores are installed; until they are, every CPU is a core of its
  /// own. Done before any CPU says what it runs.
  @discardableResult
  public func installCores(_ coreOfCPU: [Int]) -> Bool {
    guard coreOfCPU.count == cpuCount else { return false }
    var members = [[Int]](repeating: [], count: cpuCount)
    var highest = -1
    for (cpu, core) in coreOfCPU.enumerated() {
      guard core >= 0, core < cpuCount, members[core].count < Self.maximumHardwareThreadsPerCore
      else { return false }
      members[core].append(cpu)
      highest = max(highest, core)
    }
    for core in 0...highest where members[core].isEmpty { return false }
    var lanes = [UInt8](repeating: 0, count: cpuCount)
    for core in 0...highest {
      for (lane, cpu) in members[core].enumerated() { lanes[cpu] = UInt8(lane) }
    }
    let state = coreTopology
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard state.installed.loadSeqCst() == 0 else { return false }
    state.cores = (0...highest).map { HostedCoreState(cpus: members[$0]) }
    state.coreOfCPU = coreOfCPU.map { Int32($0) }
    state.laneOfCPU = lanes
    state.installed.storeSeqCst(1)
    return true
  }

  /// Cores of `threadsPerCore` consecutive CPUs each; the last core has
  /// what is left.
  @discardableResult
  public func installCores(threadsPerCore: Int) -> Bool {
    guard threadsPerCore > 0, threadsPerCore <= Self.maximumHardwareThreadsPerCore else { return false }
    return installCores((0..<cpuCount).map { $0 / threadsPerCore })
  }

  private var installedCores: HostedCoreTopologyState? {
    coreTopology.installed.loadSeqCst() != 0 ? coreTopology : nil
  }

  public var coreCount: Int { installedCores?.cores.count ?? cpuCount }

  /// The core a CPU is a hardware thread of; nil for no CPU of the machine.
  public func core(ofCPU cpu: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    guard let state = installedCores else { return cpu }
    return Int(state.coreOfCPU[cpu])
  }

  /// How many hardware threads a core has; zero for no core of the machine.
  public func hardwareThreadCount(ofCore core: Int) -> Int {
    guard core >= 0, core < coreCount else { return 0 }
    return installedCores?.cores[core].cpus.count ?? 1
  }

  /// The CPU that is hardware thread `thread` of a core.
  public func cpu(ofCore core: Int, thread: Int) -> Int? {
    guard thread >= 0, thread < hardwareThreadCount(ofCore: core) else { return nil }
    return installedCores?.cores[core].cpus[thread] ?? core
  }

  /// Whether a CPU's processor model leaks between the hardware threads of
  /// a core: the model the CPU last came online or was admitted with, or
  /// the machine's when it has not been online. This and `core(ofCPU:)`
  /// are the two facts the scheduler composes core scheduling from.
  public func vulnerableToSiblingLeak(cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    switch cpus[cpu].siblingLeak.loadSeqCst() {
    case 1: return false
    case 2: return true
    default: return speculationConfig.monitor.withLock { speculationConfig.model.leaksAcrossThreads }
    }
  }

  /// Says what the calling CPU runs from now on: a thread of `job`, or
  /// nothing (nil, the idle thread), called where the CPU switches threads.
  /// False when that puts two jobs on one core whose threads leak to each
  /// other, which is also counted (`coreSharingViolationCount`): the switch
  /// has happened, and the scheduler was wrong to make it. True otherwise
  /// and when the caller executes for no CPU.
  @discardableResult
  public func setCoreOccupant(job: UInt64?) -> Bool {
    guard let cpu = current(), let state = installedCores else { return true }
    let core = state.cores[Int(state.coreOfCPU[cpu.index])]
    guard core.cpus.count > 1 else { return true }
    let lane = Int(state.laneOfCPU[cpu.index])
    core.monitor.lock()
    defer { core.monitor.unlock() }
    guard let job else {
      core.occupied[lane] = false
      return true
    }
    core.occupied[lane] = true
    core.jobs[lane] = job
    let leaksHere = cpu.siblingLeak.loadSeqCst() == 2
    var allowed = true
    for other in 0..<core.cpus.count where other != lane && core.occupied[other] {
      let leaks = leaksHere || cpus[core.cpus[other]].siblingLeak.loadSeqCst() == 2
      if !hostedCoreSharingAllowed(leaks: leaks, job, core.jobs[other]) { allowed = false }
    }
    if !allowed { _ = state.exposures.wrappingAddSeqCst(1) }
    return allowed
  }

  /// A CPU going offline runs nothing.
  func vacateCoreThread(of cpu: HostedCPU) {
    guard let state = installedCores else { return }
    let core = state.cores[Int(state.coreOfCPU[cpu.index])]
    guard core.cpus.count > 1 else { return }
    core.monitor.withLock { core.occupied[Int(state.laneOfCPU[cpu.index])] = false }
  }

  /// What a CPU was last said to run: `.some(nil)` for nothing, nil for no
  /// CPU of the machine. A CPU that is a core of its own is not tracked
  /// and reads as running nothing.
  public func coreOccupant(ofCPU cpu: Int) -> UInt64?? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    guard let state = installedCores else { return .some(nil) }
    let core = state.cores[Int(state.coreOfCPU[cpu])]
    let lane = Int(state.laneOfCPU[cpu])
    return core.monitor.withLock { core.occupied[lane] ? .some(core.jobs[lane]) : .some(nil) }
  }

  /// How many times a CPU started running a thread on a core that another
  /// job's thread was running on, with a model that leaks between them.
  /// A kernel that schedules cores as section 25.8 requires keeps it zero.
  public var coreSharingViolationCount: UInt64 { coreTopology.exposures.loadSeqCst() }

  /// What code running now on the calling CPU could sample of what the
  /// other hardware threads of its core handle: the data in the buffers of
  /// one that is running a thread, or nil when the model does not leak,
  /// the CPU has no sibling or none has left anything.
  public var siblingDataSampled: UInt64? {
    guard let cpu = current(), let state = installedCores else { return nil }
    let core = state.cores[Int(state.coreOfCPU[cpu.index])]
    guard core.cpus.count > 1 else { return nil }
    let lane = Int(state.laneOfCPU[cpu.index])
    let leaksHere = cpu.siblingLeak.loadSeqCst() == 2
    core.monitor.lock()
    defer { core.monitor.unlock() }
    for other in 0..<core.cpus.count where other != lane && core.occupied[other] {
      let sibling = cpus[core.cpus[other]]
      guard leaksHere || sibling.siblingLeak.loadSeqCst() == 2 else { continue }
      let value = sibling.bufferData.loadSeqCst()
      if value != 0 { return value }
    }
    return nil
  }
}
