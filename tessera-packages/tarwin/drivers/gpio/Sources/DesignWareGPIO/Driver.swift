// The DesignWare APB GPIO as DeviceKit runs it (DeviceKit.md sections 8.2
// and 10.3): the `Driver` of the controller's node and the `GPIO` family it
// registers there.

import GPIOBus
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver. The driver runtime
/// implements it.
public protocol DesignWareGPIOEnvironment: Sendable {
  /// The slot's first register range, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// The slot's interrupts, unbound and in firmware's order. None when the
  /// controller has none; one for all of port A's lines; or one per line
  /// of port A, on a controller built that way.
  func interrupts(_ slot: DeviceSlotHandle) -> Result<[InterruptSource], DriverError>
  /// The controller's ports, as firmware has them
  /// (`designWareGPIODescription` reads them from a flattened device
  /// tree). The layout is the driver's to decide, from the node's identity.
  func description(_ slot: DeviceSlotHandle) -> Result<DesignWareGPIODescription, DriverError>
  /// Queues a notification with `key` on the port a line's driver bound.
  /// It never waits.
  func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError>
}

/// The `GPIO` family's implementation. Lines are numbered
/// `DesignWareGPIODescription.line(port:pin:)`.
public final class DesignWareGPIOBus: GPIOController {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var lines: DesignWareGPIOLines
    var phase = Phase.running
  }
  private let state: Mutex<State>
  private let environment: any DesignWareGPIOEnvironment
  public let lineCount: Int

  init(lines: DesignWareGPIOLines, environment: any DesignWareGPIOEnvironment) {
    lineCount = lines.lineCount
    state = Mutex(State(lines: lines))
    self.environment = environment
  }

  public var counters: DesignWareGPIOCounters { state.withLock { $0.lines.counters } }

  /// Runs `body` on the controller when it may be touched.
  private func running<Value: Sendable>(
    _ body: (inout DesignWareGPIOLines) throws(DriverError) -> Value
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

  /// Tells the lines' drivers. A line whose driver cannot be notified any
  /// more loses its interrupt.
  private func notify(_ owed: [DesignWareGPIONotification]) {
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
    let bus: DesignWareGPIOBus
    let line: Int
    let token: UInt64
    func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
      bus.running { lines throws(DriverError) in
        try lines.bind(line: line, token: token, port: port, key: key)
      }.map { owed in if let owed { bus.notify([owed]) } }
    }
    func complete() -> Result<Void, DriverError> {
      bus.running { lines throws(DriverError) in try lines.complete(line: line, token: token) }
        .map { owed in if let owed { bus.notify([owed]) } }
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

  /// One of the controller's interrupts was delivered.
  func service() -> Result<Void, DriverError> {
    switch running({ lines throws(DriverError) in try lines.service() }) {
    case .failure(.invalidRequest): return .success(())  // Suspended: every line is masked.
    case .failure(let error): return .failure(error)
    case .success(let owed):
      notify(owed)
      return .success(())
    }
  }

  var phase: Phase { state.withLock { $0.phase } }

  /// Moves to `phase`. With `quiesce` the lines' interrupts are masked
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
    let owed: Result<[DesignWareGPIONotification], DriverError> = state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("controller is not suspended"))
      }
      do throws(DriverError) {
        let owed = try state.lines.restore()
        state.phase = .running
        return .success(owed)
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
    }
    return owed.map { notify($0) }
  }

  func summary() -> String { state.withLock { "\($0.phase), " + $0.lines.summary } }
}

