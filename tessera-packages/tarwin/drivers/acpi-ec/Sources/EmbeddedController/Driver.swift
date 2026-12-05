// The embedded controller as DeviceKit runs it (DeviceKit.md section 8.2):
// the `Driver` of the controller's node and the `EmbeddedController` family
// it registers there.

import Synchronization
import TarwinDeviceKit

/// The controller's data and status/command registers as its slot grants
/// them. Firmware may describe system-I/O ports or memory-mapped bytes; both
/// are the same byte register protocol from here upward.
public struct ECRegisterBlock: Sendable {
  public let data: any ECRegisterBackend
  public let command: any ECRegisterBackend
  /// Firmware's own code talks to the controller too (`_GLK` is 1): every
  /// exchange is made holding the firmware lock.
  public let sharedWithFirmware: Bool

  public init(
    data: any ECRegisterBackend, command: any ECRegisterBackend,
    sharedWithFirmware: Bool = false
  ) {
    self.data = data
    self.command = command
    self.sharedWithFirmware = sharedWithFirmware
  }

  /// The system-I/O form of the grant.
  public init(
    ports: any ECPortBackend, dataPort: UInt16, commandPort: UInt16,
    sharedWithFirmware: Bool = false
  ) {
    self.init(
      data: ECPortRegisterBackend(ports: ports, port: dataPort),
      command: ECPortRegisterBackend(ports: ports, port: commandPort),
      sharedWithFirmware: sharedWithFirmware)
  }
}

/// What the driver's process gives the driver: the resources of its slot
/// (Tarwin.md section 19.2) and time. The driver runtime implements it;
/// nothing here reaches hardware by itself.
public protocol ECDriverEnvironment: Sendable {
  func registers(_ slot: DeviceSlotHandle) -> Result<ECRegisterBlock, DriverError>
  /// The controller's event line (its general-purpose event, or the
  /// interrupt of a hardware-reduced platform), unbound. Nil when the slot
  /// has none: the controller is then polled through `schedulePoll`.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError>
  /// Asks for the driver's `poll()` to be run once, this long from now; nil
  /// cancels the ask. The driver asks only for a controller that has no
  /// event line, and never has more than one ask outstanding: the process
  /// runs `poll()` when the timer it keeps for the ask fires.
  func schedulePoll(afterMilliseconds: UInt32?)
  func delay() -> any ECDelay
  /// Takes the lock firmware's own code holds while it uses the controller
  /// (the ACPI global lock, through the slot's firmware call). Called only
  /// for a controller shared with firmware.
  func acquireFirmwareLock(_ slot: DeviceSlotHandle) -> Result<Void, DriverError>
  func releaseFirmwareLock(_ slot: DeviceSlotHandle)
  /// Events wait to be taken: wake whoever takes them.
  func signalQueries()
}

/// The driver's state and the family's implementation. Everything that
/// touches the controller happens under one lock: its exchanges must not
/// interleave.
final class ECCore: EmbeddedControllerEndpoint {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: ~Copyable {
    var controller: EmbeddedControllerPorts
    var phase = Phase.running
    /// The event line was delivered and has not been completed: taken while
    /// suspended, or left because more events wait than may be held.
    var owed = false
    /// The controller holds events there was no room for.
    var more = false
    /// The controller's events were given up; its line stays masked.
    var eventsGivenUp = false
  }

  let environment: any ECDriverEnvironment
  let log: any DriverLog
  let slot: DeviceSlotHandle
  let shared: Bool
  let interrupt: InterruptSource?
  /// How often a controller without an event line is asked for its events.
  let pollMilliseconds: UInt32
  let state: Mutex<State>

  init(
    environment: any ECDriverEnvironment, log: any DriverLog, slot: DeviceSlotHandle, shared: Bool,
    interrupt: InterruptSource?, pollMilliseconds: UInt32,
    controller: sending EmbeddedControllerPorts
  ) {
    self.environment = environment
    self.log = log
    self.slot = slot
    self.shared = shared
    self.interrupt = interrupt
    self.pollMilliseconds = pollMilliseconds
    state = Mutex(State(controller: controller))
  }

  /// Arms or cancels the one-shot poll of a controller that has no event
  /// line: armed while running, cancelled in every other phase. Each poll
  /// asks again, so the ask is always outstanding exactly once.
  private func updatePoll(_ phase: Phase) {
    guard interrupt == nil else { return }
    environment.schedulePoll(afterMilliseconds: phase == .running ? pollMilliseconds : nil)
  }

  /// Runs `body` on the controller, holding the firmware lock when the
  /// controller is shared with firmware. A controller found gone stays gone.
  private func exchange<Value>(
    _ state: inout State,
    _ body: (inout EmbeddedControllerPorts) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    if shared, case .failure(let error) = environment.acquireFirmwareLock(slot) {
      return .failure(error)
    }
    defer { if shared { environment.releaseFirmwareLock(slot) } }
    do throws(DriverError) {
      return .success(try body(&state.controller))
    } catch {
      if error == .deviceRemoved { state.phase = .removed }
      return .failure(error)
    }
  }

