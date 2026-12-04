// The owner of one running machine on the native hypervisor: which vCPUs
// exist, what ended the machine, and making every vCPU thread return once
// it has ended. Device models, firmware and exit dispatch are
// `TvmmMachineRuntime`'s; threads and locks are the embedder's.

/// The machine's serialized lane. Everything that touches the runtime, a
/// device model or a stopped vCPU's registers runs inside `serialized`,
/// one body at a time. Bodies do not nest. It is a monitor: a body may
/// give the lane up until the next `wakeAll` (a lock and a condition
/// variable on a hosted embedder).
public protocol TvmmMachineLane: AnyObject {
  func serialized<T>(_ body: () -> T) -> T
  /// Inside a body: leave the lane, sleep until `wakeAll` is next called
  /// and re-enter. May return early; callers re-check what they wait for.
  func sleep()
  /// Inside a body: end every `sleep` in progress.
  func wakeAll()
}

/// Why a machine stopped. The first cause wins; later ones are the echo of
/// stopping it.
public enum TvmmMachineEnd: Equatable, Sendable {
  case shutdown
  case reset(type: UInt32, cookie: UInt64)
  case fault(TvmmMachineFault)
  /// `run` failed, or returned a record the kernel cannot produce.
  case hypervisorFailure(cpu: Int)
  /// The embedder asked for the stop (`TvmmNativeMachine.stop`).
  case stopped
}

/// How one vCPU thread's loop ended.
public enum TvmmCpuEnd: Equatable, Sendable {
  /// The machine ended; this thread has nothing more to run.
  case machine(TvmmMachineEnd)
  /// There is no such vCPU, or the machine has no runtime yet.
  case notRunnable
}

public final class TvmmNativeMachine {
  public let topology: MachineCpuTopology
  /// The `VirtualMachine` handle. The embedder closes it after every vCPU
  /// thread has returned.
  public let handle: UInt64
  private let createCpu: (UInt64, UInt64) -> Result<UInt64, TvmmHypervisorError>
  private let port: any TvmmHypervisorPort
  private let lane: any TvmmMachineLane

  // Lane state.
  private var cpus: [TvmmNativeCpu?]
  private var runtime: TvmmMachineRuntime?
  private var end: TvmmMachineEnd?
  /// vCPU threads asleep on the lane because their CPU is powered off.
  private var poweredOffSleepers = 0
  /// vCPU threads inside `runCpu`.
  private var runners = 0
  /// What each vCPU's own thread is to do with its stopped, settled vCPU
  /// while the machine is held stopped (`withStoppedCpus`).
  private var stoppedWork: ((TvmmNativeCpu) -> Bool)?
  private var stopGeneration: UInt64 = 0
  private var stopSeen: [UInt64]
  private var stopAnswers = 0
  private var stopRefused = false

  public init<Gate: TvmmCallGate>(
    hypervisor: TvmmNativeHypervisor<Gate>, handle: UInt64, topology: MachineCpuTopology,
    lane: any TvmmMachineLane
  ) {
    self.topology = topology
    self.handle = handle
    self.lane = lane
    port = hypervisor
    createCpu = { hypervisor.createCpu(machine: $0, index: $1) }
    cpus = [TvmmNativeCpu?](repeating: nil, count: topology.maximumCount)
    stopSeen = [UInt64](repeating: 0, count: topology.maximumCount)
  }

