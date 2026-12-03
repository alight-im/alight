import KCore

// Per-CPU performance requests on the hosted machine (Tarwin.md sections
// 12.7 item 1 and 26.4 rule 1). On hardware a cluster is not asked for a
// frequency as a whole: a CPU writes a control value to its own request
// register (a model specific register, a firmware call, a register in
// system memory), and firmware says how the CPUs of a cluster are
// coordinated. Either they share one request, which any of them writes, or
// each has its own and the hardware runs the cluster at the highest request
// of the CPUs that execute. A CPU whose register was never written, or was
// lost with its context, holds the request firmware left, so a kernel that
// misses a write runs the cluster faster than the cap it meant to impose.
// That is what is here; which point to ask for, and who writes when, is the
// kernel's (`ClusterFrequencyActuator` in tarwin-power).

/// Which CPUs of a cluster have to write a request for it to take effect.
/// The raw values are those of `FrequencyCoordination` in tarwin-power.
public enum HostedPerformanceCoordination: UInt8, Equatable, Sendable {
  /// The cluster has one request register; a write by any of its CPUs
  /// changes them all.
  case anyCPU = 0
  /// Every CPU has its own register and the hardware runs the cluster at
  /// the highest request among its CPUs that execute.
  case everyCPU = 1
}

/// The request registers of one cluster, as firmware describes them.
public struct HostedPerformanceControlDescription: Sendable {
  public let cluster: Int
  /// The value that asks for each of the cluster's operating points, by
  /// point index: the `control` of tarwin-power's `FrequencyControlPoint`.
  public let controls: [UInt64]
  public let coordination: HostedPerformanceCoordination

  public init(cluster: Int, controls: [UInt64], coordination: HostedPerformanceCoordination) {
    self.cluster = cluster
    self.controls = controls
    self.coordination = coordination
  }
}

public enum HostedPerformanceRequestRefusal: Equatable, Sendable {
  /// The calling thread executes for no CPU of this machine.
  case notOnCPU
  /// The CPU's cluster has no request register, or the CPU has no cluster.
  case noRegister
  /// The value asks for none of the cluster's operating points.
  case noSuchControl
  /// The CPU's hardware or firmware does not take requests now.
  case notTaken
  /// The machine has reset.
  case machineReset
}

public enum HostedPerformanceRequestResult: Equatable, Sendable {
  /// The register holds the value. `effectiveAt` is the counter value at
  /// which the change of frequency the cluster is making, if any,
  /// completes.
  case taken(effectiveAt: UInt64)
  /// Nothing was changed.
  case refused(HostedPerformanceRequestRefusal)
}

/// The request registers of one cluster. Guarded by the cluster's monitor.
struct HostedClusterPerformance {
  let coordination: HostedPerformanceCoordination
  let controls: [UInt64]
  /// The point indexes ordered by control value, for the lookup.
  let byControl: [UInt8]
  /// The point each register asks for: one for the cluster with `anyCPU`,
  /// one for each of its CPUs with `everyCPU`.
  var requests: [UInt8]
  /// With `everyCPU`: how many executing CPUs ask for each point, and a bit
  /// for each point that any does.
  var votes: [UInt32]
  var voted: UInt64 = 0
  /// Which CPUs count, one bit per CPU of the cluster.
  var voting: [UInt64]
  /// Which CPUs' hardware takes no request.
  var refusing: [UInt64]
  /// Writes each register took.
  var writes: [UInt64]

  init(
    _ description: HostedPerformanceControlDescription, cpuCount: Int, bootPoint: Int,
    drawing: [UInt64]
  ) {
    coordination = description.coordination
    controls = description.controls
    byControl = controls.indices.sorted { description.controls[$0] < description.controls[$1] }
      .map { UInt8($0) }
    let registers = description.coordination == .anyCPU ? 1 : cpuCount
    requests = [UInt8](repeating: UInt8(bootPoint), count: registers)
    writes = [UInt64](repeating: 0, count: registers)
    votes = [UInt32](repeating: 0, count: controls.count)
    voting = [UInt64](repeating: 0, count: drawing.count)
    refusing = [UInt64](repeating: 0, count: drawing.count)
    if coordination == .everyCPU {
      for member in 0..<cpuCount where drawing[member / 64] >> UInt64(member % 64) & 1 != 0 {
        setVoting(true, member: member)
      }
    }
  }

  /// The point `control` asks for, by binary search.
  func point(for control: UInt64) -> Int? {
    var low = 0
    var high = byControl.count
    while low < high {
      let middle = (low + high) / 2
      if controls[Int(byControl[middle])] < control { low = middle + 1 } else { high = middle }
    }
    guard low < byControl.count, controls[Int(byControl[low])] == control else { return nil }
    return Int(byControl[low])
  }

  func register(ofMember member: Int) -> Int { coordination == .anyCPU ? 0 : member }

