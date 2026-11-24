// HID over I2C as a DeviceKit driver (DeviceKit.md sections 6.4 and 8.2):
// the generic class driver for the firmware node of a device that speaks
// the protocol. It reaches the device through the `I2C` family of the
// node's provider and registers `Input` on the node itself, or `Sensors`
// when the device's report descriptor is a sensor hub's.

import GPIOBus
import HIDInput
import HIDSensors
import I2CBus
import Synchronization
import TarwinDeviceKit

/// How the device's interrupt reaches the driver.
public enum I2CHIDInterruptWiring: Sendable {
  /// One of the slot's own interrupts, unbound.
  case slot(InterruptSource)
  /// A line of a GPIO controller (ACPI `GpioInt`, or a device tree's
  /// `interrupts` under a GPIO controller): the controller's node, and
  /// whether the device pulls the line low to interrupt, as firmware says.
  /// The driver takes the line from that node's `GPIO` family.
  case gpio(controller: NodeHandle, activeLow: Bool)
}

/// What the driver's process gives the driver: what firmware and the slot
/// say about the device, time, and the way to the input service. The driver
/// runtime implements it.
public protocol I2CHIDEnvironment: Sendable {
  /// The register that holds the device's HID descriptor. Firmware says
  /// where it is: function 1 of the device's `_DSM` under ACPI, the
  /// `hid-descr-addr` property in a device tree.
  func descriptorRegister(_ slot: DeviceSlotHandle) -> Result<UInt16, DriverError>
  /// The device's interrupt: level triggered, held for as long as the
  /// device has something to be read.
  func interrupt(_ slot: DeviceSlotHandle) -> Result<I2CHIDInterruptWiring, DriverError>
  /// Waits on the driver's port for that interrupt's key, or until
  /// `milliseconds` pass. Used only while the device is brought up.
  func awaitInterrupt(milliseconds: UInt32) -> Bool
  /// The monotonic time, taken when an interrupt is handled.
  func timestampNanoseconds() -> UInt64
  /// The producer side of a new ring to the input service.
  func inputStream() throws(DriverError) -> InputReportWriter
  /// The input service sleeps on that ring: wake it.
  func signalInput()
  /// The producer side of a new ring to the sensor service, asked for when
  /// the device turns out to be a sensor hub.
  func sensorStream() throws(DriverError) -> SensorSampleWriter
  /// The sensor service sleeps on that ring: wake it.
  func signalSensors()
}

/// What the driver's state holds of the device: an input device or a
/// sensor hub, each over the same bus.
protocol I2CHIDFunction: ~Copyable {
  var phase: I2CHIDPhase { get }
  var counters: I2CHIDCounters { get }
  /// What `summary` says of the device beyond its counters.
  var note: String { get }
  mutating func interrupt(timestampNanoseconds: UInt64) -> Result<I2CHIDService, DriverError>
  mutating func sleep() -> Result<Void, DriverError>
  mutating func wake() -> Result<Void, DriverError>
  /// Leaves the device quiet for good.
  mutating func quiesce() -> Result<Void, DriverError>
  /// Wakes the service that sleeps on the device's ring.
  static func signal(_ environment: any I2CHIDEnvironment)
}

extension I2CHIDDevice: I2CHIDFunction {
  var note: String { "native mode \(device.nativeMode)" }
  mutating func quiesce() -> Result<Void, DriverError> {
    phase == .running ? sleep() : .success(())
  }
  static func signal(_ environment: any I2CHIDEnvironment) { environment.signalInput() }
}

extension I2CHIDSensorDevice: I2CHIDFunction {
  var note: String {
    let counters = hub.counters
    return "sensors \(hub.sensors.count), samples left out \(counters.ignored)"
  }
  static func signal(_ environment: any I2CHIDEnvironment) { environment.signalSensors() }
}

/// The driver's state as the driver itself holds it, whatever the device is.
protocol I2CHIDServing: AnyObject, Sendable {
  var log: any DriverLog { get }
  func service() -> Bool
  func suspend() -> Result<Void, DriverError>
  func resume() -> Result<Bool, DriverError>
  func close(to phase: I2CHIDCorePhase, quiesce: Bool) -> Result<Void, DriverError>
  func summary() -> String
}

enum I2CHIDCorePhase { case running, suspended, leaving, stopped, removed }

/// The driver's state, under one lock: a request to the device is several
/// bytes in one transaction and an answer in the next read.
final class I2CHIDCore<Function: I2CHIDFunction & ~Copyable>: I2CHIDServing {
  typealias Phase = I2CHIDCorePhase

  struct State: ~Copyable {
    var device: Function
    var phase = Phase.running
    /// An interrupt was taken while suspended; it is served on resume.
    var owed = false
  }

  let environment: any I2CHIDEnvironment
  let log: any DriverLog
  let state: Mutex<State>

