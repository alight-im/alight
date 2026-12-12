// The PCA9555 as DeviceKit runs it (DeviceKit.md sections 8.2 and 10.3):
// the `Driver` of the expander's node and the `GPIO` family it registers
// there. The expander is a device on an I2C bus, so where the PL061's
// driver is handed registers the expander's is handed the bus endpoint
// firmware scoped to its address, and where the PL061 has an interrupt of
// its own the expander has its open-drain INT pin on a line of another
// controller, taken through that controller's `GPIO` family exactly as
// `drivers/i2c-hid` takes a touchpad's.

import GPIOBus
import I2CBus
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver. The driver runtime
/// implements it.
public protocol PCA9555Environment: Sendable {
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
public final class PCA9555Bus: GPIOController {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var lines: PCA9555Lines
    var phase = Phase.running
  }
  private let state: Mutex<State>
  private let environment: any PCA9555Environment

  init(lines: PCA9555Lines, environment: any PCA9555Environment) {
    state = Mutex(State(lines: lines))
    self.environment = environment
  }

  public var lineCount: Int { state.withLock { $0.lines.lineCount } }
  public var counters: PCA9555Counters { state.withLock { $0.lines.counters } }

  /// Runs `body` on the controller when the chip may be transacted with,
  /// then delivers whatever the operation's sampling owes. Every operation
  /// can owe notifications because every input read is part of the
  /// interrupt machine.
  private func running<Value: Sendable>(
    _ body: (inout PCA9555Lines) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    let outcome: Result<(Value, [PCA9555Notification]), DriverError> = state.withLock { state in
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
  private func deliver(_ owed: [PCA9555Notification]) {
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
    let bus: PCA9555Bus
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

  /// The INT line interrupted: the input ports are sampled and diffed,
  /// which is also what clears the chip's output.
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
    let outcome: Result<[PCA9555Notification], DriverError> = state.withLock { state in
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
/// firmware names. The compatible names the chip's geometry exactly, so
/// the lines serve only the registers the chip has.
public final class PCA9555Driver: Driver {
  private struct Running: Sendable {
    let bus: PCA9555Bus
    let source: InterruptSource?
    let line: (any GPIOLineEndpoint)?
    let log: any DriverLog
  }
  private let environment: any PCA9555Environment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  public init(environment: any PCA9555Environment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  public static let deviceTreeCompatible = "nxp,pca9555"

  /// The compatible strings of every chip geometry the driver serves:
  /// the plain sixteen-, eight- and four-line PCA953x/PCA955x chips and
  /// the agile PCAL9555A, PCAL6416A, PCAL9535A and PCAL6408A.
  public static let compatibles: [String] = PCA9555Variant.served.flatMap(\.compatibleNames)

  public static let manifestEntry = DriverManifestEntry(
    name: "PCA9555GPIO", executable: "PCA9555GPIO.Main",
    matchDictionaries: compatibles.map {
      MatchDictionary(forms: [("dt.compatible", .scalar(.string($0)))], score: 500)!
    },
    familiesOffered: [GPIOFamily.familyName],
    familiesUsed: [I2CFamily.familyName, GPIOFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  /// The chip geometry firmware's compatible evidence names, or nil when
  /// the node is none of the family's chips.
  static func matchedVariant(_ properties: [String: PropertyValue]) -> PCA9555Variant? {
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
    for variant in PCA9555Variant.served {
      if names.contains(where: { variant.compatibleNames.contains($0) }) { return variant }
    }
    return nil
  }

  static func matches(_ properties: [String: PropertyValue]) -> Bool {
    matchedVariant(properties) != nil
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.matches(node.properties) ? .accept(0) : .decline("node is not a pca953x/955x expander")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let variant = Self.matchedVariant(node.properties) else {
      return .failure(.unsupported("node is not a pca953x/955x expander"))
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
    // chip's output is open-drain and holds until the input ports answer.
    var source: InterruptSource?
    var line: (any GPIOLineEndpoint)?
    // A chip with no INT output is never wired to a GPIO line, whatever
    // firmware evidence says: there is no pin that could assert it.
    let interruptWiring: Result<(controller: NodeHandle, line: Int)?, DriverError> =
      variant.hasInterruptOutput ? environment.interrupt(slot) : .success(nil)
    switch interruptWiring {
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
    let lines: PCA9555Lines
    do throws(DriverError) {
      lines = try PCA9555Lines(device: device, interrupts: source != nil, variant: variant)
    } catch {
      if let line { _ = line.releaseInterrupt() }
      return .failure(error)
    }
    let bus = PCA9555Bus(lines: lines, environment: environment)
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

  /// The INT line was delivered: the ports are sampled and diffed, then
  /// the line is completed so a level still held notifies again.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), let source = current.source,
      source.noteDelivery() == .pending
    else { return }
    // The chip cannot be silenced, so its line can fire while the driver
    // is suspended. Neither served nor completed, it stays masked until
    // the resume's sample catches the pins up.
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
    let all: [PCA9555Bus.Phase] = [.running, .suspended, .leaving, .stopped]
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

  /// Resuming writes the registers back in case the chip lost power and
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
