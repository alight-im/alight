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
  /// Entries of one `_ART` or `_TRT` table. ACPI leaves the package
  /// variable-length; this bound keeps malformed firmware from turning one
  /// zone evaluation into unbounded driver memory.
  public static let relationshipEntries = 256
  /// Entries of `_TZD`, likewise bounded because ACPI leaves it
  /// variable-length.
  public static let zoneDevices = 256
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

  private static func devices(
    _ methods: any ACPIDeviceMethods, _ method: String,
    limit: Int = ThermalLimits.devicesPerTripPoint
  ) throws(DriverError) -> [String] {
    let elements = try methods.package(method)
    guard elements.count <= limit else {
      throw ThermalRefusal.shape(method)
    }
    var paths: [String] = []
    for element in elements {
      guard case .reference(let path) = element else { throw ThermalRefusal.shape(method) }
      paths.append(path)
    }
    return paths
  }

  /// An integer object exactly as ACPI returned it. Width conversion is
  /// never applied here because `_TRT` fields are architectural integers,
  /// not necessarily 32-bit values.
  private static func integer(_ object: ACPIObject, _ method: String) throws(DriverError) -> UInt64 {
    guard case .integer(let value) = object else { throw ThermalRefusal.shape(method) }
    return value
  }

  /// One namespace reference object exactly as firmware returned it.
  private static func reference(_ methods: any ACPIDeviceMethods, _ method: String) throws(DriverError)
    -> String
  {
    switch methods.evaluate(method, []) {
    case .success(.reference(let path)): return path
    case .success: throw ThermalRefusal.shape(method)
    case .failure(let error): throw error
    }
  }

  /// The name `_STR` gives the zone. ACPI strings are byte strings, usually
  /// NUL-terminated in the namespace; invalid UTF-8 is malformed evidence,
  /// not text with replacement characters.
  private static func name(_ methods: any ACPIDeviceMethods) throws(DriverError) -> String? {
    guard methods.defines("_STR") else { return nil }
    switch methods.evaluate("_STR", []) {
    case .success(.text(let bytes)):
      let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
      guard let name = String(bytes: bytes[..<end], encoding: .utf8) else {
        throw ThermalRefusal.shape("_STR")
      }
      return name
    case .success: throw ThermalRefusal.shape("_STR")
    case .failure(let error): throw error
    }
  }

  /// A temperature interface's answer converted to absolute millidegrees
  /// Celsius. With `_RTV` nonzero ACPI makes the critical trip point the
  /// zero point and every other temperature a signed offset below it in
  /// tenths of a degree. `_CRT` itself is the reference and is therefore
  /// read as the absolute value that defines that zero point; without it a
  /// relative zone has no representable temperature scale.
  private static func temperature(
    _ object: ACPIObject, _ method: String, relative: Bool, criticalTenths: UInt64?
  ) throws(DriverError) -> Int {
    guard relative else { return try millidegrees(object, method) }
    guard case .integer(let raw) = object, let criticalTenths,
      criticalTenths <= UInt64(Int64.max)
    else { throw ThermalRefusal.shape(method) }
    // Positive values are tenths below critical. A two's-complement
    // negative value is the only representation of a temperature above it.
    let tenths = Int64(criticalTenths) - Int64(bitPattern: raw)
    guard tenths >= 0, tenths <= Int64(UInt32.max) else { throw ThermalRefusal.shape(method) }
    return Int(tenths) * 100 - 273_150
  }

  /// One `_ART` table. Every entry is validated; unlike a lenient parser,
  /// a bad entry is never dropped because dropping it would silently change
  /// the platform's cooling policy.
  private static func activeRelationships(_ methods: any ACPIDeviceMethods) throws(DriverError)
    -> ThermalActiveRelationshipTable?
  {
    guard methods.defines("_ART") else { return nil }
    let objects = try methods.package("_ART")
    guard let first = objects.first, case .integer(let revision) = first, revision == 0,
      objects.count - 1 <= ThermalLimits.relationshipEntries
    else { throw ThermalRefusal.shape("_ART") }
    var entries: [ThermalActiveRelationship] = []
    for object in objects.dropFirst() {
      guard case .package(let fields) = object, fields.count == 13,
        case .reference(let fan) = fields[0], case .reference(let target) = fields[1]
      else { throw ThermalRefusal.shape("_ART") }
      let weight = try integer(fields[2], "_ART")
      guard weight <= 100 else { throw ThermalRefusal.shape("_ART") }
      var levels: [UInt32?] = []
      for fieldObject in fields[3...12] {
        let level = try field(fieldObject, "_ART")
        guard level.map({ $0 <= 100 }) ?? true else { throw ThermalRefusal.shape("_ART") }
        levels.append(level)
      }
      guard
        let entry = ThermalActiveRelationship(
          fan: fan, target: target, weightPercent: UInt32(weight), maximumLevels: levels)
      else { throw ThermalRefusal.shape("_ART") }
      entries.append(entry)
    }
    return ThermalActiveRelationshipTable(revision: revision, entries: entries)
  }

  /// One `_TRT` table. Reserved words are preserved exactly but never
  /// interpreted.
  private static func thermalRelationships(_ methods: any ACPIDeviceMethods) throws(DriverError)
    -> [ThermalRelationship]
  {
    guard methods.defines("_TRT") else { return [] }
    let objects = try methods.package("_TRT")
    guard objects.count <= ThermalLimits.relationshipEntries else {
      throw ThermalRefusal.shape("_TRT")
    }
    var entries: [ThermalRelationship] = []
    for object in objects {
      guard case .package(let fields) = object, fields.count == 8,
        case .reference(let source) = fields[0], case .reference(let target) = fields[1]
      else { throw ThermalRefusal.shape("_TRT") }
      entries.append(
        ThermalRelationship(
          source: source, target: target,
          influenceTenthsKelvinPerWatt: try integer(fields[2], "_TRT"),
          samplingTenthsOfSecond: try integer(fields[3], "_TRT"),
          reserved1: try integer(fields[4], "_TRT"),
          reserved2: try integer(fields[5], "_TRT"),
          reserved3: try integer(fields[6], "_TRT"),
          reserved4: try integer(fields[7], "_TRT")))
    }
    return entries
  }

  /// The zone's static firmware evidence and its polling period. `_ART`
  /// makes every `_ALx` irrelevant by specification, so those lists are
  /// neither evaluated nor exposed when a relationship table exists.
  private static func trips(_ methods: any ACPIDeviceMethods) throws(DriverError)
    -> (ThermalTrips, UInt32)
  {
    func integerIfDefined(_ method: String) throws(DriverError) -> UInt64? {
      methods.defines(method) ? try methods.integer(method) : nil
    }
    let relative = try integerIfDefined("_RTV").map { $0 != 0 } ?? false
    func critical() throws(DriverError) -> (millidegrees: Int, tenths: UInt64)? {
      guard methods.defines("_CRT") else { return nil }
      switch methods.evaluate("_CRT", []) {
      case .success(.integer(let tenths)) where tenths <= UInt64(UInt32.max):
        return (try millidegrees(.integer(tenths), "_CRT"), tenths)
      case .success: throw ThermalRefusal.shape("_CRT")
      case .failure(let error): throw error
      }
    }
    let criticalTrip = try critical()
    if relative, criticalTrip == nil { throw ThermalRefusal.shape("_RTV") }
    func trip(_ method: String) throws(DriverError) -> Int? {
      guard methods.defines(method) else { return nil }
      switch methods.evaluate(method, []) {
      case .success(let object):
        return try temperature(
          object, method, relative: relative, criticalTenths: criticalTrip?.tenths)
      case .failure(let error): throw error
      }
    }
    let relationships = try activeRelationships(methods)
    var active: [ThermalActiveTrip] = []
    for number in UInt8(0)..<10 {
      guard let millidegrees = try trip("_AC\(number)") else { continue }
      let list = "_AL\(number)"
      active.append(
        ThermalActiveTrip(
          number: number, millidegrees: millidegrees,
          devices: relationships == nil && methods.defines(list) ? try devices(methods, list) : []))
    }
    let minimumThrottle = try integerIfDefined("_MTL")
    guard minimumThrottle.map({ $0 <= 100 }) ?? true else { throw ThermalRefusal.shape("_MTL") }
    let passiveCooling = ThermalPassiveCooling(
      processors: methods.defines("_PSL") ? try devices(methods, "_PSL") : [],
      thermalConstant1: try integerIfDefined("_TC1"),
      thermalConstant2: try integerIfDefined("_TC2"),
      fastSamplingMilliseconds: try integerIfDefined("_TFP"),
      samplingTenthsOfSecond: try integerIfDefined("_TSP"),
      minimumThrottlePercent: minimumThrottle)
    var polling: UInt32 = 0
    if methods.defines("_TZP") {
      // Tenths of a second.
      let tenths = try methods.integer("_TZP")
      guard tenths <= UInt64(UInt32.max / 100) else { throw ThermalRefusal.shape("_TZP") }
      polling = UInt32(tenths) * 100
    }
    return (
      ThermalTrips(
        critical: criticalTrip?.millidegrees, hot: try trip("_HOT"), passive: try trip("_PSV"),
        active: active, warm: try trip("_CR3"), passiveCooling: passiveCooling,
        activeRelationships: relationships,
        thermalRelationships: try thermalRelationships(methods),
        zoneDevices: methods.defines("_TZD")
          ? try devices(methods, "_TZD", limit: ThermalLimits.zoneDevices) : [],
        sensorDevice: methods.defines("_TSN") ? try reference(methods, "_TSN") : nil,
        name: try name(methods), relativeTemperatures: relative), polling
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
      switch state.methods.evaluate("_TMP", []) {
      case .success(let object):
        temperature = try Self.temperature(
          object, "_TMP", relative: state.trips.relativeTemperatures,
          criticalTenths: state.trips.critical.map { UInt64(($0 + 273_150) / 100) })
      case .failure(let error): throw error
      }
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

  /// Evaluates `_SCP` and then re-reads the trip points and relationship
  /// tables, because firmware is expressly allowed to reassign them from
  /// the policy. The write is never made while the zone is asleep or after
  /// removal; limits are unrepresentable outside ACPI's one-through-five
  /// range because `ThermalCoolingPolicy` is failable.
  public func setCoolingPolicy(_ policy: ThermalCoolingPolicy) -> Result<Void, DriverError> {
    let access = running.withLock { running -> Result<any ACPIDeviceMethods, DriverError> in
      guard let state = running else { return .failure(.deviceRemoved) }
      if state.phase == .running { return .success(state.methods) }
      if state.phase == .suspended { return .failure(ThermalRefusal.suspended) }
      return .failure(.deviceRemoved)
    }
    let methods: any ACPIDeviceMethods
    switch access {
    case .success(let value): methods = value
    case .failure(let error): return .failure(error)
    }
    guard methods.defines("_SCP") else {
      return .failure(.unsupported("the thermal zone has no cooling-policy method"))
    }
    switch methods.evaluate(
      "_SCP", [policy.mode.rawValue, policy.acousticLimit, policy.powerLimit])
    {
    case .success(.none): break
    case .success: return .failure(ThermalRefusal.shape("_SCP"))
    case .failure(let error): return .failure(error)
    }
    let outcome = read(everything: true, rearm: false)
    finish(outcome)
    if let failure = outcome.failure { return .failure(failure) }
    return .success(())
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
