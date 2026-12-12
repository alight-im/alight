// The PCF857x as DeviceKit runs it (DeviceKit.md sections 8.2 and 10.3):
// the `Driver` of the expander's node and the `GPIO` family it registers
// there. The expander is a device on an I2C bus, so its driver is handed
// the bus endpoint firmware scoped to its address; its open-drain INT pin
// is a line of another controller, taken through that controller's `GPIO`
// family exactly as `drivers/i2c-hid` takes a touchpad's.

import GPIOBus
import I2CBus
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver. The driver runtime
/// implements it.
public protocol PCF857xEnvironment: Sendable {
  /// The expander's interrupt wiring: the node of the GPIO controller
  /// whose line the chip's open-drain INT output is wired to, and the
  /// line number there. Nil when firmware wires no interrupt; the lines
  /// are still served, without interrupts.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<(controller: NodeHandle, line: Int)?, DriverError>
  /// Queues a notification with `key` on the port a line's driver bound.
  /// It never waits.
  func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError>
}

/// The `GPIO` family's implementation.
public final class PCF857xBus: GPIOController {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var lines: PCF857xLines
    var phase = Phase.running
  }
  private let state: Mutex<State>
  private let environment: any PCF857xEnvironment

  init(lines: PCF857xLines, environment: any PCF857xEnvironment) {
    state = Mutex(State(lines: lines))
    self.environment = environment
  }

  public var lineCount: Int { state.withLock { $0.lines.lineCount } }
  public var counters: PCF857xCounters { state.withLock { $0.lines.counters } }

  /// Runs `body` on the controller when the chip may be transacted with,
  /// then delivers whatever the operation's sampling owes. Every operation
  /// can owe notifications because every pin read — and the read half of
  /// every latch write — is part of the interrupt machine.
  private func running<Value: Sendable>(
    _ body: (inout PCF857xLines) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    let outcome: Result<(Value, [PCF857xNotification]), DriverError> = state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("controller is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      do throws(DriverError) {
        let value = try body(&state.lines)
        return .success((value, state.lines.takeNotifications()))
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let pair):
      deliver(pair.1)
      return .success(pair.0)
    }
  }

  /// Delivers owed notifications; a line whose driver cannot be notified
  /// any more loses its interrupt instead of storming.
  private func deliver(_ owed: [PCF857xNotification]) {
    for notification in owed {
      if case .failure = environment.notify(port: notification.port, key: notification.key) {
        _ = releaseInterrupt(line: notification.line)
      }
    }
  }

  public func configure(line: Int, _ direction: GPIODirection) -> Result<Void, DriverError> {
    running { lines throws(DriverError) in try lines.configure(line: line, direction) }
  }
  public func read(line: Int) -> Result<Bool, DriverError> {
    running { lines throws(DriverError) in try lines.level(line: line) }
  }
  public func write(line: Int, high: Bool) -> Result<Void, DriverError> {
    running { lines throws(DriverError) in try lines.drive(line: line, high: high) }
  }
  public func releaseInterrupt(line: Int) -> Result<Void, DriverError> {
    running { lines throws(DriverError) in try lines.release(line: line) }
  }

  /// One line's interrupt, as its driver's `InterruptSource` uses it.
  private struct LineInterrupt: InterruptSourceBackend {
    let bus: PCF857xBus
    let line: Int
    let token: UInt64
    func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
      bus.running { lines throws(DriverError) in
        try lines.bind(line: line, token: token, port: port, key: key)
      }
    }
    func complete() -> Result<Void, DriverError> {
      bus.running { lines throws(DriverError) in try lines.complete(line: line, token: token) }
    }
    func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
      moderation == .disabled
        ? .success(()) : .failure(.unsupported("a line's interrupt is not moderated"))
    }
  }

  public func interrupt(
    line: Int, trigger: GPIOTrigger
  ) -> Result<any InterruptSourceBackend, DriverError> {
    running { lines throws(DriverError) in try lines.claim(line: line, trigger: trigger) }
      .map { LineInterrupt(bus: self, line: line, token: $0) }
  }

  /// The INT line interrupted: the pins are sampled and diffed, which is
  /// also what clears the chip's output.
  func service() -> Result<Void, DriverError> {
    running { lines throws(DriverError) in try lines.service() }.map { _ in () }
  }

  var phase: Phase { state.withLock { $0.phase } }

  /// Moves to `phase`. Nothing is ever written to silence the chip: it
  /// has nothing that silences it, so a suspended controller simply is
  /// not served.
  func move(to phase: Phase, from allowed: [Phase]) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard allowed.contains(state.phase) else {
        return .failure(.invalidRequest("controller is not in a state to do that"))
      }
      state.phase = phase
      return .success(())
    }
  }

  func resume() -> Result<Void, DriverError> {
    let outcome: Result<[PCF857xNotification], DriverError> = state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(
          state.phase == .removed
            ? .deviceRemoved : .invalidRequest("controller is not suspended"))
      }
      do throws(DriverError) {
        try state.lines.restore()
        state.phase = .running
        return .success(state.lines.takeNotifications())
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let owed):
      deliver(owed)
      return .success(())
    }
  }

  func summary() -> String { state.withLock { "\($0.phase), " + $0.lines.summary } }
}

