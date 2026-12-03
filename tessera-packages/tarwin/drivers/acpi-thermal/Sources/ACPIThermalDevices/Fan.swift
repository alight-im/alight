// The driver of an ACPI fan (`PNP0C0B`, ACPI 6.4 section 11.3): what the
// fan is (`_FIF`), its curve (`_FPS`), setting it (`_FSL`) and what it is
// doing (`_FST`). A fan with none of these is on while its device has
// power and off without.

import ACPIPowerDevices
import Synchronization
import TarwinDeviceKit

extension FanInformation {
  /// From what `_FIF` and `_FPS` return; `settable` says firmware has
  /// `_FSL`. A fan whose firmware gives no way to choose a level is set by
  /// power.
  init(information: [ACPIObject]?, states: [ACPIObject]?, settable: Bool) throws(DriverError) {
    var fine = false
    var step: UInt8 = 1
    var lowSpeed = false
    if let information {
      // Revision, fine-grained control, step size, low speed notification.
      guard information.count >= 4, case .integer(let grained) = information[1],
        case .integer(let size) = information[2], case .integer(let notifies) = information[3]
      else { throw ThermalRefusal.shape("_FIF") }
      fine = grained != 0
      step = UInt8(min(max(size, 1), 100))
      lowSpeed = notifies != 0
    }
    var curve: [FanState] = []
    if let states {
      // A revision, then one package per state.
      guard !states.isEmpty, states.count - 1 <= ThermalLimits.fanStates else {
        throw ThermalRefusal.shape("_FPS")
      }
      for entry in states.dropFirst() {
        guard case .package(let fields) = entry, fields.count >= 5,
          let control = try field(fields[0], "_FPS")
        else { throw ThermalRefusal.shape("_FPS") }
        let trip = try field(fields[1], "_FPS")
        curve.append(
          FanState(
            control: control, tripPoint: trip.flatMap { $0 <= 9 ? UInt8($0) : nil },
            revolutionsPerMinute: try field(fields[2], "_FPS"),
            noise: try field(fields[3], "_FPS"), milliwatts: try field(fields[4], "_FPS")))
      }
    }
    // Slowest first: by speed where firmware gives every state's, by the
    // control value otherwise.
    if curve.allSatisfy({ $0.revolutionsPerMinute != nil }) {
      curve.sort {
        ($0.revolutionsPerMinute ?? 0, $0.control) < ($1.revolutionsPerMinute ?? 0, $1.control)
      }
    } else {
      curve.sort { $0.control < $1.control }
    }
    self.states = curve
    lowSpeedNotification = lowSpeed
    if settable, fine {
      control = .percent(step: step)
    } else if settable, !curve.isEmpty {
      control = .states
    } else {
      control = .power
    }
  }

  /// What `_FSL` is given for `request`; nil for a fan set by power. A
  /// state firmware names for the trip point reached is used as it is;
  /// otherwise the fan climbs its curve in equal parts over the trip
  /// points that name it, and a trip point reached never leaves it off.
  public func level(for request: CoolingRequest) -> UInt32? {
    switch control {
    case .power: return nil
    case .percent(let step):
      switch request {
      case .off: return 0
      case .maximum: return 100
      case .active(let tripPoint, let reached, let of):
        if let named = states.first(where: { $0.tripPoint == tripPoint }) {
          return min(named.control, 100)
        }
        let share = (UInt32(reached) * 100 + UInt32(max(of, 1)) - 1) / UInt32(max(of, 1))
        let size = UInt32(step)
        return min((share + size - 1) / size * size, 100)
      }
    case .states:
      guard let slowest = states.first, let fastest = states.last else { return nil }
      switch request {
      case .off: return slowest.control
      case .maximum: return fastest.control
      case .active(let tripPoint, let reached, let of):
        if let named = states.first(where: { $0.tripPoint == tripPoint }) { return named.control }
        let top = states.count - 1
        let parts = Int(max(of, 1))
        let index = min((Int(reached) * top + parts - 1) / parts, top)
        return states[max(index, min(1, top))].control
      }
    }
  }
}

public final class ACPIFanDriver: Driver, CoolingDeviceEndpoint {
  public static let identities = ["PNP0C0B"]