  func refuses(member: Int) -> Bool { refusing[member / 64] >> UInt64(member % 64) & 1 != 0 }

  private mutating func count(_ point: Int, _ delta: Int) {
    if delta > 0 { votes[point] += 1 } else { votes[point] -= 1 }
    if votes[point] == 0 { voted &= ~(1 << UInt64(point)) } else { voted |= 1 << UInt64(point) }
  }

  /// Whether the CPU's request counts: it does while the CPU executes.
  mutating func setVoting(_ counts: Bool, member: Int) {
    let mask = UInt64(1) << UInt64(member % 64)
    guard (voting[member / 64] & mask != 0) != counts else { return }
    voting[member / 64] ^= mask
    count(Int(requests[member]), counts ? 1 : -1)
  }

  /// Puts `point` in an `everyCPU` CPU's register.
  mutating func setRequest(_ point: Int, member: Int) {
    let old = Int(requests[member])
    guard old != point else { return }
    requests[member] = UInt8(point)
    if voting[member / 64] >> UInt64(member % 64) & 1 != 0 {
      count(old, -1)
      count(point, 1)
    }
  }

  /// The highest point an executing CPU asks for; nil while none executes.
  var highestVote: Int? { voted == 0 ? nil : 63 - voted.leadingZeroBitCount }
}

extension HostedClusterState {
  /// Brings an `everyCPU` cluster to the highest request of its executing
  /// CPUs. With none executing it stays where it is: nothing runs at it.
  /// Called with `monitor` held, settled; the change starts at `stamp`.
  @discardableResult
  func followVotes() -> UInt64 {
    guard let point = performance?.highestVote else {
      return effectiveAt == .max ? stamp : effectiveAt
    }
    return retarget(point, now: stamp)
  }
}

extension HostedMachine {
  /// Describes the request registers of clusters, once, after
  /// `installClusters`, as boot reads them from firmware. Every register
  /// starts out asking for its cluster's boot point. A cluster not named
  /// has no request register: `requestFrequency` is all there is for it.
  ///
  /// False, changing nothing, when registers are already installed or
  /// clusters are not; when a cluster is named twice or does not exist;
  /// or when a description does not give exactly one value for each of
  /// the cluster's operating points, or gives two points the same value.
  @discardableResult
  public func installPerformanceControls(_ descriptions: [HostedPerformanceControlDescription]) -> Bool {
    let shared = frequency
    guard shared.installed.loadSeqCst() != 0, !descriptions.isEmpty else { return false }
    var named = [Bool](repeating: false, count: shared.clusters.count)
    for description in descriptions {
      guard description.cluster >= 0, description.cluster < shared.clusters.count,
        !named[description.cluster],
        description.controls.count == shared.clusters[description.cluster].points.count,
        Set(description.controls).count == description.controls.count
      else { return false }
      named[description.cluster] = true
    }
    shared.monitor.lock()
    defer { shared.monitor.unlock() }
    guard shared.performanceInstalled.loadSeqCst() == 0 else { return false }
    for description in descriptions {
      let state = shared.clusters[description.cluster]
      state.monitor.lock()
      state.settle(counter())
      state.performance = HostedClusterPerformance(
        description, cpuCount: state.cpus.count, bootPoint: state.bootPoint,
        drawing: state.drawingBits)
      if description.coordination == .everyCPU { state.followVotes() }
      state.monitor.unlock()
    }
    shared.performanceInstalled.storeSeqCst(1)
    return true
  }

  /// The values that ask for each of a cluster's operating points, by
  /// point index; nil for a cluster with no request register.
  public func performanceControls(cluster: Int) -> [UInt64]? {
    guard let state = clusterState(cluster) else { return nil }
    return state.monitor.withLock { state.performance?.controls }
  }

  /// How a cluster's CPUs are coordinated; nil for a cluster with no
  /// request register.
  public func performanceCoordination(cluster: Int) -> HostedPerformanceCoordination? {
    guard let state = clusterState(cluster) else { return nil }
    return state.monitor.withLock { state.performance?.coordination }
  }

  private func registerCluster(ofCPU cpu: Int) -> HostedClusterState? {
    guard frequency.performanceInstalled.loadSeqCst() != 0, cpu >= 0, cpu < cpuCount else {
      return nil
    }
    let cluster = frequency.clusterOfCPU[cpu]
    return cluster < 0 ? nil : frequency.clusters[Int(cluster)]
  }