/// The driver of one controller's node. The process's port loop calls
/// `interruptDelivered(key:)` for each of the controller's keys.
public final class DesignWareGPIODriver: Driver {
  private struct Running: Sendable {
    let bus: DesignWareGPIOBus
    let interrupts: [InterruptSource]
    let log: any DriverLog
  }
  private let environment: any DesignWareGPIOEnvironment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  /// The controller's interrupts are bound to `port`, the first with
  /// `key` and each further one with the key after.
  public init(environment: any DesignWareGPIOEnvironment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  /// The names the controller goes by, and where each has its registers.
  static let identities: [(key: String, name: String, layout: DesignWareGPIORegisterLayout)] = [
    ("dt.compatible", "snps,dw-apb-gpio", .standard),
    ("dt.compatible", "apm,dw-apb-gpio", .relocated),
    ("acpi.hid", "APMC0D07", .standard), ("acpi.hid", "HISI0181", .standard),
    ("acpi.hid", "FUJI200A", .standard), ("acpi.hid", "APMC0D81", .relocated),
    ("acpi.cid", "APMC0D07", .standard), ("acpi.cid", "HISI0181", .standard),
    ("acpi.cid", "FUJI200A", .standard), ("acpi.cid", "APMC0D81", .relocated),
  ]

  public static let manifestEntry = DriverManifestEntry(
    name: "DesignWareGPIO", executable: "DesignWareGPIO.Main",
    matchDictionaries: identities.map {
      MatchDictionary(
        forms: [($0.key, .scalar(.string($0.name)))], score: $0.key == "acpi.cid" ? 400 : 500)!
    },
    familiesOffered: [GPIOFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  /// The layout of the controller a node describes; nil when the node is
  /// not one. The first of the node's identities that is known decides.
  public static func layout(
    of properties: [String: PropertyValue]
  ) -> DesignWareGPIORegisterLayout? {
    for key in ["dt.compatible", "acpi.hid", "acpi.cid"] {
      let names: [PropertyValue]
      switch properties[key] {
      case .string(let name)?: names = [.string(name)]
      case .array(let values)?: names = values
      default: continue
      }
      for case .string(let name) in names {
        if let known = identities.first(where: { $0.key == key && $0.name == name }) {
          return known.layout
        }
      }
    }
    return nil
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.layout(of: node.properties) != nil
      ? .accept(0) : .decline("node is not a DesignWare GPIO controller")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let layout = Self.layout(of: node.properties) else {
      return .failure(.unsupported("node is not a DesignWare GPIO controller"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    var description: DesignWareGPIODescription
    switch environment.description(slot) {
    case .failure(let error): return .failure(error)
    case .success(let found): description = found
    }
    description.layout = layout
    let backend: any MmioRegisterBackend
    switch environment.registers(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): backend = mapped
    }
    let interrupts: [InterruptSource]
    switch environment.interrupts(slot) {
    case .failure(let error): return .failure(error)
    case .success(let sources): interrupts = sources
    }
    guard interrupts.count <= 1 || interrupts.count == description.widths[0] else {
      return .failure(.invalidRequest("controller has neither one interrupt nor one per line"))
    }
    // The lines' interrupts are masked before the controller's are bound,
    // so nothing an earlier owner enabled is delivered.
    let lines: DesignWareGPIOLines
    do throws(DriverError) {
      lines = try DesignWareGPIOLines(
        backend: backend, description: description, interrupts: !interrupts.isEmpty)
    } catch { return .failure(error) }
    for (index, interrupt) in interrupts.enumerated() {
      if case .failure(let error) = interrupt.bind(port: port, key: key &+ UInt64(index)) {
        return .failure(error)
      }
    }
    let bus = DesignWareGPIOBus(lines: lines, environment: environment)
    let log = context.log()
    running.withLock { $0 = Running(bus: bus, interrupts: interrupts, log: log) }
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

  /// The interrupt bound with `key` was delivered: the lines that asked
  /// are masked and their drivers notified, then the kernel unmasks.
  public func interruptDelivered(key delivered: UInt64) {
    guard let current = running.withLock({ $0 }) else { return }
    let index = delivered &- key
    guard index < UInt64(current.interrupts.count) else { return }
    let interrupt = current.interrupts[Int(index)]
    guard interrupt.noteDelivery() == .pending else { return }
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
    let all: [DesignWareGPIOBus.Phase] = [.running, .suspended, .leaving, .stopped]
    let result =
      reason == .removed
      ? current.bus.move(to: .removed, from: all, quiesce: false)
      : current.bus.move(to: .stopped, from: all, quiesce: current.bus.phase == .running)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// Every suspended state is the lines' interrupts masked. The lines keep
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
