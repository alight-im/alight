// The controller as DeviceKit runs it (DeviceKit.md sections 8.2 and 10.3):
// the `Driver` of a controller's node and the `I2C` family it registers
// there, which the drivers of the devices on the bus connect to.

import I2CBus
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver: the slot's resources, what
/// firmware says of the clock, and time. The driver runtime implements it.
public protocol DesignWareI2CEnvironment: Sendable {
  /// The slot's first register range, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// The slot's interrupt, unbound; nil when the controller has none.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError>
  /// The input clock's rate and whatever timing firmware gives.
  func timing(_ slot: DeviceSlotHandle) -> Result<DesignWareI2CTiming, DriverError>
  /// Waits on the driver's port for the interrupt's key, or until
  /// `microseconds` pass.
  func awaitInterrupt(microseconds: UInt32) -> Bool
  func pause(microseconds: UInt32)
  func monotonicNanoseconds() -> UInt64
}

/// The `I2C` family's implementation: the bus. Transactions are serialized;
/// one that arrives while the driver is suspended is refused, and after the
/// driver stopped the bus is gone.
public final class DesignWareI2CBus: I2CController {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var master: DesignWareI2CMaster
    var phase = Phase.running
  }
  private let state: Mutex<State>

  init(master: DesignWareI2CMaster) { state = Mutex(State(master: master)) }

  public func transfer(
    to target: I2CTarget, write: [UInt8], readLength: Int
  ) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("controller is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      let result = state.master.transfer(to: target, write: write, readLength: readLength)
      if case .failure(.deviceRemoved) = result { state.phase = .removed }
      return result
    }
  }

  public var counters: DesignWareI2CCounters { state.withLock { $0.master.counters } }

  var phase: Phase { state.withLock { $0.phase } }

  func quietInterrupt() {
    state.withLock { state in
      if state.phase != .removed { state.master.quietInterrupt() }
    }
  }

  /// Moves to `phase`. With `quiesce` the controller is disabled first.
  func move(to phase: Phase, from allowed: [Phase], quiesce: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard allowed.contains(state.phase) else {
        return .failure(.invalidRequest("controller is not in a state to do that"))
      }
      if quiesce, case .failure(let error) = state.master.quiesce() {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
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
      if case .failure(let error) = state.master.restore() {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
      state.phase = .running
      return .success(())
    }
  }

  func summary() -> String {
    state.withLock { state in
      let counters = state.master.counters
      return
        "\(state.phase), FIFOs \(state.master.transmitDepth)/\(state.master.receiveDepth)"
        + ", fastest \(state.master.fastestSpeed.hertz) Hz"
        + ", transactions \(counters.transactions)"
        + ", address refusals \(counters.addressRefusals)"
        + ", data refusals \(counters.dataRefusals), bus losses \(counters.busLosses)"
        + ", timeouts \(counters.timeouts), bus recoveries \(counters.busRecoveries)"
        + ", other failures \(counters.otherFailures)"
    }
  }
}

