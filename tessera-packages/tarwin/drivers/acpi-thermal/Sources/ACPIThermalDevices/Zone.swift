// The driver of an ACPI thermal zone (ACPI 6.4 section 11): its
// temperature (`_TMP`), its trip points (`_CRT`, `_HOT`, `_PSV`, `_ACx`)
// and the cooling devices of each active trip point (`_ALx`).
//
// The kernel reads the same zones for its own policy, which lowers
// performance (Tarwin.md section 26.4). What it does not do is run the
// fans: that is what a zone's reading is for here.

import ACPIPowerDevices
import Synchronization
import TarwinDeviceKit

/// Bounds on what one zone's firmware may make the driver hold.
public enum ThermalLimits {
  public static let devicesPerTripPoint = 64
  public static let fanStates = 64
}

public final class ACPIThermalZoneDriver: Driver, ThermalZoneEndpoint {
  private struct Running {
    let node: NodeHandle
    let methods: any ACPIDeviceMethods
    let log: any DriverLog
    var phase = ThermalPhase.running
    var trips = ThermalTrips.none
    var polling: UInt32 = 0
    var reading = ThermalZoneReading(millidegrees: nil, trips: .none, pollingMilliseconds: 0)
    var generation: UInt64 = 0
    var timestamp: UInt64 = 0
    /// The trip points held are not known to be firmware's.
    var stale = true
    var evaluations: UInt64 = 0
    var failures: UInt64 = 0
  }

  private let environment: any ACPIThermalEnvironment
  private let running = Mutex<Running?>(nil)

  public init(environment: any ACPIThermalEnvironment) { self.environment = environment }

