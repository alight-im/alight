// The keyboard controller as a DeviceKit driver (DeviceKit.md section 8.2):
// one driver for the controller's node, which publishes a child node for
// the device on each port and registers the `Input` family on it.

import HIDInput
import Synchronization
import TarwinDeviceKit

/// The controller's I/O ports as its slot grants them.
public struct PS2PortBlock: Sendable {
  public let ports: any PS2PortBackend
  public let dataPort: UInt16
  public let commandPort: UInt16

  public init(ports: any PS2PortBackend, dataPort: UInt16, commandPort: UInt16) {
    self.ports = ports
    self.dataPort = dataPort
    self.commandPort = commandPort
  }
}

/// What the driver's process gives the driver: the resources of its slot
/// (Tarwin.md section 19.2), time, and the way to the input service. The
/// driver runtime implements it; nothing here reaches hardware by itself.
public protocol PS2DriverEnvironment: Sendable {
  func ports(_ slot: DeviceSlotHandle) -> Result<PS2PortBlock, DriverError>
  /// The interrupt of one device port. Firmware describes the auxiliary
  /// port's interrupt on a node of its own; the platform bus grants both
  /// with the controller's slot. Nil when the port has none.
  func interrupt(_ slot: DeviceSlotHandle, port: PS2Port) -> Result<InterruptSource?, DriverError>
  func delay() -> any PS2Delay
  /// The monotonic time, taken when an interrupt is handled.
  func timestampNanoseconds() -> UInt64
  /// The producer side of a new ring to the input service for the device on
  /// `port`.
  func inputStream(port: PS2Port) throws(DriverError) -> InputReportWriter
  /// The input service sleeps on that ring: wake it.
  func signalInput(port: PS2Port)
}

/// The driver's state. Everything that touches the controller happens under
/// one lock: the controller's command sequences must not interleave.
final class PS2Core: Sendable {
  enum Phase { case running, suspended, leaving, stopped, removed }

  struct Device: ~Copyable {
    var driver: PS2HIDDriver
    let node: NodeHandle
    /// The node of the pass-through stick behind the port's touchpad, where
    /// one is published.
    var stickNode: NodeHandle? = nil
    let epoch: UInt64
  }

  struct State: ~Copyable {
    let controller: I8042Controller
    var phase = Phase.running
    var first: Device?
    var second: Device?
    var mux0: Device?
    var mux1: Device?
    var mux2: Device?
    var mux3: Device?
    var epochs: UInt64 = 0
    var wake = Set(PS2Port.allCases)
    /// Interrupts taken while suspended; completed once resumed.
    var owed: Set<PS2Port> = []
    var reports: UInt64 = 0

    mutating func take(_ port: PS2Port) -> Device? {
      switch port {
      case .first: first.take()
      case .second: second.take()
      case .mux0: mux0.take()
      case .mux1: mux1.take()
      case .mux2: mux2.take()
      case .mux3: mux3.take()
      }
    }
    mutating func put(_ port: PS2Port, _ device: consuming Device) {
      switch port {
      case .first: first = consume device
      case .second: second = consume device
      case .mux0: mux0 = consume device
      case .mux1: mux1 = consume device
      case .mux2: mux2 = consume device
      case .mux3: mux3 = consume device
      }
    }
  }

  let environment: any PS2DriverEnvironment
  let context: DriverContext
  let log: any DriverLog
  let state: Mutex<State>

  init(
    environment: any PS2DriverEnvironment, context: DriverContext,
    controller: sending I8042Controller
  ) {
    self.environment = environment
    self.context = context
    log = context.log()
    state = Mutex(State(controller: controller))
  }

  // MARK: Devices

