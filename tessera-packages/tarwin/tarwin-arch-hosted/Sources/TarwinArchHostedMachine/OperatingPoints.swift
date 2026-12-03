import KCore

// CPU frequency on the hosted machine (Tarwin.md sections 12.6, 12.7 item 1
// and 26.4). CPUs are grouped into clusters, each with the operating points
// firmware describes for it; a cluster runs at one of them. The scheduler's
// governor chooses a point and the thermal policy caps it; changing the
// cluster to it is the architecture's job, and that is what is here: when a
// request takes effect, what the cluster really runs at while the hardware
// holds it back, and the hardware's own count of the time spent at each
// point. Which point to ask for, and the energy book, belong to the
// scheduler and the power layer.

/// One operating point of a cluster. `hz` and `capacity` are the fields of
/// `FrequencyPoint` in tarwin-sched, `hz` and `powerMicrowatts` those of
/// `CPUEnergyPoint` in tarwin-power. The machine acts on `hz` alone; the
/// rest is the firmware description the kernel builds its models from.
public struct HostedOperatingPoint: Equatable, Sendable {
  public let hz: UInt64
  /// Work per unit time at this point, in the platform model's units.
  public let capacity: UInt32
  /// Power of one CPU running at this point.
  public let powerMicrowatts: UInt32

  /// Nil for a point with no frequency or no capacity.
  public init?(hz: UInt64, capacity: UInt32, powerMicrowatts: UInt32) {
    guard hz != 0, capacity != 0 else { return nil }
    self.hz = hz
    self.capacity = capacity
    self.powerMicrowatts = powerMicrowatts
  }
}

/// A group of CPUs that change frequency together, as firmware describes it.
public struct HostedClusterDescription: Sendable {
  public let cpus: Range<Int>
  /// Ascending by frequency.
  public let points: [HostedOperatingPoint]
  /// Counter ticks from a request to the cluster running at the new point.
  public let transitionLatency: UInt64
  /// The point firmware leaves the cluster at.
  public let bootPoint: Int

  public init(
    cpus: Range<Int>, points: [HostedOperatingPoint], transitionLatency: UInt64 = 0,
    bootPoint: Int = 0
  ) {
    self.cpus = cpus
    self.points = points
    self.transitionLatency = transitionLatency
    self.bootPoint = bootPoint
  }
}

public enum HostedFrequencyRefusal: Equatable, Sendable {
  case noSuchCluster
  /// The cluster has no operating point at exactly that frequency.
  case noSuchPoint
  /// The machine has reset.
  case machineReset
  /// The cluster has no request of its own: each of its CPUs has a
  /// register and the hardware runs the cluster at the highest of them
  /// (`writePerformanceRequest`).
  case perCPURequests
}

public enum HostedFrequencyResult: Equatable, Sendable {
  /// The cluster is at the point, or will be when the counter reaches
  /// `effectiveAt`, unless the hardware limit holds it lower.
  case accepted(effectiveAt: UInt64)
  case refused(HostedFrequencyRefusal)
}

/// What a cluster is doing right now.
public struct HostedClusterFrequency: Equatable, Sendable {
  /// The frequency the cluster's CPUs run at.
  public let deliveredHz: UInt64
  /// The frequency last asked for. It differs from `deliveredHz` while the
  /// change is under way and while the hardware limit is below it.
  public let requestedHz: UInt64
  /// The hardware's own ceiling, nil when it imposes none.
  public let limitHz: UInt64?
  /// The counter value at which a change under way completes.
  public let changeCompletesAt: UInt64?
}