  public static var manifestEntry: DriverManifestEntry {
    DriverManifestEntry(
      name: "ACPIThermalZone", executable: "ACPIThermalZone.Main",
      matchDictionaries: [
        MatchDictionary(
          forms: [(ThermalZoneNode.propertyKey, .scalar(.string(ThermalZoneNode.propertyValue)))],
          score: 500)!
      ],
      familiesOffered: [ThermalFamily.familyName], familiesUsed: [],
      power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))
  }

  private static func drives(_ node: NodeInfo) -> Bool {
    node.properties[ThermalZoneNode.propertyKey] == .string(ThermalZoneNode.propertyValue)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.drives(node) ? .accept(0) : .decline("node is not a thermal zone")
  }

  // MARK: Reading firmware

  private static func devices(_ methods: any ACPIDeviceMethods, _ method: String)
    throws(DriverError) -> [String]
  {
    let elements = try methods.package(method)
    guard elements.count <= ThermalLimits.devicesPerTripPoint else {
      throw ThermalRefusal.shape(method)
    }
    var paths: [String] = []
    for element in elements {
      guard case .reference(let path) = element else { throw ThermalRefusal.shape(method) }
      paths.append(path)
    }
    return paths
  }

  private static func trips(_ methods: any ACPIDeviceMethods) throws(DriverError)
    -> (ThermalTrips, UInt32)
  {
    func trip(_ method: String) throws(DriverError) -> Int? {
      methods.defines(method) ? try methods.temperature(method) : nil
    }
    var active: [ThermalActiveTrip] = []
    for number in UInt8(0)..<10 {
      guard let millidegrees = try trip("_AC\(number)") else { continue }
      let list = "_AL\(number)"
      active.append(
        ThermalActiveTrip(
          number: number, millidegrees: millidegrees,
          devices: methods.defines(list) ? try devices(methods, list) : []))
    }
    var polling: UInt32 = 0
    if methods.defines("_TZP") {
      // Tenths of a second.
      let tenths = try methods.integer("_TZP")
      guard tenths <= UInt64(UInt32.max / 100) else { throw ThermalRefusal.shape("_TZP") }
      polling = UInt32(tenths) * 100
    }
    return (
      ThermalTrips(
        critical: try trip("_CRT"), hot: try trip("_HOT"), passive: try trip("_PSV"),
        active: active), polling
    )
  }

  /// Reads the zone. A zone firmware does not answer for has no
  /// temperature, and keeps the cooling devices it was last known to have
  /// so that they can be asked for everything. Whether the reading changed.
  private func evaluate(_ state: inout Running, everything: Bool) -> (Bool, DriverError?) {
    state.evaluations += 1
    state.timestamp = environment.timestampNanoseconds()
    var failure: DriverError?
    var temperature: Int?
    do throws(DriverError) {
      if everything || state.stale {
        (state.trips, state.polling) = try Self.trips(state.methods)
        state.stale = false
      }
      temperature = try state.methods.temperature("_TMP")
    } catch {
      failure = error
      state.stale = true
      state.failures += 1
    }
    let next = ThermalZoneReading(
      millidegrees: temperature, trips: state.trips, pollingMilliseconds: state.polling)
    guard next != state.reading else { return (false, failure) }
    state.reading = next
    state.generation += 1
    return (true, failure)
  }

  private func sampled(_ state: Running) -> Sampled<ThermalZoneReading> {
    Sampled(
      reading: state.reading, generation: state.generation,
      timestampNanoseconds: state.timestamp)
  }

  private struct Outcome {
    var node: NodeHandle?
    var changed = false
    var failure: DriverError?
    var log: (any DriverLog)?
    /// The period to poll at from now on, when polling is to be set again.
    var poll: UInt32??
  }

  /// What every evaluation ends with, outside the lock.
  private func finish(_ outcome: Outcome) {
    guard let node = outcome.node else { return }
    if let failure = outcome.failure {
      outcome.log?.write(
        level: .error, category: "firmware", message: "zone not read: \(failure)")
    }
    if let poll = outcome.poll { environment.schedulePoll(node, afterMilliseconds: poll) }
    if outcome.changed { environment.signalChange(node) }
  }

  private func read(everything: Bool, rearm: Bool) -> Outcome {
    running.withLock { running in
      guard var state = running, state.phase == .running else { return Outcome() }
      let before = state.polling
      let (changed, failure) = evaluate(&state, everything: everything)
      running = state
      var outcome = Outcome(node: state.node, changed: changed, failure: failure, log: state.log)
      if rearm || state.polling != before {
        outcome.poll = .some(state.polling > 0 ? state.polling : nil)
      }
      return outcome
    }
  }

  // MARK: Driver

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let info = context.node()
    guard Self.drives(info), let node = NodeHandle(rawValue: info.id) else {
      return .failure(.unsupported("node is not a thermal zone"))
    }
    let methods: any ACPIDeviceMethods
    switch environment.methods(node) {
    case .success(let granted): methods = granted
    case .failure(let error): return .failure(error)
    }
    guard methods.defines("_TMP") else {
      return .failure(.firmwareRejected("the thermal zone has no temperature"))
    }
    var state = Running(node: node, methods: methods, log: context.log())
    let (_, failure) = evaluate(&state, everything: true)
    if case .failure(let error) = context.register(
      node: node, implementation: .zone(self), as: ThermalFamily.self)
    {
      return .failure(error)
    }
    let polling = state.polling
    let summary = Self.summary(state)
    running.withLock { $0 = state }
    finish(
      Outcome(
        node: node, changed: true, failure: failure, log: context.log(),
        poll: .some(polling > 0 ? polling : nil)))
    context.log().write(
      level: .info, category: "lifecycle",
      message: "started: " + summary + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// Firmware ran `Notify` on the zone (ACPI 6.4 section 5.6.6): 0x80 says
  /// the temperature changed, anything else that trip points or device
  /// lists did. While suspended the zone is read once resumed.
  public func notified(_ value: UInt64) {
    let suspended = running.withLock { running -> Bool in
      guard running?.phase == .suspended else { return false }
      running?.stale = true
      return true
    }
    if !suspended { finish(read(everything: value != 0x80, rearm: false)) }
  }

  /// The poll asked for through `schedulePoll` is due.
  public func poll() { finish(read(everything: false, rearm: true)) }

  public func reading() -> Result<Sampled<ThermalZoneReading>, DriverError> {
    running.withLock { running in
      guard let state = running, state.phase == .running || state.phase == .suspended else {
        return .failure(.deviceRemoved)
      }
      return .success(sampled(state))
    }
  }

  public func refresh() -> Result<Sampled<ThermalZoneReading>, DriverError> {
    switch running.withLock({ $0?.phase }) {
    case .running?: break
    case .suspended?: return .failure(ThermalRefusal.suspended)
    default: return .failure(.deviceRemoved)
    }
    let outcome = read(everything: false, rearm: false)
    finish(outcome)
    if let failure = outcome.failure { return .failure(failure) }
    return reading()
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let node = running.withLock { running -> NodeHandle? in
      guard let state = running, state.phase == .running || state.phase == .suspended else {
        return nil
      }
      running?.phase = reason == .removed ? .removed : .stopped
      return state.node
    }
    if let node { environment.schedulePoll(node, afterMilliseconds: nil) }
    return .success(())
  }

  /// A zone has no power state: firmware watches the temperature through
  /// sleep. Nothing polls it meanwhile.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    let node = running.withLock { running -> NodeHandle? in
      guard let state = running, state.phase == .running else { return nil }
      running?.phase = .suspended
      return state.node
    }
    guard let node else { return .failure(ThermalRefusal.notStarted) }
    environment.schedulePoll(node, afterMilliseconds: nil)
    return .success(())
  }

  public func resume() async -> Result<Void, DriverError> {
    let resumed = running.withLock { running -> Bool in
      guard running?.phase == .suspended else { return false }
      running?.phase = .running
      return true
    }
    guard resumed else { return .failure(.invalidRequest("device is not suspended")) }
    finish(read(everything: true, rearm: true))
    return .success(())
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    await stop(reason: .unbind)
  }

  private static func summary(_ state: Running) -> String {
    "phase \(state.phase) generation \(state.generation) evaluations \(state.evaluations)"
      + " failures \(state.failures) active trip points \(state.trips.active.count)"
      + " polling \(state.polling) ms" + (state.stale ? " stale" : "")
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state" else { return "" }
    return running.withLock { $0.map(Self.summary) ?? "" }
  }
}