  /// Create vCPU `index`. The calling thread becomes the only one that can
  /// run it, so each vCPU's own thread calls this. A CPU past the boot set
  /// is offered to the guest as present and powered off; made after the
  /// runtime is attached it is a hot-plug, and a runtime that refuses it
  /// fails the call with `badState` (the kernel vCPU then lives, unused,
  /// until the machine handle is closed).
  public func makeCpu(index: Int) -> Result<TvmmNativeCpu, TvmmHypervisorError> {
    lane.serialized {
      guard index >= 0, index < cpus.count, cpus[index] == nil, end == nil else {
        return .failure(.invalidArgument)
      }
      switch createCpu(handle, UInt64(index)) {
      case .failure(let error): return .failure(error)
      case .success(let cpuHandle):
        let cpu = TvmmNativeCpu(
          architecture: topology.architecture, handle: cpuHandle, index: index, port: port)
        cpu.poweredOn = { [unowned self] in
          if poweredOffSleepers > 0 { lane.wakeAll() }
        }
        // An x64 CPU other than the first, of the boot set or added
        // later, waits in the kernel for the guest's startup message.
        if topology.architecture == .x64, index != 0, !cpu.awaitStartup()
        {
          return .failure(.badState)
        }
        if let runtime, index >= topology.bootCount,
          !runtime.installCpu(index: index, backend: cpu)
        {
          return .failure(.badState)
        }
        cpus[index] = cpu
        return .success(cpu)
      }
    }
  }

  /// The boot vCPUs, in index order, once every one of them exists: what
  /// `TvmmMachineRuntime` takes as `bootCpus`.
  public func bootCpus() -> [TvmmNativeCpu]? {
    lane.serialized {
      let boot = cpus[0..<topology.bootCount].compactMap { $0 }
      return boot.count == topology.bootCount ? boot : nil
    }
  }

  /// Attach the runtime that services this machine's exits. Once, before
  /// any vCPU runs; the runtime must be the one built over `bootCpus()`.
  /// CPUs already made past the boot set are installed in it; a refusal
  /// fails the attach and the runtime is not to be used.
  public func attach(_ runtime: TvmmMachineRuntime) -> Bool {
    lane.serialized {
      guard self.runtime == nil, end == nil,
        runtime.topology.maximumCount == topology.maximumCount,
        runtime.topology.architecture == topology.architecture
      else { return false }
      for index in 0..<topology.bootCount {
        guard cpus[index] != nil, runtime.cpuIsInstalled(index) else { return false }
      }
      for index in topology.bootCount..<cpus.count {
        guard let cpu = cpus[index] else { continue }
        guard runtime.installCpu(index: index, backend: cpu) else { return false }
      }
      self.runtime = runtime
      return true
    }
  }

  /// What ended the machine, nil while it runs.
  public var ended: TvmmMachineEnd? { lane.serialized { end } }

  /// What ended the machine, read on the lane.
  public var endedOnLane: TvmmMachineEnd? { end }

  /// Whether every vCPU made has its thread in `runCpu`: what a stop of
  /// the machine needs. Read on the lane.
  public var everyCpuRuns: Bool { runners == cpus.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }

  /// Record the first end and get every other vCPU out of the guest or out
  /// of its sleep. On the lane.
  private func finish(_ cause: TvmmMachineEnd, from index: Int?) -> TvmmMachineEnd {
    if let end { return end }
    end = cause
    // Sleepers: powered-off CPUs' threads, and a stop in progress.
    lane.wakeAll()
    for cpu in cpus {
      if let cpu, cpu.index != index { _ = cpu.requestExit() }
    }
    return cause
  }

  /// End the machine from outside its vCPU threads. Every `runCpu` returns
  /// `.machine`; the first cause, which may be earlier than this call, is
  /// what they and this report.
  @discardableResult
  public func stop() -> TvmmMachineEnd {
    lane.serialized { finish(.stopped, from: nil) }
  }