/// One cluster. Everything mutable is guarded by `monitor`.
final class HostedClusterState: @unchecked Sendable {
  let cpus: Range<Int>
  let points: [HostedOperatingPoint]
  let latency: UInt64
  let monitor = HostMonitor()
  /// The point the cluster would run at with no hardware limit.
  var current: Int
  /// The point asked for; equal to `current` when no change is under way.
  var target: Int
  var effectiveAt = UInt64.max
  /// The highest point the hardware allows.
  var ceiling: Int
  var limitHz: UInt64?
  /// The counter up to which `ticks` is settled.
  var stamp: UInt64
  var ticks: [UInt64]
  var changes: UInt64 = 0
  /// Which of the cluster's CPUs draw power, one bit per CPU from
  /// `cpus.lowerBound`, and how many (see `Thermal.swift`).
  var drawingBits: [UInt64]
  var drawing = 0
  /// The energy the cluster has used up to `stamp`, in femtojoules
  /// (microwatts times counter ticks).
  var femtojoules: UInt128 = 0
  /// The cluster's power as each thermal zone sensing it feels it.
  var lags: [HostedPowerLag] = []
  let bootPoint: Int
  /// The request registers of the cluster's CPUs, when firmware describes
  /// any (`PerformanceRequests.swift`).
  var performance: HostedClusterPerformance?

  init(_ description: HostedClusterDescription, now: UInt64) {
    cpus = description.cpus
    points = description.points
    latency = description.transitionLatency
    bootPoint = description.bootPoint
    current = description.bootPoint
    target = description.bootPoint
    ceiling = description.points.count - 1
    stamp = now
    ticks = [UInt64](repeating: 0, count: description.points.count)
    drawingBits = [UInt64](repeating: 0, count: (description.cpus.count + 63) / 64)
  }

  var delivered: Int { min(current, ceiling) }

  /// Brings the residency counts and the point up to `now`: a change whose
  /// time has come is charged to the old point up to that time and to the
  /// new one after it. Called with `monitor` held.
  func settle(_ now: UInt64) {
    if effectiveAt <= now {
      let before = delivered
      if effectiveAt > stamp { charge(upTo: effectiveAt) }
      current = target
      effectiveAt = .max
      if delivered != before {
        changes &+= 1
        powerChanged()
      }
    }
    if now > stamp { charge(upTo: now) }
  }

  /// Charges the time from `stamp` to `time`, which is later, to the point
  /// the cluster runs at and to its energy.
  private func charge(upTo time: UInt64) {
    let elapsed = time - stamp
    ticks[delivered] &+= elapsed
    femtojoules &+= UInt128(elapsed) * UInt128(powerMicrowatts)
    stamp = time
  }

  /// Asks for `point` at `now`, and answers when the cluster runs at it.
  /// Called with `monitor` held, settled at `now`.
  func retarget(_ point: Int, now: UInt64) -> UInt64 {
    if point != target {
      target = point
      let (at, overflow) = now.addingReportingOverflow(latency)
      // A change that would complete past the end of the counter never does.
      effectiveAt = overflow ? .max - 1 : at
      if latency == 0 { settle(now) }
    }
    return effectiveAt == .max ? now : effectiveAt
  }

  /// The index of the point at exactly `hz`, by binary search.
  func point(at hz: UInt64) -> Int? {
    var low = 0
    var high = points.count
    while low < high {
      let middle = (low + high) / 2
      if points[middle].hz < hz { low = middle + 1 } else { high = middle }
    }
    return low < points.count && points[low].hz == hz ? low : nil
  }

  /// The highest point not above `hz`; the lowest point when all are above.
  func highestPoint(notAbove hz: UInt64) -> Int {
    var low = 0
    var high = points.count
    while low < high {
      let middle = (low + high) / 2
      if points[middle].hz <= hz { low = middle + 1 } else { high = middle }
    }
    return max(low - 1, 0)
  }
}