/// The driver of one expander's node. Firmware describes the chip as a
/// child of its I2C controller (one of the family's compatibles, the
/// address in `reg`); the manager scopes the bus endpoint to that
/// address, and the driver takes its INT line from the GPIO controller
/// firmware names. The compatible names the chip's width exactly.
public final class PCF857xDriver: Driver {
  private struct Running: Sendable {
    let bus: PCF857xBus
    let source: InterruptSource?
    let line: (any GPIOLineEndpoint)?
    let log: any DriverLog
  }
  private let environment: any PCF857xEnvironment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  public init(environment: any PCF857xEnvironment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  public static let deviceTreeCompatible = "nxp,pcf8574"

  /// The compatible strings of every chip geometry the driver serves:
  /// the eight-line PCF8574 and PCF8574A and the sixteen-line PCF8575.
  public static let compatibles: [String] = PCF857xVariant.served.flatMap(\.compatibleNames)

  public static let manifestEntry = DriverManifestEntry(
    name: "PCF857xGPIO", executable: "PCF857xGPIO.Main",
    matchDictionaries: compatibles.map {
      MatchDictionary(forms: [("dt.compatible", .scalar(.string($0)))], score: 500)!
    },
    familiesOffered: [GPIOFamily.familyName],
    familiesUsed: [I2CFamily.familyName, GPIOFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  /// The chip geometry firmware's compatible evidence names, or nil when
  /// the node is none of the family's chips.
  static func matchedVariant(_ properties: [String: PropertyValue]) -> PCF857xVariant? {
    let names: [String]
    switch properties["dt.compatible"] {
    case .string(let name)?: names = [name]
    case .array(let values)?:
      names = values.compactMap { value in
        if case .string(let name) = value { return name }
        return nil
      }
    default: return nil
    }
    for variant in PCF857xVariant.served {
      if names.contains(where: { variant.compatibleNames.contains($0) }) { return variant }
    }
    return nil
  }

  static func matches(_ properties: [String: PropertyValue]) -> Bool {
    matchedVariant(properties) != nil
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.matches(node.properties) ? .accept(0) : .decline("node is not a pcf857x expander")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let variant = Self.matchedVariant(node.properties) else {
      return .failure(.unsupported("node is not a pcf857x expander"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("expander node has no device slot"))
    }
    // The bus the expander is on: the manager hands the endpoint firmware
    // scoped to the expander's own address.
    guard let provider = NodeHandle(rawValue: node.provider) else {
      return .failure(.invalidRequest("expander node has no bus"))
    }
    let device: any I2CDeviceEndpoint
    switch await context.connect(node: provider, as: I2CFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): device = endpoint
    }
    // The INT line, when firmware wires one: level-low, because the
    // chip's output is open-drain and holds until the pins answer.
    var source: InterruptSource?
    var line: (any GPIOLineEndpoint)?
    switch environment.interrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(.none): break
    case .success(.some((let controller, _))):
      let gpioLine: any GPIOLineEndpoint
      switch await context.connect(node: controller, as: GPIOFamily.self) {
      case .failure(let error): return .failure(error)
      case .success(let endpoint): gpioLine = endpoint
      }
      // The line is this expander's alone, so an interrupt still claimed
      // on it was a predecessor's that ended without stopping: it is
      // taken over before being claimed.
      if case .failure(let error) = gpioLine.releaseInterrupt() { return .failure(error) }
      if case .failure(let error) = gpioLine.configure(.input) {
        return .failure(error)
      }
      switch gpioLine.interrupt(trigger: .levelLow) {
      case .failure(let error): return .failure(error)
      case .success(let backend):
        let handle = InterruptHandle(rawValue: key) ?? InterruptHandle(rawValue: 1)!
        let interruptSource = InterruptSource(interrupt: handle, backend: backend)
        if case .failure(let error) = interruptSource.bind(port: port, key: key) {
          _ = gpioLine.releaseInterrupt()
          return .failure(error)
        }
        source = interruptSource
        line = gpioLine
      }
    }
    let lines: PCF857xLines
    do throws(DriverError) {
      lines = try PCF857xLines(device: device, interrupts: source != nil, variant: variant)
    } catch {
      if let line { _ = line.releaseInterrupt() }
      return .failure(error)
    }
    let bus = PCF857xBus(lines: lines, environment: environment)
    let log = context.log()
    running.withLock { $0 = Running(bus: bus, source: source, line: line, log: log) }
    context.setProperty(key: "gpio.lines", value: .u64(UInt64(bus.lineCount)))
    if case .failure(let error) = context.register(
      node: own, implementation: bus, as: GPIOFamily.self)
    {
      running.withLock { $0 = nil }
      if let line { _ = line.releaseInterrupt() }
      _ = bus.move(to: .stopped, from: [.running])
      return .failure(error)
    }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + bus.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The INT line was delivered: the pins are sampled and diffed, then
  /// the line is completed so a level still held notifies again.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), let source = current.source,
      source.noteDelivery() == .pending
    else { return }
    // The chip cannot be silenced, so its line can fire while the driver
    // is suspended. Neither served nor completed, it stays masked until
    // the resume's samples catch the pins up.
    guard current.bus.phase == .running else { return }
    if case .failure(let error) = current.bus.service() {
      // Not completed: an expander that cannot be served stays masked.
      current.log.write(
        level: .error, category: "interrupt", message: "expander not served: \(error)")
      return
    }
    if case .failure(let error) = source.complete() {
      current.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  /// Stopping leaves the pins as they are: devices on them may still be
  /// running, and a pin that changes under one glitches it.
  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    if let line = current.line { _ = line.releaseInterrupt() }
    let all: [PCF857xBus.Phase] = [.running, .suspended, .leaving, .stopped]
    let result = current.bus.move(to: reason == .removed ? .removed : .stopped, from: all)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// A suspended expander is not served. The chip cannot be silenced, so
  /// its INT may stay low for the sleep; nothing is notified until the
  /// resume samples what changed.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return current.bus.move(to: .suspended, from: [.running])
  }

  /// Resuming writes the latch back in case the chip lost power and
  /// samples the pins: a level that moved while the system slept is
  /// notified exactly as the lines' triggers ask.
  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.bus.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.bus.move(to: .leaving, from: [.running, .suspended])
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.bus.summary()
  }
}