  init(environment: any I2CHIDEnvironment, log: any DriverLog, device: consuming sending Function) {
    self.environment = environment
    self.log = log
    state = Mutex(State(device: device))
  }

  /// Serves one delivery. True when the interrupt is to be completed.
  func service() -> Bool {
    let timestamp = environment.timestampNanoseconds()
    let (complete, notify): (Bool, Bool) = state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended:
        state.owed = true
        return (false, false)
      case .leaving, .stopped, .removed: return (false, false)
      }
      switch state.device.interrupt(timestampNanoseconds: timestamp) {
      case .success(.delivered(let notifyPeer)): return (true, notifyPeer)
      case .success(.nothing): return (true, false)
      case .success(.reset):
        log.write(level: .info, category: "interrupt", message: "device reset; set up again")
        return (true, false)
      case .failure(.deviceRemoved):
        state.phase = .removed
        return (false, false)
      case .failure(let error):
        // Left masked: a device that cannot be read would interrupt for ever.
        log.write(level: .error, category: "health", message: "device given up: \(error)")
        return (false, false)
      }
    }
    if notify { Function.signal(environment) }
    return complete
  }

  func suspend() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .running else {
        return .failure(.invalidRequest("driver is not running"))
      }
      if case .failure(let error) = state.device.sleep() {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
      state.phase = .suspended
      return .success(())
    }
  }

  /// Wakes the device. True when an interrupt taken meanwhile waits to be
  /// served.
  func resume() -> Result<Bool, DriverError> {
    state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("driver is not suspended"))
      }
      if case .failure(let error) = state.device.wake() {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
      state.phase = .running
      let owed = state.owed
      state.owed = false
      return .success(owed)
    }
  }

  /// Ends the driver's use of the device. With `quiesce` the device is put
  /// to sleep first, so it stops raising an interrupt nobody takes.
  func close(to phase: Phase, quiesce: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      let was = state.phase
      guard was != .removed else { return .failure(.deviceRemoved) }
      state.phase = phase
      guard quiesce, was == .running || was == .suspended, state.device.phase != .failed else {
        return .success(())
      }
      switch state.device.quiesce() {
      case .success, .failure(.deviceRemoved): return .success(())
      case .failure(let error): return .failure(error)
      }
    }
  }

  func summary() -> String {
    state.withLock { state in
      let counters = state.device.counters
      let phase: String
      switch state.phase {
      case .running: phase = state.device.phase == .failed ? "failed" : "running"
      case .suspended: phase = "suspended"
      case .leaving: phase = "leaving"
      case .stopped: phase = "stopped"
      case .removed: phase = "removed"
      }
      return
        "\(phase), \(state.device.note), delivered \(counters.delivered)"
        + ", refused \(counters.refused), dropped \(counters.dropped)"
        + ", malformed \(counters.malformed), resets \(counters.resets)"
    }
  }
}

extension I2CHIDCore where Function == I2CHIDDevice {
  func report(kind: HIDReportKind, reportID: UInt8, sending bytes: [UInt8]?)
    -> Result<[UInt8], DriverError>
  {
    state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("device is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      let result: Result<[UInt8], DriverError>
      if let bytes {
        result = state.device.send(bytes, kind: kind).map { [] }
      } else {
        result = state.device.read(kind, reportID: reportID)
      }
      if case .failure(.deviceRemoved) = result { state.phase = .removed }
      return result
    }
  }
}

extension I2CHIDCore where Function == I2CHIDSensorDevice {
  func configure(sensor: Int, _ request: SensorRequest) -> Result<SensorSetting, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("device is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      let result = state.device.configure(sensor: sensor, request)
      if case .failure(.deviceRemoved) = result { state.phase = .removed }
      return result
    }
  }

  func setting(sensor: Int) -> Result<SensorSetting, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running, .suspended: return state.device.setting(sensor: sensor)
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
    }
  }
}

/// The `Sensors` family endpoint of a device that is a sensor hub.
public final class I2CHIDSensorsEndpoint: SensorHubEndpoint {
  private let core: I2CHIDCore<I2CHIDSensorDevice>
  public let sensors: [SensorInfo]

  init(core: I2CHIDCore<I2CHIDSensorDevice>, sensors: [SensorInfo]) {
    self.core = core
    self.sensors = sensors
  }

  public func configure(sensor: Int, _ request: SensorRequest) -> Result<SensorSetting, DriverError>
  {
    core.configure(sensor: sensor, request)
  }
  public func setting(sensor: Int) -> Result<SensorSetting, DriverError> {
    core.setting(sensor: sensor)
  }
}

/// The `Input` family endpoint of the device.
public final class I2CHIDInputEndpoint: InputDeviceEndpoint {
  private let core: I2CHIDCore<I2CHIDDevice>
  public let reportDescriptor: [UInt8]

