// The PL061 as DeviceKit runs it (DeviceKit.md sections 8.2 and 10.3): the
// `Driver` of the controller's node and the `GPIO` family it registers
// there.

import GPIOBus
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver. The driver runtime
/// implements it.
public protocol PL061Environment: Sendable {
  /// The slot's first register range, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// The slot's interrupt, unbound; nil when the controller has none.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError>
  /// Queues a notification with `key` on the port a line's driver bound.
  /// It never waits.
  func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError>
}

/// The `GPIO` family's implementation.
public final class PL061Bus: GPIOController {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var lines: PL061Lines
    var phase = Phase.running
  }
  private let state: Mutex<State>
  private let environment: any PL061Environment

  init(lines: PL061Lines, environment: any PL061Environment) {
    state = Mutex(State(lines: lines))
    self.environment = environment
  }

  public var lineCount: Int { PL061Lines.lineCount }
  public var counters: PL061Counters { state.withLock { $0.lines.counters } }

  /// Runs `body` on the controller when it may be touched.
  private func running<Value: Sendable>(
    _ body: (inout PL061Lines) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("controller is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      do throws(DriverError) {
        return .success(try body(&state.lines))
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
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
    let bus: PL061Bus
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

  /// The controller's interrupt was delivered. A line whose driver cannot
  /// be notified any more loses its interrupt.
  func service() -> Result<Void, DriverError> {
    let owed = running { lines throws(DriverError) in try lines.service() }
    switch owed {
    case .failure(.invalidRequest): return .success(())  // Suspended: nothing is enabled.
    case .failure(let error): return .failure(error)
    case .success(let notifications):
      for notification in notifications {
        if case .failure = environment.notify(port: notification.port, key: notification.key) {
          _ = releaseInterrupt(line: notification.line)
        }
      }
      return .success(())
    }
  }

  var phase: Phase { state.withLock { $0.phase } }

  /// Moves to `phase`. With `quiesce` the lines' interrupts are turned off
  /// first; the lines themselves keep what they drive.
  func move(to phase: Phase, from allowed: [Phase], quiesce: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard allowed.contains(state.phase) else {
        return .failure(.invalidRequest("controller is not in a state to do that"))
      }
      if quiesce {
        do throws(DriverError) { try state.lines.quiesce() } catch {
          if error == .deviceRemoved { state.phase = .removed }
          return .failure(error)
        }
      }
      state.phase = phase
      return .success(())
    }
  }

  func resume() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("controller is not suspended"))
      }
      do throws(DriverError) { try state.lines.restore() } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
      state.phase = .running
      return .success(())
    }
  }

  func summary() -> String { state.withLock { "\($0.phase), " + $0.lines.summary } }
}

/// The driver of one controller's node. The process's port loop calls
/// `interruptDelivered()` for the controller's key.
public final class PL061Driver: Driver {
  private struct Running: Sendable {
    let bus: PL061Bus
    let interrupt: InterruptSource?
    let log: any DriverLog
  }
  private let environment: any PL061Environment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  public init(environment: any PL061Environment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  public static let deviceTreeCompatible = "arm,pl061"
  public static let acpiIdentity = "ARMH0061"

  public static let manifestEntry = DriverManifestEntry(
    name: "PL061GPIO", executable: "PL061GPIO.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("dt.compatible", .scalar(.string(deviceTreeCompatible)))], score: 500)!,
      MatchDictionary(forms: [("acpi.hid", .scalar(.string(acpiIdentity)))], score: 500)!,
      MatchDictionary(forms: [("acpi.cid", .scalar(.string(acpiIdentity)))], score: 400)!,
    ],
    familiesOffered: [GPIOFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  static func matches(_ properties: [String: PropertyValue]) -> Bool {
    func holds(_ key: String, _ wanted: String) -> Bool {
      switch properties[key] {
      case .string(let name)?: return name == wanted
      case .array(let values)?: return values.contains(.string(wanted))
      default: return false
      }
    }
    return holds("dt.compatible", deviceTreeCompatible) || holds("acpi.hid", acpiIdentity)
      || holds("acpi.cid", acpiIdentity)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.matches(node.properties) ? .accept(0) : .decline("node is not a PL061")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.matches(node.properties) else {
      return .failure(.unsupported("node is not a PL061"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let backend: any MmioRegisterBackend
    switch environment.registers(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): backend = mapped
    }
    let interrupt: InterruptSource?
    switch environment.interrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(let source): interrupt = source
    }
    // The lines' interrupts are off before the controller's is bound, so
    // nothing an earlier owner enabled is delivered.
    let lines: PL061Lines
    do throws(DriverError) {
      lines = try PL061Lines(backend: backend, interrupts: interrupt != nil)
    } catch { return .failure(error) }
    if let interrupt, case .failure(let error) = interrupt.bind(port: port, key: key) {
      return .failure(error)
    }
    let bus = PL061Bus(lines: lines, environment: environment)
    let log = context.log()
    running.withLock { $0 = Running(bus: bus, interrupt: interrupt, log: log) }
    context.setProperty(key: "gpio.lines", value: .u64(UInt64(bus.lineCount)))
    if case .failure(let error) = context.register(
      node: own, implementation: bus, as: GPIOFamily.self)
    {
      running.withLock { $0 = nil }
      _ = bus.move(to: .stopped, from: [.running], quiesce: false)
      return .failure(error)
    }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + bus.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The controller's interrupt was delivered: the lines that asked are
  /// masked and their drivers notified, then the kernel unmasks.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), let interrupt = current.interrupt,
      interrupt.noteDelivery() == .pending
    else { return }
    if case .failure(let error) = current.bus.service() {
      // Not completed: a controller that cannot be served stays masked.
      current.log.write(
        level: .error, category: "interrupt", message: "controller not served: \(error)")
      return
    }
    if case .failure(let error) = interrupt.complete() {
      current.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let all: [PL061Bus.Phase] = [.running, .suspended, .leaving, .stopped]
    let result =
      reason == .removed
      ? current.bus.move(to: .removed, from: all, quiesce: false)
      : current.bus.move(to: .stopped, from: all, quiesce: current.bus.phase == .running)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// Every suspended state is the lines' interrupts off. The lines keep
  /// what they drive while the controller has power, and get it back on
  /// resume when it had none.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return current.bus.move(to: .suspended, from: [.running], quiesce: true)
  }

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
    return current.bus.move(to: .leaving, from: [.running, .suspended], quiesce: true)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.bus.summary()
  }
}
