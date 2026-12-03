import KCore

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

// Heat on the hosted machine (Tarwin.md sections 26.4 and 26.5). A cluster
// draws the power of the operating point it runs at for each of its CPUs
// that executes, and the machine meters the energy that comes to. Thermal
// zones, as firmware tables describe them, sense that power: a zone's
// temperature follows what its clusters draw, with the zone's own delay.
// So what a kernel does about heat changes what its sensors read next:
// capping a cluster's frequency or leaving its CPUs idle cools the zone,
// and a kernel that does neither is powered off by the platform. Reading
// the zones, the bands and the policy belong to the power layer.

/// The trip point kinds firmware describes, with the values of
/// `ThermalTripKind` in tarwin-power.
public enum HostedThermalTripKind: UInt8, Equatable, Sendable {
  case active = 0
  case passive = 1
  case hot = 2
  case critical = 3
}

/// One trip point of a zone's firmware description: the fields of
/// `ThermalTrip` in tarwin-power. The machine does not act on trips; the
/// kernel builds its thresholds from them.
public struct HostedThermalTrip: Equatable, Sendable {
  public let kind: HostedThermalTripKind
  public let millidegrees: Int

  public init(kind: HostedThermalTripKind, millidegrees: Int) {
    self.kind = kind
    self.millidegrees = millidegrees
  }
}

/// What a zone measures, with the values of `ThermalZoneRole` in
/// tarwin-power.
public enum HostedThermalZoneRole: UInt32, Equatable, Sendable {
  case platform = 0
  case skin = 1
}

/// One cluster a zone senses: every watt the cluster draws raises the
/// zone's settled temperature by `millidegreesPerWatt`.
public struct HostedHeatSource: Equatable, Sendable {
  public let cluster: Int
  public let millidegreesPerWatt: UInt32

  public init(cluster: Int, millidegreesPerWatt: UInt32) {
    self.cluster = cluster
    self.millidegreesPerWatt = millidegreesPerWatt
  }
}

/// A thermal zone as firmware describes it, and the physics behind its
/// sensor.
public struct HostedThermalZoneDescription: Equatable, Sendable {
  public let role: HostedThermalZoneRole
  /// The temperature of the zone with nothing drawing power.
  public let ambientMillidegrees: Int
  public let sources: [HostedHeatSource]
  /// Counter ticks in which the zone covers all but 1/e of the way to the
  /// temperature its sources' power settles at; zero for a zone that
  /// follows the power at once.
  public let timeConstant: UInt64
  public let trips: [HostedThermalTrip]
  /// How often firmware asks for the zone to be read. The machine raises
  /// no interrupt for a zone: every hosted zone is polled.
  public let pollingMilliseconds: UInt32
  /// The temperature at which the platform removes power, whatever the
  /// kernel does; nil for a zone with no such protection.
  public let shutdownMillidegrees: Int?

  public init(
    role: HostedThermalZoneRole = .platform, ambientMillidegrees: Int, sources: [HostedHeatSource],
    timeConstant: UInt64, trips: [HostedThermalTrip] = [], pollingMilliseconds: UInt32 = 1_000,
    shutdownMillidegrees: Int? = nil
  ) {
    self.role = role
    self.ambientMillidegrees = ambientMillidegrees
    self.sources = sources
    self.timeConstant = timeConstant
    self.trips = trips
    self.pollingMilliseconds = pollingMilliseconds
    self.shutdownMillidegrees = shutdownMillidegrees
  }
}

/// A cluster's power as something with thermal mass feels it: the power
/// drawn, delayed by a time constant. Between two changes of the power the
/// value is a function of time alone, so reading it changes nothing and
/// what is read does not depend on when anything else was read.
struct HostedPowerLag {
  let timeConstant: UInt64
  /// The felt power at `since`, and the drawn power from then on, in
  /// microwatts.
  var start: Double = 0
  var since: UInt64
  var drawn: Double = 0

  func value(at time: UInt64) -> Double {
    guard timeConstant != 0, time > since else { return timeConstant == 0 ? drawn : start }
    return drawn + (start - drawn) * exp(-Double(time - since) / Double(timeConstant))
  }

  mutating func retarget(_ power: Double, at time: UInt64) {
    start = value(at: time)
    since = max(time, since)
    drawn = power
  }
}