  init(core: I2CHIDCore<I2CHIDDevice>, reportDescriptor: [UInt8]) {
    self.core = core
    self.reportDescriptor = reportDescriptor
  }

  public func send(_ bytes: [UInt8], kind: HIDReportKind) -> Result<Void, DriverError> {
    core.report(kind: kind, reportID: 0, sending: bytes).map { _ in }
  }
  public func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError> {
    core.report(kind: kind, reportID: reportID, sending: nil)
  }
}

/// The driver of one HID over I2C device's node. The process's port loop
/// calls `interruptDelivered()` when the key bound for the device's
/// interrupt arrives.
public final class I2CHIDDriver: Driver {
  private struct Running: Sendable {
    let core: any I2CHIDServing
    let interrupt: InterruptSource
    /// The GPIO line the interrupt was taken from, when it was.
    let line: (any GPIOLineEndpoint)?
  }
  private let environment: any I2CHIDEnvironment
  private let port: UInt64
  private let key: UInt64
  private let running = Mutex<Running?>(nil)

  /// `port` is the driver process's completion port and `key` the key its
  /// loop will see for the device's interrupt.
  public init(environment: any I2CHIDEnvironment, port: UInt64, key: UInt64) {
    self.environment = environment
    self.port = port
    self.key = key
  }