  private struct Running {
    let node: NodeHandle
    let methods: any ACPIDeviceMethods
    let power: any PowerControl
    let log: any DriverLog
    let information: FanInformation
    var phase = ThermalPhase.running
    /// What the fan was last asked for, kept to across sleep.
    var request: CoolingRequest?
    /// Whether the last request reached the fan.
    var applied = false
    var powered: Bool?
    var reading = FanReading(level: nil, revolutionsPerMinute: nil, running: nil)
    var generation: UInt64 = 0
    var timestamp: UInt64 = 0
    var evaluations: UInt64 = 0
    var failures: UInt64 = 0
  }

  private let environment: any ACPIThermalEnvironment
  private let running = Mutex<Running?>(nil)

  public init(environment: any ACPIThermalEnvironment) { self.environment = environment }

  public static var manifestEntry: DriverManifestEntry {
    DriverManifestEntry(
      name: "ACPIFan", executable: "ACPIFan.Main",
      matchDictionaries: acpiMatchDictionaries(identities),
      familiesOffered: [ThermalFamily.familyName], familiesUsed: [],
      power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    acpiNode(node.properties, answersTo: Self.identities)
      ? .accept(0) : .decline("node is not a fan")
  }

  /// Reads what the fan is doing. A fan firmware does not answer for reads
  /// as unknown. Whether the reading changed.
  private func evaluate(_ state: inout Running) -> (Bool, DriverError?) {
    state.evaluations += 1
    state.timestamp = environment.timestampNanoseconds()
    var next = FanReading(level: nil, revolutionsPerMinute: nil, running: state.powered)
    var failure: DriverError?
    if state.methods.defines("_FST") {
      do throws(DriverError) {
        // Revision, control, speed.
        let status = try state.methods.package("_FST")
        guard status.count >= 3 else { throw ThermalRefusal.shape("_FST") }
        let level = try field(status[1], "_FST")
        let speed = try field(status[2], "_FST")
        let turning = speed.map { $0 > 0 } ?? level.map { $0 > 0 }
        next = FanReading(
          level: level, revolutionsPerMinute: speed,
          running: state.powered == false ? false : turning)
      } catch {
        failure = error
        state.failures += 1
        next = FanReading(level: nil, revolutionsPerMinute: nil, running: nil)
      }
    }
    guard next != state.reading else { return (false, failure) }
    state.reading = next
    state.generation += 1
    return (true, failure)
  }

  /// Puts the fan where the request held asks.
  private func apply(_ state: inout Running) -> DriverError? {
    guard let request = state.request else { return nil }
    state.applied = false
    if let level = state.information.level(for: request) {
      if case .failure(let error) = state.methods.evaluate("_FSL", [UInt64(level)]) {
        state.failures += 1
        return error
      }
    } else {
      let on = request != .off
      if case .failure(let error) = state.power.setPowerState(on ? .on : .off) {
        state.failures += 1
        return error
      }
      state.powered = on
    }
    state.applied = true
    return nil
  }

  private func sampled(_ state: Running) -> Sampled<FanReading> {
    Sampled(
      reading: state.reading, generation: state.generation,
      timestampNanoseconds: state.timestamp)
  }

  /// Sets the fan when `request` is given, reads it, and tells whoever
  /// reads the fan when what it reports changed.
  private func act(_ request: CoolingRequest?, reapply: Bool = false)
    -> Result<Sampled<FanReading>, DriverError>
  {
    let (result, changed, node, log) = running.withLock { running
      -> (Result<Sampled<FanReading>, DriverError>, Bool, NodeHandle?, (any DriverLog)?) in
      guard var state = running else { return (.failure(.deviceRemoved), false, nil, nil) }
      switch state.phase {
      case .running: break
      case .suspended:
        // What is asked for during sleep is done on the way out of it.
        guard let request else { return (.failure(ThermalRefusal.suspended), false, nil, nil) }
        running?.request = request
        running?.applied = false
        return (.success(sampled(state)), false, nil, nil)
      case .stopped, .removed: return (.failure(.deviceRemoved), false, nil, nil)
      }
      var failure: DriverError?
      if let request {
        state.request = request
        failure = apply(&state)
      } else if reapply {
        failure = apply(&state)
      }
      let (changed, unread) = evaluate(&state)
      running = state
      if let failure { return (.failure(failure), changed, state.node, state.log) }
      // Reading the fan back is not what was asked of a caller that set it.
      if request == nil, !reapply, let unread {
        return (.failure(unread), changed, state.node, state.log)
      }
      return (.success(sampled(state)), changed, state.node, state.log)
    }
    if case .failure(let error) = result, let log {
      log.write(level: .error, category: "firmware", message: "fan: \(error)")
    }
    if changed, let node { environment.signalChange(node) }
    return result
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let info = context.node()
    guard acpiNode(info.properties, answersTo: Self.identities),
      let node = NodeHandle(rawValue: info.id)
    else { return .failure(.unsupported("node is not a fan")) }
    let methods: any ACPIDeviceMethods
    switch environment.methods(node) {
    case .success(let granted): methods = granted
    case .failure(let error): return .failure(error)
    }
    let information: FanInformation
    do throws(DriverError) {
      information = try FanInformation(
        information: methods.defines("_FIF") ? try methods.package("_FIF") : nil,
        states: methods.defines("_FPS") ? try methods.package("_FPS") : nil,
        settable: methods.defines("_FSL"))
    } catch {
      return .failure(error)
    }
    var state = Running(
      node: node, methods: methods, power: context.power(), log: context.log(),
      information: information)
    _ = evaluate(&state)
    if case .failure(let error) = context.register(
      node: node, implementation: .coolingDevice(self), as: ThermalFamily.self)
    {
      return .failure(error)
    }
    let summary = Self.summary(state)
    running.withLock { $0 = state }
    environment.signalChange(node)
    context.log().write(
      level: .info, category: "lifecycle",
      message: "started: " + summary + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  public func information() -> Result<FanInformation, DriverError> {
    running.withLock { running in
      guard let state = running, state.phase == .running || state.phase == .suspended else {
        return .failure(.deviceRemoved)
      }
      return .success(state.information)
    }
  }

  public func reading() -> Result<Sampled<FanReading>, DriverError> {
    running.withLock { running in
      guard let state = running, state.phase == .running || state.phase == .suspended else {
        return .failure(.deviceRemoved)
      }
      return .success(sampled(state))
    }
  }

  public func refresh() -> Result<Sampled<FanReading>, DriverError> { act(nil) }

  public func setCooling(_ request: CoolingRequest) -> Result<Void, DriverError> {
    act(request).map { _ in }
  }

  /// What the fan was last asked for, and whether that reached it.
  public var request: (request: CoolingRequest, applied: Bool)? {
    running.withLock { running in
      running.flatMap { state in state.request.map { ($0, state.applied) } }
    }
  }

  /// Firmware ran `Notify` on the fan: its speed is not what it was set to
  /// (0x80, ACPI 6.4 section 11.2.3).
  public func notified(_ value: UInt64) { _ = act(nil) }

  /// A fan whose driver goes away is left with nobody to speed it up, so
  /// it is left at all it has, unless the fan itself is gone.
  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    running.withLock { running in
      guard var state = running, state.phase == .running || state.phase == .suspended else {
        return
      }
      if reason != .removed {
        state.request = .maximum
        if let error = apply(&state) {
          state.log.write(
            level: .error, category: "firmware", message: "fan not left running: \(error)")
        }
      }
      state.phase = reason == .removed ? .removed : .stopped
      running = state
    }
    return .success(())
  }

  /// Firmware and the embedded controller have the fan through sleep.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return running.withLock { running in
      guard running?.phase == .running else { return .failure(ThermalRefusal.notStarted) }
      running?.phase = .suspended
      return .success(())
    }
  }

  /// Sleep may have left the fan anywhere: it is set again.
  public func resume() async -> Result<Void, DriverError> {
    let resumed = running.withLock { running -> Bool in
      guard running?.phase == .suspended else { return false }
      running?.phase = .running
      return true
    }
    guard resumed else { return .failure(.invalidRequest("device is not suspended")) }
    _ = act(nil, reapply: true)
    return .success(())
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    await stop(reason: .unbind)
  }

  private static func summary(_ state: Running) -> String {
    "phase \(state.phase) control \(state.information.control)"
      + " states \(state.information.states.count) generation \(state.generation)"
      + " evaluations \(state.evaluations) failures \(state.failures)"
      + (state.request.map { " asked \($0)" + (state.applied ? "" : " (not done)") } ?? "")
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state" else { return "" }
    return running.withLock { $0.map(Self.summary) ?? "" }
  }
}
