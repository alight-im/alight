import TarwinArchHostedMachine
import TarwinPower
import TarwinSched

// The hosted machine's performance registers as the kernel's frequency
// actuator (Tarwin §12.7 rule 1, §26.4 rule 1). tarwin-arch-hosted owns
// what a register write does to a cluster; this file joins that hardware
// model to `ClusterFrequencyActuator`, which owns which point was asked
// for, which CPUs still have to write it and what the scheduler sees.

/// The calling CPU's performance request register as a `PerformanceRequestPort`.
public struct HostedFrequencyRequestPort: PerformanceRequestPort, Sendable {
  public let hardware: HostedPerformanceRequestHardware

  public init(machine: HostedMachine) {
    hardware = HostedPerformanceRequestHardware(machine: machine)
  }

  public func request(_ control: UInt64, cpu: Int) -> Bool {
    hardware.request(control, cpu: cpu)
  }
}

/// What the actuator needs of the hosted machine's CPUs. A prompt is the
/// machine's reschedule interrupt; an offline CPU is not prompted because
/// it applies the request before it next runs a thread.
public struct HostedFrequencyActuatorCPUs: FrequencyActuatorCPUs, Sendable {
  public let machine: HostedMachine

  public init(machine: HostedMachine) { self.machine = machine }

  public func currentCPU() -> Int { machine.currentCPU ?? -1 }

  public func prompt(cpu: Int) -> Bool {
    guard machine.isOnline(cpu) else { return false }
    return machine.sendReschedule(to: cpu)
  }
}

/// Why the hosted machine's frequency description cannot make an actuator.
public enum HostedFrequencyActuatorFailure: Equatable, Sendable, Error {
  /// The machine has no frequency clusters.
  case noClusters
  /// No cluster has performance request registers.
  case noPerformanceControls
  /// The machine's cluster, point and register descriptions do not agree.
  case inconsistentMachine
  /// The composed tables are not ones the actuator admits.
  case actuator(FrequencyActuatorFailure)
}

/// A `ClusterFrequencyActuator` over the hosted machine's performance
/// request registers. The value owns the actuator's pinned tables and
/// control memory, so a hosted kernel composition can build the actuator
/// once the machine's clusters and registers are described and hand it to
/// the scheduler as its frequency hardware.
///
/// A cluster the machine says has no request register is left undriven:
/// its CPUs are marked `noCluster`, exactly as firmware describes a CPU
/// whose frequency control Tarwin cannot use. Cluster numbers still match
/// the machine's, so a gap never renumbers a driven cluster.
public final class HostedFrequencyActuator: SchedulerFrequencyHardware, @unchecked Sendable {
  public typealias Actuator = ClusterFrequencyActuator<
    HostedFrequencyRequestPort, HostedFrequencyActuatorCPUs
  >

  public let machine: HostedMachine
  public let remoteDelayNanoseconds: UInt64
  private let actuatorMemory: UnsafeMutableRawBufferPointer
  private let clusterStorage: UnsafeMutableBufferPointer<FrequencyClusterDescription>
  private let cpuClusterStorage: UnsafeMutableBufferPointer<UInt32>
  private let pointStorage: UnsafeMutableBufferPointer<FrequencyControlPoint>
  private var actuator: Actuator

  private struct Tables {
    var clusters: [FrequencyClusterDescription] = []
    var cpuClusters: [UInt32] = []
    var points: [FrequencyControlPoint] = []
    var drivenClusters = 0
    var inconsistent = false
  }

  private static func readTables(machine: HostedMachine) -> Tables {
    var tables = Tables()
    let clusterCount = machine.clusterCount
    tables.cpuClusters = [UInt32](
      repeating: Actuator.noCluster, count: machine.cpuCount)
    for cluster in 0..<clusterCount {
      guard let operatingPoints = machine.operatingPoints(cluster: cluster),
        let cpus = machine.clusterCPUs(cluster),
        let latency = machine.frequencyTransitionLatency(cluster: cluster)
      else {
        tables.inconsistent = true
        continue
      }
      let start = tables.points.count
      let controls = machine.performanceControls(cluster: cluster)
      let coordination = machine.performanceCoordination(cluster: cluster)
      if let controls, let coordination {
        guard controls.count == operatingPoints.count else {
          tables.inconsistent = true
          continue
        }
        for (point, control) in zip(operatingPoints, controls) {
          tables.points.append(
            FrequencyControlPoint(
              hz: point.hz, control: control, transitionNanoseconds: latency))
        }
        let actuatorCoordination: FrequencyCoordination
        switch coordination {
        case .anyCPU: actuatorCoordination = .anyCPU
        case .everyCPU: actuatorCoordination = .everyCPU
        }
        tables.clusters.append(
          FrequencyClusterDescription(
            pointStart: start, pointCount: operatingPoints.count,
            coordination: actuatorCoordination))
        tables.drivenClusters += 1
        for cpu in cpus { tables.cpuClusters[cpu] = UInt32(cluster) }
      } else {
        // The cluster has no register the kernel can write. Its points still
        // occupy the table so every driven cluster keeps the machine's
        // numbering; no CPU is assigned to it, so the zero controls are
        // never read.
        for point in operatingPoints {
          tables.points.append(
            FrequencyControlPoint(hz: point.hz, control: 0, transitionNanoseconds: latency))
        }
        tables.clusters.append(
          FrequencyClusterDescription(
            pointStart: start, pointCount: operatingPoints.count, coordination: .anyCPU))
      }
    }
    return tables
  }