  /// Presents whatever the controller found on `port`. A device that cannot
  /// be presented is logged and left out; it does not take the other down.
  func attach(_ port: PS2Port, _ state: inout State) {
    guard let kind = state.controller.devices[port] else { return }
    do throws(DriverError) {
      let driver = try PS2HIDDriver(
        controller: state.controller, port: port, writer: try environment.inputStream(port: port))
      var properties = [String: PropertyValue]()
      for (key, value) in driver.device.nodeProperties { properties[key] = value }
      let name = switch kind {
      case .keyboard: "keyboard"
      case .mouse: "mouse"
      case .synapticsTouchpad, .elantechTouchpad, .cypressTouchpad, .alpsTouchpad: "touchpad"
      }
      let node = try context.publish(
        child: NodeDescriptionInput(
          name: name, busLocalAddress: [port.rawValue],
          properties: properties)
      ).get()
      state.epochs += 1
      let endpoint = PS2InputEndpoint(
        core: self, port: port, epoch: state.epochs,
        reportDescriptor: driver.device.descriptorBytes)
      if case .failure(let error) = context.register(
        node: node, implementation: endpoint, as: InputFamily.self)
      {
        context.unpublish(child: node)
        throw error
      }
      var device = Device(driver: driver, node: node, epoch: state.epochs)
      // A pointing stick behind or beside the pad is a pointing device of
      // its own: its own node and ring. One that cannot be presented is
      // logged and left out; it does not take the pad down.
      let stickServed = switch kind {
      case .synapticsTouchpad, .elantechTouchpad: true
      case .keyboard, .mouse, .cypressTouchpad, .alpsTouchpad: false
      }
      if state.controller.sticks[port] != nil, stickServed {
        do throws(DriverError) {
          let publication = try device.driver.attachStick(
            writer: environment.inputStream(port: port))
          var stickProperties = [String: PropertyValue]()
          for (key, value) in publication.properties { stickProperties[key] = value }
          let stickNode = try context.publish(
            child: NodeDescriptionInput(
              name: "mouse", busLocalAddress: [port.rawValue, 1],
              properties: stickProperties)
          ).get()
          let stickEndpoint = PS2InputEndpoint(
            core: self, port: port, epoch: state.epochs, stick: true,
            reportDescriptor: publication.descriptorBytes)
          if case .failure(let error) = context.register(
            node: stickNode, implementation: stickEndpoint, as: InputFamily.self)
          {
            context.unpublish(child: stickNode)
            throw error
          }
          device.stickNode = stickNode
        } catch {
          log.write(
            level: .error, category: "lifecycle",
            message: "stick on port \(port.rawValue) not presented: \(error)")
        }
      }
      state.put(port, consume device)
    } catch {
      log.write(
        level: .error, category: "lifecycle",
        message: "device on port \(port.rawValue) not presented: \(error)")
    }
  }

  func detach(_ port: PS2Port, _ state: inout State) {
    guard let device = state.take(port) else { return }
    context.unpublish(child: device.node)
    if let stickNode = device.stickNode { context.unpublish(child: stickNode) }
  }

  /// Moves every waiting byte to its device. Returns the ports whose ring
  /// reader must be woken.
  private func drain(_ state: inout State) -> Set<PS2Port> {
    var wake: Set<PS2Port> = []
    let timestamp = environment.timestampNanoseconds()
    // A controller that never runs dry is broken or hostile; stop after a
    // bounded amount and let the next interrupt carry on.
    for _ in 0..<16 {
      let bytes: [(port: PS2Port, byte: UInt8)]
      switch state.controller.poll() {
      case .success(let waiting): bytes = waiting
      case .failure(let error):
        log.write(level: .error, category: "interrupt", message: "controller not read: \(error)")
        return wake
      }
      for (port, byte) in bytes {
        guard var device = state.take(port) else {
          // Nothing was on this port: 0xAA is a device announcing itself.
          if byte == 0xaa, case .success(.some) = state.controller.replugged(port) {
            attach(port, &state)
          }
          continue
        }
        switch device.driver.received(byte, timestampNanoseconds: timestamp) {
        case .success(.absorbed): state.put(port, device)
        case .success(.delivered(let notifyPeer)):
          state.reports += 1
          if notifyPeer { wake.insert(port) }
          state.put(port, device)
        case .success(.replaced):
          context.unpublish(child: device.node)
          attach(port, &state)
        case .failure(let error):
          log.write(
            level: .error, category: "interrupt",
            message: "port \(port.rawValue) did not answer: \(error)")
          state.put(port, device)
        }
      }
      if bytes.count < PS2Limits.bytesPerPoll { break }
    }
    return wake
  }