extension HostedClusterState {
  /// What the cluster draws right now, in microwatts.
  var powerMicrowatts: UInt64 { UInt64(points[delivered].powerMicrowatts) * UInt64(drawing) }

  /// The point the cluster runs at, or the number of its CPUs that
  /// execute, changed at `stamp`. Called with `monitor` held, settled.
  func powerChanged() {
    let power = Double(powerMicrowatts)
    for index in lags.indices { lags[index].retarget(power, at: stamp) }
  }

  /// Records whether one of the cluster's CPUs draws power. Called with
  /// `monitor` held, settled; recording what is already recorded changes
  /// nothing.
  func setDrawing(_ draws: Bool, cpu: Int) {
    let bit = cpu - cpus.lowerBound
    let mask = UInt64(1) << UInt64(bit % 64)
    guard (drawingBits[bit / 64] & mask != 0) != draws else { return }
    drawingBits[bit / 64] ^= mask
    drawing += draws ? 1 : -1
    // The hardware coordinates the requests of the CPUs that execute.
    if performance?.coordination == .everyCPU {
      performance!.setVoting(draws, member: bit)
      followVotes()
    }
    powerChanged()
  }
}

struct HostedThermalSource: Sendable {
  let cluster: HostedClusterState
  let lag: Int
  let millidegreesPerWatt: Double
}

final class HostedThermalZoneState: Sendable {
  let description: HostedThermalZoneDescription
  let sources: [HostedThermalSource]
  /// The ambient temperature, a signed number of millidegrees.
  let ambient: KernelAtomicUInt64

  init(_ description: HostedThermalZoneDescription, sources: [HostedThermalSource]) {
    self.description = description
    self.sources = sources
    ambient = KernelAtomicUInt64(UInt64(bitPattern: Int64(description.ambientMillidegrees)))
  }
}

/// The machine's thermal zones. `zones` is written once, under `monitor`,
/// before `installed` is set, and only read after it.
final class HostedThermalState: @unchecked Sendable {
  let monitor = HostMonitor()
  let installed = KernelAtomicUInt32(0)
  var zones: [HostedThermalZoneState] = []
  let shutdowns = KernelAtomicUInt64(0)
}

extension HostedMachine {
  /// The most thermal zones a machine has.
  public static var maximumThermalZoneCount: Int { 16 }
  /// The most trip points one zone's description holds.
  public static var maximumThermalTripCount: Int { 16 }
  static var absoluteZeroMillidegrees: Int { -273_150 }

  // MARK: Which CPUs draw power

  /// One of the things that decide whether `cpu` draws power changed. A
  /// CPU draws its cluster's power while it is online and executes: not
  /// while it waits for an interrupt or a wake, in an idle state or not,
  /// and not while it is parked for a suspend or stopped. Called with the
  /// CPU's monitor held.
  func powerStateChanged(of cpu: HostedCPU) {
    let draws = cpu.online && !cpu.stopped && !cpu.parked && !cpu.resting
    guard draws != cpu.drawsPower else { return }
    cpu.drawsPower = draws
    guard frequency.installed.loadSeqCst() != 0 else { return }
    let cluster = frequency.clusterOfCPU[cpu.index]
    guard cluster >= 0 else { return }
    let state = frequency.clusters[Int(cluster)]
    state.monitor.lock()
    state.settle(counter())
    state.setDrawing(draws, cpu: cpu.index)
    state.monitor.unlock()
  }

  /// The CPU is about to wait. Called with its monitor held.
  func rest(_ cpu: HostedCPU) {
    guard !cpu.resting else { return }
    cpu.resting = true
    powerStateChanged(of: cpu)
  }

  /// The CPU executes again. Called with its monitor held.
  func endRest(_ cpu: HostedCPU) {
    // It has work again: a hypervisor that took it meanwhile keeps it.
    holdForHypervisor(cpu)
    guard cpu.resting else { return }
    cpu.resting = false
    powerStateChanged(of: cpu)
  }

  /// Tells the clusters, just installed, which of their CPUs draw power
  /// already. A CPU whose state changes meanwhile tells its cluster
  /// itself, and telling it twice is harmless.
  func countDrawingCPUs() {
    for state in frequency.clusters {
      for index in state.cpus {
        let cpu = cpus[index]
        cpu.monitor.lock()
        let draws = cpu.drawsPower
        state.monitor.lock()
        state.settle(counter())
        state.setDrawing(draws, cpu: index)
        state.monitor.unlock()
        cpu.monitor.unlock()
      }
    }
  }