/// The driver of one controller's node. The process's port loop calls
/// `interruptDelivered()` for a delivery no transaction was waiting for.
public final class DesignWareI2CDriver: Driver {
  private struct Running: Sendable {
    let bus: DesignWareI2CBus
    let interrupt: InterruptSource?
    let log: any DriverLog
  }
  private let environment: any DesignWareI2CEnvironment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for the controller's interrupt.
  public init(environment: any DesignWareI2CEnvironment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  /// The ACPI hardware IDs chip makers gave the controller.
  public static let acpiIdentities = [
    "INT33C2", "INT33C3", "INT3432", "INT3433", "80860F41", "808622C1", "AMD0010", "AMDI0010",
    "AMDI0510", "APMC0D0F", "HISI02A1", "HISI02A2", "HISI02A3", "HYGO0010",
  ]
  /// The device-tree binding.
  public static let deviceTreeCompatible = "snps,designware-i2c"

  /// The controller as a PCI function of Intel's chipsets, inside the
  /// wrapper whose reset lines hold it. The chip fixes the input clock.
  struct IntelFunction {
    let devices: [UInt64]
    let clockHertz: UInt32
  }
  static let intelVendor: UInt64 = 0x8086
  static let intelFunctions = [
    // Sunrise Point.
    IntelFunction(
      devices: [0x9d60, 0x9d61, 0x9d62, 0x9d63, 0x9d64, 0x9d65, 0xa160, 0xa161],
      clockHertz: 120_000_000),
    // Cannon Lake, Ice Lake and Tiger Lake.
    IntelFunction(
      devices: [
        0x9dc5, 0x9dc6, 0x9de8, 0x9de9, 0x9dea, 0x9deb, 0xa368, 0xa369, 0xa36a, 0xa36b,
        0x34c5, 0x34c6, 0x34e8, 0x34e9, 0x34ea, 0x34eb,
        0xa0c5, 0xa0c6, 0xa0e8, 0xa0e9, 0xa0ea, 0xa0eb,
      ], clockHertz: 216_000_000),
  ]

  public static let manifestEntry = DriverManifestEntry(
    name: "DesignWareI2C", executable: "DesignWareI2C.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("acpi.hid", .anyOf(acpiIdentities.map { .string($0) }))], score: 500)!,
      MatchDictionary(
        forms: [("acpi.cid", .anyOf(acpiIdentities.map { .string($0) }))], score: 400)!,
      MatchDictionary(
        forms: [("dt.compatible", .scalar(.string(deviceTreeCompatible)))], score: 500)!,
    ]
      + intelFunctions.map {
        MatchDictionary(
          forms: [
            ("pci.vendor", .scalar(.u64(intelVendor))),
            ("pci.device", .anyOf($0.devices.map { .u64($0) })),
          ], score: 500)!
      },
    familiesOffered: [I2CFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  enum Identity: Equatable {
    case platform
    case intel(clockHertz: UInt32)
  }

  static func identity(_ properties: [String: PropertyValue]) -> Identity? {
    func holds(_ key: String, _ wanted: [String]) -> Bool {
      switch properties[key] {
      case .string(let name)?: return wanted.contains(name)
      case .array(let values)?:
        for case .string(let name) in values where wanted.contains(name) { return true }
        return false
      default: return false
      }
    }
    if holds("acpi.hid", acpiIdentities) || holds("acpi.cid", acpiIdentities)
      || holds("dt.compatible", [deviceTreeCompatible])
    {
      return .platform
    }
    if properties["pci.vendor"] == .u64(intelVendor), case .u64(let device)? = properties["pci.device"],
      let function = intelFunctions.first(where: { $0.devices.contains(device) })
    {
      return .intel(clockHertz: function.clockHertz)
    }
    return nil
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.identity(node.properties) != nil
      ? .accept(0) : .decline("node is not a DesignWare I2C controller")
  }

  /// A transaction's waits, with each delivery it consumes accounted for.
  private struct Waiter: DesignWareI2CWaiter {
    let environment: any DesignWareI2CEnvironment
    let interrupt: InterruptSource?
    func awaitInterrupt(microseconds: UInt32) -> Bool {
      guard let interrupt else {
        environment.pause(microseconds: microseconds)
        return false
      }
      guard environment.awaitInterrupt(microseconds: microseconds) else { return false }
      return interrupt.noteDelivery() == .pending
    }
    func interruptHandled() { _ = interrupt?.complete() }
    func pause(microseconds: UInt32) { environment.pause(microseconds: microseconds) }
    func nanoseconds() -> UInt64 { environment.monotonicNanoseconds() }
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard let identity = Self.identity(node.properties) else {
      return .failure(.unsupported("node is not a DesignWare I2C controller"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let backend: any MmioRegisterBackend
    switch environment.registers(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): backend = mapped
    }
    var timing: DesignWareI2CTiming
    switch environment.timing(slot) {
    case .failure(let error): return .failure(error)
    case .success(let given): timing = given
    }
    if case .intel(let clockHertz) = identity, timing.inputClockHertz == nil {
      timing.inputClockHertz = clockHertz
    }
    let interrupt: InterruptSource?
    switch environment.interrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(let source): interrupt = source
    }
    // The master leaves the controller disabled with every cause masked, so
    // binding afterwards cannot deliver anything from an earlier owner.
    let master: DesignWareI2CMaster
    do throws(DriverError) {
      master = try DesignWareI2CMaster(
        backend: backend, waiter: Waiter(environment: environment, interrupt: interrupt),
        configuration: DesignWareI2CConfiguration(
          timing: timing, interruptDriven: interrupt != nil, lpssWrapper: identity != .platform))
    } catch { return .failure(error) }
    if let interrupt, case .failure(let error) = interrupt.bind(port: port, key: key) {
      return .failure(error)
    }
    let bus = DesignWareI2CBus(master: master)
    let log = context.log()
    running.withLock { $0 = Running(bus: bus, interrupt: interrupt, log: log) }
    context.setProperty(
      key: "i2c.hertz", value: .u64(UInt64(min(master.fastestSpeed.hertz, timing.busHertz))))
    if case .failure(let error) = context.register(
      node: own, implementation: bus, as: I2CFamily.self)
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

  /// A delivery outside any transaction. Nothing is in flight, so there is
  /// nothing to serve: the causes are masked and the kernel unmasks.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), let interrupt = current.interrupt,
      interrupt.noteDelivery() == .pending
    else { return }
    current.bus.quietInterrupt()
    if case .failure(let error) = interrupt.complete() {
      current.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let all: [DesignWareI2CBus.Phase] = [.running, .suspended, .leaving, .stopped]
    let result =
      reason == .removed
      ? current.bus.move(to: .removed, from: all, quiesce: false)
      : current.bus.move(to: .stopped, from: all, quiesce: current.bus.phase == .running)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// Every suspended state is the controller disabled. It keeps nothing the
  /// driver does not write again on resume, so it may lose power.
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