  private func refusal(_ phase: Phase) -> DriverError? {
    switch phase {
    case .running: nil
    case .suspended: .invalidRequest("controller is suspended")
    case .leaving, .stopped, .removed: .deviceRemoved
    }
  }

  func read(offset: UInt8, count: Int) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      if let error = refusal(state.phase) { return .failure(error) }
      return exchange(&state) { ec throws(DriverError) in try ec.read(offset: offset, count: count) }
    }
  }

  func write(offset: UInt8, bytes: [UInt8]) -> Result<Void, DriverError> {
    state.withLock { state in
      if let error = refusal(state.phase) { return .failure(error) }
      return exchange(&state) { ec throws(DriverError) in try ec.write(offset: offset, bytes: bytes) }
    }
  }

  /// Asks the controller for its events while it may be asked. Whether the
  /// line is to be completed now, and whether events newly wait to be taken.
  private func pump(_ state: inout State) -> (complete: Bool, signal: Bool) {
    guard state.phase == .running, !state.eventsGivenUp else { return (false, false) }
    let before = state.controller.queries.count
    let outcome = exchange(&state) { ec throws(DriverError) in try ec.service() }
    let signal = state.controller.queries.count > before
    state.more = false
    var served = true
    switch outcome {
    case .success(.idle): break
    case .success(.full):
      state.more = true
      served = false
    case .success(.stuck):
      state.eventsGivenUp = true
      served = false
      log.write(
        level: .error, category: "interrupt",
        message: "controller claims events it does not name; its events are given up")
    case .failure(let error):
      log.write(level: .error, category: "interrupt", message: "events not read: \(error)")
      // A controller that is gone raises nothing more. One that did not
      // answer is asked again when its line fires again.
      served = error != .deviceRemoved
    }
    let complete = served && state.owed
    if complete { state.owed = false }
    return (complete, signal)
  }

  private func finish(_ pumped: (complete: Bool, signal: Bool)) {
    if pumped.signal { environment.signalQueries() }
    if pumped.complete, let interrupt, case .failure(let error) = interrupt.complete() {
      log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  /// Events the controller raised before anyone listened: an edge-triggered
  /// line was pulled for them already and will not be pulled again.
  func begin() { finish(state.withLock { pump(&$0) }) }

  /// The poll the process was asked for is due. Nothing for a controller
  /// that has an event line, nor while the driver is not running: sleep and
  /// shutdown cancel the ask rather than being chased by it.
  func poll() {
    guard interrupt == nil else { return }
    let outcome = state.withLock { state -> ((complete: Bool, signal: Bool), Phase)? in
      guard state.phase == .running else { return nil }
      return (pump(&state), state.phase)
    }
    guard let (pumped, phase) = outcome else { return }
    finish(pumped)
    updatePoll(phase)
  }

  /// One delivery of the event line. While suspended the events are read
  /// once resumed; once given up or closing, the line stays masked.
  func service() {
    finish(
      state.withLock { state in
        state.owed = true
        return pump(&state)
      })
  }

  func takeQueries() -> Result<[UInt8], DriverError> {
    let (result, pumped) = state.withLock {
      state -> (Result<[UInt8], DriverError>, (complete: Bool, signal: Bool)) in
      if let error = refusal(state.phase) { return (.failure(error), (false, false)) }
      let taken = state.controller.takeQueries()
      // The controller was left holding events for want of room.
      return (.success(taken), state.more ? pump(&state) : (false, false))
    }
    finish(pumped)
    return result
  }

  func suspend() -> Result<Void, DriverError> {
    let result: Result<Void, DriverError> = state.withLock { state in
      guard state.phase == .running else {
        return .failure(.invalidRequest("controller is not running"))
      }
      state.phase = .suspended
      return .success(())
    }
    if case .success = result { updatePoll(.suspended) }
    return result
  }

  /// Back from sleep: what the controller raised meanwhile (the lid, the
  /// power button, the charger) is read now.
  func resume() -> Result<Void, DriverError> {
    let pumped = state.withLock { state -> (complete: Bool, signal: Bool)? in
      guard state.phase == .suspended else { return nil }
      state.phase = .running
      return pump(&state)
    }
    guard let pumped else { return .failure(.invalidRequest("controller is not suspended")) }
    finish(pumped)
    updatePoll(.running)
    return .success(())
  }

  /// Closes the service. With `quiesce` the controller is taken out of
  /// burst mode; a removed controller is not touched.
  func close(to phase: Phase, quiesce: Bool) -> Result<Void, DriverError> {
    updatePoll(phase)
    return state.withLock { state in
      let was = state.phase
      guard was != .removed else { return .success(()) }
      state.phase = phase
      guard quiesce, was == .running || was == .suspended else { return .success(()) }
      return exchange(&state) { ec throws(DriverError) in try ec.quiesce() }
    }
  }

  func summary() -> String {
    state.withLock { state in
      let counters = state.controller.counters
      return "phase \(state.phase) read \(counters.bytesRead) written \(counters.bytesWritten)"
        + " queries \(counters.queries) waiting \(state.controller.queries.count)"
        + " stray \(counters.strayBytes) empty \(counters.emptyEvents)"
        + " timeouts \(counters.timeouts)" + (state.eventsGivenUp ? " events given up" : "")
    }
  }

  var counters: ECCounters { state.withLock { $0.controller.counters } }
}

/// The driver of the embedded controller's node. The process's port loop
/// calls `interruptDelivered()` when the key bound for the event line
/// arrives.
public final class EmbeddedControllerDriver: Driver {
  private let environment: any ECDriverEnvironment
  private let port: UInt64
  private let key: UInt64
  private let pollMilliseconds: UInt32
  private let running = Mutex<ECCore?>(nil)

  public static let hardwareID = "PNP0C09"

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for the event line. `pollMilliseconds` is how often a
  /// controller without an event line is asked for its events: twenty
  /// milliseconds keeps the lid, the keys and the charger within human
  /// perception while costing the process one short exchange per poll.
  public init(
    environment: any ECDriverEnvironment, port: UInt64, key: UInt64,
    pollMilliseconds: UInt32 = 20
  ) {
    self.environment = environment
    self.port = port
    self.key = key
    self.pollMilliseconds = pollMilliseconds
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1). The
  /// controller reports the lid, the power button and the charger, which
  /// wake the system.
  public static let manifestEntry = DriverManifestEntry(
    name: "EmbeddedController", executable: "EmbeddedController.Main",
    matchDictionaries: [
      MatchDictionary(forms: [("acpi.hid", .scalar(.string(hardwareID)))], score: 500)!,
      MatchDictionary(forms: [("acpi.cid", .scalar(.string(hardwareID)))], score: 400)!,
    ],
    familiesOffered: [EmbeddedControllerFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["platform"]))

  private static func names(_ properties: [String: PropertyValue]) -> Bool {
    for key in ["acpi.hid", "acpi.cid"] {
      switch properties[key] {
      case .string(let name)? where name == hardwareID: return true
      case .array(let values)?:
        for case .string(let name) in values where name == hardwareID { return true }
      default: break
      }
    }
    return false
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.names(node.properties) ? .accept(0) : .decline("node is not an embedded controller")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.names(node.properties) else {
      return .failure(.unsupported("node is not an embedded controller"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let block: ECRegisterBlock
    switch environment.registers(slot) {
    case .failure(let error): return .failure(error)
    case .success(let granted): block = granted
    }
    let interrupt: InterruptSource?
    switch environment.interrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(let source): interrupt = source
    }
    // Bringing the controller up takes it out of whatever an earlier owner
    // left it in.
    if block.sharedWithFirmware, case .failure(let error) = environment.acquireFirmwareLock(slot) {
      return .failure(error)
    }
    let core: ECCore
    do throws(DriverError) {
      defer { if block.sharedWithFirmware { environment.releaseFirmwareLock(slot) } }
      core = ECCore(
        environment: environment, log: context.log(), slot: slot,
        shared: block.sharedWithFirmware, interrupt: interrupt,
        pollMilliseconds: pollMilliseconds,
        controller: try EmbeddedControllerPorts(
          data: block.data, command: block.command, delay: environment.delay()))
    } catch { return .failure(error) }
    running.withLock { $0 = core }
    if case .failure(let error) = context.register(
      node: own, implementation: core, as: EmbeddedControllerFamily.self)
    {
      running.withLock { $0 = nil }
      _ = core.close(to: .stopped, quiesce: true)
      return .failure(error)
    }
    if let interrupt {
      if case .failure(let error) = interrupt.bind(port: port, key: key) {
        running.withLock { $0 = nil }
        _ = core.close(to: .stopped, quiesce: true)
        return .failure(error)
      }
      context.setProperty(key: "power.wakeCapable", value: .bool(true))
    }
    core.begin()
    if interrupt == nil { environment.schedulePoll(afterMilliseconds: pollMilliseconds) }
    core.log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// One delivery of the controller's event line: its events are read and
  /// whoever runs their methods is woken, then the kernel unmasks.
  public func interruptDelivered() {
    guard let core = running.withLock({ $0 }), let interrupt = core.interrupt,
      interrupt.noteDelivery() == .pending
    else { return }
    core.service()
  }

  /// The timer the process keeps for `schedulePoll` fired: a controller
  /// without an event line is asked for its events.
  public func poll() {
    guard let core = running.withLock({ $0 }) else { return }
    core.poll()
  }

  /// The family endpoint registered on the controller's node.
  public var endpoint: (any EmbeddedControllerEndpoint)? { running.withLock { $0 } }

  public var counters: ECCounters? { running.withLock { $0 }?.counters }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let result =
      reason == .removed
      ? core.close(to: .removed, quiesce: false) : core.close(to: .stopped, quiesce: true)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// The controller has no power state of its own and stays awake through
  /// sleep: it is what notices the lid and the power button.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return core.suspend()
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return core.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return core.close(to: .leaving, quiesce: true)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let core = running.withLock({ $0 }) else { return "" }
    return core.summary()
  }
}