  // MARK: Power and energy

  private func meteredCluster(_ cluster: Int) -> HostedClusterState? {
    guard frequency.installed.loadSeqCst() != 0, cluster >= 0, cluster < frequency.clusters.count
    else { return nil }
    return frequency.clusters[cluster]
  }

  /// What a cluster draws right now, in microwatts: the power of the
  /// operating point it runs at, for each of its CPUs that executes.
  public func clusterPower(_ cluster: Int) -> UInt64? {
    guard let state = meteredCluster(cluster) else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    state.settle(counter())
    return state.powerMicrowatts
  }

  /// How many of a cluster's CPUs draw power right now.
  public func clusterDrawingCPUCount(_ cluster: Int) -> Int? {
    guard let state = meteredCluster(cluster) else { return nil }
    return state.monitor.withLock { state.drawing }
  }

  /// The platform's energy meter for a cluster: the microjoules it has
  /// used since the clusters were installed, up to now. This is what the
  /// kernel's estimate of CPU energy (section 26.5), summed over
  /// everything that ran on the cluster, is checked against.
  public func clusterEnergyMicrojoules(_ cluster: Int) -> UInt64? {
    guard let state = meteredCluster(cluster) else { return nil }
    state.monitor.lock()
    defer { state.monitor.unlock() }
    state.settle(counter())
    let microjoules = state.femtojoules / 1_000_000_000
    return microjoules > UInt128(UInt64.max) ? .max : UInt64(microjoules)
  }

  // MARK: Thermal zones

  /// Describes the machine's thermal zones, once, after its clusters.
  /// Every zone starts at its ambient temperature, as a machine just
  /// powered on, and warms from now.
  ///
  /// False, changing nothing, when zones are already installed or clusters
  /// are not; when there are no zones or too many; when a zone senses no
  /// cluster, one that does not exist or one twice; when it has too many
  /// trips; when its ambient temperature or a trip is below absolute zero,
  /// or the ambient one is more than a sensor can read;
  /// or when its shutdown temperature is not above its ambient one.
  @discardableResult
  public func installThermalZones(_ descriptions: [HostedThermalZoneDescription]) -> Bool {
    guard frequency.installed.loadSeqCst() != 0, !descriptions.isEmpty,
      descriptions.count <= Self.maximumThermalZoneCount
    else { return false }
    let clusters = frequency.clusters
    for zone in descriptions {
      guard !zone.sources.isEmpty, zone.trips.count <= Self.maximumThermalTripCount,
        zone.ambientMillidegrees >= Self.absoluteZeroMillidegrees,
        zone.ambientMillidegrees <= Int(Int32.max),
        zone.trips.allSatisfy({ $0.millidegrees >= Self.absoluteZeroMillidegrees }),
        zone.shutdownMillidegrees.map({ $0 > zone.ambientMillidegrees }) ?? true
      else { return false }
      var seen = Set<Int>()
      for source in zone.sources {
        guard source.cluster >= 0, source.cluster < clusters.count, seen.insert(source.cluster).inserted
        else { return false }
      }
    }
    thermal.monitor.lock()
    defer { thermal.monitor.unlock() }
    guard thermal.installed.loadSeqCst() == 0 else { return false }
    thermal.zones = descriptions.map { zone in
      let sources = zone.sources.map { source in
        let cluster = clusters[source.cluster]
        cluster.monitor.lock()
        defer { cluster.monitor.unlock() }
        cluster.settle(counter())
        var lag = HostedPowerLag(timeConstant: zone.timeConstant, since: cluster.stamp)
        lag.retarget(Double(cluster.powerMicrowatts), at: cluster.stamp)
        cluster.lags.append(lag)
        return HostedThermalSource(
          cluster: cluster, lag: cluster.lags.count - 1,
          millidegreesPerWatt: Double(source.millidegreesPerWatt))
      }
      return HostedThermalZoneState(zone, sources: sources)
    }
    thermal.installed.storeSeqCst(1)
    return true
  }

  private func zoneState(_ zone: Int) -> HostedThermalZoneState? {
    guard thermal.installed.loadSeqCst() != 0, zone >= 0, zone < thermal.zones.count else { return nil }
    return thermal.zones[zone]
  }