  /// Hold the machine stopped: every vCPU out of the guest and settled
  /// (owing no exit a completion), `perCpu` run for each on the thread
  /// that owns it, then `body`, all on the lane; the vCPUs run on when it
  /// returns. Called from a thread that runs no vCPU, while every vCPU
  /// that was made is in `runCpu`. Nil, with `body` not run, when that is
  /// not so, the machine has ended or ends meanwhile, another stop is in
  /// progress, or `perCpu` refused for some vCPU. When `endAfter` says so
  /// of what `body` returned, the machine ends as stopped there: its
  /// guest never runs past the state `body` saw.
  public func withStoppedCpus<T>(
    perCpu: @escaping (TvmmNativeCpu) -> Bool, endAfter: (T) -> Bool = { _ in false },
    _ body: () -> T
  ) -> T? {
    lane.serialized {
      let live = cpus.compactMap { $0 }
      guard end == nil, stoppedWork == nil, runtime != nil, runners == live.count else {
        return nil
      }
      stoppedWork = perCpu
      stopGeneration += 1
      stopAnswers = 0
      stopRefused = false
      for cpu in live { _ = cpu.requestExit() }
      lane.wakeAll()
      while end == nil, stopAnswers < live.count { lane.sleep() }
      defer {
        stoppedWork = nil
        lane.wakeAll()
      }
      guard end == nil, !stopRefused else { return nil }
      let result = body()
      if endAfter(result) { _ = finish(.stopped, from: nil) }
      return result
    }
  }

  private enum Step {
    case run
    case settle
    case end(TvmmMachineEnd)
  }

  /// Run vCPU `index` on the calling thread, which must be the one that
  /// made it, until the machine ends. While the guest has the CPU powered
  /// off the thread sleeps on the lane; while the guest idles it sleeps in
  /// the kernel.
  public func runCpu(index: Int) -> TvmmCpuEnd {
    let ready: (TvmmNativeCpu, TvmmMachineRuntime)? = lane.serialized {
      guard index >= 0, index < cpus.count, let cpu = cpus[index], let runtime else { return nil }
      runners += 1
      // Whoever waits for this vCPU to have its thread.
      lane.wakeAll()
      return (cpu, runtime)
    }
    guard let (cpu, runtime) = ready else { return .notRunnable }
    defer {
      lane.serialized {
        runners -= 1
        // A stop in progress is not left waiting for this thread.
        if stoppedWork != nil { lane.wakeAll() }
      }
    }

    while true {
      // Checked on the lane before every entry: a stop requested while this
      // thread was servicing an exit is seen here, and one requested after
      // is seen by the kernel as a pending exit request.
      let step: Step = lane.serialized {
        while true {
          if let end { return .end(end) }
          let held = stoppedWork != nil
          if held, stopSeen[index] != stopGeneration { return .settle }
          if !held, cpu.started { return .run }
          let off = !cpu.started
          if off { poweredOffSleepers += 1 }
          lane.sleep()
          if off { poweredOffSleepers -= 1 }
        }
      }
      var settling = false
      switch step {
      case .end(let ended): return .machine(ended)
      case .run: break
      case .settle:
        settling = true
        // The request is consumed by this thread's own next entry, which
        // completes what the last exit was owed and enters no guest code.
        if cpu.started { _ = cpu.requestExit() }
      }

      if !settling || cpu.started {
        guard let exit = cpu.run() else {
          return .machine(lane.serialized { finish(.hypervisorFailure(cpu: index), from: index) })
        }
        let ending: TvmmMachineEnd? = lane.serialized {
          if let end { return end }
          switch runtime.service(exit: exit, cpuIndex: index) {
          case .resume, .park, .canceled, .stoppedCpu: return nil
          case .shutdown: return finish(.shutdown, from: index)
          case .reset(let type, let cookie):
            return finish(.reset(type: type, cookie: cookie), from: index)
          case .fault(let fault): return finish(.fault(fault), from: index)
          }
        }
        if let ending { return .machine(ending) }
        // An exit that was already on its way out is serviced like any
        // other, and the vCPU is asked again.
        if settling, exit.reason != .canceled { continue }
      }
      if settling {
        lane.serialized {
          guard let work = stoppedWork, stopSeen[index] != stopGeneration else { return }
          stopSeen[index] = stopGeneration
          if !work(cpu) { stopRefused = true }
          stopAnswers += 1
          lane.wakeAll()
        }
      }
    }
  }
}