  /// The ACPI compatible IDs of the class (`PNP0C50`, and `ACPI0C50` for
  /// devices that also need a GPIO reset line), which a device carries
  /// under a hardware ID of its vendor.
  public static let acpiIdentities = ["PNP0C50", "ACPI0C50"]
  /// The device-tree binding of the class.
  public static let deviceTreeCompatible = "hid-over-i2c"

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver, which a vendor's driver outranks. A touch or a
  /// key can wake the system, and so can a sensor asked to.
  public static let manifestEntry = DriverManifestEntry(
    name: "I2CHID", executable: "I2CHID.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("acpi.cid", .anyOf(acpiIdentities.map { .string($0) }))], score: 400)!,
      MatchDictionary(
        forms: [("acpi.hid", .anyOf(acpiIdentities.map { .string($0) }))], score: 400)!,
      MatchDictionary(forms: [("dt.compatible", .scalar(.string(deviceTreeCompatible)))], score: 400)!,
    ],
    familiesOffered: [InputFamily.familyName, SensorsFamily.familyName],
    familiesUsed: [I2CFamily.familyName, GPIOFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["input", "sensor"]))

  private static func names(_ properties: [String: PropertyValue]) -> Bool {
    func holds(_ key: String, _ wanted: [String]) -> Bool {
      switch properties[key] {
      case .string(let name)?: return wanted.contains(name)
      case .array(let values)?:
        for case .string(let name) in values where wanted.contains(name) { return true }
        return false
      default: return false
      }
    }
    return holds("acpi.hid", acpiIdentities) || holds("acpi.cid", acpiIdentities)
      || holds("dt.compatible", [deviceTreeCompatible])
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.names(node.properties) ? .accept(0) : .decline("node is not a HID over I2C device")
  }

  /// Bring-up as the device sees it: every delivery it waits for is one the
  /// kernel masked, so each is completed once the device has been read.
  private struct BringUp: I2CHIDBringUp {
    let environment: any I2CHIDEnvironment
    let interrupt: InterruptSource
    func awaitInterrupt(milliseconds: UInt32) -> Bool {
      guard environment.awaitInterrupt(milliseconds: milliseconds) else { return false }
      _ = interrupt.noteDelivery()
      return true
    }
    func interruptHandled() { _ = interrupt.complete() }
    func nanoseconds() -> UInt64 { environment.timestampNanoseconds() }
  }

  /// Takes the device's line from its controller's `GPIO` family as an
  /// interrupt. The protocol defines the interrupt as a level the device
  /// holds until it has been read, so a level is what is asked for
  /// whatever firmware says of edges; a controller that cannot detect one
  /// refuses, and the driver does not start.
  private func claim(
    context: DriverContext, controller: NodeHandle, activeLow: Bool
  ) async -> Result<(source: InterruptSource, line: any GPIOLineEndpoint), DriverError> {
    let line: any GPIOLineEndpoint
    switch await context.connect(node: controller, as: GPIOFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): line = endpoint
    }
    // The line is this device's alone, so an interrupt still claimed on it
    // was a predecessor's that ended without stopping: it is taken over.
    if case .failure(let error) = line.releaseInterrupt() { return .failure(error) }
    if case .failure(let error) = line.configure(.input) { return .failure(error) }
    switch line.interrupt(trigger: activeLow ? .levelLow : .levelHigh) {
    case .failure(let error): return .failure(error)
    case .success(let backend):
      // A line has no kernel handle of its own; the key the port loop
      // knows it by names it within the driver.
      let handle = InterruptHandle(rawValue: key) ?? InterruptHandle(rawValue: 1)!
      return .success((InterruptSource(interrupt: handle, backend: backend), line))
    }
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.names(node.properties) else {
      return .failure(.unsupported("node is not a HID over I2C device"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id),
      let provider = NodeHandle(rawValue: node.provider)
    else { return .failure(.invalidRequest("device node has no slot or no provider")) }
    let bus: any I2CDeviceEndpoint
    switch await context.connect(node: provider, as: I2CFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): bus = endpoint
    }
    let register: UInt16
    switch environment.descriptorRegister(slot) {
    case .failure(let error): return .failure(error)
    case .success(let named): register = named
    }
    let interrupt: InterruptSource
    let line: (any GPIOLineEndpoint)?
    switch environment.interrupt(slot) {
    case .failure(let error): return .failure(error)
    case .success(.slot(let source)): (interrupt, line) = (source, nil)
    case .success(.gpio(let controller, let activeLow)):
      switch await claim(context: context, controller: controller, activeLow: activeLow) {
      case .failure(let error): return .failure(error)
      case .success(let claimed): (interrupt, line) = (claimed.source, claimed.line)
      }
    }
    // Bound before the reset: the device answers it with an interrupt.
    if case .failure(let error) = interrupt.bind(port: port, key: key) {
      _ = line?.releaseInterrupt()
      return .failure(error)
    }
    let log = context.log()
    let core: any I2CHIDServing
    let properties: [(key: String, value: PropertyValue)]
    let registered: Result<FamilyEndpoint, DriverError>
    do throws(DriverError) {
      let link = try I2CHIDLink(
        bus: bus, descriptorRegister: register,
        bringUp: BringUp(environment: environment, interrupt: interrupt))
      // What the device is, is in its report descriptor: a hub of sensors
      // goes to the sensor service, anything else to the input service.
      var transport = link.transport
      let bytes = try HIDInputDevice<I2CHIDTransport>.readDescriptor(&transport)
      if let parsed = try? HIDReportDescriptor(bytes: bytes), HIDSensorLayout.describesSensors(parsed)
      {
        let device = try I2CHIDSensorDevice(
          link: link, reportDescriptor: bytes, writer: try environment.sensorStream())
        properties = device.hub.nodeProperties
        let sensors = device.hub.sensors
        let hub = I2CHIDCore(environment: environment, log: log, device: device)
        core = hub
        for (key, value) in properties { context.setProperty(key: key, value: value) }
        registered = context.register(
          node: own, implementation: I2CHIDSensorsEndpoint(core: hub, sensors: sensors),
          as: SensorsFamily.self)
      } else {
        let device = try I2CHIDDevice(
          link: link, reportDescriptor: bytes, writer: try environment.inputStream())
        properties = device.device.nodeProperties
        let descriptor = device.device.descriptorBytes
        let input = I2CHIDCore(environment: environment, log: log, device: device)
        core = input
        for (key, value) in properties { context.setProperty(key: key, value: value) }
        registered = context.register(
          node: own, implementation: I2CHIDInputEndpoint(core: input, reportDescriptor: descriptor),
          as: InputFamily.self)
      }
    } catch {
      _ = line?.releaseInterrupt()
      return .failure(error)
    }
    if case .failure(let error) = registered {
      _ = core.close(to: .stopped, quiesce: true)
      _ = line?.releaseInterrupt()
      return .failure(error)
    }
    running.withLock { $0 = Running(core: core, interrupt: interrupt, line: line) }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// One delivery of the device's interrupt: what the device has is read
  /// and goes on to the input service, then the kernel unmasks.
  public func interruptDelivered() {
    guard let current = running.withLock({ $0 }), current.interrupt.noteDelivery() == .pending
    else { return }
    if current.core.service() { complete(current) }
  }

  private func complete(_ current: Running) {
    if case .failure(let error) = current.interrupt.complete() {
      current.core.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let result =
      reason == .removed
      ? current.core.close(to: .removed, quiesce: false)
      : current.core.close(to: .stopped, quiesce: true)
    // The line goes back to its controller once the device is quiet. A
    // controller that is itself gone has nothing left to release.
    if let line = current.line, case .failure(let error) = line.releaseInterrupt(),
      error != .deviceRemoved
    {
      current.core.log.write(
        level: .error, category: "interrupt", message: "line not released: \(error)")
    }
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// Every suspended state is the device's one sleep state: it keeps its
  /// settings there while it has power, and says so itself if it lost it.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return current.core.suspend()
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    switch current.core.resume() {
    case .failure(let error): return .failure(error)
    case .success(let owed):
      // The interrupt that woke the system is still masked: serve it now.
      if owed, current.core.service() { complete(current) }
      return .success(())
    }
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.core.close(to: .leaving, quiesce: true)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.core.summary()
  }
}