/// The machine's clusters. `clusters` and `clusterOfCPU` are written once,
/// under `monitor`, before `installed` is set, and only read after it.
final class HostedFrequencyState: @unchecked Sendable {
  let monitor = HostMonitor()
  let installed = KernelAtomicUInt32(0)
  var clusters: [HostedClusterState] = []
  /// -1 for a CPU in no cluster.
  var clusterOfCPU: [Int32] = []
  /// The line raised when the hardware limit changes what a cluster runs
  /// at; -1 when there is none.
  var limitLine = -1
  /// Set once the request registers are described; `performance` of each
  /// cluster is read under the cluster's monitor.
  let performanceInstalled = KernelAtomicUInt32(0)
  let refusedRequests = KernelAtomicUInt64(0)
  let foreignRequests = KernelAtomicUInt64(0)
}

extension HostedMachine {
  /// The most operating points one cluster can have.
  public static var maximumOperatingPointCount: Int { 64 }

  /// Describes the machine's clusters, once, as boot reads them from
  /// firmware. Each cluster starts at its boot point with its residency
  /// counted from now. With `limitLine`, that wired line is raised
  /// whenever the hardware limit changes the frequency a cluster runs at.
  ///
  /// False, changing nothing, when clusters are already installed; when a
  /// cluster has no CPU, a CPU outside the machine or one in an earlier
  /// cluster; when its points are none, too many or not strictly ascending
  /// in frequency, or a faster point has less capacity than a slower one;
  /// when its boot point is not one of them; or when `limitLine` is not a
  /// wired line. A CPU in no cluster has no frequency the kernel can
  /// change.
  @discardableResult
  public func installClusters(_ descriptions: [HostedClusterDescription], limitLine: Int? = nil) -> Bool {
    if let limitLine, limitLine < 0 || limitLine >= lineCount { return false }
    guard !descriptions.isEmpty else { return false }
    var owner = [Int32](repeating: -1, count: cpuCount)
    for (index, cluster) in descriptions.enumerated() {
      guard !cluster.cpus.isEmpty, cluster.cpus.lowerBound >= 0, cluster.cpus.upperBound <= cpuCount,
        !cluster.points.isEmpty, cluster.points.count <= Self.maximumOperatingPointCount,
        cluster.bootPoint >= 0, cluster.bootPoint < cluster.points.count
      else { return false }
      for point in 1..<cluster.points.count {
        guard cluster.points[point].hz > cluster.points[point - 1].hz,
          cluster.points[point].capacity >= cluster.points[point - 1].capacity
        else { return false }
      }
      for cpu in cluster.cpus {
        guard owner[cpu] < 0 else { return false }
        owner[cpu] = Int32(index)
      }
    }
    let state = frequency
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard state.installed.loadSeqCst() == 0 else { return false }
    let now = counter()
    state.clusters = descriptions.map { HostedClusterState($0, now: now) }
    state.clusterOfCPU = owner
    state.limitLine = limitLine ?? -1
    state.installed.storeSeqCst(1)
    countDrawingCPUs()
    return true
  }

  func clusterState(_ cluster: Int) -> HostedClusterState? {
    guard frequency.installed.loadSeqCst() != 0, cluster >= 0, cluster < frequency.clusters.count
    else { return nil }
    return frequency.clusters[cluster]
  }

  /// The number of clusters; zero until they are installed.
  public var clusterCount: Int {
    frequency.installed.loadSeqCst() != 0 ? frequency.clusters.count : 0
  }

  /// The cluster a CPU belongs to; nil for a CPU in none.
  public func cluster(ofCPU cpu: Int) -> Int? {
    guard frequency.installed.loadSeqCst() != 0, cpu >= 0, cpu < cpuCount else { return nil }
    let cluster = frequency.clusterOfCPU[cpu]
    return cluster < 0 ? nil : Int(cluster)
  }

  /// The CPUs of a cluster.
  public func clusterCPUs(_ cluster: Int) -> Range<Int>? { clusterState(cluster)?.cpus }

  /// A cluster's operating points, ascending by frequency.
  public func operatingPoints(cluster: Int) -> [HostedOperatingPoint]? { clusterState(cluster)?.points }

  /// Counter ticks a cluster takes to change point.
  public func frequencyTransitionLatency(cluster: Int) -> UInt64? { clusterState(cluster)?.latency }