  /// One interrupt of `port`. Returns whether it is to be completed now.
  func service(_ port: PS2Port) -> Bool {
    let (complete, wake) = state.withLock { state -> (Bool, Set<PS2Port>) in
      switch state.phase {
      case .running: return (true, drain(&state))
      case .suspended:
        // This is the wake. The bytes are read after `resume` has made the
        // controller usable again, and the line stays masked until then.
        state.owed.insert(port)
        return (false, [])
      case .leaving, .stopped, .removed: return (true, [])
      }
    }
    for port in wake { environment.signalInput(port: port) }
    return complete
  }

  // MARK: Power and lifecycle

  func suspend(listening: Set<PS2Port>) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .running else {
        return .failure(.invalidRequest("driver is not running"))
      }
      // `listening` is physical interrupts. Every multiplexed auxiliary port
      // shares the second port's interrupt. Arming that physical port arms
      // the logical devices behind it; an arm may also name one logical port.
      var armed = state.wake.intersection(listening)
      if listening.contains(.second) {
        armed.formUnion(state.wake.filter { $0.muxIndex != nil })
        if state.wake.contains(.second) {
          armed.formUnion([.mux0, .mux1, .mux2, .mux3])
        }
      }
      let result = state.controller.suspend(wake: armed)
      if case .success = result { state.phase = .suspended }
      return result
    }
  }

  /// Returns the interrupts taken while suspended.
  func resume() -> Result<Set<PS2Port>, DriverError> {
    let outcome = state.withLock { state -> Result<(Set<PS2Port>, Set<PS2Port>), DriverError> in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("driver is not suspended"))
      }
      let changed: Set<PS2Port>
      switch state.controller.resume() {
      case .failure(let error): return .failure(error)
      case .success(let ports): changed = ports
      }
      state.phase = .running
      var wake: Set<PS2Port> = []
      let timestamp = environment.timestampNanoseconds()
      for port in PS2Port.allCases {
        guard var device = state.take(port) else {
          if changed.contains(port) { attach(port, &state) }
          continue
        }
        // Nothing is known to be held any more.
        if case .delivered(notifyPeer: true) = device.driver.resumed(
          timestampNanoseconds: timestamp)
        {
          wake.insert(port)
        }
        if changed.contains(port) {
          context.unpublish(child: device.node)
          attach(port, &state)
        } else {
          state.put(port, device)
        }
      }
      wake.formUnion(drain(&state))
      let owed = state.owed
      state.owed = []
      return .success((owed, wake))
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let (owed, wake)):
      for port in wake { environment.signalInput(port: port) }
      return .success(owed)
    }
  }

  /// Closes the service. `quiesce` switches both device ports off, so the
  /// controller raises no interrupt nobody handles; a removed controller is
  /// not touched.
  func close(to phase: Phase, quiesce: Bool, unpublish: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      let was = state.phase
      state.phase = phase
      if unpublish { for port in PS2Port.allCases { detach(port, &state) } }
      guard quiesce, was == .running || was == .suspended else { return .success(()) }
      return state.controller.suspend(wake: [])
    }
  }

  func setWake(_ ports: Set<PS2Port>) { state.withLock { $0.wake = ports } }

  func summary() -> String {
    state.withLock { state in
      let found = PS2Port.allCases.compactMap { port in
        state.controller.devices[port].map { "port \(port.rawValue) \($0)" }
      }
      return "phase \(state.phase) " + found.joined(separator: ", ")
        + " reports \(state.reports)"
    }
  }

  /// A report to or from the device an endpoint was made for: `bytes` is
  /// sent when given, otherwise report `reportID` is read. `stick` answers
  /// the pass-through stick behind the port rather than its device.
  func report(
    _ port: PS2Port, epoch: UInt64, kind: HIDReportKind, reportID: UInt8, sending bytes: [UInt8]?,
    stick: Bool = false
  ) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      switch state.phase {
      case .removed: return .failure(.deviceRemoved)
      case .running: break
      case .suspended, .leaving, .stopped:
        return .failure(.invalidRequest("input device is not running"))
      }
      guard var device = state.take(port) else { return .failure(.deviceRemoved) }
      let result: Result<[UInt8], DriverError>
      if device.epoch != epoch {
        result = .failure(.deviceRemoved)
      } else if stick {
        if let bytes {
          result = device.driver.sendStick(bytes, kind: kind)?.map { [] }
            ?? .failure(.deviceRemoved)
        } else {
          result = device.driver.readStick(kind, reportID: reportID) ?? .failure(.deviceRemoved)
        }
      } else if let bytes {
        result = device.driver.device.send(bytes, kind: kind).map { [] }
      } else {
        result = device.driver.device.read(kind, reportID: reportID)
      }
      state.put(port, device)
      return result
    }
  }
}