  /// Writes `control` to the calling CPU's performance request register.
  /// The register holds what was written whether or not the frequency
  /// changes: a shared register asks the cluster for the point, with the
  /// cluster's transition latency, as `requestFrequency` does; a CPU's
  /// own register is one of the requests the hardware runs the cluster at
  /// the highest of. A refused write changes nothing.
  @discardableResult
  public func writePerformanceRequest(_ control: UInt64) -> HostedPerformanceRequestResult {
    guard let cpu = currentCPU else { return .refused(.notOnCPU) }
    guard resetState.loadSeqCst() == 0 else { return .refused(.machineReset) }
    guard let state = registerCluster(ofCPU: cpu) else { return .refused(.noRegister) }
    let member = cpu - state.cpus.lowerBound
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard state.performance != nil else { return .refused(.noRegister) }
    guard !state.performance!.refuses(member: member) else {
      _ = frequency.refusedRequests.wrappingAddRelease(1)
      return .refused(.notTaken)
    }
    guard let point = state.performance!.point(for: control) else {
      _ = frequency.refusedRequests.wrappingAddRelease(1)
      return .refused(.noSuchControl)
    }
    state.settle(counter())
    let register = state.performance!.register(ofMember: member)
    state.performance!.writes[register] &+= 1
    switch state.performance!.coordination {
    case .anyCPU:
      state.performance!.requests[0] = UInt8(point)
      return .taken(effectiveAt: state.retarget(point, now: state.stamp))
    case .everyCPU:
      state.performance!.setRequest(point, member: member)
      return .taken(effectiveAt: state.followVotes())
    }
  }

  /// The value in the calling CPU's performance request register: what
  /// was last written to it, or the value of the cluster's boot point.
  /// Nil off a CPU and on a CPU with no register.
  public func readPerformanceRequest() -> UInt64? {
    guard let cpu = currentCPU else { return nil }
    return performanceRequest(ofCPU: cpu)
  }

  /// The value in a CPU's performance request register, for the test to
  /// check what the kernel left there. Nil for a CPU with no register.
  public func performanceRequest(ofCPU cpu: Int) -> UInt64? {
    guard let state = registerCluster(ofCPU: cpu) else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard let performance = state.performance else { return nil }
    let register = performance.register(ofMember: cpu - state.cpus.lowerBound)
    return performance.controls[Int(performance.requests[register])]
  }

  /// How many writes the register a CPU writes has taken: its own, or
  /// the one its cluster shares. Zero for a CPU with no register.
  public func performanceRequestWriteCount(cpu: Int) -> UInt64 {
    guard let state = registerCluster(ofCPU: cpu) else { return 0 }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard let performance = state.performance else { return 0 }
    return performance.writes[performance.register(ofMember: cpu - state.cpus.lowerBound)]
  }

  /// Writes a register refused because its hardware took none or the value
  /// asked for no operating point.
  public var refusedPerformanceRequestCount: UInt64 { frequency.refusedRequests.loadAcquire() }

  /// Requests made through `HostedPerformanceRequestHardware` for a CPU
  /// other than the one that made them. No CPU can write another's
  /// register, so each was refused.
  public var foreignPerformanceRequestCount: UInt64 { frequency.foreignRequests.loadAcquire() }

  /// Makes a CPU's hardware or firmware refuse performance requests, or
  /// take them again: the test's part, as firmware that answers a
  /// performance call with an error. False for a CPU with no register.
  @discardableResult
  public func setPerformanceRequestsRefused(_ refused: Bool, cpu: Int) -> Bool {
    guard let state = registerCluster(ofCPU: cpu) else { return false }
    let member = cpu - state.cpus.lowerBound
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard state.performance != nil else { return false }
    let mask = UInt64(1) << UInt64(member % 64)
    if refused {
      state.performance!.refusing[member / 64] |= mask
    } else {
      state.performance!.refusing[member / 64] &= ~mask
    }
    return true
  }

  /// The CPU came online or came back from an idle state that lost its
  /// context: its own request register holds what firmware leaves there,
  /// the cluster's boot point, until the kernel writes it again. A
  /// register the cluster shares is not the CPU's to lose.
  func resetPerformanceRequest(of cpu: HostedCPU) {
    guard let state = registerCluster(ofCPU: cpu.index) else { return }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard state.performance?.coordination == .everyCPU else { return }
    state.settle(counter())
    state.performance!.setRequest(state.bootPoint, member: cpu.index - state.cpus.lowerBound)
    state.followVotes()
  }
}

/// The calling CPU's performance request register with the members of
/// `PerformanceRequestPort` in tarwin-power, so a kernel's
/// `ClusterFrequencyActuator` drives the hosted machine's clusters.
public struct HostedPerformanceRequestHardware: Sendable {
  public let machine: HostedMachine

  public init(machine: HostedMachine) { self.machine = machine }

  /// Writes `control` as the request of `cpu`, which is the calling CPU.
  /// False, with nothing changed, when it is not, or when the write is
  /// refused.
  public func request(_ control: UInt64, cpu: Int) -> Bool {
    guard machine.currentCPU == cpu else {
      _ = machine.frequency.foreignRequests.wrappingAddRelease(1)
      return false
    }
    if case .taken = machine.writePerformanceRequest(control) { return true }
    return false
  }
}