  /// What is wrong with the machine's description, or nil when an actuator
  /// can be made from it.
  public static func failure(machine: HostedMachine) -> HostedFrequencyActuatorFailure? {
    guard machine.clusterCount != 0 else { return .noClusters }
    let tables = readTables(machine: machine)
    if tables.inconsistent { return .inconsistentMachine }
    guard tables.drivenClusters != 0 else { return .noPerformanceControls }
    let byteCount = Actuator.byteCount(
      clusterCount: tables.clusters.count, cpuCount: tables.cpuClusters.count)
    guard let byteCount else { return .actuator(.storage) }
    return tables.clusters.withUnsafeBufferPointer { clusters in
      tables.cpuClusters.withUnsafeBufferPointer { cpuClusters in
        tables.points.withUnsafeBufferPointer { points in
          if let failure = Actuator.failure(
            memoryBytes: byteCount, aligned: true, clusters: clusters,
            cpuClusters: cpuClusters, points: points)
          {
            return .actuator(failure)
          }
          return nil
        }
      }
    }
  }

  /// Build the actuator of `machine`'s installed frequency clusters and
  /// performance request registers. Nil when `failure(machine:)` gives the
  /// reason. `remoteDelayNanoseconds` is the longest a running CPU takes to
  /// reach its next scheduler pass on this composition.
  public init?(machine: HostedMachine, remoteDelayNanoseconds: UInt64) {
    guard Self.failure(machine: machine) == nil else { return nil }
    let tables = Self.readTables(machine: machine)
    guard let bytes = Actuator.byteCount(
      clusterCount: tables.clusters.count, cpuCount: tables.cpuClusters.count)
    else { return nil }
    let actuatorMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    let clusterStorage = UnsafeMutableBufferPointer<FrequencyClusterDescription>.allocate(
      capacity: tables.clusters.count)
    let cpuClusterStorage = UnsafeMutableBufferPointer<UInt32>.allocate(
      capacity: tables.cpuClusters.count)
    let pointStorage = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(
      capacity: tables.points.count)
    for index in 0..<tables.clusters.count {
      clusterStorage.initializeElement(at: index, to: tables.clusters[index])
    }
    for index in 0..<tables.cpuClusters.count {
      cpuClusterStorage.initializeElement(at: index, to: tables.cpuClusters[index])
    }
    for index in 0..<tables.points.count {
      pointStorage.initializeElement(at: index, to: tables.points[index])
    }
    guard
      let actuator = Actuator(
        initializing: actuatorMemory, clusters: UnsafeBufferPointer(clusterStorage),
        cpuClusters: UnsafeBufferPointer(cpuClusterStorage),
        points: UnsafeBufferPointer(pointStorage),
        remoteDelayNanoseconds: remoteDelayNanoseconds,
        port: HostedFrequencyRequestPort(machine: machine),
        cpus: HostedFrequencyActuatorCPUs(machine: machine))
    else {
      actuatorMemory.deallocate()
      clusterStorage.deallocate()
      cpuClusterStorage.deallocate()
      pointStorage.deallocate()
      return nil
    }
    self.machine = machine
    self.remoteDelayNanoseconds = remoteDelayNanoseconds
    self.actuatorMemory = actuatorMemory
    self.clusterStorage = clusterStorage
    self.cpuClusterStorage = cpuClusterStorage
    self.pointStorage = pointStorage
    self.actuator = actuator
  }

  deinit {
    actuatorMemory.deallocate()
    clusterStorage.deallocate()
    cpuClusterStorage.deallocate()
    pointStorage.deallocate()
  }

  /// The scheduler's frequency request. Called under the scheduler
  /// composition lock, as `SchedulerFrequencyHardware` requires.
  public func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    actuator.requestFrequency(cluster: cluster, hz: hz, now: now)
  }

  /// Write the calling CPU's part of a pending request. Each CPU calls this
  /// at the start of a scheduler pass, on leaving idle and from its
  /// reschedule interrupt.
  public func applyPending(cpu: Int) -> FrequencyApplyOutcome {
    actuator.applyPending(cpu: cpu)
  }

  /// Forget what a CPU's register holds after it came online or lost its
  /// context, so its next pass writes the cluster's request again.
  public func invalidate(cpu: Int) {
    actuator.invalidate(cpu: cpu)
  }

  /// Where one cluster's latest request stands, for the power service and
  /// the thermal poll.
  public func status(cluster: UInt32) -> FrequencyClusterStatus? {
    actuator.status(cluster: cluster)
  }
}