/// The `Input` family endpoint of one PS/2 device. It answers for the
/// device it was made for only: after that device is unplugged or exchanged
/// it reports `deviceRemoved`, whatever sits on the port by then.
public final class PS2InputEndpoint: InputDeviceEndpoint {
  private let core: PS2Core
  private let epoch: UInt64
  public let port: PS2Port
  /// Whether the endpoint answers the pass-through stick behind the port's
  /// device rather than the device itself.
  public let stick: Bool
  public let reportDescriptor: [UInt8]

  init(
    core: PS2Core, port: PS2Port, epoch: UInt64, stick: Bool = false, reportDescriptor: [UInt8]
  ) {
    self.core = core
    self.port = port
    self.epoch = epoch
    self.stick = stick
    self.reportDescriptor = reportDescriptor
  }

  public func send(_ bytes: [UInt8], kind: HIDReportKind) -> Result<Void, DriverError> {
    core.report(port, epoch: epoch, kind: kind, reportID: 0, sending: bytes, stick: stick)
      .map { _ in }
  }
  public func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError> {
    core.report(port, epoch: epoch, kind: kind, reportID: reportID, sending: nil, stick: stick)
  }
}

/// The driver of the keyboard controller's node. The process's port loop
/// calls `interruptDelivered(port:)` when the key bound for that device
/// port's interrupt arrives.
public final class PS2ControllerDriver: Driver {
  private struct Running: Sendable {
    let core: PS2Core
    let interrupts: [PS2Port: InterruptSource]
  }
  private let environment: any PS2DriverEnvironment
  private let port: UInt64
  private let keys: [PS2Port: UInt64]
  private let running = Mutex<Running?>(nil)