  /// Asks a cluster to run at the operating point of exactly `hz`. Any
  /// thread may ask. The cluster keeps running at its present point for
  /// the cluster's transition latency and at the new one from then on; a
  /// later request replaces one still under way, and its own latency
  /// counts from when it was made. Asking for the point already asked for
  /// changes nothing and answers with that request's time. While the
  /// hardware limit is below the point, the request stands and the
  /// cluster runs at the limit. On a cluster whose CPUs share one request
  /// register this is a write of that register.
  @discardableResult
  public func requestFrequency(cluster: Int, hz: UInt64) -> HostedFrequencyResult {
    guard let state = clusterState(cluster) else { return .refused(.noSuchCluster) }
    guard resetState.loadSeqCst() == 0 else { return .refused(.machineReset) }
    guard let point = state.point(at: hz) else { return .refused(.noSuchPoint) }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    if let performance = state.performance, performance.coordination == .everyCPU {
      return .refused(.perCPURequests)
    }
    // The shared register then holds this request.
    state.performance?.requests[0] = UInt8(point)
    let now = counter()
    state.settle(now)
    return .accepted(effectiveAt: state.retarget(point, now: now))
  }

  /// What a cluster runs at right now.
  public func clusterFrequency(_ cluster: Int) -> HostedClusterFrequency? {
    guard let state = clusterState(cluster) else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    state.settle(counter())
    return HostedClusterFrequency(
      deliveredHz: state.points[state.delivered].hz, requestedHz: state.points[state.target].hz,
      limitHz: state.limitHz, changeCompletesAt: state.effectiveAt == .max ? nil : state.effectiveAt)
  }

  /// The frequency a CPU runs at right now; nil for a CPU in no cluster.
  public func frequency(ofCPU cpu: Int) -> UInt64? {
    guard let cluster = cluster(ofCPU: cpu) else { return nil }
    return clusterFrequency(cluster)?.deliveredHz
  }

  /// The hardware holding a cluster back (section 26.4's "hardware's
  /// limits"): from now on the cluster runs no faster than its highest
  /// operating point at or below `hz`, or its lowest point when all are
  /// above, whatever was asked for; nil lifts the limit. The limit acts at
  /// once, with no transition latency. When it changes the frequency the
  /// cluster runs at, the limit line is raised. A test calls this as the
  /// hardware; the kernel only reads the result. False for no such
  /// cluster.
  @discardableResult
  public func imposeFrequencyLimit(cluster: Int, hz: UInt64?) -> Bool {
    guard let state = clusterState(cluster) else { return false }
    state.monitor.lock()
    state.settle(counter())
    let before = state.delivered
    state.limitHz = hz
    state.ceiling = hz.map { state.highestPoint(notAbove: $0) } ?? state.points.count - 1
    let changed = state.delivered != before
    if changed {
      state.changes &+= 1
      state.powerChanged()
    }
    state.monitor.unlock()
    if changed, frequency.limitLine >= 0 { raiseLine(frequency.limitLine) }
    return true
  }

  /// The hardware's count of the counter ticks a cluster has run at each
  /// of its operating points since the clusters were installed, by point
  /// index, up to now. A change under way is charged to the old point
  /// until it completes.
  public func operatingPointResidency(cluster: Int) -> [UInt64]? {
    guard let state = clusterState(cluster) else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    state.settle(counter())
    return state.ticks
  }

  /// The same count for one point, without copying the others.
  public func operatingPointResidency(cluster: Int, point: Int) -> UInt64? {
    guard let state = clusterState(cluster), point >= 0, point < state.points.count else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    state.settle(counter())
    return state.ticks[point]
  }

  /// How many times the frequency a cluster runs at has changed, counted
  /// when each change was observed to have completed.
  public func frequencyChangeCount(cluster: Int) -> UInt64? {
    guard let state = clusterState(cluster) else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    state.settle(counter())
    return state.changes
  }
}