  /// The number of thermal zones; zero until they are installed.
  public var thermalZoneCount: Int { thermal.installed.loadSeqCst() != 0 ? thermal.zones.count : 0 }

  /// A zone as firmware describes it.
  public func thermalZone(_ zone: Int) -> HostedThermalZoneDescription? { zoneState(zone)?.description }

  private func measure(_ zone: HostedThermalZoneState, at now: UInt64) -> Int {
    var rise = 0.0
    for source in zone.sources {
      let cluster = source.cluster
      cluster.monitor.lock()
      cluster.settle(now)
      // Microwatts times millidegrees per watt.
      rise += cluster.lags[source.lag].value(at: now) * source.millidegreesPerWatt
      cluster.monitor.unlock()
    }
    let ambient = Int(Int64(bitPattern: zone.ambient.loadAcquire()))
    let millidegrees = (rise / 1_000_000).rounded()
    // A sensor reads no more than it can represent.
    guard millidegrees < Double(Int32.max) else { return ambient + Int(Int32.max) }
    return ambient + Int(millidegrees)
  }

  /// Removes power when `millidegrees` reached the zone's shutdown
  /// temperature: a cold reset, which loses the reserved region too.
  private func protect(_ zone: HostedThermalZoneState, reading millidegrees: Int, at now: UInt64) {
    guard let limit = zone.description.shutdownMillidegrees, millidegrees >= limit,
      beginReset(.cold, cause: .thermal, at: now, excluding: nil)
    else { return }
    _ = thermal.shutdowns.wrappingAddAcquire(1)
    watchdog.monitor.lock()
    watchdog.armed = false
    watchdog.deadline = .max
    watchdog.monitor.unlock()
  }

  /// Reads a zone's sensor: its temperature now, in millidegrees Celsius.
  /// It is the ambient temperature plus, for each cluster the zone senses,
  /// what that cluster's power has raised it by; a change of power is felt
  /// gradually, over the zone's time constant. Any thread may read; a
  /// read changes nothing about the temperature.
  ///
  /// A reading at or above the zone's shutdown temperature is the
  /// platform removing power: the machine is cold reset, with the cause
  /// recorded as thermal. As with the watchdog, the machine finds this out
  /// when a sensor is read or `thermalShutdownCount` is asked for.
  public func temperature(zone: Int) -> Int? {
    guard let state = zoneState(zone) else { return nil }
    let now = counter()
    let millidegrees = measure(state, at: now)
    protect(state, reading: millidegrees, at: now)
    return millidegrees
  }

  /// The temperature the zone would settle at if its clusters went on
  /// drawing what they draw now.
  public func settledTemperature(zone: Int) -> Int? {
    guard let state = zoneState(zone) else { return nil }
    let now = counter()
    var rise = 0.0
    for source in state.sources {
      let cluster = source.cluster
      cluster.monitor.lock()
      cluster.settle(now)
      rise += Double(cluster.powerMicrowatts) * source.millidegreesPerWatt
      cluster.monitor.unlock()
    }
    let millidegrees = min((rise / 1_000_000).rounded(), Double(Int32.max))
    return Int(Int64(bitPattern: state.ambient.loadAcquire())) + Int(millidegrees)
  }

  /// The surroundings changing: the zone reads this much with nothing
  /// drawing power, from now on. A test calls this as the environment.
  /// False for no such zone or a temperature below absolute zero.
  @discardableResult
  public func setAmbientTemperature(zone: Int, millidegrees: Int) -> Bool {
    guard let state = zoneState(zone), millidegrees >= Self.absoluteZeroMillidegrees,
      millidegrees <= Int(Int32.max)
    else { return false }
    state.ambient.storeRelease(UInt64(bitPattern: Int64(millidegrees)))
    return true
  }

  /// How many times the platform has removed power for heat: once at
  /// most, since the machine is over after it. Reads every protected
  /// zone's sensor first.
  public var thermalShutdownCount: UInt64 {
    if thermal.installed.loadSeqCst() != 0, resetState.loadSeqCst() == 0 {
      let now = counter()
      for zone in thermal.zones where zone.description.shutdownMillidegrees != nil {
        protect(zone, reading: measure(zone, at: now), at: now)
      }
    }
    return thermal.shutdowns.loadAcquire()
  }
}