  /// `port` is the driver process's completion port; `firstKey` and
  /// `secondKey` are the keys its loop will see for the two interrupts.
  public init(
    environment: any PS2DriverEnvironment, port: UInt64, firstKey: UInt64, secondKey: UInt64
  ) {
    self.environment = environment
    self.port = port
    keys = [.first: firstKey, .second: secondKey]
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1). It
  /// binds the controller through the keyboard port's node, which carries
  /// the I/O ports; a key or a mouse movement can wake the system.
  public static let manifestEntry = DriverManifestEntry(
    name: "PS2Controller", executable: "PS2Input.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("acpi.hid", .anyOf(PS2HIDDriver.keyboardHardwareIDs.map { .string($0) }))],
        score: 500)!,
      MatchDictionary(
        forms: [("acpi.cid", .anyOf(PS2HIDDriver.keyboardHardwareIDs.map { .string($0) }))],
        score: 400)!,
    ],
    familiesOffered: [InputFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["input"]))

  private static func names(_ properties: [String: PropertyValue]) -> Bool {
    for key in ["acpi.hid", "acpi.cid"] {
      switch properties[key] {
      case .string(let name)? where PS2HIDDriver.keyboardHardwareIDs.contains(name): return true
      case .array(let values)?:
        for case .string(let name) in values
        where PS2HIDDriver.keyboardHardwareIDs.contains(name) { return true }
      default: break
      }
    }
    return false
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.names(node.properties) ? .accept(0) : .decline("node is not a keyboard controller")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    guard Self.names(context.node().properties) else {
      return .failure(.unsupported("node is not a keyboard controller"))
    }
    guard let slot = context.slot() else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let block: PS2PortBlock
    switch environment.ports(slot) {
    case .failure(let error): return .failure(error)
    case .success(let granted): block = granted
    }
    var interrupts: [PS2Port: InterruptSource] = [:]
    for port in PS2Port.physical {
      switch environment.interrupt(slot, port: port) {
      case .failure(let error): return .failure(error)
      case .success(let source): interrupts[port] = source
      }
    }
    guard interrupts[.first] != nil else {
      return .failure(.invalidRequest("controller slot has no keyboard interrupt"))
    }
    // Bringing the controller up tests it, finds the devices and leaves
    // them reporting; whatever an earlier instance left is overwritten.
    let environment = self.environment
    let core: PS2Core
    do throws(DriverError) {
      core = PS2Core(
        environment: environment, context: context,
        controller: try I8042Controller(
          ports: block.ports, delay: environment.delay(), dataPort: block.dataPort,
          commandPort: block.commandPort,
          timestampNanoseconds: { environment.timestampNanoseconds() }))
    } catch { return .failure(error) }
    running.withLock { $0 = Running(core: core, interrupts: interrupts) }
    for (port, interrupt) in interrupts {
      if case .failure(let error) = interrupt.bind(port: self.port, key: keys[port]!) {
        running.withLock { $0 = nil }
        _ = core.close(to: .stopped, quiesce: true, unpublish: false)
        return .failure(error)
      }
    }
    context.setProperty(key: "power.wakeCapable", value: .bool(true))
    core.state.withLock { state in
      for port in PS2Port.allCases { core.attach(port, &state) }
    }
    core.log.write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// One delivery of a device port's interrupt: the waiting bytes go to
  /// their devices and on to the input service, then the kernel unmasks.
  public func interruptDelivered(port: PS2Port) {
    guard let current = running.withLock({ $0 }), let interrupt = current.interrupts[port],
      interrupt.noteDelivery() == .pending
    else { return }
    if current.core.service(port) { complete(interrupt, current.core) }
  }

  private func complete(_ interrupt: InterruptSource, _ core: PS2Core) {
    if case .failure(let error) = interrupt.complete() {
      core.log.write(
        level: .error, category: "interrupt", message: "interrupt not completed: \(error)")
    }
  }

  /// The device ports the power service armed for the next sleep
  /// (DeviceKit.md 16.4). Both are armed until it says otherwise.
  public func armWake(_ ports: Set<PS2Port>) {
    running.withLock { $0 }?.core.setWake(ports)
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let result =
      reason == .removed
      ? current.core.close(to: .removed, quiesce: false, unpublish: true)
      : current.core.close(to: .stopped, quiesce: true, unpublish: true)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// The controller has no power state of its own. Suspending leaves the
  /// armed ports able to raise their interrupt and switches the others off.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return current.core.suspend(listening: Set(current.interrupts.keys))
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    switch current.core.resume() {
    case .failure(let error): return .failure(error)
    case .success(let owed):
      for port in owed {
        if let interrupt = current.interrupts[port] { complete(interrupt, current.core) }
      }
      return .success(())
    }
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.core.close(to: .leaving, quiesce: true, unpublish: false)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.core.summary()
  }
}
