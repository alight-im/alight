import TarwinArchHostedMachine
import TarwinPower
import TarwinPowerHosted
import TarwinPowerKernel
import TarwinSched

/// The hosted machine's coordinated performance-request hardware composed
/// for the kernel scheduler's exact frequency-accounting boundary.
///
/// `HostedFrequencyActuator` is the power package's hardware owner: it makes
/// the machine's register model available as `SchedulerFrequencyHardware`.
/// The scheduler boundary needs one more piece because its request hook has
/// no energy observer parameter. This composition drives the underlying
/// actuator with observer evidence, stages the one boundary a local request
/// can cross before the scheduler's mandatory post-pass drain, and forwards
/// every later per-CPU catch-up boundary from `applyPendingFrequency` in
/// hardware order. The frequency passed to the scheduler is therefore never
/// reread or inferred: it is the certified control point the actuator saw
/// the hardware accept.
///
/// Correct kernel use is serialized exactly as the scheduler frequency path
/// serializes it: `requestFrequency` runs under the scheduler lock and the
/// owning CPU drains with `applyPendingFrequency` before the pass can resume
/// a thread. One slot is therefore enough in that path. Each CPU still has a
/// small fixed ring so direct composition tests and bounded catch-up cannot
/// silently collapse several writes. If even that fixed ring overflows, the
/// next drain reports zero after the valid boundaries; zero is invalid
/// machine composition at the scheduler boundary and fails closed rather
/// than publishing continuity after lost energy evidence.
public final class HostedKernelFrequencyActuator: SchedulerFrequencyHardware,
  FrequencyWriteObserver, @unchecked Sendable
{
  public typealias Actuator = HostedFrequencyActuator.Actuator

  public let machine: HostedMachine
  public let remoteDelayNanoseconds: UInt64
  /// How many accepted-write boundaries one CPU can hold before its drain.
  public let boundaryCapacityPerCPU: Int

  private let actuatorMemory: UnsafeMutableRawBufferPointer
  private let clusterStorage: UnsafeMutableBufferPointer<FrequencyClusterDescription>
  private let cpuClusterStorage: UnsafeMutableBufferPointer<UInt32>
  private let pointStorage: UnsafeMutableBufferPointer<FrequencyControlPoint>
  // Invariant: initialized pinned memory for the object's lifetime. The
  // pointer never escapes this class except inside the stateless kernel
  // frequency composition below, whose callers make the same lifetime
  // promise to the power composition boundary.
  private let actuatorStorage: UnsafeMutablePointer<Actuator>

  /// Fixed per-CPU boundary rings. State is three words per CPU: ring start,
  /// count and overflow. Every mutation is under the same scheduler
  /// serialization as the frequency operation that produced the evidence.
  private let boundaryStorage: UnsafeMutableBufferPointer<UInt64>
  private let boundaryState: UnsafeMutableBufferPointer<UInt32>

  /// The latest certified control-point frequency each CPU has observed.
  /// Initialization reads the control firmware/boot left in the request
  /// register and maps it back to the certified operating-point table; a
  /// later accepted write replaces it only through the observer evidence.
  private let certifiedFrequencyStorage: UnsafeMutableBufferPointer<UInt64>

  /// Set only synchronously inside `applyPendingFrequency`. In that call an
  /// actuator boundary is already on its owning CPU and is reported at once;
  /// outside it, an accepted request boundary must wait for the scheduler's
  /// drain because the request hook cannot report it.
  private var activeReport: ((UInt64) -> Void)?
  private var activeCPU: Int?

  private struct Tables {
    var clusters: [FrequencyClusterDescription] = []
    var cpuClusters: [UInt32] = []
    var points: [FrequencyControlPoint] = []
  }

  /// Translate the hosted machine's cluster and register descriptions into
  /// the actuator's compact tables. Cluster numbering is deliberately the
  /// machine's: an undriven cluster still owns its point range and cluster
  /// index, while no CPU is assigned to it. Renumbering later driven clusters
  /// would make the scheduler address different hardware from firmware.
  private static func readTables(machine: HostedMachine) -> Tables {
    var tables = Tables()
    tables.cpuClusters = [UInt32](
      repeating: Actuator.noCluster, count: machine.cpuCount)
    for cluster in 0..<machine.clusterCount {
      guard let operatingPoints = machine.operatingPoints(cluster: cluster),
        let cpus = machine.clusterCPUs(cluster),
        let latency = machine.frequencyTransitionLatency(cluster: cluster)
      else { continue }
      let start = tables.points.count
      if let controls = machine.performanceControls(cluster: cluster),
        let coordination = machine.performanceCoordination(cluster: cluster),
        controls.count == operatingPoints.count
      {
        for (point, control) in zip(operatingPoints, controls) {
          tables.points.append(
            FrequencyControlPoint(
              hz: point.hz, control: control, transitionNanoseconds: latency))
        }
        tables.clusters.append(
          FrequencyClusterDescription(
            pointStart: start, pointCount: operatingPoints.count,
            coordination: coordination == .anyCPU ? .anyCPU : .everyCPU))
        for cpu in cpus { tables.cpuClusters[cpu] = UInt32(cluster) }
      } else {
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

  /// Why the machine cannot compose this actuator. This is the same machine
  /// description contract as the power package's hardware-only hosted
  /// actuator; the scheduler composition adds no weaker admission rule.
  public static func failure(machine: HostedMachine) -> HostedFrequencyActuatorFailure? {
    HostedFrequencyActuator.failure(machine: machine)
  }

  /// Build the actuator and its fixed boundary rings. Nil when
  /// `failure(machine:)` gives the machine-description reason, when the
  /// actuator refuses the translated tables, or when
  /// `boundaryCapacityPerCPU` is zero. The object owns every table and ring
  /// it pins; boot keeps the object for the kernel's lifetime.
  public init?(machine: HostedMachine, remoteDelayNanoseconds: UInt64, boundaryCapacityPerCPU: Int = 4) {
    guard boundaryCapacityPerCPU > 0, Self.failure(machine: machine) == nil else { return nil }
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

    let (boundaryCount, boundaryOverflow) = machine.cpuCount.multipliedReportingOverflow(
      by: boundaryCapacityPerCPU)
    let (stateCount, stateOverflow) = machine.cpuCount.multipliedReportingOverflow(by: 3)
    guard !boundaryOverflow, !stateOverflow else {
      actuatorMemory.deallocate()
      clusterStorage.deallocate()
      cpuClusterStorage.deallocate()
      pointStorage.deallocate()
      return nil
    }
    let boundaryStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: boundaryCount)
    boundaryStorage.initialize(repeating: 0)
    let boundaryState = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: stateCount)
    boundaryState.initialize(repeating: 0)
    let certifiedFrequencyStorage = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: machine.cpuCount)
    for cpu in 0..<machine.cpuCount {
      var initial = UInt64(0)
      if let cluster = machine.cluster(ofCPU: cpu),
        let points = machine.operatingPoints(cluster: cluster),
        let controls = machine.performanceControls(cluster: cluster),
        let control = machine.performanceRequest(ofCPU: cpu),
        let pointIndex = controls.firstIndex(of: control),
        pointIndex < points.count
      {
        initial = points[pointIndex].hz
      }
      certifiedFrequencyStorage.initializeElement(at: cpu, to: initial)
    }

    self.machine = machine
    self.remoteDelayNanoseconds = remoteDelayNanoseconds
    self.boundaryCapacityPerCPU = boundaryCapacityPerCPU
    self.actuatorMemory = actuatorMemory
    self.clusterStorage = clusterStorage
    self.cpuClusterStorage = cpuClusterStorage
    self.pointStorage = pointStorage
    let actuatorStorage = UnsafeMutablePointer<Actuator>.allocate(capacity: 1)
    actuatorStorage.initialize(to: actuator)
    self.actuatorStorage = actuatorStorage
    self.boundaryStorage = boundaryStorage
    self.boundaryState = boundaryState
    self.certifiedFrequencyStorage = certifiedFrequencyStorage
  }

  deinit {
    actuatorStorage.deinitialize(count: 1)
    actuatorStorage.deallocate()
    certifiedFrequencyStorage.deinitialize()
    certifiedFrequencyStorage.deallocate()
    boundaryStorage.deinitialize()
    boundaryStorage.deallocate()
    boundaryState.deinitialize()
    boundaryState.deallocate()
    actuatorMemory.deallocate()
    clusterStorage.deallocate()
    cpuClusterStorage.deallocate()
    pointStorage.deallocate()
  }

  private func boundaryStateIndex(_ cpu: Int) -> Int { cpu * 3 }

  /// The observer endpoint of the underlying actuator. During a request the
  /// evidence is staged for the owning CPU's scheduler drain. During
  /// `applyPendingFrequency` it is already being observed on that CPU and
  /// goes directly to the scheduler's reporting closure. A CPU mismatch or
  /// overflow is reported as zero at the drain boundary, the composition's
  /// fail-closed malformed-evidence value.
  public func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    if cpu >= 0, cpu < machine.cpuCount {
      certifiedFrequencyStorage[cpu] = hz
    }
    if let report = activeReport {
      report(cpu == activeCPU ? hz : 0)
      return
    }
    guard cpu >= 0, cpu < machine.cpuCount else { return }
    let stateIndex = boundaryStateIndex(cpu)
    let countIndex = stateIndex + 1
    let overflowIndex = stateIndex + 2
    let count = Int(boundaryState[countIndex])
    guard count < boundaryCapacityPerCPU else {
      boundaryState[overflowIndex] = 1
      return
    }
    let start = Int(boundaryState[stateIndex])
    let slot = (start + count) % boundaryCapacityPerCPU
    boundaryStorage[cpu * boundaryCapacityPerCPU + slot] = hz
    boundaryState[countIndex] = UInt32(count + 1)
  }

  private func drainStagedBoundaries(on cpu: Int, report: (UInt64) -> Void) {
    guard cpu >= 0, cpu < machine.cpuCount else { return }
    let stateIndex = boundaryStateIndex(cpu)
    let countIndex = stateIndex + 1
    let overflowIndex = stateIndex + 2
    while boundaryState[countIndex] != 0 {
      let start = Int(boundaryState[stateIndex])
      let hz = boundaryStorage[cpu * boundaryCapacityPerCPU + start]
      boundaryState[stateIndex] = UInt32((start + 1) % boundaryCapacityPerCPU)
      boundaryState[countIndex] -= 1
      report(hz)
    }
    if boundaryState[overflowIndex] != 0 {
      boundaryState[overflowIndex] = 0
      report(0)
    }
  }

  /// The scheduler governor's frequency request. A local accepted write is
  /// observed by the actuator and staged here; it is reported by the owning
  /// CPU's next `applyPendingFrequency`, which the kernel scheduler performs
  /// immediately after its frequency pass. Remote members of coordinated
  /// clusters are prompted by the underlying actuator itself.
  @_semantics("tarwin.context.any")
  public func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    var observer = self
    return actuatorStorage.pointee.requestFrequency(
      cluster: cluster, hz: hz, now: now, observer: &observer)
  }

  /// Drain this CPU's exact frequency boundaries. Staged local-request
  /// evidence is older than anything this call newly writes, so it is
  /// reported first. The actuator is then given its per-CPU catch-up pass
  /// and every accepted boundary it reports is forwarded in the same order.
  /// The closure is synchronous and never escapes this call.
  @discardableResult
  public func applyPendingFrequency(
    on cpu: Int, report: (UInt64) -> Void
  ) -> FrequencyApplyOutcome {
    drainStagedBoundaries(on: cpu, report: report)
    return withoutActuallyEscaping(report) { escapingReport in
      activeReport = escapingReport
      activeCPU = cpu
      defer {
        activeReport = nil
        activeCPU = nil
      }
      var observer = self
      return actuatorStorage.pointee.applyPending(cpu: cpu, observer: &observer)
    }
  }

  /// Forget what a CPU's own register holds after it came online or lost its
  /// context. Staged evidence is not discarded: it was already accepted by
  /// hardware and the CPU's accounting still owes the boundary before the
  /// replacement write it will now make. A register shared by the cluster is
  /// not the CPU's to lose in the hosted machine: its accepted state and the
  /// CPU's observation state both remain valid, so no rewrite is invented.
  public func invalidate(cpu: Int) {
    guard let cluster = machine.cluster(ofCPU: cpu),
      machine.performanceCoordination(cluster: cluster) == .everyCPU
    else { return }
    actuatorStorage.pointee.invalidate(cpu: cpu)
  }

  /// The latest certified control-point frequency `cpu` observed, or zero
  /// when boot left no control-point evidence for it. This is deliberately
  /// not a re-read of delivered frequency: transition ramping cannot move
  /// energy attribution away from the exact accepted control-point boundary.
  public func certifiedFrequencyHz(on cpu: Int) -> UInt64 {
    guard cpu >= 0, cpu < machine.cpuCount else { return 0 }
    return certifiedFrequencyStorage[cpu]
  }

  /// How many compact frequency clusters the machine's certified table has.
  /// Thermal and power compositions size their fixed cluster tables from
  /// this exact topology rather than carrying entries the actuator cannot
  /// program.
  public var clusterCount: Int {
    actuatorStorage.pointee.clusterCount
  }

  /// Where one cluster's latest request stands, for power and thermal
  /// composition audit.
  public func status(cluster: UInt32) -> FrequencyClusterStatus? {
    actuatorStorage.pointee.status(cluster: cluster)
  }

  /// The highest certified control-point frequency of `cluster` not above
  /// a continuous ceiling, using the actuator's single rounding rule.
  public func controlPointFrequency(cluster: UInt32, notAbove hertz: UInt64) -> UInt64? {
    actuatorStorage.pointee.controlPointFrequency(cluster: cluster, notAbove: hertz)
  }

  /// Present this object's pinned actuator through the shared power-kernel
  /// frequency composition. The returned value is stateless — all frequency
  /// and governor state remains in this object, the access implementation
  /// and the scheduler — so it may be formed at each machine hook without
  /// copying or repinning hardware state. The object must remain alive for
  /// every use of the returned composition, exactly the kernel-lifetime
  /// promise the power composition contract already requires.
  public func kernelFrequencyComposition<Access: KernelFrequencyClusterAccess>(
    access: Access
  ) -> KernelFrequencyComposition<HostedFrequencyRequestPort, HostedFrequencyActuatorCPUs, Access> {
    KernelFrequencyComposition(actuator: actuatorStorage, access: access)
  }
}
